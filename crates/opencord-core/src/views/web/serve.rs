//! Answering a page (web apps design §6): every URL the engine asks for in
//! the page's origin, each answer with the content policy and
//! `nosniff`.
//!
//! - `/<p>`: the package file `web/<p>`, by the hash `ViewOpened` listed,
//!   as a file on disk (the cache) the native part streams.
//! - `/_opencord/avatar/<user id>`, `/_opencord/attachment/<id>` (decrypted
//!   in memory, never written), `/_opencord/file/<path>`,
//!   `/_opencord/file-token/<token>`, `/_opencord/image?url=…`: fetched with
//!   this device's credentials, as bytes, typed only as an image, audio,
//!   video or font, else plain data.
//! - `/_opencord/picked/<token>`: a file the viewer picked, to its own
//!   view, while the token is fresh (read again for each piece of a big
//!   file), as plain data, streamed from where it lies.
//! - `/_opencord/session`: the `sessionStorage` pairs from the page's note,
//!   to its own view, once, as JSON.
//! - Anything else, or a host other than the view's: 404.

use std::time::Instant;

use opencord_plugins::limits::IMAGE_FETCH_MAX_BYTES;

use super::files::{FILE_IMAGE_MAX_BYTES, Known, TOKEN_MAX_CHARS, URL_MAX_BYTES};
use super::{PICKED_FOR, Shared, check_path};
use crate::api::types::{CoreError, WebAppBody, WebAppResponse};
use crate::views::web::origin::{self, OPENCORD_PREFIX};
use crate::views::web::policy::{self, CONTENT_POLICY, OCTET_STREAM};

/// The `/_opencord/` files one page can have on their way at once: each is
/// held whole in memory, and a page may ask for hundreds.
pub(crate) const PAGE_FETCHES: usize = 6;

/// What one view's page is, for one answer.
struct Page {
    key: String,
    plugin_id: String,
    host: String,
    fetches: std::sync::Arc<tokio::sync::Semaphore>,
}

pub(super) async fn fetch(
    shared: &Shared,
    view_id: &str,
    url: &str,
) -> Result<WebAppResponse, CoreError> {
    let page = {
        let state = shared.lock();
        let view = state
            .views
            .get(view_id)
            .ok_or_else(|| CoreError::InvalidInput {
                message: "that view isn't open".to_owned(),
            })?;
        Page {
            key: view.key.clone(),
            plugin_id: view.plugin_id.clone(),
            host: view.host.clone(),
            fetches: view.fetches.clone(),
        }
    };
    let began = Instant::now();
    let Some(asked) = origin::read_url(url).filter(|asked| asked.host == page.host) else {
        tracing::debug!(view = %view_id, "a page asked for another origin, or a bad URL");
        return Ok(not_found(CONTENT_POLICY));
    };
    let answer = match asked.path.strip_prefix(OPENCORD_PREFIX) {
        Some(rest) => opencord_path(shared, view_id, &page, rest, &asked.query).await,
        None => package_file(shared, view_id, &page, &asked.path).await,
    };
    let response = answer.unwrap_or_else(|| not_found(CONTENT_POLICY));
    tracing::debug!(view = %view_id, status = response.status, after_ms = began.elapsed().as_millis() as u64, "a page's request answered");
    Ok(response)
}

/// `/<p>` → `web/<p>`, checked against its hash.
async fn package_file(
    shared: &Shared,
    view_id: &str,
    page: &Page,
    path: &str,
) -> Option<WebAppResponse> {
    let package_path = format!("web{path}");
    check_path(&package_path).ok()?;
    let known: Known = {
        let state = shared.lock();
        state.views.get(view_id)?.files.get(&package_path)?.clone()
    };
    match shared
        .asset_by_hash(&page.key, &page.plugin_id, &package_path, known)
        .await
    {
        Ok(cached) => Some(WebAppResponse {
            status: 200,
            headers: policy::headers(CONTENT_POLICY, policy::content_type(&package_path)),
            body: WebAppBody::File(cached.to_string_lossy().into_owned()),
        }),
        Err(error) => {
            tracing::warn!(view = %view_id, ?error, "a page's file couldn't be loaded");
            None
        }
    }
}

