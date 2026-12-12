//! Plugin web apps through the core's client, against a real server (web
//! apps plan Task 4): the agreement before `OpenView`, the page's files
//! with the content policy, and messages both ways.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use opencord_common::address::format_fingerprint;
use opencord_core::api::types::{
    ActivitySession, AgreementState, ChannelKind, CoreError, CoreEvent, CoreEventPayload,
    ErrorCode, PluginChannelState, PluginChannelType, ReadySnapshot, ViewOpen, WebAppBody,
};
use opencord_core::client::Client;
use opencord_core::identity::Identity;
use opencord_core::views::client::ViewOutput;
use opencord_server::config::Config;
use opencord_server::server::{self, ServerHandle};
use serde_json::{Value, json};
use sha2::Digest as _;
use tokio::sync::mpsc::UnboundedReceiver;

const WAIT: Duration = Duration::from_secs(15);
const FEATURES: [&str; 2] = ["plugin_users", "plugin_channels"];
const ACTIVITY_FEATURES: [&str; 3] = ["plugin_users", "plugin_channels", "activities"];

/// Each view open makes the server send `opened` with the view's session
/// (none for a channel); each `press` is answered with `count`, an
/// activity's `paint_press` to every view of its session. At start it
/// saves a public file for the image tests.
const SERVER: &str = r#"
ui.register_channel_type("desk", { name = "Desk" })
ui.register_activity("paint", { name = "Paint" })
opencord.on("start", function()
    files.put("pub/a.png", "public bytes", { public = true })
end)
opencord.on("view_open", function(event)
    log.info("view_open " .. event.view.id)
    event.view:send("opened", { session = event.view.place.session_id })
end)
ui.on("paint_press", function(view)
    ui.send_place({ session_id = view.place.session_id }, "count", {})
end)
opencord.on("file_uploaded", function(event)
    log.info("uploaded " .. event.file.name .. " " .. event.file.size)
end)
ui.on("press", function(view)
    view:send("count", {})
end)
"#;

/// The plugin's `assets/logo.png`: not an image, but the core never looks.
const LOGO: &[u8] = b"logo bytes";

fn page(label: &str) -> String {
    format!("<!doctype html><title>{label}</title><script src=\"app.js\"></script>")
}

fn package(version: &str, label: &str) -> Vec<u8> {
    let manifest = format!(
        r#"return {{ id = "tickets", name = "Tickets", version = "{version}", author = "A",
            license = "MIT", api = 2,
            permissions = {{ "create_channel_types", "accept_uploads", "register_activities" }},
            server = {{ "server/main.luau" }},
            web = {{ entry = "web/index.html" }} }}"#
    );
    let dir = tempfile::tempdir().unwrap();
    for (path, bytes) in [
        ("manifest.lua", manifest.into_bytes()),
        ("server/main.luau", SERVER.as_bytes().to_vec()),
        ("web/index.html", page(label).into_bytes()),
        ("web/app.js", b"opencord.send('press', {});".to_vec()),
        ("assets/logo.png", LOGO.to_vec()),
    ] {
        let path = dir.path().join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, bytes).unwrap();
    }
    opencord_plugins::package::Package::from_dir(dir.path())
        .unwrap()
        .write_zip()
}

struct TestServer {
    handle: ServerHandle,
    dir: tempfile::TempDir,
}

impl TestServer {
    async fn start() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let handle = server::start(Self::config(&dir, 0)).await.unwrap();
        Self { handle, dir }
    }

    /// Stops the server and starts it again on the same port and data:
    /// every session is gone.
    async fn restart(self) -> Self {
        let port = self.handle.local_addr.port();
        self.handle.shutdown().await;
        let deadline = Instant::now() + WAIT;
        let handle = loop {
            match server::start(Self::config(&self.dir, port)).await {
                Ok(handle) => break handle,
                Err(_) if Instant::now() < deadline => {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                Err(error) => panic!("could not restart the test server: {error:?}"),
            }
        };
        Self {
            handle,
            dir: self.dir,
        }
    }

    fn config(dir: &tempfile::TempDir, port: u16) -> Config {
        let mut config = Config::default();
        config.server.bind = format!("127.0.0.1:{port}").parse().unwrap();
        config.server.public_host = "127.0.0.1".to_owned();
        config.server.data_dir = dir.path().join("data");
        config.server.name = "Test Server".to_owned();
        config.plugins.enabled = true;
        config.voice.udp_port = 0;
        config.music.audio_udp_port = 0;
        config.network.ip_lookup_v4 = String::new();
        config.network.ip_lookup_v6 = String::new();
        config
    }

    fn key(&self) -> String {
        format!("127.0.0.1:{}", self.handle.local_addr.port())
    }

    /// A file of the installed package on the server's disk.
    fn installed(&self, path: &str) -> PathBuf {
        let plugin = self.dir.path().join("data/plugins/tickets");
        let version = std::fs::read_dir(&plugin)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .find(|version| version.join(path).exists())
            .expect("an installed version");
        version.join(path)
    }
}

