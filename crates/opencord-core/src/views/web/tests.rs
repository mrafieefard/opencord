//! Plugin web apps in the core (web apps plan Task 4), with a fake server.
//! Each test's name is what it checks; "Fails if" names the code it guards.

use std::collections::{BTreeSet, HashMap};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_util::future::BoxFuture;
use opencord_proto::v1 as proto;
use proto::request::Kind as Request;
use proto::response::Result as Response;
use sha2::{Digest as _, Sha256};

use super::origin::storage_id;
use super::policy::{content_policy, content_type};
use crate::api::types::{
    ActivitySession, AgreementState, Channel, ChannelKind, CoreError, CoreEventPayload, ErrorCode,
    Member, User, ViewOpen, WebAppBody, WebAppResponse,
};
use crate::http::HttpResponse;
use crate::views::ViewPlatform;
use crate::views::client::{At, ViewOutput, ViewTransport, Views};

const PAGE: &[u8] = b"<!doctype html><script src=\"app.js\"></script>";
const APP_JS: &[u8] = b"opencord.send('hello', {});";
/// What the fake server answers for `/_opencord/avatar/7`.
const AVATAR_PNG: &[u8] = b"\x89PNG\r\n\x1a\nfake avatar";
/// A decrypted attachment, as the media cache hands it over.
const SECRET: &[u8] = b"<html>the attachment's secret words</html>";

fn sha(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

/// A server with one plugin, `tickets`, on the channel 42 and in the
/// activity session 9; what it answers can be changed between calls.
struct FakeServer {
    web_app: Mutex<Result<proto::PluginWebApp, CoreError>>,
    opened: Mutex<proto::ViewOpened>,
    /// Package files by path: what `GET /plugins/tickets/assets/<path>`
    /// answers.
    files: Mutex<HashMap<String, Vec<u8>>>,
    /// Plugin file routes (`/plugins/tickets/files/...`) and the image route.
    routes: Mutex<HashMap<String, Vec<u8>>>,
    asked: Mutex<Vec<(String, Request)>>,
    fetched: Mutex<Vec<String>>,
    uploads: Mutex<Vec<(i64, String)>>,
    in_call: AtomicBool,
    /// While set, `get` answers only once it is closed.
    gate: Mutex<Option<Arc<tokio::sync::Semaphore>>>,
}

impl FakeServer {
    fn new(domains: &[&str]) -> Arc<Self> {
        let mut files = HashMap::new();
        files.insert("web/index.html".to_owned(), PAGE.to_vec());
        files.insert("web/app.js".to_owned(), APP_JS.to_vec());
        let server = Arc::new(Self {
            web_app: Mutex::new(Ok(web_app(2, domains))),
            opened: Mutex::new(opened(domains, &files)),
            files: Mutex::new(files),
            routes: Mutex::default(),
            asked: Mutex::default(),
            fetched: Mutex::default(),
            uploads: Mutex::default(),
            in_call: AtomicBool::new(true),
            gate: Mutex::default(),
        });
        server.approve(domains);
        server
    }

    /// The admin approved exactly `domains`: what the next
    /// `GetPluginWebApp` and `ViewOpened` say.
    fn approve(&self, domains: &[&str]) {
        let domains: Vec<String> = domains.iter().map(|d| (*d).to_owned()).collect();
        if let Ok(app) = self.web_app.lock().unwrap().as_mut() {
            app.domains = domains.clone();
        }
        self.opened.lock().unwrap().web_domains = domains;
    }

    fn requests(&self) -> Vec<Request> {
        self.asked
            .lock()
            .unwrap()
            .iter()
            .map(|(_, kind)| kind.clone())
            .collect()
    }

    fn open_views(&self) -> usize {
        self.requests()
            .iter()
            .filter(|kind| matches!(kind, Request::OpenView(_)))
            .count()
    }
}

fn web_app(api: u32, domains: &[&str]) -> proto::PluginWebApp {
    proto::PluginWebApp {
        plugin_id: "tickets".into(),
        name: "Tickets".into(),
        author: "Ada".into(),
        icon_hash: String::new(),
        verified: true,
        api,
        domains: domains.iter().map(|d| (*d).to_owned()).collect(),
        entry: "web/index.html".into(),
    }
}

fn opened(domains: &[&str], files: &HashMap<String, Vec<u8>>) -> proto::ViewOpened {
    let mut refs: Vec<proto::PluginFileRef> = files
        .iter()
        .map(|(path, bytes)| proto::PluginFileRef {
            path: path.clone(),
            sha256: sha(bytes),
            size_bytes: bytes.len() as u64,
        })
        .collect();
    refs.sort_by(|a, b| a.path.cmp(&b.path));
    proto::ViewOpened {
        view_id: 5,
        plugin_id: "tickets".into(),
        api: 2,
        entry: "web/index.html".into(),
        files: refs,
        show_errors: false,
        web_domains: domains.iter().map(|d| (*d).to_owned()).collect(),
        dev: false,
    }
}

impl ViewTransport for FakeServer {
    fn request(&self, key: &str, kind: Request) -> BoxFuture<'static, Result<Response, CoreError>> {
        self.asked
            .lock()
            .unwrap()
            .push((key.to_owned(), kind.clone()));
        let answer = match kind {
            Request::GetPluginWebApp(_) => self
                .web_app
                .lock()
                .unwrap()
                .clone()
                .map(Response::PluginWebApp),
            Request::OpenView(_) => Ok(Response::ViewOpened(self.opened.lock().unwrap().clone())),
            _ => Ok(Response::Ack(proto::Ack {})),
        };
        Box::pin(async move { answer })
    }

    fn get(
        &self,
        _key: &str,
        path: String,
        _limit: usize,
    ) -> BoxFuture<'static, Result<HttpResponse, CoreError>> {
        self.fetched.lock().unwrap().push(path.clone());
        let asset = path
            .strip_prefix("/plugins/tickets/assets/")
            .map(|rest| rest.split('?').next().unwrap_or_default().to_owned());
        let body = match asset {
            Some(asset) => self.files.lock().unwrap().get(&asset).cloned(),
            None => self.routes.lock().unwrap().get(&path).cloned(),
        };
        let gate = self.gate.lock().unwrap().clone();
        Box::pin(async move {
            if let Some(gate) = gate {
                // Never granted: closing the gate lets every waiter go.
                let _ = gate.acquire().await;
            }
            Ok(match body {
                Some(body) => HttpResponse { status: 200, body },
                None => HttpResponse {
                    status: 404,
                    body: Vec::new(),
                },
            })
        })
    }

    fn avatar(&self, _key: &str, hash: &str) -> BoxFuture<'static, Result<Vec<u8>, CoreError>> {
        let answer = if hash == "h7" {
            Ok(AVATAR_PNG.to_vec())
        } else {
            Err(CoreError::InvalidInput {
                message: "no such avatar".into(),
            })
        };
        Box::pin(async move { answer })
    }

    fn attachment(
        &self,
        _key: &str,
        attachment_id: i64,
    ) -> BoxFuture<'static, Result<Vec<u8>, CoreError>> {
        let answer = if attachment_id == 9 {
            Ok(SECRET.to_vec())
        } else {
            Err(CoreError::InvalidInput {
                message: "no such attachment".into(),
            })
        };
        Box::pin(async move { answer })
    }

    fn upload(
        &self,
        _key: &str,
        server_view: i64,
        path: String,
    ) -> BoxFuture<'static, Result<(String, u64), CoreError>> {
        self.uploads.lock().unwrap().push((server_view, path));
        Box::pin(async { Ok(("notes.txt".to_owned(), 5)) })
    }

    fn in_call(&self, _key: &str, _channel_id: i64) -> bool {
        self.in_call.load(Ordering::Relaxed)
    }
}

