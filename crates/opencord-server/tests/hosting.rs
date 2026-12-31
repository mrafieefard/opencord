//! Server settings in the app: the file, the environment, saved values and
//! the one-time import of an existing `opencord.toml` (feature 1, Task 3).

mod common;

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

use common::*;
use opencord_proto::v1 as proto;
use opencord_server::cli;
use opencord_server::config::{Config, ConfigError, VoiceMode};
use opencord_server::db;
use opencord_server::hosting::{Sources, resolve_offline};
use opencord_server::server::{self, ServerHandle};
use proto::request::Kind;

const FIXTURE: &str = include_str!("fixtures/opencord-before-app-settings.toml");

/// What every server here gets from its environment: no fixed port and no
/// address lookups (Ruling 3). Voice stays on port 0 unless a test is about
/// the port.
fn quiet() -> Vec<(&'static str, &'static str)> {
    vec![
        ("OPENCORD_BIND", "127.0.0.1:0"),
        ("OPENCORD_MUSIC_UDP_PORT", "0"),
        ("OPENCORD_IP_LOOKUP_V4", ""),
        ("OPENCORD_IP_LOOKUP_V6", ""),
    ]
}

fn quiet_with(extra: &[(&'static str, &'static str)]) -> HashMap<&'static str, String> {
    let mut env: HashMap<&'static str, String> = quiet()
        .into_iter()
        .map(|(name, value)| (name, value.to_owned()))
        .collect();
    for (name, value) in extra {
        env.insert(name, (*value).to_owned());
    }
    env
}

fn read(path: &Path, env: &HashMap<&'static str, String>) -> Sources {
    Sources::read(path, |name| env.get(name).cloned()).unwrap()
}

async fn start(path: &Path, env: &HashMap<&'static str, String>) -> ServerHandle {
    server::start_from(read(path, env), None).await.unwrap()
}

fn config_file(dir: &tempfile::TempDir, text: &str) -> PathBuf {
    let path = dir.path().join("opencord.toml");
    std::fs::write(&path, text).unwrap();
    path
}

/// Every `hosting.` key saved, with its value.
async fn saved(handle: &ServerHandle) -> BTreeMap<String, String> {
    let mut conn = handle.state().db.acquire().await.unwrap();
    db::meta::load_prefixed(&mut conn, "hosting.")
        .await
        .unwrap()
        .into_iter()
        .collect()
}