struct App {
    client: Client,
    events: UnboundedReceiver<CoreEvent>,
    outputs: UnboundedReceiver<ViewOutput>,
    /// What arrived for each view, as the bridge's JSON.
    received: Vec<(String, Value)>,
    _dir: tempfile::TempDir,
}

impl App {
    fn new(name: &str, features: Option<&[&str]>) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let (client, events) = Client::new(dir.path(), tokio::runtime::Handle::current()).unwrap();
        client.set_identity(Identity::generate(), name.to_owned());
        if let Some(features) = features {
            let features = features.iter().map(|f| (*f).to_owned()).collect();
            client.set_plugin_features(features).unwrap();
        }
        let outputs = client.view_outputs();
        Self {
            client,
            events,
            outputs,
            received: Vec::new(),
            _dir: dir,
        }
    }

    async fn ready(&mut self) -> ReadySnapshot {
        let found = tokio::time::timeout(WAIT, async {
            loop {
                let event = self.events.recv().await.expect("the event stream ended");
                if let CoreEventPayload::Ready(ready) = event.payload {
                    return ready;
                }
            }
        });
        found.await.expect("no Ready")
    }

    /// Reads events until one makes `found` true.
    async fn hears(&mut self, what: &str, found: impl Fn(&CoreEventPayload) -> bool) {
        let heard = tokio::time::timeout(WAIT, async {
            loop {
                let event = self.events.recv().await.expect("the event stream ended");
                if found(&event.payload) {
                    return;
                }
            }
        });
        heard
            .await
            .unwrap_or_else(|_| panic!("timed out waiting for {what}"));
    }

    /// Reads what arrives for `view` until `done` holds for it.
    async fn until(&mut self, view: &str, what: &str, done: impl Fn(&[Value]) -> bool) {
        let deadline = Instant::now() + WAIT;
        while !done(&self.of(view)) {
            let left = deadline.saturating_duration_since(Instant::now());
            let output = tokio::time::timeout(left, self.outputs.recv()).await;
            let output = output
                .unwrap_or_else(|_| panic!("timed out waiting for {what}: {:#?}", self.received))
                .expect("the output stream ended");
            let json = serde_json::from_str(&output.json).unwrap();
            self.received.push((output.view_id, json));
        }
    }

    fn of(&self, view: &str) -> Vec<Value> {
        self.received
            .iter()
            .filter(|(id, _)| id == view)
            .map(|(_, json)| json.clone())
            .collect()
    }

    /// Waits until `view` has heard the event `name` `times` times.
    async fn heard(&mut self, view: &str, name: &str, times: usize) {
        let what = format!("{times} {name:?}");
        self.until(view, &what, |seen| events(seen, name) >= times)
            .await;
    }

    /// Takes in whatever arrived meanwhile.
    async fn settle(&mut self) {
        tokio::time::sleep(Duration::from_millis(500)).await;
        while let Ok(output) = self.outputs.try_recv() {
            let json = serde_json::from_str(&output.json).unwrap();
            self.received.push((output.view_id, json));
        }
    }

    fn send(&self, view: &str, name: &str) {
        let message = json!({ "t": "send", "name": name, "data": {} });
        self.client.view_input(view, &message.to_string());
    }
}

/// How many `{"t":"event","name":name}` are in `seen`.
fn events(seen: &[Value], name: &str) -> usize {
    seen.iter()
        .filter(|json| json["t"] == "event" && json["name"] == name)
        .count()
}