fn plugin_channel(id: i64, plugin_id: &str) -> Channel {
    Channel {
        id,
        kind: ChannelKind::Plugin,
        name: "tickets".into(),
        topic: None,
        parent_id: None,
        position: 0,
        overwrites: Vec::new(),
        bitrate: 0,
        user_limit: 0,
        text_in_voice: false,
        plugin_id: Some(plugin_id.into()),
        type_key: Some("board".into()),
        plugin_state: None,
    }
}

fn member(id: i64, avatar_hash: &str) -> Member {
    Member {
        user: User {
            id,
            public_key_hex: String::new(),
            fingerprint: String::new(),
            display_name: "Bea".into(),
            avatar_hash: Some(avatar_hash.into()),
        },
        nickname: None,
        role_ids: Vec::new(),
        joined_at_ms: 0,
    }
}

fn session(id: i64) -> ActivitySession {
    ActivitySession {
        id,
        channel_id: 3,
        plugin_id: "tickets".into(),
        activity_key: "board".into(),
        name: "Board".into(),
        icon: String::new(),
        plugin_name: "Tickets".into(),
        starter_id: 1,
        started_at_ms: 0,
        viewer_ids: Vec::new(),
    }
}

/// The views service on `server` for the servers `keys`, each with the
/// plugin channel 42 and the session 9, and the member 7 with an avatar.
fn views_on(server: Arc<FakeServer>, dir: &Path, keys: &[&str]) -> Views {
    let views = Views::new(tokio::runtime::Handle::current(), dir, server);
    for key in keys {
        views.observe(
            key,
            &CoreEventPayload::ChannelCreate(plugin_channel(42, "tickets")),
        );
        views.observe(key, &CoreEventPayload::ActivitySessionCreate(session(9)));
        views.observe(key, &CoreEventPayload::MemberJoin(member(7, "h7")));
    }
    views
}

async fn open_web(views: &Views, key: &str) -> (String, String) {
    match views.open(key, At::Channel(42)).await.unwrap() {
        ViewOpen::Web {
            view_id, origin, ..
        } => (view_id, origin),
        other => panic!("not a web view: {other:?}"),
    }
}

fn header<'a>(response: &'a WebAppResponse, name: &str) -> Option<&'a str> {
    response
        .headers
        .iter()
        .find(|(key, _)| key.eq_ignore_ascii_case(name))
        .map(|(_, value)| value.as_str())
}

fn bytes_of(response: &WebAppResponse) -> Vec<u8> {
    match &response.body {
        WebAppBody::Bytes(bytes) => bytes.clone(),
        WebAppBody::File(path) => std::fs::read(path).unwrap(),
    }
}

async fn next_output(outputs: &mut tokio::sync::mpsc::UnboundedReceiver<ViewOutput>) -> ViewOutput {
    tokio::time::timeout(Duration::from_secs(5), outputs.recv())
        .await
        .expect("no output came")
        .expect("the outputs closed")
}

async fn wait_for(server: &FakeServer, what: &str, found: impl Fn(&Request) -> bool) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while !server.requests().iter().any(&found) {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap_or_else(|_| panic!("the server never got {what}"));
}

/// Every file under `dir`, read.
fn every_file(dir: &Path) -> Vec<(std::path::PathBuf, Vec<u8>)> {
    let mut found = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return found;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            found.extend(every_file(&path));
        } else if let Ok(bytes) = std::fs::read(&path) {
            found.push((path, bytes));
        }
    }
    found
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle)
}

const POLICY_NONE: &str = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; \
style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' data: blob:; \
font-src 'self' data:; connect-src 'self'; worker-src 'self'; frame-src 'none'; \
child-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'; \
manifest-src 'none'; frame-ancestors 'none'";

// Fails if `origin::storage_id` takes more or less of the hash, another
// separator, or hashes something other than the server key.
#[tokio::test]
async fn the_origin_host_is_plugin_dashes_server_hash() {
    let host = format!("tickets--{}", &sha(b"server-one")[..12]);
    assert_eq!(storage_id("tickets", "server-one"), host);

    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&[]), dir.path(), &["server-one"]);
    match views.open("server-one", At::Channel(42)).await.unwrap() {
        ViewOpen::Web {
            storage_id,
            origin,
            entry_url,
            ..
        } => {
            assert_eq!(storage_id, host);
            assert_eq!(origin, format!("opencord-plugin://{host}"));
            assert_eq!(entry_url, format!("opencord-plugin://{host}/index.html"));
        }
        other => panic!("{other:?}"),
    }
}

// Fails if `policy::content_policy` changes a directive, puts a domain in
// a directive it doesn't belong to, or drops the `wss` form.
#[test]
fn the_policy_lists_exactly_the_approved_domains() {
    assert_eq!(content_policy(&[]), POLICY_NONE);
    let domains = ["api.example.com".to_owned(), "*.cdn.example.com".to_owned()];
    assert_eq!(
        content_policy(&domains),
        "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; \
style-src 'self' 'unsafe-inline'; \
img-src 'self' data: blob: https://api.example.com https://*.cdn.example.com; \
media-src 'self' data: blob: https://api.example.com https://*.cdn.example.com; \
font-src 'self' data: https://api.example.com https://*.cdn.example.com; \
connect-src 'self' https://api.example.com https://*.cdn.example.com wss://api.example.com wss://*.cdn.example.com; \
worker-src 'self'; frame-src 'none'; child-src 'none'; object-src 'none'; \
form-action 'none'; base-uri 'none'; manifest-src 'none'; frame-ancestors 'none'"
    );
}

// Fails if a framed website may also be fetched from, if one the page only
// reaches may be framed, or if the frame's entry reaches another directive.
#[test]
fn only_framed_websites_may_be_framed() {
    let domains = [
        "api.example.com".to_owned(),
        "frame:www.example.com".to_owned(),
        "frame:*.video.example.com".to_owned(),
    ];
    assert_eq!(
        content_policy(&domains),
        "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; \
style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https://api.example.com; \
media-src 'self' data: blob: https://api.example.com; \
font-src 'self' data: https://api.example.com; \
connect-src 'self' https://api.example.com wss://api.example.com; worker-src 'self'; \
frame-src https://www.example.com https://*.video.example.com; \
child-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'; \
manifest-src 'none'; frame-ancestors 'none'"
    );
}