#[tokio::test]
async fn a_new_server_needs_no_file() {
    // Change that must fail it: writing a default file in `Sources::read`
    // when there is none.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("opencord.toml");

    let sources = read(&path, &quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")]));
    assert!(!sources.file_found);
    let handle = server::start_from(sources, None).await.unwrap();

    assert!(!path.exists(), "the server wrote a config file");
    assert_eq!(handle.state().config().server.name, "Opencord");
    handle.shutdown().await;
    assert!(!path.exists(), "the server wrote a config file");
}

#[tokio::test]
async fn the_old_default_file_still_loads_and_imports_nothing() {
    // Change that must fail it: removing "voice.max_egress_mbps" from
    // `RETIRED` (registry.rs).
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, FIXTURE);

    let handle = start(&path, &quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")])).await;

    assert_eq!(
        saved(&handle).await,
        BTreeMap::from([("hosting.imported".to_owned(), "true".to_owned())])
    );
    let mut conn = handle.state().db.acquire().await.unwrap();
    assert!(
        db::meta::load_prefixed(&mut conn, "music_settings")
            .await
            .unwrap()
            .is_empty()
    );
    assert!(
        db::meta::load_prefixed(&mut conn, "private.")
            .await
            .unwrap()
            .is_empty()
    );
    drop(conn);
    handle.shutdown().await;
}

#[tokio::test]
async fn a_changed_file_is_imported_once() {
    // Change that must fail it: importing without looking at the marker
    // (`import::run` ignores `hosting.imported`).
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(
        &dir,
        "[voice]\nudp_port = 7800\nmode = \"external\"\n\n[uploads]\nmax_file_mb = 10\n",
    );
    let env = quiet_with(&[]);

    let handle = start(&path, &env).await;
    let config = handle.state().config();
    assert_eq!(config.voice.udp_port, 7800);
    assert_eq!(config.voice.mode, VoiceMode::External);
    assert_eq!(config.uploads.max_file_mb, 10);
    handle.shutdown().await;

    // The second file also changes a key the first left alone: an import
    // that ran again would take it, as it takes no saved key twice.
    std::fs::write(
        &path,
        "[voice]\nudp_port = 7800\nmode = \"external\"\n\n[uploads]\nmax_file_mb = 20\n\n\
         [gateway]\nidentify_per_minute = 9\n",
    )
    .unwrap();
    let handle = start(&path, &env).await;
    let config = handle.state().config();
    assert_eq!(config.uploads.max_file_mb, 10);
    assert_eq!(config.gateway.identify_per_minute, 5);
    assert_eq!(config.voice.udp_port, 7800);
    handle.shutdown().await;
}

#[tokio::test]
async fn the_second_start_keeps_what_the_first_imported() {
    // Change that must fail it: not saving the music settings in the import.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(
        &dir,
        "[music]\nenabled = false\nbridge_domain = \"music.example\"\n\n\
         [private_messages]\nenabled = false\n",
    );
    let env = quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")]);

    let handle = start(&path, &env).await;
    handle.shutdown().await;
    let handle = start(&path, &env).await;
    let state = handle.state();
    assert_eq!(state.music.settings().bridge_domain, "music.example");
    assert!(!state.music.settings().enabled);
    assert!(!state.private.owner_settings().enabled);
    assert!(!state.private.enabled());
    // Allowed by the environment's absence: only the owner's switch is off.
    assert!(state.config().private_messages.enabled);
    assert!(state.config().music.enabled);

    let server = TestServer { handle, dir };
    let (mut owner, _) = owner(&server).await;
    owner
        .ok(Kind::UpdatePrivateSettings(proto::UpdatePrivateSettings {
            enabled: Some(true),
            friends_only: None,
        }))
        .await;
    owner.close().await;
    let TestServer { handle, dir } = server;
    handle.shutdown().await;

    let handle = start(&path, &env).await;
    assert!(handle.state().private.enabled());
    assert_eq!(
        handle.state().music.settings().bridge_domain,
        "music.example"
    );
    handle.shutdown().await;
    drop(dir);
}