/// A server with the tickets plugin installed by its owner, and a `desk`
/// channel of it.
async fn world() -> (TestServer, App, i64) {
    let (server, owner, channel_id, _) = world_with(&FEATURES).await;
    (server, owner, channel_id)
}

/// [`world`] for an owner whose app lists `features`, with the owner's
/// `Ready`.
async fn world_with(features: &[&str]) -> (TestServer, App, i64, ReadySnapshot) {
    let server = TestServer::start().await;
    let mut owner = App::new("Owner", Some(features));
    let key = server.key();
    owner
        .client
        .trust_fingerprint(&key, &format_fingerprint(&server.handle.fingerprint))
        .unwrap();
    owner
        .client
        .add_server(&key, server.handle.claim_token.clone())
        .await
        .unwrap();
    let ready = owner.ready().await;
    install(&owner, &key, "1.0.0", "v1").await;
    let deadline = Instant::now() + WAIT;
    let channel = loop {
        // The type is registered once the plugin's start runs.
        let created = owner
            .client
            .create_plugin_channel(
                &key,
                "tickets".into(),
                "desk".into(),
                "desk".into(),
                None,
                None,
            )
            .await;
        match created {
            Ok(channel) => break channel,
            Err(_) if Instant::now() < deadline => {
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            Err(error) => panic!("no plugin channel: {error:?}"),
        }
    };
    (server, owner, channel.id, ready)
}

async fn install(app: &App, key: &str, version: &str, label: &str) {
    let review = app
        .client
        .upload_plugin_package(key, package(version, label))
        .await
        .unwrap();
    let granted = vec![
        "create_channel_types".to_owned(),
        "accept_uploads".to_owned(),
        "register_activities".to_owned(),
    ];
    app.client
        .confirm_plugin_review(key, review.review_id, granted, vec![], false)
        .await
        .unwrap();
}

/// Opens the channel, retrying while the plugin's start hasn't finished.
async fn open_answer(app: &App, key: &str, channel_id: i64) -> ViewOpen {
    let deadline = Instant::now() + WAIT;
    loop {
        match app.client.view_open(key, channel_id).await {
            Ok(opened) => return opened,
            Err(CoreError::Server { .. } | CoreError::InvalidInput { .. })
                if Instant::now() < deadline =>
            {
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            Err(error) => panic!("the view didn't open: {error:?}"),
        }
    }
}

/// Agrees to the plugin's websites and opens the channel's web app.
async fn open(app: &App, key: &str, channel_id: i64) -> String {
    app.client.web_app_agree(key, "tickets").unwrap();
    match open_answer(app, key, channel_id).await {
        ViewOpen::Web { view_id, .. } => view_id,
        other => panic!("not a web view: {other:?}"),
    }
}

// Fails if `Identify` lists "plugin_channels" by default (the phone would
// get plugin channels), or if `set_plugin_features` isn't what it sends.
#[tokio::test(flavor = "multi_thread")]
async fn only_an_app_that_asks_gets_plugin_channels() {
    let (server, owner, channel_id) = world().await;
    let key = server.key();
    let invite = owner
        .client
        .create_invite(&key, None, None, None)
        .await
        .unwrap();

    let mut plain = App::new("Plain", None);
    plain.client.add_server(&invite.link, None).await.unwrap();
    let plain_ready = plain.ready().await;
    let mut asking = App::new("Asking", Some(&FEATURES));
    asking.client.add_server(&invite.link, None).await.unwrap();
    let asking_ready = asking.ready().await;

    assert!(!plain_ready.channels.iter().any(|c| c.id == channel_id));
    assert!(asking_ready.channels.iter().any(|c| c.id == channel_id));
}

// Review Focus 3. Fails if `OpenView` goes out before this device agreed
// to the plugin's screen (the server would hear `view_open`), or if the
// page isn't served from its private origin with the policy.
#[tokio::test(flavor = "multi_thread")]
async fn a_web_app_asks_first_then_serves_its_page() {
    let (server, mut owner, channel_id) = world().await;
    let key = server.key();

    let first = open_answer(&owner, &key, channel_id).await;
    let ViewOpen::NeedsAgreement { info } = first else {
        panic!("no agreement asked for: {first:?}");
    };
    assert_eq!(info.plugin_id, "tickets");
    let asked = owner
        .client
        .web_app_agreement(&key, "tickets")
        .await
        .unwrap();
    assert!(
        matches!(&asked, AgreementState::NeedsAgreement { info } if info.plugin_id == "tickets"),
        "{asked:?}"
    );
    owner.settle().await;
    assert!(owner.received.is_empty(), "{:?}", owner.received);

    owner.client.web_app_agree(&key, "tickets").unwrap();
    let opened = open_answer(&owner, &key, channel_id).await;
    let ViewOpen::Web {
        view_id,
        storage_id,
        origin,
        entry_url,
        ..
    } = opened
    else {
        panic!("not a web view: {opened:?}");
    };
    assert!(storage_id.starts_with("tickets--"), "{storage_id}");
    assert_eq!(origin, format!("opencord-plugin://{storage_id}"));
    assert_eq!(entry_url, format!("{origin}/index.html"));
    owner.heard(&view_id, "opened", 1).await;

    let answer = owner
        .client
        .web_app_fetch(&view_id, &entry_url)
        .await
        .unwrap();
    assert_eq!(answer.status, 200);
    let header = |name: &str| {
        answer
            .headers
            .iter()
            .find(|(n, _)| n.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.clone())
    };
    let policy = header("Content-Security-Policy").expect("a policy");
    assert!(
        policy.contains("connect-src 'self' https: wss:;"),
        "{policy}"
    );
    assert_eq!(header("X-Content-Type-Options").as_deref(), Some("nosniff"));
    let WebAppBody::File(path) = answer.body else {
        panic!("the page isn't a file");
    };
    assert_eq!(std::fs::read_to_string(path).unwrap(), page("v1"));
}

// Fails if the page's `send` never becomes `SendViewEvent`, or a
// `ViewMessage` never reaches the page as an event.
#[tokio::test(flavor = "multi_thread")]
async fn a_page_send_reaches_the_server_and_its_answer_arrives() {
    let (server, mut owner, channel_id) = world().await;
    let view = open(&owner, &server.key(), channel_id).await;
    owner.heard(&view, "opened", 1).await;

    owner.send(&view, "press");

    owner.heard(&view, "count", 1).await;
}

// Review Focus 4. Fails if a new session doesn't open the view again (no
// second `opened`), or if an event is delivered twice after it.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_session_reopens_open_views() {
    let (server, mut owner, channel_id) = world().await;
    let key = server.key();
    let view = open(&owner, &key, channel_id).await;
    owner.heard(&view, "opened", 1).await;
    owner.send(&view, "press");
    owner.heard(&view, "count", 1).await;

    // A restarted server forgets every session: the core identifies anew.
    let _server = server.restart().await;
    owner.heard(&view, "opened", 2).await;
    owner.send(&view, "press");

    owner.heard(&view, "count", 2).await;
    owner.settle().await;
    assert_eq!(events(&owner.of(&view), "count"), 2);
}

// Fails if new files (an update; a dev push sends the same event) don't
// make the page reload, or the reloaded page is served the old files.
#[tokio::test(flavor = "multi_thread")]
async fn an_update_reloads_the_page_with_its_new_files() {
    let (server, mut owner, channel_id) = world().await;
    let key = server.key();
    let view = open(&owner, &key, channel_id).await;
    owner.heard(&view, "opened", 1).await;

    install(&owner, &key, "1.0.1", "v2").await;

    owner
        .until(&view, "a reload", |seen| {
            seen.iter()
                .any(|json| json["t"] == "state" && json["state"] == "reload")
        })
        .await;
    let entry = format!("opencord-plugin://{}/index.html", storage_of(&owner, &key));
    let answer = owner.client.web_app_fetch(&view, &entry).await.unwrap();
    let WebAppBody::File(path) = answer.body else {
        panic!("the page isn't a file");
    };
    assert_eq!(std::fs::read_to_string(path).unwrap(), page("v2"));
}

fn storage_of(app: &App, key: &str) -> String {
    app.client
        .web_app_storages()
        .unwrap()
        .into_iter()
        .find(|storage| storage.server_key == key)
        .expect("a storage")
        .storage_id
}

/// Waits for `view`'s closing and returns its reason.
async fn closed(app: &mut App, view: &str) -> String {
    let is_closed = |json: &Value| json["t"] == "state" && json["state"] == "closed";
    app.until(view, "the view closing", |seen| seen.iter().any(is_closed))
        .await;
    let seen = app.of(view);
    let last = seen.iter().find(|json| is_closed(json)).unwrap();
    last["reason"].as_str().unwrap_or_default().to_owned()
}

// Fails if `ViewClosed` doesn't reach the app as `closed` with its reason.
#[tokio::test(flavor = "multi_thread")]
async fn server_closing_the_view_sends_closed() {
    let (server, mut owner, channel_id) = world().await;
    let key = server.key();
    let view = open(&owner, &key, channel_id).await;
    owner.heard(&view, "opened", 1).await;

    owner.client.delete_channel(&key, channel_id).await.unwrap();

    assert_eq!(closed(&mut owner, &view).await, "channel_deleted");
}

// Fails if the core drops a plugin channel's plugin, type or state on the
// way from the wire, gives them to other channels, leaves
// `plugin_channel_types` out of `Ready`, or drops `PluginChannelTypesUpdate`
// (the app would offer the type of a plugin that stopped).
#[tokio::test(flavor = "multi_thread")]
async fn plugin_channels_and_their_types_reach_the_app() {
    let (server, owner, channel_id) = world().await;
    let key = server.key();
    let invite = owner
        .client
        .create_invite(&key, None, None, None)
        .await
        .unwrap();
    let mut asking = App::new("Asking", Some(&FEATURES));
    asking.client.add_server(&invite.link, None).await.unwrap();

    let ready = asking.ready().await;

    let channel = ready
        .channels
        .iter()
        .find(|c| c.id == channel_id)
        .expect("the plugin channel");
    assert_eq!(channel.kind, ChannelKind::Plugin);
    assert_eq!(channel.plugin_id.as_deref(), Some("tickets"));
    assert_eq!(channel.type_key.as_deref(), Some("desk"));
    assert_eq!(channel.plugin_state, Some(PluginChannelState::Available));
    let others: Vec<_> = ready
        .channels
        .iter()
        .filter(|c| c.kind != ChannelKind::Plugin)
        .collect();
    assert!(!others.is_empty());
    assert!(
        others
            .iter()
            .all(|c| c.plugin_id.is_none() && c.type_key.is_none() && c.plugin_state.is_none()),
        "{others:?}"
    );
    assert_eq!(
        ready.plugin_channel_types,
        vec![PluginChannelType {
            plugin_id: "tickets".into(),
            type_key: "desk".into(),
            name: "Desk".into(),
            description: String::new(),
            icon: String::new(),
            plugin_name: "Tickets".into(),
        }]
    );

    owner
        .client
        .set_plugin_running(&key, "tickets".into(), false)
        .await
        .unwrap();

    asking
        .hears("an empty PluginChannelTypesUpdate", |payload| {
            matches!(payload, CoreEventPayload::PluginChannelTypesUpdate(types) if types.is_empty())
        })
        .await;
}

// Fails if `plugin_asset_file` fetches a file it already has (the server's
// copy changed under the same hash, so a second fetch brings other bytes),
// returns a path to anything but the asset, or accepts bytes that don't
// match the hash it was given.
#[tokio::test(flavor = "multi_thread")]
async fn assets_load_once_and_match_their_hash() {
    let (server, owner, _) = world().await;
    let key = server.key();
    let sha256 = hex::encode(sha2::Sha256::digest(LOGO));

    let first = owner
        .client
        .plugin_asset_file(&key, "tickets", "assets/logo.png", "")
        .await
        .unwrap();
    std::fs::write(server.installed("assets/logo.png"), b"changed").unwrap();
    let again = owner
        .client
        .plugin_asset_file(&key, "tickets", "assets/logo.png", "")
        .await
        .unwrap();
    let by_hash = owner
        .client
        .plugin_asset_file(&key, "tickets", "assets/logo.png", &sha256)
        .await
        .unwrap();
    let wrong = owner
        .client
        .plugin_asset_file(&key, "tickets", "assets/logo.png", &"ab".repeat(32))
        .await;

    assert_eq!(std::fs::read(&first).unwrap(), LOGO);
    assert_eq!(again, first);
    assert_eq!(by_hash, first);
    assert!(wrong.is_err(), "{wrong:?}");
}

// Fails if an image source isn't fetched from its plugin route (`file`
// from the public files, `asset` from the package), if `bytes` aren't
// written out as they are, or if an `attachment` is written to disk
// instead of refused: attachments come from `attachment_bytes`, through
// the encrypted cache.
#[tokio::test(flavor = "multi_thread")]
async fn image_sources_become_files() {
    let (server, owner, _) = world().await;
    let key = server.key();
    let image = |source: serde_json::Value| {
        let client = &owner.client;
        let key = &key;
        async move {
            client
                .plugin_image_file(key, "tickets", &source.to_string())
                .await
        }
    };

    // The plugin saves the file when its start runs.
    let deadline = Instant::now() + WAIT;
    let file = loop {
        match image(json!({ "file": "pub/a.png" })).await {
            Ok(path) => break path,
            Err(_) if Instant::now() < deadline => {
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            Err(error) => panic!("no public file: {error:?}"),
        }
    };
    let asset = image(json!({ "asset": "assets/logo.png" })).await.unwrap();
    let raw = data_encoding::BASE64.encode(b"raw image");
    let bytes = image(json!({ "bytes": raw })).await.unwrap();
    let attachment = image(json!({ "attachment": 1 })).await;

    assert_eq!(std::fs::read(file).unwrap(), b"public bytes");
    assert_eq!(std::fs::read(asset).unwrap(), LOGO);
    assert_eq!(std::fs::read(bytes).unwrap(), b"raw image");
    assert!(
        matches!(attachment, Err(CoreError::InvalidInput { .. })),
        "{attachment:?}"
    );
}

// Fails if `view_upload` doesn't upload through `CreateUpload` for the
// view (the server refuses one with neither a channel nor a view), or
// doesn't answer with the file's name and size.
#[tokio::test(flavor = "multi_thread")]
async fn a_page_uploads_a_file_for_its_view() {
    let (server, mut owner, channel_id) = world().await;
    let view = open(&owner, &server.key(), channel_id).await;
    owner.heard(&view, "opened", 1).await;
    let path = owner._dir.path().join("notes.txt");
    std::fs::write(&path, "hello").unwrap();

    let uploaded = owner
        .client
        .view_upload(&view, path.to_string_lossy().into_owned())
        .await
        .unwrap();

    assert_eq!((uploaded.name.as_str(), uploaded.size), ("notes.txt", 5));
    // Not the bridge's temporary file: it stays.
    assert!(path.exists());
}

// Fails if a refused upload reaches the caller as success.
#[tokio::test(flavor = "multi_thread")]
async fn a_refused_upload_is_an_error() {
    let (server, mut owner, channel_id) = world().await;
    let key = server.key();
    owner
        .client
        .update_upload_settings(&key, Some(vec!["exe".to_owned()]))
        .await
        .unwrap();
    let view = open(&owner, &key, channel_id).await;
    owner.heard(&view, "opened", 1).await;
    let path = owner._dir.path().join("run.exe");
    std::fs::write(&path, "MZ").unwrap();

    let uploaded = owner
        .client
        .view_upload(&view, path.to_string_lossy().into_owned())
        .await;

    assert!(uploaded.is_err(), "{uploaded:?}");
}

// Activities. The tickets plugin registers `paint`; `opened` carries the
// session the server's view is in, and `paint_press` is answered to every
// view of the session.

/// A server with the tickets plugin, its owner's app listing "activities";
/// the owner's user id and the server's voice channel. Nobody is in it.
async fn call_world() -> (TestServer, App, i64, i64) {
    let (server, owner, _, ready) = world_with(&ACTIVITY_FEATURES).await;
    let voice = ready
        .channels
        .iter()
        .find(|channel| channel.kind == ChannelKind::Voice)
        .expect("a voice channel")
        .id;
    (server, owner, ready.self_user.id, voice)
}

/// A second member, whose app lists "activities", in the call `voice`.
async fn member_in_call(server: &TestServer, owner: &App, name: &str, voice: i64) -> App {
    let invite = owner
        .client
        .create_invite(&server.key(), None, None, None)
        .await
        .unwrap();
    let mut member = App::new(name, Some(&ACTIVITY_FEATURES));
    member.client.add_server(&invite.link, None).await.unwrap();
    member.ready().await;
    member
        .client
        .voice_join(&server.key(), voice)
        .await
        .unwrap();
    member
}

async fn start_paint(app: &App, key: &str, voice: i64) -> ActivitySession {
    app.client
        .start_activity(key, voice, "tickets".into(), "paint".into())
        .await
        .unwrap()
}

async fn open_activity(app: &App, key: &str, session: &ActivitySession) -> String {
    app.client.web_app_agree(key, "tickets").unwrap();
    let opened = app
        .client
        .view_open_activity(key, session.id, session.channel_id, &session.activity_key)
        .await
        .unwrap();
    match opened {
        ViewOpen::Web { view_id, .. } => view_id,
        other => panic!("not a web view: {other:?}"),
    }
}

/// Waits until `app` has heard of `session`, which someone else started:
/// the answer to their start can arrive before the server's event does
/// here, and an app only offers a session it has heard of.
async fn hears_of(app: &mut App, session: &ActivitySession) {
    app.hears("the session's create", |payload| {
        matches!(payload, CoreEventPayload::ActivitySessionCreate(s) if s.id == session.id)
    })
    .await;
}

/// The session the server's `opened` named, the last time.
fn opened_in(app: &App, view: &str) -> Option<i64> {
    app.of(view)
        .iter()
        .rev()
        .find(|json| json["t"] == "event" && json["name"] == "opened")
        // Lua's ids are decimal strings.
        .and_then(|json| json["data"]["session"].as_str()?.parse().ok())
}

/// The owner's connection drops and the server forgets its session, as
/// after a minute away: the core's next connection is a new session.
fn lose_the_session(server: &TestServer, user_id: i64) {
    server.handle.drop_user_connections(user_id);
    server.handle.reap_sessions_after(Duration::from_secs(120));
}

// The owner starts and opens it alone. Fails if `start_activity` or
// `view_open_activity` don't reach the server, if the server's view isn't
// in the started session, or if the session's create and its viewer
// update don't reach the app.
#[tokio::test(flavor = "multi_thread")]
async fn starting_and_opening_an_activity_opens_it() {
    let (server, mut owner, owner_id, voice) = call_world().await;
    let key = server.key();
    owner.client.voice_join(&key, voice).await.unwrap();

    let session = start_paint(&owner, &key, voice).await;
    let view = open_activity(&owner, &key, &session).await;

    owner.heard(&view, "opened", 1).await;
    assert_eq!(opened_in(&owner, &view), Some(session.id));
    assert_eq!(
        (
            session.channel_id,
            session.plugin_id.as_str(),
            session.activity_key.as_str(),
            session.starter_id
        ),
        (voice, "tickets", "paint", owner_id)
    );
    owner
        .hears("the session's create", |payload| {
            matches!(payload, CoreEventPayload::ActivitySessionCreate(s) if s.id == session.id)
        })
        .await;
    owner
        .hears("the owner as its viewer", |payload| {
            matches!(payload, CoreEventPayload::ActivitySessionUpdate(s)
                if s.id == session.id && s.viewer_ids == [owner_id])
        })
        .await;
}

// Fails if the activity page's `send` doesn't reach the plugin as the
// view's event, or `ui.send_place({ session_id })` doesn't reach the page.
#[tokio::test(flavor = "multi_thread")]
async fn a_send_in_an_activity_reaches_its_plugin_and_back() {
    let (server, mut owner, _, voice) = call_world().await;
    let key = server.key();
    owner.client.voice_join(&key, voice).await.unwrap();
    let session = start_paint(&owner, &key, voice).await;
    let view = open_activity(&owner, &key, &session).await;
    owner.heard(&view, "opened", 1).await;

    owner.send(&view, "paint_press");

    owner.heard(&view, "count", 1).await;
}

// Fails if `end_activity` doesn't reach the server, or `ACTIVITY_ENDED`
// reaches the app as another reason.
#[tokio::test(flavor = "multi_thread")]
async fn ending_the_activity_closes_the_view_with_its_reason() {
    let (server, mut owner, _, voice) = call_world().await;
    let key = server.key();
    owner.client.voice_join(&key, voice).await.unwrap();
    let session = start_paint(&owner, &key, voice).await;
    let view = open_activity(&owner, &key, &session).await;
    owner.heard(&view, "opened", 1).await;

    owner.client.end_activity(&key, session.id).await.unwrap();

    assert_eq!(closed(&mut owner, &view).await, "activity_ended");
}

// The owner leaves; B stays, so the call goes on. Fails if `LEFT_CALL`
// reaches the app as another reason.
#[tokio::test(flavor = "multi_thread")]
async fn leaving_the_call_closes_the_view() {
    let (server, mut owner, _, voice) = call_world().await;
    let key = server.key();
    owner.client.voice_join(&key, voice).await.unwrap();
    let _b = member_in_call(&server, &owner, "B", voice).await;
    let session = start_paint(&owner, &key, voice).await;
    let view = open_activity(&owner, &key, &session).await;
    owner.heard(&view, "opened", 1).await;

    owner.client.voice_leave().await.unwrap();

    assert_eq!(closed(&mut owner, &view).await, "left_call");
}

// Review Focus 5's core half. Fails if a new session opens the view again
// as a channel's (the server refuses it) or not at all (no second
// `opened`), in another session, or if an event is delivered twice.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_session_reopens_the_activity() {
    let (server, mut owner, owner_id, voice) = call_world().await;
    let key = server.key();
    owner.client.voice_join(&key, voice).await.unwrap();
    let _b = member_in_call(&server, &owner, "B", voice).await;
    let session = start_paint(&owner, &key, voice).await;
    let view = open_activity(&owner, &key, &session).await;
    owner.heard(&view, "opened", 1).await;
    owner.send(&view, "paint_press");
    owner.heard(&view, "count", 1).await;

    lose_the_session(&server, owner_id);

    owner.ready().await;
    owner.heard(&view, "opened", 2).await;
    assert_eq!(opened_in(&owner, &view), Some(session.id));
    owner.send(&view, "paint_press");
    owner.heard(&view, "count", 2).await;
    owner.settle().await;
    assert_eq!(events(&owner.of(&view), "count"), 2);
}

// B, its starter, ends it while the owner is away. Fails if the refused
// reopen (`NOT_FOUND`) ends the view as anything but `activity_ended`.
#[tokio::test(flavor = "multi_thread")]
async fn an_activity_gone_while_away_closes_the_view() {
    let (server, mut owner, owner_id, voice) = call_world().await;
    let key = server.key();
    owner.client.voice_join(&key, voice).await.unwrap();
    let b = member_in_call(&server, &owner, "B", voice).await;
    let session = start_paint(&b, &key, voice).await;
    hears_of(&mut owner, &session).await;
    let view = open_activity(&owner, &key, &session).await;
    owner.heard(&view, "opened", 1).await;

    lose_the_session(&server, owner_id);
    b.client.end_activity(&key, session.id).await.unwrap();

    assert_eq!(closed(&mut owner, &view).await, "activity_ended");
}

// B starts it in the call; the owner isn't in the call. Fails if the core
// doesn't send the activity's place (a channel place would be refused as
// another error) or hides the server's code.
#[tokio::test(flavor = "multi_thread")]
async fn opening_without_the_call_is_refused() {
    let (server, mut owner, _, voice) = call_world().await;
    let key = server.key();
    let b = member_in_call(&server, &owner, "B", voice).await;
    let session = start_paint(&b, &key, voice).await;
    hears_of(&mut owner, &session).await;
    owner.client.web_app_agree(&key, "tickets").unwrap();

    let opened = owner
        .client
        .view_open_activity(&key, session.id, session.channel_id, &session.activity_key)
        .await;

    assert!(
        matches!(
            &opened,
            Err(CoreError::Server { code: ErrorCode::Forbidden, message, .. })
                if message.contains("join the call")
        ),
        "{opened:?}"
    );
}