// Fails if any of `serve`'s answers (a file, a 404, an Opencord path, a
// bad path) leaves out the policy or `nosniff`.
#[tokio::test]
async fn a_response_carries_the_policy_on_every_status() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["api.example.com"]);
    let views = views_on(server, dir.path(), &["s"]);
    views
        .agree("s", "tickets", vec!["api.example.com".into()])
        .unwrap();
    let (id, origin) = open_web(&views, "s").await;
    let policy = content_policy(&["api.example.com".to_owned()]);
    let mut statuses = Vec::new();
    for path in [
        "/index.html",
        "/missing.js",
        "/",
        "/_opencord/avatar/7",
        "/_opencord/avatar/8",
        "/_opencord/attachment/nine",
        "/_opencord/nothing",
        "/%2e%2e/secret",
    ] {
        let response = views.fetch(&id, &format!("{origin}{path}")).await.unwrap();
        assert_eq!(
            header(&response, "content-security-policy"),
            Some(policy.as_str()),
            "{path}"
        );
        assert_eq!(
            header(&response, "x-content-type-options"),
            Some("nosniff"),
            "{path}"
        );
        statuses.push(response.status);
    }
    assert_eq!(statuses, [200, 404, 404, 200, 404, 404, 404, 404]);
}

// Fails if a package file is served without checking it against the hash
// `ViewOpened` listed, or fetched again from the server once it's cached.
#[tokio::test]
async fn a_fetch_serves_package_files_by_hash() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let (id, origin) = open_web(&views, "s").await;

    for _ in 0..2 {
        let page = views.fetch(&id, &format!("{origin}/app.js")).await.unwrap();
        assert_eq!(page.status, 200);
        assert_eq!(bytes_of(&page), APP_JS);
    }
    let fetched = server.fetched.lock().unwrap().clone();
    assert_eq!(
        fetched,
        [format!(
            "/plugins/tickets/assets/web/app.js?v={}",
            sha(APP_JS)
        )]
    );

    // The server's copy changed under the same listed hash: refused.
    server
        .files
        .lock()
        .unwrap()
        .insert("web/index.html".into(), b"<script>evil()</script>".to_vec());
    let page = views
        .fetch(&id, &format!("{origin}/index.html"))
        .await
        .unwrap();
    assert_eq!(page.status, 404);
    assert!(!contains(&bytes_of(&page), b"evil"));
}

// Fails if `policy::content_type` gives any extension of the plan's table
// another type.
#[test]
fn each_extension_has_its_content_type() {
    let table = [
        ("html", "text/html; charset=utf-8"),
        ("css", "text/css; charset=utf-8"),
        ("js", "text/javascript; charset=utf-8"),
        ("mjs", "text/javascript; charset=utf-8"),
        ("json", "application/json"),
        ("wasm", "application/wasm"),
        ("data", "application/octet-stream"),
        ("png", "image/png"),
        ("jpg", "image/jpeg"),
        ("jpeg", "image/jpeg"),
        ("webp", "image/webp"),
        ("gif", "image/gif"),
        ("svg", "image/svg+xml"),
        ("woff2", "font/woff2"),
        ("woff", "font/woff"),
        ("ttf", "font/ttf"),
        ("otf", "font/otf"),
        ("ogg", "audio/ogg"),
        ("mp3", "audio/mpeg"),
        ("wav", "audio/wav"),
        ("m4a", "audio/mp4"),
        ("mp4", "video/mp4"),
        ("webm", "video/webm"),
    ];
    for (extension, expected) in table {
        assert_eq!(
            content_type(&format!("web/a/b.{extension}")),
            expected,
            "{extension}"
        );
    }
    assert_eq!(content_type("web/a.exe"), "application/octet-stream");
}

// Fails if an attachment is written to a file (as plugin images are) on
// its way to the page.
#[tokio::test]
async fn attachments_are_decrypted_in_memory_and_never_written() {
    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&[]), dir.path(), &["s"]);
    let (id, origin) = open_web(&views, "s").await;

    let response = views
        .fetch(&id, &format!("{origin}/_opencord/attachment/9"))
        .await
        .unwrap();
    assert_eq!(response.status, 200);
    let WebAppBody::Bytes(bytes) = &response.body else {
        panic!("an attachment came as a file");
    };
    assert_eq!(bytes.as_slice(), SECRET);
    for (path, bytes) in every_file(dir.path()) {
        assert!(!contains(&bytes, b"secret words"), "{path:?} holds it");
    }
}

// Fails if a page that asks for many files at once gets them all fetched
// at once: each is held whole in memory on its way to the page.
#[tokio::test]
async fn a_page_has_only_a_few_files_on_their_way() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    for n in 0..20 {
        server
            .routes
            .lock()
            .unwrap()
            .insert(format!("/plugins/tickets/files/{n}"), vec![0; 8]);
    }
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let (id, origin) = open_web(&views, "s").await;
    let gate = Arc::new(tokio::sync::Semaphore::new(0));
    *server.gate.lock().unwrap() = Some(gate.clone());
    let asked = |server: &FakeServer| {
        let fetched = server.fetched.lock().unwrap();
        fetched.iter().filter(|p| p.contains("/files/")).count()
    };

    let waiting: Vec<_> = (0..20)
        .map(|n| {
            let (views, id) = (views.clone(), id.clone());
            let url = format!("{origin}/_opencord/file/{n}");
            tokio::spawn(async move { views.fetch(&id, &url).await.unwrap().status })
        })
        .collect();
    for _ in 0..200 {
        tokio::task::yield_now().await;
    }
    assert_eq!(asked(&server), 6);

    gate.close();
    for answer in waiting {
        assert_eq!(answer.await.unwrap(), 200);
    }
    assert_eq!(asked(&server), 20);
}

// Fails if `open` sends `OpenView` before the device agreed to the
// plugin's websites.
#[tokio::test]
async fn no_open_request_before_agreement() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["api.example.com"]);
    let views = views_on(server.clone(), dir.path(), &["s"]);

    let answer = views.open("s", At::Channel(42)).await.unwrap();
    let ViewOpen::NeedsAgreement { info, changed } = answer else {
        panic!("{answer:?}");
    };
    assert!(!changed);
    assert_eq!(info.plugin_id, "tickets");
    assert_eq!(info.name, "Tickets");
    assert_eq!(info.domains, ["api.example.com"]);
    assert_eq!(server.open_views(), 0);
    assert!(matches!(
        server.requests().as_slice(),
        [Request::GetPluginWebApp(proto::GetPluginWebApp { plugin_id })] if plugin_id == "tickets"
    ));

    // The same holds for an activity.
    let answer = views
        .open(
            "s",
            At::Activity {
                session_id: 9,
                channel_id: 3,
                activity_key: "board".into(),
            },
        )
        .await
        .unwrap();
    assert!(
        matches!(answer, ViewOpen::NeedsAgreement { .. }),
        "{answer:?}"
    );
    assert_eq!(server.open_views(), 0);
    assert!(matches!(
        views.agreement("s", "tickets").await.unwrap(),
        AgreementState::NeedsAgreement { .. }
    ));
}

