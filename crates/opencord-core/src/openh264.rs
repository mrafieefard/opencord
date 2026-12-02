//! Cisco's OpenH264 (D100), the video encoder a computer falls back to
//! when its graphics card has none that opens. Cisco's patent licence
//! covers its build only when each computer downloads it from Cisco, and
//! only while the user can switch it off: so it is fetched here, into the
//! app's data folder (which updates leave alone), whenever the switch is
//! on and the folder lacks it.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use opencord_media::video::codec::openh264 as cisco;
use tokio::runtime::Handle;

use crate::tofu::TlsTrust;

/// The folder in the app's data folder.
const DIR: &str = "openh264";
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const TIMEOUT: Duration = Duration::from_secs(120);
/// The most a download may be; Cisco's are under 1 MB.
const LARGEST_DOWNLOAD: usize = 8 << 20;
/// The waits before trying again while the switch stays on; after the
/// last, the next start or the next turn of the switch tries.
const RETRIES: [Duration; 3] = [
    Duration::from_secs(30),
    Duration::from_secs(120),
    Duration::from_secs(600),
];

static FETCHING: AtomicBool = AtomicBool::new(false);

pub(crate) fn library_dir(data_dir: &Path) -> PathBuf {
    data_dir.join(DIR)
}

/// Whether this computer can use Cisco's build: the switch shows only
/// where it can.
pub(crate) fn supported() -> bool {
    cisco::cisco_build().is_some()
}

/// The user's switch. On fetches Cisco's build if the folder lacks it; off
/// stops new encoders using it, and the file stays for turning it on again.
pub(crate) fn set_enabled(enabled: bool, runtime: &Handle) {
    cisco::set_cisco_enabled(enabled);
    tracing::info!(enabled, "Cisco's OpenH264 switch");
    let (Some(dir), Some(_)) = (cisco::library_dir(), cisco::cisco_build()) else {
        return;
    };
    if !enabled || FETCHING.swap(true, Ordering::AcqRel) {
        return;
    }
    let dir = dir.to_owned();
    runtime.spawn(async move {
        keep_trying(&dir).await;
        FETCHING.store(false, Ordering::Release);
    });
}

async fn keep_trying(dir: &Path) {
    let mut waits = RETRIES.iter();
    loop {
        if !cisco::cisco_enabled() {
            return;
        }
        let Some(url) = cisco::cisco_build().map(|build| build.url) else {
            return;
        };
        match fetch(dir, url).await {
            Ok(Fetched::AlreadyThere) => {
                tracing::info!("Cisco's OpenH264 is already here");
                return;
            }
            Ok(Fetched::Downloaded) => {
                let version = cisco::cisco_version(dir);
                tracing::info!(?version, "Cisco's OpenH264 downloaded");
                return;
            }
            Err(error) => {
                let Some(wait) = waits.next() else {
                    tracing::warn!(%error, "Cisco's OpenH264 could not be downloaded; giving up until the next start");
                    return;
                };
                tracing::warn!(%error, retry_s = wait.as_secs(), "Cisco's OpenH264 could not be downloaded");
                tokio::time::sleep(*wait).await;
            }
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Fetched {
    AlreadyThere,
    Downloaded,
}

/// Downloads Cisco's build from `url` into `dir`, unless it is there.
pub(crate) async fn fetch(dir: &Path, url: &str) -> Result<Fetched, String> {
    let present = dir.to_owned();
    if tokio::task::spawn_blocking(move || cisco::cisco_installed(&present))
        .await
        .map_err(|error| error.to_string())?
    {
        return Ok(Fetched::AlreadyThere);
    }
    let compressed = download(url).await?;
    let dir = dir.to_owned();
    tokio::task::spawn_blocking(move || cisco::install_cisco(&dir, &compressed))
        .await
        .map_err(|error| error.to_string())?
        .map_err(|error| error.to_string())?;
    Ok(Fetched::Downloaded)
}

/// The error with every cause under it: reqwest's own words ("error
/// sending request") don't say whether the name, the connection or TLS
/// failed.
fn describe(error: reqwest::Error) -> String {
    let error = error.without_url();
    let mut text = error.to_string();
    let mut cause = std::error::Error::source(&error);
    while let Some(next) = cause {
        text.push_str(": ");
        text.push_str(&next.to_string());
        cause = next.source();
    }
    text
}

async fn download(url: &str) -> Result<Vec<u8>, String> {
    // Public certificate authorities only: nothing is pinned for Cisco.
    let trust = TlsTrust::new(None);
    let client = reqwest::Client::builder()
        .tls_backend_preconfigured((*trust.config).clone())
        .connect_timeout(CONNECT_TIMEOUT)
        .timeout(TIMEOUT)
        .build()
        .map_err(|error| error.to_string())?;
    let mut response = client
        .get(url)
        .send()
        .await
        .and_then(reqwest::Response::error_for_status)
        .map_err(describe)?;
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(describe)? {
        if body.len() + chunk.len() > LARGEST_DOWNLOAD {
            return Err(format!(
                "the download is larger than {LARGEST_DOWNLOAD} bytes"
            ));
        }
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Answers one request with `status` and `body`; its URL.
    async fn serve_once(status: &'static str, body: &'static [u8]) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut request = [0; 4096];
            let _ = stream.read(&mut request).await;
            let head = format!(
                "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            stream.write_all(head.as_bytes()).await.unwrap();
            stream.write_all(body).await.unwrap();
        });
        format!("http://{address}/libopenh264.bz2")
    }

    fn files_in(dir: &Path) -> usize {
        std::fs::read_dir(dir).map_or(0, |entries| entries.count())
    }

    #[tokio::test]
    async fn a_refused_download_saves_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let url = serve_once("404 Not Found", b"gone").await;

        let error = fetch(dir.path(), &url).await.unwrap_err();

        assert!(error.contains("404"), "{error}");
        assert_eq!(files_in(dir.path()), 0);
    }

    /// The log says why: "error sending request" alone can't tell a
    /// blocked address from a refused or timed-out connection.
    #[tokio::test]
    async fn a_failed_download_says_what_went_wrong_underneath() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        drop(listener);
        let dir = tempfile::tempdir().unwrap();

        let error = fetch(dir.path(), &format!("http://{address}/x.bz2"))
            .await
            .unwrap_err();

        assert!(error.to_lowercase().contains("refused"), "{error}");
    }

    #[tokio::test]
    async fn a_download_that_is_not_cisco_s_build_saves_nothing() {
        if !supported() {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let url = serve_once("200 OK", b"<html>a captive portal</html>").await;

        let error = fetch(dir.path(), &url).await.unwrap_err();

        assert!(error.contains("unpacked"), "{error}");
        assert_eq!(files_in(dir.path()), 0);
    }

    /// Downloads Cisco's real build and loads it: this one only, never a
    /// system copy (`cisco_version` loads nothing else).
    #[tokio::test]
    #[ignore = "downloads from Cisco"]
    async fn cisco_s_build_downloads_and_loads() {
        let Some(build) = cisco::cisco_build() else {
            return;
        };
        let dir = tempfile::tempdir().unwrap();

        assert_eq!(fetch(dir.path(), build.url).await, Ok(Fetched::Downloaded));
        assert_eq!(cisco::cisco_version(dir.path()), Some((2, 6)));
        assert_eq!(
            fetch(dir.path(), build.url).await,
            Ok(Fetched::AlreadyThere)
        );
    }
}
