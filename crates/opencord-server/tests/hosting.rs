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
    server::start_from(read(path, env)).await.unwrap()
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
    let handle = server::start_from(sources).await.unwrap();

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