// Fails if the agreement's hash depends on the order of the domains, or
// covers a list it wasn't made for.
#[tokio::test]
async fn agreement_covers_exactly_the_approved_list() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["a.example.com", "b.example.com"]);
    let views = views_on(server.clone(), dir.path(), &["s"]);

    views
        .agree("s", "tickets", vec!["a.example.com".into()])
        .unwrap();
    assert!(matches!(
        views.open("s", At::Channel(42)).await.unwrap(),
        ViewOpen::NeedsAgreement { .. }
    ));
    views
        .agree(
            "s",
            "tickets",
            vec!["b.example.com".into(), "a.example.com".into()],
        )
        .unwrap();
    assert!(matches!(
        views.agreement("s", "tickets").await.unwrap(),
        AgreementState::Covered
    ));
    let (id, origin) = open_web(&views, "s").await;
    let page = views
        .fetch(&id, &format!("{origin}/index.html"))
        .await
        .unwrap();
    assert_eq!(
        header(&page, "content-security-policy"),
        Some(content_policy(&["a.example.com".to_owned(), "b.example.com".to_owned()]).as_str())
    );

    // A plugin without websites needs no agreement.
    server.approve(&[]);
    assert!(matches!(
        views.agreement("s", "tickets").await.unwrap(),
        AgreementState::Covered
    ));
}

// Review focus 3. Fails if a new approved domain reaches an open page's
// policy, or the next open doesn't ask again.
#[tokio::test]
async fn a_new_domain_asks_again_and_leaves_the_open_view_alone() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["a.example.com"]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let mut outputs = views.outputs();
    views
        .agree("s", "tickets", vec!["a.example.com".into()])
        .unwrap();
    let (id, origin) = open_web(&views, "s").await;

    // An update adds b.example.com, and the admin approves it.
    server.approve(&["a.example.com", "b.example.com"]);
    let new_page = b"<!doctype html>v2".to_vec();
    server
        .files
        .lock()
        .unwrap()
        .insert("web/index.html".into(), new_page.clone());
    views.on_scripts(
        "s",
        proto::ViewScriptsUpdate {
            plugin_id: "tickets".into(),
            entry: "web/index.html".into(),
            files: vec![proto::PluginFileRef {
                path: "web/index.html".into(),
                sha256: sha(&new_page),
                size_bytes: new_page.len() as u64,
            }],
        },
    );
    let reload = next_output(&mut outputs).await;
    assert_eq!(reload.view_id, id);

    let page = views
        .fetch(&id, &format!("{origin}/index.html"))
        .await
        .unwrap();
    assert_eq!(bytes_of(&page), new_page);
    assert_eq!(
        header(&page, "content-security-policy"),
        Some(content_policy(&["a.example.com".to_owned()]).as_str())
    );

    let answer = views.open("s", At::Channel(42)).await.unwrap();
    let ViewOpen::NeedsAgreement { info, changed } = answer else {
        panic!("{answer:?}");
    };
    assert!(changed);
    assert_eq!(info.domains, ["a.example.com", "b.example.com"]);
}

// Fails if a removed or changed domain opens without asking, or the first
// question already says the list changed.
#[tokio::test]
async fn any_change_of_the_list_asks_with_changed() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["a.example.com", "b.example.com"]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let first = views.agreement("s", "tickets").await.unwrap();
    assert!(
        matches!(first, AgreementState::NeedsAgreement { changed: false, .. }),
        "{first:?}"
    );

    views
        .agree(
            "s",
            "tickets",
            vec!["a.example.com".into(), "b.example.com".into()],
        )
        .unwrap();
    server.approve(&["a.example.com"]);
    let answer = views.agreement("s", "tickets").await.unwrap();
    assert!(
        matches!(answer, AgreementState::NeedsAgreement { changed: true, .. }),
        "{answer:?}"
    );
    server.approve(&["a.example.com", "c.example.com"]);
    let answer = views.open("s", At::Channel(42)).await.unwrap();
    assert!(
        matches!(answer, ViewOpen::NeedsAgreement { changed: true, .. }),
        "{answer:?}"
    );
}

// Fails if the settings file keeps the domains themselves rather than
// their hash.
#[tokio::test]
async fn the_settings_file_holds_no_domain_names() {
    let dir = tempfile::tempdir().unwrap();
    let domains = ["api.example.com", "*.cdn.example.net"];
    let views = views_on(FakeServer::new(&domains), dir.path(), &["s"]);
    views
        .agree(
            "s",
            "tickets",
            domains.iter().map(|d| (*d).to_owned()).collect(),
        )
        .unwrap();
    open_web(&views, "s").await;

    let file = dir.path().join("plugins").join("web-settings.json");
    let text = std::fs::read_to_string(&file).unwrap();
    let mut sorted = domains.to_vec();
    sorted.sort_unstable();
    assert!(text.contains(&sha(sorted.join("\n").as_bytes())), "{text}");
    for (path, bytes) in every_file(dir.path()) {
        for name in ["example.com", "example.net"] {
            assert!(!contains(&bytes, name.as_bytes()), "{path:?} holds {name}");
        }
    }
}

// Fails if a picked file's token works for another view or after its view
// closed, or can't be read again by its own view: a big file is read in
// pieces, one request each (owner, 2026-12-07).
#[tokio::test]
async fn a_picked_file_is_served_to_its_view_only() {
    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&[]), dir.path(), &["s"]);
    let (first, origin) = open_web(&views, "s").await;
    let (second, _) = open_web(&views, "s").await;
    let picked_path = dir.path().join("notes.txt");
    std::fs::write(&picked_path, b"hello").unwrap();

    let picked = views.pick(&first, &picked_path.to_string_lossy()).unwrap();
    assert_eq!(picked.name, "notes.txt");
    assert_eq!(picked.size, 5);
    let url = format!("{origin}/_opencord/picked/{}", picked.token);
    assert_eq!(views.fetch(&second, &url).await.unwrap().status, 404);
    let response = views.fetch(&first, &url).await.unwrap();
    assert_eq!(response.status, 200);
    assert_eq!(bytes_of(&response), b"hello");
    let again = views.fetch(&first, &url).await.unwrap();
    assert_eq!(again.status, 200);
    assert_eq!(bytes_of(&again), b"hello");
    assert_eq!(views.fetch(&second, &url).await.unwrap().status, 404);

    let picked = views.pick(&first, &picked_path.to_string_lossy()).unwrap();
    views.close(&first);
    let (third, _) = open_web(&views, "s").await;
    let url = format!("{origin}/_opencord/picked/{}", picked.token);
    assert_eq!(views.fetch(&third, &url).await.unwrap().status, 404);
}