#[tokio::test]
async fn the_environment_wins_and_the_files_value_waits() {
    // Change that must fail it: importing the resolved value (the
    // environment's 20) instead of the file's.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[uploads]\nmax_file_mb = 10\n");

    let handle = start(
        &path,
        &quiet_with(&[
            ("OPENCORD_VOICE_UDP_PORT", "0"),
            ("OPENCORD_UPLOADS_MAX_FILE_MB", "20"),
        ]),
    )
    .await;
    assert_eq!(handle.state().config().uploads.max_file_mb, 20);
    assert_eq!(
        handle.state().hosting.held_by("uploads.max_file_mb"),
        Some("OPENCORD_UPLOADS_MAX_FILE_MB")
    );
    handle.shutdown().await;

    let handle = start(&path, &quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")])).await;
    assert_eq!(handle.state().config().uploads.max_file_mb, 10);
    assert_eq!(handle.state().hosting.held_by("uploads.max_file_mb"), None);
    handle.shutdown().await;
}

#[tokio::test]
async fn private_messages_allowed_by_the_environment_stay_off_when_the_owner_turned_them_off() {
    // Change that must fail it: putting "private_messages.enabled" in `held`
    // when the environment says true, not only when it says false.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[private_messages]\nenabled = false\n");

    let handle = start(
        &path,
        &quiet_with(&[
            ("OPENCORD_VOICE_UDP_PORT", "0"),
            ("OPENCORD_PRIVATE_ENABLED", "true"),
        ]),
    )
    .await;
    let state = handle.state();
    assert!(!state.private.enabled());
    assert!(state.config().private_messages.enabled);
    assert_eq!(state.hosting.held_by("private_messages.enabled"), None);
    handle.shutdown().await;

    // False in the environment locks the switch off.
    let locked = read(&path, &quiet_with(&[("OPENCORD_PRIVATE_ENABLED", "false")]));
    assert_eq!(
        locked.held.get("private_messages.enabled"),
        Some(&"OPENCORD_PRIVATE_ENABLED")
    );
    assert!(!locked.base.private_messages.enabled);
}

#[tokio::test]
async fn a_new_servers_name_comes_from_the_file() {
    // Change that must fail it: seeding the new server with
    // `sources.base.server.name`.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[server]\nname = \"Friends\"\n");

    let handle = start(&path, &quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")])).await;
    assert_eq!(handle.state().guild().meta.name, "Friends");
    handle.shutdown().await;

    // The environment's name comes first.
    let other = tempfile::tempdir().unwrap();
    let path = config_file(&other, "[server]\nname = \"Friends\"\n");
    let handle = start(
        &path,
        &quiet_with(&[
            ("OPENCORD_VOICE_UDP_PORT", "0"),
            ("OPENCORD_SERVER_NAME", "Opencord"),
        ]),
    )
    .await;
    assert_eq!(handle.state().guild().meta.name, "Opencord");
    handle.shutdown().await;
}

#[tokio::test]
async fn the_first_certificate_names_the_files_public_host() {
    // Change that must fail it: running the import after
    // `tls::load_or_generate` has made the certificate.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[server]\npublic_host = \"chat.example\"\n");

    let handle = start(&path, &quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")])).await;
    assert_eq!(handle.state().config().server.public_host, "chat.example");
    handle.shutdown().await;

    let pem =
        std::fs::read_to_string(dir.path().join("data").join("tls").join("cert.pem")).unwrap();
    let chain = opencord_server::certs::pem::chain(&pem).unwrap();
    let leaf = opencord_server::certs::pem::leaf(&chain[0]).unwrap();
    assert!(
        leaf.names.iter().any(|name| name == "chat.example"),
        "certificate names {:?}",
        leaf.names
    );
}

#[tokio::test]
async fn a_file_value_over_a_new_limit_becomes_the_limit() {
    // Change that must fail it: skipping numbers outside the limits instead
    // of taking the nearest allowed one.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[voice]\nmax_participants_per_channel = 1000\n");

    let handle = start(&path, &quiet_with(&[("OPENCORD_VOICE_UDP_PORT", "0")])).await;
    assert_eq!(
        handle.state().config().voice.max_participants_per_channel,
        500
    );
    handle.shutdown().await;
}

#[tokio::test]
async fn an_environment_value_is_checked_as_before() {
    // Change that must fail it: checking held environment values with the
    // registry's limits in `Sources::read`.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("opencord.toml");

    let handle = start(
        &path,
        &quiet_with(&[
            ("OPENCORD_HEARTBEAT_INTERVAL_MS", "500"),
            ("OPENCORD_VOICE_UDP_PORT", "0"),
        ]),
    )
    .await;
    let config = handle.state().config();
    assert_eq!(config.gateway.heartbeat_interval_ms, 500);
    assert_eq!(config.voice.udp_port, 0);
    handle.shutdown().await;

    // Today's limits still stop the server.
    let refused = Sources::read(&path, |name| {
        (name == "OPENCORD_UPLOADS_MAX_FILE_MB").then(|| "0".to_owned())
    });
    assert!(matches!(
        refused,
        Err(ConfigError::Invalid {
            key: "uploads.max_file_mb",
            ..
        })
    ));
}

#[tokio::test]
async fn a_bad_moved_value_in_the_file_does_not_stop_the_server() {
    // Change that must fail it: parsing the whole file into `Config` before
    // taking the moved keys out.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[voice]\nudp_port = \"x\"\n");

    let handle = start(&path, &quiet_with(&[("OPENCORD_VOICE_ENABLED", "false")])).await;
    assert_eq!(handle.state().config().voice.udp_port, 7711);
    assert_eq!(
        saved(&handle).await,
        BTreeMap::from([("hosting.imported".to_owned(), "true".to_owned())])
    );
    handle.shutdown().await;
}

#[tokio::test]
async fn an_unknown_key_in_the_file_still_does() {
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[voice]\nudp_prot = 7800\n");

    assert!(matches!(
        Sources::read(&path, |_| None),
        Err(ConfigError::Parse { .. })
    ));
}

#[tokio::test]
async fn a_bad_saved_value_falls_back_to_the_default() {
    // Change that must fail it: returning the error of a saved value that
    // doesn't check out instead of logging it.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("opencord.toml");
    let env = quiet_with(&[("OPENCORD_VOICE_ENABLED", "false")]);
    start(&path, &env).await.shutdown().await;

    let pool = db::connect(&dir.path().join("data").join(db::DATABASE_FILE))
        .await
        .unwrap();
    db::meta::put(
        &mut pool.acquire().await.unwrap(),
        "hosting.voice.udp_port",
        Some("x"),
    )
    .await
    .unwrap();
    pool.close().await;

    let handle = start(&path, &env).await;
    assert_eq!(handle.state().config().voice.udp_port, 7711);
    handle.shutdown().await;
}

#[tokio::test]
async fn the_fingerprint_command_works_before_the_first_start() {
    // Change that must fail it: opening the database in `resolve_offline`
    // without checking that it exists.
    let dir = tempfile::tempdir().unwrap();
    let path = config_file(&dir, "[server]\npublic_host = \"chat.example\"\n");
    // As a mounted volume would be: an empty data directory.
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    let config = resolve_offline(read(&path, &quiet_with(&[])))
        .await
        .unwrap();
    assert_eq!(config.server.public_host, "chat.example");
    cli::fingerprint(&config).unwrap();

    assert!(data.join("tls").join("cert.pem").exists());
    assert!(
        !data.join(db::DATABASE_FILE).exists(),
        "the command made a database"
    );

    // A fresh install: no file and no data directory either.
    let fresh = tempfile::tempdir().unwrap();
    let config = resolve_offline(read(&fresh.path().join("opencord.toml"), &quiet_with(&[])))
        .await
        .unwrap();
    cli::fingerprint(&config).unwrap();
    assert!(
        !fresh.path().join("data").join(db::DATABASE_FILE).exists(),
        "the command made a database"
    );
}

#[tokio::test]
async fn an_invite_made_before_the_first_start_after_an_update_names_the_files_host() {
    // Change that must fail it: `resolve_offline` ignoring the file (no
    // import plan applied when the marker is missing).
    let dir = tempfile::tempdir().unwrap();
    // The server as the version before the update ran it: no marker.
    let mut old = Config::default();
    old.server.bind = "127.0.0.1:0".parse().unwrap();
    old.server.data_dir = dir.path().join("data");
    old.voice.udp_port = 0;
    old.music.audio_udp_port = 0;
    old.network.ip_lookup_v4 = String::new();
    old.network.ip_lookup_v6 = String::new();
    server::start(old).await.unwrap().shutdown().await;
    let path = config_file(&dir, "[server]\npublic_host = \"chat.example\"\n");

    let config = resolve_offline(read(&path, &quiet_with(&[])))
        .await
        .unwrap();
    let link = cli::create_invite(&config, None, None).await.unwrap();

    assert_eq!(link.address.host, "chat.example");
}

// Changing the settings from the app (feature 1, Task 4).

use opencord_common::permissions::Permissions;
use opencord_proto::v1::response::Result as Res;

fn set(key: &str, value: &str) -> proto::HostingChange {
    proto::HostingChange {
        key: key.to_owned(),
        value: Some(value.to_owned()),
    }
}

fn reset(key: &str) -> proto::HostingChange {
    proto::HostingChange {
        key: key.to_owned(),
        value: None,
    }
}

fn update(changes: Vec<proto::HostingChange>) -> Kind {
    Kind::UpdateHostingSettings(proto::UpdateHostingSettings { changes })
}

fn fetch() -> Kind {
    Kind::FetchHostingSettings(proto::FetchHostingSettings {})
}

fn settings(result: Res) -> proto::HostingSettings {
    match result {
        Res::HostingSettings(settings) => settings,
        other => panic!("expected the hosting settings, got {other:?}"),
    }
}

fn setting<'a>(all: &'a proto::HostingSettings, key: &str) -> &'a proto::HostingSetting {
    all.settings
        .iter()
        .find(|setting| setting.key == key)
        .unwrap_or_else(|| panic!("no setting {key} in {all:?}"))
}

fn code(error: &proto::Error) -> proto::ErrorCode {
    proto::ErrorCode::try_from(error.code).unwrap()
}

/// A member holding Manage server, and one holding nothing.
async fn staff(server: &TestServer, owner: &mut TestClient) -> (TestClient, TestClient) {
    let invite = invite(owner, None).await;
    let (manager, ready) = join(server, 2, &invite).await;
    let (plain, _) = join(server, 3, &invite).await;
    let role = match owner
        .ok(Kind::CreateRole(proto::CreateRole {
            name: "Managers".into(),
            color: 0,
            permissions: Permissions::MANAGE_SERVER.bits(),
            hoist: false,
            mentionable: false,
            max_upload_bytes: None,
        }))
        .await
    {
        Res::Role(role) => role,
        other => panic!("expected a role, got {other:?}"),
    };
    owner
        .ok(Kind::AddMemberRole(proto::AddMemberRole {
            user_id: self_id(&ready),
            role_id: role.id,
        }))
        .await;
    (manager, plain)
}

#[tokio::test]
async fn a_change_is_saved_used_and_survives_a_restart() {
    // Change that must fail it: `Hosting::update` not calling
    // `state.set_config` for an at-once setting.
    let server = TestServer::start().await;
    let (mut owner, ready) = owner(&server).await;
    let voice = channel_id(&ready, "General");
    let invite = invite(&mut owner, None).await;
    let (mut other, _) = join(&server, 2, &invite).await;
    assert!(ready.hosting_settings);

    let all = settings(
        owner
            .ok(update(vec![set("voice.max_participants_per_channel", "1")]))
            .await,
    );

    let changed = setting(&all, "voice.max_participants_per_channel");
    assert_eq!(changed.value, "1");
    assert_eq!(changed.default_value, "99");
    assert!(!changed.restart_needed);
    assert_eq!(
        saved(&server.handle).await["hosting.voice.max_participants_per_channel"],
        "1"
    );
    let join_voice = || {
        Kind::UpdateVoiceState(proto::UpdateVoiceState {
            channel_id: Some(voice),
            ..Default::default()
        })
    };
    owner.ok(join_voice()).await;
    let error = other.error(join_voice()).await;
    assert_eq!(code(&error), proto::ErrorCode::VoiceChannelFull);
    owner.close().await;
    other.close().await;

    // The default config of the restarted server says 99; what the app
    // saved wins.
    let server = server.restart(|_| {}).await;
    assert_eq!(
        server.state().config().voice.max_participants_per_channel,
        1
    );
    let (mut owner, _) = owner_again(&server).await;
    let mut other = TestClient::connect(&server, key(2)).await;
    other.identify("user2", None, None).await.unwrap();
    owner.ok(join_voice()).await;
    let error = other.error(join_voice()).await;
    assert_eq!(code(&error), proto::ErrorCode::VoiceChannelFull);
}

#[tokio::test]
async fn one_refused_change_saves_nothing() {
    // Change that must fail it: checking and saving one change at a time.
    let server = TestServer::start().await;
    let (mut owner, _) = owner(&server).await;
    let (mut manager, _) = staff(&server, &mut owner).await;
    let before = server.state().config().uploads.max_file_mb;

    let error = manager
        .error(update(vec![
            set("uploads.max_file_mb", "10"),
            set("voice.udp_port", "7800"),
        ]))
        .await;

    assert_eq!(code(&error), proto::ErrorCode::Forbidden);
    assert_eq!(
        error.message,
        "only the server's owner can change The voice port"
    );
    assert_eq!(server.state().config().uploads.max_file_mb, before);
    assert!(
        saved(&server.handle)
            .await
            .keys()
            .all(|key| key == "hosting.imported")
    );

    // The same for a value that is not valid, and for one key twice.
    let error = owner
        .error(update(vec![
            set("uploads.max_file_mb", "10"),
            set("gateway.identify_per_minute", "0"),
        ]))
        .await;
    assert_eq!(code(&error), proto::ErrorCode::InvalidArgument);
    let error = owner
        .error(update(vec![
            set("uploads.max_file_mb", "10"),
            set("uploads.max_file_mb", "11"),
        ]))
        .await;
    assert_eq!(code(&error), proto::ErrorCode::InvalidArgument);
    let error = owner.error(update(vec![set("no.such_key", "1")])).await;
    assert_eq!(error.message, "there is no setting called no.such_key");
    assert_eq!(server.state().config().uploads.max_file_mb, before);
}

#[tokio::test]
async fn members_see_only_the_settings_they_may_change() {
    // Change that must fail it: dropping the filter in `to_proto`.
    let server = TestServer::start().await;
    let (mut owner, _) = owner(&server).await;
    let (mut manager, mut plain) = staff(&server, &mut owner).await;

    let all = settings(owner.ok(fetch()).await);
    let some = settings(manager.ok(fetch()).await);

    assert!(setting(&all, "server.public_host").key == "server.public_host");
    assert!(all.settings.iter().any(|s| s.key == "voice.udp_port"));
    assert!(some.settings.iter().all(|s| s.key != "server.public_host"));
    assert!(some.settings.iter().all(|s| s.key != "voice.udp_port"));
    assert!(some.settings.iter().any(|s| s.key == "uploads.max_file_mb"));
    assert!(some.settings.len() < all.settings.len());
    // In the registry's order.
    let order: Vec<&str> = all.settings.iter().map(|s| s.key.as_str()).collect();
    assert_eq!(order[0], "server.public_host");
    let error = plain.error(fetch()).await;
    assert_eq!(code(&error), proto::ErrorCode::Forbidden);
    let error = plain
        .error(update(vec![set("uploads.max_file_mb", "10")]))
        .await;
    assert_eq!(code(&error), proto::ErrorCode::Forbidden);
}

#[tokio::test]
async fn a_held_setting_is_locked_and_refuses_changes() {
    // Change that must fail it: leaving out the held check in
    // `Hosting::update`.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("opencord.toml");
    let env = quiet_with(&[
        ("OPENCORD_VOICE_UDP_PORT", "0"),
        ("OPENCORD_UPLOADS_MAX_FILE_MB", "20"),
    ]);
    let handle = server::start_from(read(&path, &env), None).await.unwrap();
    let server = TestServer { handle, dir };
    let (mut owner, _) = owner(&server).await;

    let all = settings(owner.ok(fetch()).await);
    let held = setting(&all, "uploads.max_file_mb");
    assert_eq!(held.locked_by, "OPENCORD_UPLOADS_MAX_FILE_MB");
    assert_eq!(held.value, "20");
    assert_eq!(setting(&all, "plugins.max_plugins").locked_by, "");

    let error = owner
        .error(update(vec![set("uploads.max_file_mb", "10")]))
        .await;

    assert_eq!(code(&error), proto::ErrorCode::Conflict);
    assert_eq!(
        error.message,
        "The largest upload is set by the server's environment (OPENCORD_UPLOADS_MAX_FILE_MB)"
    );
    assert_eq!(server.state().config().uploads.max_file_mb, 20);
}

#[tokio::test]
async fn a_restart_setting_says_so_until_the_restart() {
    // Change that must fail it: `restart_needed` comparing the resolved
    // value with the default instead of the running one.
    let server = TestServer::start().await;
    let (mut owner, _) = owner(&server).await;

    let all = settings(
        owner
            .ok(update(vec![set("plugins.max_plugins", "10")]))
            .await,
    );
    let changed = setting(&all, "plugins.max_plugins");
    assert_eq!(changed.value, "10");
    assert!(changed.restart_needed);
    assert_eq!(server.state().config().plugins.max_plugins, 50);

    // After the restart the server runs what was saved, which is not the
    // default: nothing to restart for.
    owner.close().await;
    let server = server.restart(|_| {}).await;
    let (mut owner, _) = owner_again(&server).await;
    let all = settings(owner.ok(fetch()).await);
    let changed = setting(&all, "plugins.max_plugins");
    assert_eq!(changed.value, "10");
    assert_eq!(changed.default_value, "50");
    assert!(!changed.restart_needed);

    // Saved again as something else, then back to what runs.
    let all = settings(
        owner
            .ok(update(vec![set("plugins.max_plugins", "20")]))
            .await,
    );
    assert!(setting(&all, "plugins.max_plugins").restart_needed);
    let all = settings(
        owner
            .ok(update(vec![set("plugins.max_plugins", "10")]))
            .await,
    );
    let changed = setting(&all, "plugins.max_plugins");
    assert_eq!(changed.value, "10");
    assert!(!changed.restart_needed);
}

#[tokio::test]
async fn resetting_returns_to_the_default() {
    // Change that must fail it: saving an empty value instead of removing
    // the saved one.
    let server = TestServer::start().await;
    let (mut owner, _) = owner(&server).await;
    owner
        .ok(update(vec![set("uploads.max_file_mb", "10")]))
        .await;
    assert_eq!(server.state().config().uploads.max_file_mb, 10);
    assert_eq!(
        server.state().attachments.max_file_bytes(),
        10 * 1024 * 1024
    );

    let all = settings(owner.ok(update(vec![reset("uploads.max_file_mb")])).await);

    let upload = setting(&all, "uploads.max_file_mb");
    assert_eq!(upload.value, upload.default_value);
    assert_eq!(server.state().config().uploads.max_file_mb, 4096);
    assert!(
        !saved(&server.handle)
            .await
            .contains_key("hosting.uploads.max_file_mb")
    );
}

// Changes that apply at once (feature 1, Task 5).

#[tokio::test]
async fn a_new_upload_limit_reaches_everyone_and_is_enforced() {
    // Change that must fail it: `Hosting::update` not sending
    // `UploadSettingsUpdate` after `uploads.max_file_mb` changes.
    let server = TestServer::start().await;
    let (mut owner, ready) = owner(&server).await;
    let text = channel_id(&ready, "general");
    let invite = invite(&mut owner, None).await;
    let (mut member, _) = join(&server, 2, &invite).await;
    let create = |size_bytes: u64| {
        Kind::CreateUpload(proto::CreateUpload {
            channel_id: text,
            filename: "big.zip".into(),
            size_bytes,
            kind: proto::AttachmentKind::File.into(),
            width: None,
            height: None,
            duration_ms: None,
            view_id: None,
        })
    };
    // Two MB goes through at the default limit (50 MB).
    member.ok(create(2 * 1024 * 1024)).await;

    owner
        .ok(update(vec![set("uploads.max_file_mb", "1")]))
        .await;

    let limit = member
        .wait_for(|event| match event {
            proto::event::Kind::UploadSettingsUpdate(update) => {
                update.settings.as_ref().map(|s| s.max_file_bytes)
            }
            _ => None,
        })
        .await;
    assert_eq!(limit, 1024 * 1024);
    let refused = member.error(create(2 * 1024 * 1024)).await;
    assert_eq!(code(&refused), proto::ErrorCode::FileTooLarge);
    assert!(refused.message.contains("1 MB"), "{}", refused.message);
}

#[tokio::test]
async fn the_sign_in_limit_changes_at_once() {
    // Change that must fail it: `Hosting::update` changing only the
    // configuration, not `rate_limits`.
    let server = TestServer::start().await;
    let (mut owner, _) = owner(&server).await;
    let invite = invite(&mut owner, None).await;

    owner
        .ok(update(vec![set("gateway.identify_per_minute", "2")]))
        .await;

    // The default allows five from one address; now it is two.
    let (_first, _) = join(&server, 2, &invite).await;
    let (_second, _) = join(&server, 3, &invite).await;
    let mut third = TestClient::connect(&server, key(4)).await;
    let refused = third.identify("user4", Some(&invite), None).await;
    assert_eq!(
        refused.unwrap_err().code,
        proto::ErrorCode::RateLimited as i32
    );
}

#[tokio::test]
async fn the_old_public_host_still_signs_in_until_a_restart() {
    // Change that must fail it: `Hosting::update` not keeping the name
    // the server was running with when `server.public_host` changes.
    let server = TestServer::start_with(|config| {
        config.server.public_host = "old.example.com".to_owned();
    })
    .await;
    let (mut owner, _) = owner(&server).await;
    let invite = invite(&mut owner, None).await;
    // The certificate a proxy shows, not ours.
    let proxy: opencord_common::address::Fingerprint = [7; 32];
    let through = |seed: u8, host: &'static str| {
        let server = &server;
        let invite = invite.clone();
        async move {
            let mut client = TestClient::connect(server, key(seed)).await;
            let identify =
                client.identify_through(&format!("user{seed}"), Some(&invite), host, proxy);
            client
                .send(opencord_proto::v1::envelope::Payload::Identify(identify))
                .await;
            match client.recv_payload().await {
                opencord_proto::v1::envelope::Payload::Ready(_) => true,
                opencord_proto::v1::envelope::Payload::Error(_) => false,
                other => panic!("expected Ready or Error, got {other:?}"),
            }
        }
    };
    assert!(through(2, "old.example.com").await);
    assert!(!through(3, "new.example.com").await);

    owner
        .ok(update(vec![set("server.public_host", "new.example.com")]))
        .await;

    assert!(through(4, "new.example.com").await);
    assert!(through(5, "old.example.com").await);
    assert!(!through(6, "other.example.com").await);
}