/// `/_opencord/<rest>`.
async fn opencord_path(
    shared: &Shared,
    view_id: &str,
    page: &Page,
    rest: &str,
    query: &str,
) -> Option<WebAppResponse> {
    let (kind, value) = rest.split_once('/').unwrap_or((rest, ""));
    let plugin = &page.plugin_id;
    // Waited for, then held until the answer is made. A picked file is read
    // from the viewer's disk in pieces, and the session is in memory, so
    // they take no turn.
    let _turn = match kind {
        "picked" | "session" => None,
        _ => page.fetches.acquire().await.ok(),
    };
    let fetched = match kind {
        "avatar" => {
            let user: i64 = value.parse().ok()?;
            let hash = shared
                .lock()
                .avatars
                .get(&(page.key.clone(), user))
                .cloned()?;
            shared.transport.avatar(&page.key, &hash).await
        }
        "attachment" => {
            let id: i64 = value.parse().ok()?;
            shared.transport.attachment(&page.key, plugin, id).await
        }
        "file" => {
            check_path(value).ok()?;
            let route = format!("/plugins/{plugin}/files/{value}");
            shared.fetch(&page.key, route, FILE_IMAGE_MAX_BYTES).await
        }
        "file-token" => {
            let fine = (1..=TOKEN_MAX_CHARS).contains(&value.len())
                && value
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
            if !fine {
                return None;
            }
            let route = format!("/plugins/{plugin}/files/t/{value}");
            shared.fetch(&page.key, route, FILE_IMAGE_MAX_BYTES).await
        }
        "image" if value.is_empty() => {
            let url = origin::query_value(query, "url")?;
            if !url.starts_with("https://") || url.len() > URL_MAX_BYTES {
                return None;
            }
            let route = format!(
                "/plugins/{plugin}/images?url={}",
                origin::percent_encode(&url)
            );
            shared.fetch(&page.key, route, IMAGE_FETCH_MAX_BYTES).await
        }
        "picked" => return picked(shared, view_id, value),
        "session" if value.is_empty() => return session(shared, view_id),
        _ => return None,
    };
    match fetched {
        Ok(bytes) => {
            let content_type = policy::media_type(&bytes, value);
            Some(WebAppResponse {
                status: 200,
                headers: policy::headers(CONTENT_POLICY, content_type),
                body: WebAppBody::Bytes(bytes),
            })
        }
        Err(error) => {
            tracing::info!(view = %view_id, kind, ?error, "an Opencord path couldn't be fetched for a page");
            None
        }
    }
}

/// A picked file, for its own view only, while its token is fresh: a big
/// file is read in pieces, a request each (owner, 2026-12-07).
fn picked(shared: &Shared, view_id: &str, token: &str) -> Option<WebAppResponse> {
    let path = {
        let mut state = shared.lock();
        let picked = state.picked.get(token)?;
        if picked.view_id != view_id {
            return None;
        }
        if picked.at.elapsed() >= PICKED_FOR {
            state.picked.remove(token);
            return None;
        }
        picked.path.clone()
    };
    Some(WebAppResponse {
        status: 200,
        headers: policy::headers(CONTENT_POLICY, OCTET_STREAM),
        body: WebAppBody::File(path.to_string_lossy().into_owned()),
    })
}

/// The `sessionStorage` pairs the page's note gave back, to its own view,
/// once: only the first document the view loads gets them (design §11).
fn session(shared: &Shared, view_id: &str) -> Option<WebAppResponse> {
    let pairs = shared.lock().views.get_mut(view_id)?.session.take()?;
    tracing::debug!(view = %view_id, bytes = pairs.len(), "a page's session was given back");
    Some(WebAppResponse {
        status: 200,
        headers: policy::headers(CONTENT_POLICY, "application/json; charset=utf-8"),
        body: WebAppBody::Bytes(pairs.into_bytes()),
    })
}

fn not_found(policy: &str) -> WebAppResponse {
    WebAppResponse {
        status: 404,
        headers: policy::headers(policy, "text/plain; charset=utf-8"),
        body: WebAppBody::Bytes(Vec::new()),
    }
}