// Fails if a package file or a picked file is read into memory and sent
// as bytes rather than named as a file the native part streams.
#[tokio::test]
async fn package_and_picked_files_are_answered_as_files() {
    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&[]), dir.path(), &["s"]);
    let (id, origin) = open_web(&views, "s").await;
    let page = views
        .fetch(&id, &format!("{origin}/index.html"))
        .await
        .unwrap();
    assert!(matches!(page.body, WebAppBody::File(_)), "{:?}", page.body);
    assert_eq!(
        header(&page, "content-type"),
        Some("text/html; charset=utf-8")
    );

    let picked_path = dir.path().join("movie.webm");
    std::fs::write(&picked_path, b"\x1a\x45\xdf\xa3 not really").unwrap();
    let picked = views.pick(&id, &picked_path.to_string_lossy()).unwrap();
    assert_eq!(picked.content_type, "video/webm");
    let response = views
        .fetch(&id, &format!("{origin}/_opencord/picked/{}", picked.token))
        .await
        .unwrap();
    let WebAppBody::File(path) = &response.body else {
        panic!("a picked file came as bytes");
    };
    assert_eq!(Path::new(path), picked_path);
    assert_eq!(
        header(&response, "content-type"),
        Some("application/octet-stream")
    );
}

// Fails if forgetting a plugin's websites also forgets that its dialogs
// were turned off.
#[tokio::test]
async fn forgetting_websites_keeps_the_dialog_setting() {
    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&["a.example.com"]), dir.path(), &["s"]);
    // The viewer agrees after being asked: the core knows the name then.
    views.agreement("s", "tickets").await.unwrap();
    views
        .agree("s", "tickets", vec!["a.example.com".into()])
        .unwrap();
    views.set_dialogs_allowed("s", "tickets", false).unwrap();
    views.forget("s", "tickets").unwrap();

    let settings = views.plugin_settings().unwrap();
    assert_eq!(settings.len(), 1, "{settings:?}");
    assert!(!settings[0].agreed);
    assert!(!settings[0].dialogs_allowed);
    assert_eq!(settings[0].plugin_name, "Tickets");
    let answer = views.agreement("s", "tickets").await.unwrap();
    assert!(
        matches!(
            answer,
            AgreementState::NeedsAgreement { changed: false, .. }
        ),
        "{answer:?}"
    );

    views.set_dialogs_allowed("s", "tickets", true).unwrap();
    assert!(views.plugin_settings().unwrap().is_empty());
}

// Fails if the dialog setting is kept per plugin alone, or per server.
#[tokio::test]
async fn dialog_settings_are_per_server_and_plugin() {
    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&[]), dir.path(), &["s", "t"]);
    views.agreement("s", "tickets").await.unwrap();
    views.agreement("t", "tickets").await.unwrap();
    views.set_dialogs_allowed("s", "tickets", false).unwrap();
    views.set_dialogs_allowed("t", "paint", false).unwrap();

    let mut off: Vec<(String, String, bool)> = views
        .plugin_settings()
        .unwrap()
        .into_iter()
        .map(|setting| {
            (
                setting.server_key,
                setting.plugin_id,
                setting.dialogs_allowed,
            )
        })
        .collect();
    off.sort();
    assert_eq!(
        off,
        [
            ("s".to_owned(), "tickets".to_owned(), false),
            ("t".to_owned(), "paint".to_owned(), false)
        ]
    );
}

// Review focus 4. Fails if one plugin on two servers gets one origin, one
// storage or one agreement, or a view serves another view's origin.
#[tokio::test]
async fn one_plugin_on_two_servers_shares_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["a.example.com"]);
    let views = views_on(server.clone(), dir.path(), &["s", "t"]);
    views
        .agree("s", "tickets", vec!["a.example.com".into()])
        .unwrap();
    let (on_s, origin_s) = open_web(&views, "s").await;
    assert!(matches!(
        views.open("t", At::Channel(42)).await.unwrap(),
        ViewOpen::NeedsAgreement { changed: false, .. }
    ));
    views
        .agree("t", "tickets", vec!["a.example.com".into()])
        .unwrap();
    let (on_t, origin_t) = open_web(&views, "t").await;
    assert_ne!(origin_s, origin_t);

    let crossed = views
        .fetch(&on_s, &format!("{origin_t}/index.html"))
        .await
        .unwrap();
    assert_eq!(crossed.status, 404);
    assert_eq!(
        views
            .fetch(&on_t, &format!("{origin_t}/index.html"))
            .await
            .unwrap()
            .status,
        200
    );

    let mut storages: Vec<(String, String)> = views
        .storages()
        .unwrap()
        .into_iter()
        .map(|storage| (storage.server_key, storage.storage_id))
        .collect();
    storages.sort();
    assert_eq!(
        storages,
        [
            ("s".to_owned(), storage_id("tickets", "s")),
            ("t".to_owned(), storage_id("tickets", "t"))
        ]
    );
    views.forget("s", "tickets").unwrap();
    assert!(matches!(
        views.agreement("t", "tickets").await.unwrap(),
        AgreementState::Covered
    ));
}

// Fails if an api 1 plugin is opened on the server (its Lua client can't
// run any more) instead of answering that it needs an update.
#[tokio::test]
async fn an_api_1_plugin_needs_an_update() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    *server.web_app.lock().unwrap() = Ok(web_app(1, &[]));
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let answer = views.open("s", At::Channel(42)).await.unwrap();
    assert!(matches!(answer, ViewOpen::NeedsUpdate { .. }), "{answer:?}");
    *server.web_app.lock().unwrap() = Ok(web_app(3, &[]));
    let answer = views.open("s", At::Channel(42)).await.unwrap();
    assert!(matches!(answer, ViewOpen::TooOld { .. }), "{answer:?}");
    assert_eq!(server.open_views(), 0);
}

// Fails if the phone asks the server anything, or gets another batch than
// the one it shows "too old" for.
#[tokio::test]
async fn the_phone_gets_the_too_old_batch() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    views.set_platform(ViewPlatform::Phone);
    let mut outputs = views.outputs();
    let answer = views.open("s", At::Channel(42)).await.unwrap();
    let ViewOpen::TooOld { view_id } = answer else {
        panic!("{answer:?}");
    };
    let output = next_output(&mut outputs).await;
    assert_eq!(output.view_id, view_id);
    assert_eq!(
        output.json,
        format!(r#"{{"view":"{view_id}","seq":1,"ops":[{{"op":"too_old"}}]}}"#)
    );
    assert!(server.requests().is_empty(), "{:?}", server.requests());
}

// Fails if `send` doesn't reach the server as a view event, or a server
// event doesn't reach the page as `event`.
#[tokio::test]
async fn page_messages_reach_the_server_and_back() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let mut outputs = views.outputs();
    let (id, _) = open_web(&views, "s").await;

    views.input(&id, r#"{"t":"send","name":"vote","data":{"up":true}}"#);
    wait_for(&server, "the event", |kind| {
        matches!(kind, Request::SendViewEvent(event)
            if event.view_id == 5 && event.name == "vote" && event.data_json == r#"{"up":true}"#)
    })
    .await;

    views.on_message(
        "s",
        proto::ViewMessage {
            view_id: 5,
            name: "votes".into(),
            data_json: r#"{"count":3}"#.into(),
        },
    );
    let output = next_output(&mut outputs).await;
    assert_eq!(output.view_id, id);
    let json: serde_json::Value = serde_json::from_str(&output.json).unwrap();
    assert_eq!(
        json,
        serde_json::json!({"t": "event", "name": "votes", "data": {"count": 3}})
    );
}

// Fails if every page error goes to the server rather than one per
// `VIEW_ERROR_REPORT_EVERY`.
#[tokio::test]
async fn view_errors_are_reported_once_per_window() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let (id, _) = open_web(&views, "s").await;
    views.input(
        &id,
        r#"{"t":"error","message":"boom","stack":"at app.js:1"}"#,
    );
    views.input(&id, r#"{"t":"error","message":"again","stack":""}"#);
    views.input(&id, r#"{"t":"send","name":"after","data":null}"#);
    wait_for(
        &server,
        "the event after",
        |kind| matches!(kind, Request::SendViewEvent(event) if event.name == "after"),
    )
    .await;
    let reports: Vec<String> = server
        .requests()
        .into_iter()
        .filter_map(|kind| match kind {
            Request::ReportViewError(report) => Some(report.text),
            _ => None,
        })
        .collect();
    assert_eq!(reports, ["boom\nat app.js:1"]);
}

// Fails if new files (a dev push, an update) don't tell the page to
// reload.
#[tokio::test]
async fn a_reload_reaches_the_page() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let mut outputs = views.outputs();
    let (id, _) = open_web(&views, "s").await;
    let files = server.files.lock().unwrap().clone();
    views.on_scripts(
        "s",
        proto::ViewScriptsUpdate {
            plugin_id: "tickets".into(),
            entry: "web/index.html".into(),
            files: opened(&[], &files).files,
        },
    );
    let output = next_output(&mut outputs).await;
    assert_eq!(output.view_id, id);
    assert_eq!(output.json, r#"{"t":"state","state":"reload"}"#);

    views.on_closed(
        "s",
        proto::ViewClosed {
            view_id: 5,
            reason: proto::ViewCloseReason::PluginStopped as i32,
        },
    );
    let output = next_output(&mut outputs).await;
    assert_eq!(
        output.json,
        r#"{"t":"state","state":"closed","reason":"plugin_stopped"}"#
    );
}

// Fails if a stored file or an attachment is answered with a type the
// browser would run or style.
#[tokio::test]
async fn opencord_media_is_never_served_as_script_or_style() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    server.routes.lock().unwrap().extend([
        (
            "/plugins/tickets/files/x.js".to_owned(),
            b"alert(1)".to_vec(),
        ),
        (
            "/plugins/tickets/files/x.css".to_owned(),
            b"body{}".to_vec(),
        ),
        (
            "/plugins/tickets/files/y.png".to_owned(),
            b"alert(2)".to_vec(),
        ),
        (
            "/plugins/tickets/files/t/abc".to_owned(),
            b"\x89PNG\r\n\x1a\nimage".to_vec(),
        ),
        (
            "/plugins/tickets/images?url=https%3A%2F%2Fexample.org%2Fa.js".to_owned(),
            b"GIF89a.".to_vec(),
        ),
    ]);
    let views = views_on(server, dir.path(), &["s"]);
    let (id, origin) = open_web(&views, "s").await;
    let cases = [
        ("/_opencord/file/x.js", "application/octet-stream"),
        ("/_opencord/file/x.css", "application/octet-stream"),
        ("/_opencord/file/y.png", "image/png"),
        ("/_opencord/attachment/9", "application/octet-stream"),
        ("/_opencord/file-token/abc", "image/png"),
        (
            "/_opencord/image?url=https%3A%2F%2Fexample.org%2Fa.js",
            "image/gif",
        ),
    ];
    for (path, expected) in cases {
        let response = views.fetch(&id, &format!("{origin}{path}")).await.unwrap();
        assert_eq!(response.status, 200, "{path}");
        assert_eq!(header(&response, "content-type"), Some(expected), "{path}");
    }
}

// Fails if the core forwards a message the bridge table doesn't give it,
// or a message that isn't JSON.
#[tokio::test]
async fn the_bridge_refuses_unknown_messages() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let (id, _) = open_web(&views, "s").await;
    for json in [
        r#"{"t":"eval","code":"x"}"#,
        r#"{"t":"upload_start","id":1,"name":"a","size":1,"type":""}"#,
        r#"{"name":"vote"}"#,
        r#"{"t":"send","name":7}"#,
        "not json",
        r#"["send","vote"]"#,
    ] {
        views.input(&id, json);
    }
    let big = "x".repeat(opencord_plugins::limits::VIEW_EVENT_MAX_BYTES);
    views.input(
        &id,
        &format!(r#"{{"t":"send","name":"big","data":"{big}"}}"#),
    );
    views.input(&id, r#"{"t":"send","name":"last","data":1}"#);
    wait_for(
        &server,
        "the last event",
        |kind| matches!(kind, Request::SendViewEvent(event) if event.name == "last"),
    )
    .await;
    let events: Vec<String> = server
        .requests()
        .into_iter()
        .filter_map(|kind| match kind {
            Request::SendViewEvent(event) => Some(event.name),
            _ => None,
        })
        .collect();
    assert_eq!(events, ["last"]);
}

// Fails if a server from before web apps (which answers an unknown request
// as an empty one) is treated as an error rather than "needs an update".
#[tokio::test]
async fn an_older_server_means_needs_update() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    *server.web_app.lock().unwrap() = Err(CoreError::Server {
        code: ErrorCode::InvalidArgument,
        message: "the request is empty".into(),
        retry_after_ms: None,
    });
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let answer = views.open("s", At::Channel(42)).await.unwrap();
    assert!(matches!(answer, ViewOpen::NeedsUpdate { .. }), "{answer:?}");
    assert_eq!(server.open_views(), 0);

    // Any other refusal stays an error.
    *server.web_app.lock().unwrap() = Err(CoreError::Server {
        code: ErrorCode::NotFound,
        message: "plugin".into(),
        retry_after_ms: None,
    });
    assert!(views.open("s", At::Channel(42)).await.is_err());
}

// Fails if a domain the admin approved between `GetPluginWebApp` and
// `OpenView` reaches the page's policy instead of asking again.
#[tokio::test]
async fn a_domain_approved_mid_open_is_not_in_the_policy() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&["a.example.com"]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    views
        .agree("s", "tickets", vec!["a.example.com".into()])
        .unwrap();
    server.opened.lock().unwrap().web_domains =
        vec!["a.example.com".into(), "b.example.com".into()];

    let answer = views.open("s", At::Channel(42)).await.unwrap();
    let ViewOpen::NeedsAgreement { info, changed } = answer else {
        panic!("{answer:?}");
    };
    assert!(changed);
    assert_eq!(info.domains, ["a.example.com", "b.example.com"]);
    wait_for(
        &server,
        "the close",
        |kind| matches!(kind, Request::CloseView(close) if close.view_id == 5),
    )
    .await;
}

// Fails if anything but the app's own theme and file input setting goes
// into the script, or `<` and the line separators go in unescaped.
#[tokio::test]
async fn the_init_script_embeds_nothing_from_others() {
    let dir = tempfile::tempdir().unwrap();
    let views = views_on(FakeServer::new(&[]), dir.path(), &["s"]);
    let (id, _) = open_web(&views, "s").await;
    let start = r#"{"theme":{"mode":"dark","vars":{"--opencord-bg":"</script><b>","--opencord-font":"Inter x","color":"red"},"extra":1},
        "fileInputs":"bridge","name":"Tickets"}"#;
    let script = views.init_script(&id, start).unwrap();
    assert!(
        script.starts_with(include_str!("../../../../opencord-plugins/web/bridge.js").trim_end())
    );
    assert!(!script.contains("</script>"));
    assert!(!script.contains('\u{2028}'));
    assert!(script.contains(r"\u003c/script\u003e\u003cb\u003e"));
    assert!(script.contains(r#""fileInputs":"bridge""#));
    for absent in ["Tickets", "\"color\"", "\"extra\"", "\"name\""] {
        assert!(!script.contains(absent), "{absent}");
    }
    assert!(views.init_script("nope", start).is_err());
    assert!(
        views
            .init_script(
                &id,
                r#"{"theme":{"mode":"blue","vars":{}},"fileInputs":"engine"}"#
            )
            .is_err()
    );
}

/// Runs `bridge.js` with `start` in Node with a small DOM stand-in, then
/// `check`, a script that prints one JSON line. `None` without Node.
fn run_bridge(start: &str, check: &str) -> Option<serde_json::Value> {
    run_bridge_after("", start, check)
}

/// [`run_bridge`] with `setup` run before the bridge.
fn run_bridge_after(setup: &str, start: &str, check: &str) -> Option<serde_json::Value> {
    if std::process::Command::new("node")
        .arg("--version")
        .output()
        .is_err()
    {
        println!("node isn't installed: the bridge's script isn't run here (CI runs it)");
        return None;
    }
    let dir = tempfile::tempdir().unwrap();
    let script = format!(
        "{}\n{setup}\n{}({start});\n{check}\n",
        include_str!("bridge_stub.js"),
        include_str!("../../../../opencord-plugins/web/bridge.js").trim_end()
    );
    let path = dir.path().join("run.js");
    std::fs::write(&path, script).unwrap();
    let output = std::process::Command::new("node")
        .arg(&path)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8(output.stdout).unwrap();
    let line = stdout.lines().last().expect("the check printed nothing");
    Some(serde_json::from_str(line).unwrap())
}

const START_ENGINE: &str =
    r##"{"theme":{"mode":"dark","vars":{"--opencord-bg":"#000"}},"fileInputs":"engine"}"##;
const START_BRIDGE: &str = r#"{"theme":{"mode":"light","vars":{}},"fileInputs":"bridge"}"#;

// Fails if `bridge.js` adds a call to `window.opencord`, leaves it
// writable, lets the page replace `__opencordReceive`, or leaves WebRTC.
#[test]
fn bridge_exposes_only_its_four_calls() {
    let Some(result) = run_bridge(
        START_ENGINE,
        r#"
        const keys = Object.keys(window.opencord).sort();
        let replaced = true;
        try { window.opencord = {}; } catch (e) {}
        replaced = Object.keys(window.opencord).length === 0;
        let receive = Object.getOwnPropertyDescriptor(window, '__opencordReceive');
        window.__opencordReceive({ t: 'event', name: 'votes', data: { n: 1 } });
        console.log(JSON.stringify({
          keys,
          frozen: Object.isFrozen(window.opencord),
          replaced,
          receiveConfigurable: receive.configurable,
          receiveWritable: receive.writable,
          rtc: typeof window.RTCPeerConnection,
          webkitRtc: typeof window.webkitRTCPeerConnection,
          theme: document.documentElement.dataset.opencordTheme,
          bg: document.documentElement.style.props['--opencord-bg'],
        }));
        "#,
    ) else {
        return;
    };
    assert_eq!(
        result,
        serde_json::json!({
            "keys": ["on", "readClipboard", "send", "upload"],
            "frozen": true,
            "replaced": false,
            "receiveConfigurable": false,
            "receiveWritable": false,
            "rtc": "undefined",
            "webkitRtc": "undefined",
            "theme": "dark",
            "bg": "#000",
        })
    );
}

// Fails if a framed document (another website's, `web.frames`) gets
// `window.opencord`, a way to post to the app, or keeps WebRTC.
#[test]
fn a_framed_document_gets_no_bridge() {
    let Some(result) = run_bridge_after(
        "globalThis.top = {};",
        START_BRIDGE,
        r#"
        const input = document.createElement('input');
        input.type = 'file';
        input.click();
        console.log(JSON.stringify({
          opencord: typeof window.opencord,
          receive: typeof window.__opencordReceive,
          rtc: typeof window.RTCPeerConnection,
          theme: document.documentElement.dataset.opencordTheme || null,
          posted: posted.length,
          nativeClicks,
        }));
        "#,
    ) else {
        return;
    };
    assert_eq!(
        result,
        serde_json::json!({
            "opencord": "undefined",
            "receive": "undefined",
            "rtc": "undefined",
            "theme": null,
            "posted": 0,
            "nativeClicks": 1,
        })
    );
}

// Fails if `bridge.js` turns file inputs into `pick_files` where the
// engine has its own chooser, or leaves them alone where it hasn't.
#[test]
fn file_inputs_follow_the_start_setting() {
    let check = r#"
        const input = document.createElement('input');
        input.type = 'file';
        input.multiple = true;
        input.accept = 'image/*,.txt';
        input.click();
        console.log(JSON.stringify({
          posted: posted.map((m) => JSON.parse(m)),
          nativeClicks: nativeClicks,
        }));
    "#;
    let Some(engine) = run_bridge(START_ENGINE, check) else {
        return;
    };
    assert_eq!(engine, serde_json::json!({"posted": [], "nativeClicks": 1}));
    let bridge = run_bridge(START_BRIDGE, check).unwrap();
    assert_eq!(
        bridge,
        serde_json::json!({
            "posted": [{"t": "pick_files", "id": 1, "accept": ["image/*", ".txt"], "multiple": true}],
            "nativeClicks": 0,
        })
    );
}

// Fails if `bridge.js` reads a picked file whole where it may only have
// pieces (above 64 MB, owner 2026-12-07), loses or repeats a piece, or
// breaks on an empty file or an answer of the whole file.
#[test]
fn a_picked_file_is_read_in_pieces() {
    let check = r#"
        // The app's rule, with 4-byte pieces: Range only.
        const files = { big: 'abcdefghijklmnopqrstuvw', empty: '', whole: 'xyz' };
        const asked = [];
        globalThis.fetch = async (url, init) => {
          const token = decodeURIComponent(url.split('/').pop());
          const range = (init && init.headers && init.headers.Range) || null;
          asked.push(token + ' ' + range);
          const body = files[token];
          if (token === 'whole') return new Response(body, { status: 200 });
          const from = Number(/^bytes=(\d+)-$/.exec(range)[1]);
          if (from >= body.length) {
            return new Response(null, {
              status: 416, headers: { 'Content-Range': 'bytes */' + body.length } });
          }
          const to = Math.min(from + 4, body.length) - 1;
          return new Response(body.slice(from, to + 1), {
            status: 206,
            headers: { 'Content-Range': 'bytes ' + from + '-' + to + '/' + body.length },
          });
        };
        globalThis.DataTransfer = class {
          constructor() { this.list = []; this.items = { add: (f) => this.list.push(f) }; }
          get files() { return this.list; }
        };
        const input = document.createElement('input');
        input.type = 'file';
        input.click();
        window.__opencordReceive({ t: 'picked', id: 1, files: [
          { token: 'big', name: 'big.bin', type: '' },
          { token: 'empty', name: 'empty.bin', type: '' },
          { token: 'whole', name: 'whole.txt', type: 'text/plain' },
        ] });
        setTimeout(async () => {
          const got = [];
          for (const file of input.files || []) {
            got.push({ name: file.name, type: file.type, text: await file.text() });
          }
          const errors = posted.map((m) => JSON.parse(m)).filter((m) => m.t === 'error');
          console.log(JSON.stringify({ got, asked, errors }));
        }, 200);
    "#;
    let Some(result) = run_bridge(START_BRIDGE, check) else {
        return;
    };
    assert_eq!(
        result,
        serde_json::json!({
            "got": [
                {"name": "big.bin", "type": "", "text": "abcdefghijklmnopqrstuvw"},
                {"name": "empty.bin", "type": "", "text": ""},
                {"name": "whole.txt", "type": "text/plain", "text": "xyz"},
            ],
            "asked": [
                "big bytes=0-", "big bytes=4-", "big bytes=8-", "big bytes=12-",
                "big bytes=16-", "big bytes=20-",
                "empty bytes=0-",
                "whole bytes=0-",
            ],
            "errors": [],
        })
    );
}

// Fails if a plugin whose manifest has no `web` is opened on the server.
#[tokio::test]
async fn a_plugin_without_web_has_no_screen() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    if let Ok(app) = server.web_app.lock().unwrap().as_mut() {
        app.entry = String::new();
    }
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let answer = views.open("s", At::Channel(42)).await.unwrap();
    assert!(matches!(answer, ViewOpen::NoScreen { .. }), "{answer:?}");
    assert_eq!(server.open_views(), 0);
}

// Fails if the core still depends on mlua (the Lua client runtime).
#[test]
fn removing_the_lua_runtime_leaves_no_lua_in_the_core() {
    let manifest = include_str!("../../../Cargo.toml");
    assert!(
        !manifest.contains("mlua"),
        "crates/opencord-core/Cargo.toml names mlua"
    );
}

// Fails if an upload's temporary file under `<data>/plugins/uploads/`
// stays after the upload, or a file elsewhere is deleted.
#[tokio::test]
async fn an_upload_answers_and_removes_only_its_temporary_file() {
    let dir = tempfile::tempdir().unwrap();
    let server = FakeServer::new(&[]);
    let views = views_on(server.clone(), dir.path(), &["s"]);
    let (id, _) = open_web(&views, "s").await;
    let uploads = dir.path().join("plugins").join("uploads");
    std::fs::create_dir_all(&uploads).unwrap();
    let temporary = uploads.join("1-notes.txt");
    std::fs::write(&temporary, b"hello").unwrap();
    let mine = dir.path().join("mine.txt");
    std::fs::write(&mine, b"hello").unwrap();

    let uploaded = views
        .upload(&id, temporary.to_string_lossy().into_owned())
        .await
        .unwrap();
    assert_eq!((uploaded.name.as_str(), uploaded.size), ("notes.txt", 5));
    assert!(!temporary.exists());
    views
        .upload(&id, mine.to_string_lossy().into_owned())
        .await
        .unwrap();
    assert!(mine.exists());
    assert_eq!(server.uploads.lock().unwrap().len(), 2);
}

/// Fails if `window.opencord` and its types in `opencord.d.ts` name
/// different calls: a page written against the types would call nothing, or
/// miss one.
#[test]
fn the_definitions_cover_the_bridge() {
    /// The names called at `indent` inside the block that `start` opens.
    fn calls(source: &str, start: &str, end: &str, indent: usize) -> BTreeSet<String> {
        let block = source.split_once(start).expect("the block").1;
        let block = block.split_once(end).expect("its end").0;
        block
            .lines()
            .filter(|line| line.len() - line.trim_start().len() == indent)
            .map(str::trim_start)
            // Comments and closing braces aren't members.
            .filter(|line| !line.starts_with(['/', '*', '}']))
            .map(|line| {
                line.split_once('(')
                    .map(|(name, _)| name)
                    .filter(|name| name.chars().all(|c| c.is_ascii_alphabetic()))
                    .unwrap_or_else(|| panic!("this test can't read the member: {line}"))
                    .to_owned()
            })
            .collect()
    }
    let types = include_str!("../../../../opencord-plugins/web/opencord.d.ts").replace('\r', "");
    let bridge = super::bridge::BRIDGE.replace('\r', "");
    let defined = calls(&types, "interface Opencord {\n", "\n}", 2);
    let given = calls(&bridge, "const opencord = freeze({\n", "\n  });", 4);
    assert!(given.contains("send"), "the bridge's calls weren't found");
    assert_eq!(given, defined);
}

/// Not a check: the canary test (web apps plan Task 8, `tests/canary/`)
/// runs this to get the real content policy and bridge, so the page it
/// loads gets exactly what the core gives a plugin page. Writes
/// `policy.txt` (for the one domain in `OPENCORD_CANARY_DOMAIN`) and
/// `init.js` into `OPENCORD_CANARY_OUT`.
#[test]
#[ignore = "run by tests/canary/run.sh"]
fn write_canary_files() {
    let out = std::env::var("OPENCORD_CANARY_OUT").expect("OPENCORD_CANARY_OUT");
    let domain = std::env::var("OPENCORD_CANARY_DOMAIN").expect("OPENCORD_CANARY_DOMAIN");
    let framed = std::env::var("OPENCORD_CANARY_FRAMED").expect("OPENCORD_CANARY_FRAMED");
    let out = Path::new(&out);
    std::fs::create_dir_all(out).unwrap();
    let domains = [domain, format!("frame:{framed}")];
    std::fs::write(out.join("policy.txt"), content_policy(&domains)).unwrap();
    let script =
        super::bridge::init_script(r#"{"theme":{"mode":"dark","vars":{}},"fileInputs":"engine"}"#)
            .unwrap();
    std::fs::write(out.join("init.js"), script).unwrap();
}
