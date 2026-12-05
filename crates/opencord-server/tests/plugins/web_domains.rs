// SPDX-License-Identifier: MPL-2.0

//! Web apps on the server: the websites an admin approves, what an app
//! asks before opening a view, and serving `web/` (web apps plan Task 2,
//! design 2026-12-03 §5, §7.2 and §14).

use std::time::Duration;

use opencord_proto::v1 as proto;
use proto::ErrorCode;
use proto::request::Kind;
use proto::response::Result as Reply;
use sha2::{Digest, Sha256};

use crate::common::{TestClient, TestServer, decode_response, invite, media_token, owner};
use crate::support::{install, manifest_with, package, review, session, wait_for_log};

const FEATURE: &str = "plugin_channels";
const PAGE: &str = "<!doctype html><title>Desk</title><script src=\"app.js\"></script>";
const SCRIPT: &str = "opencord.send('hello')";
const SERVER: &str = r#"
ui.register_channel_type("desk", { name = "Desk" })
opencord.on("start", function() log.info("started") end)
"#;

/// An `api = 2` manifest of plugin `id` at `version` whose web app lists
/// `domains`.
fn web_manifest(id: &str, version: &str, domains: &[&str]) -> String {
    let domains: Vec<String> = domains.iter().map(|domain| format!("{domain:?}")).collect();
    format!(
        r#"return {{
    id = "{id}",
    name = "Web plugin",
    version = "{version}",
    author = "Tester",
    license = "MIT",
    api = 2,
    permissions = {{ "create_channel_types" }},
    server = {{ "server/main.luau" }},
    web = {{ entry = "web/index.html", domains = {{ {} }} }},
}}
"#,
        domains.join(", ")
    )
}

/// Plugin `id` at `version`, a web app listing `domains`.
fn web_plugin(id: &str, version: &str, domains: &[&str]) -> Vec<u8> {
    package(&[
        ("manifest.lua", &web_manifest(id, version, domains)),
        ("server/main.luau", SERVER),
        ("web/index.html", PAGE),
        ("web/app.js", SCRIPT),
        ("assets/logo.png", "not really a png"),
    ])
}

fn confirm_domains(review: &proto::PluginReview, domains: &[&str]) -> Kind {
    Kind::ConfirmPluginReview(proto::ConfirmPluginReview {
        review_id: review.review_id.clone(),
        granted: vec!["create_channel_types".to_owned()],
        config: Vec::new(),
        accept_license: true,
        granted_domains: domains.iter().map(|domain| (*domain).to_owned()).collect(),
    })
}

/// Uploads and confirms `zip`, approving `domains`; waits for its start.
async fn install_web(
    server: &TestServer,
    admin: &mut TestClient,
    token: &str,
    zip: Vec<u8>,
    domains: &[&str],
) -> proto::Plugin {
    let review = review(server, token, zip).await;
    let plugin = match admin.ok(confirm_domains(&review, domains)).await {
        Reply::Plugin(plugin) => plugin,
        other => panic!("not installed: {other:?}"),
    };
    wait_for_log(admin, &plugin.id, "started").await;
    plugin
}

fn get_web_app(plugin_id: &str) -> Kind {
    Kind::GetPluginWebApp(proto::GetPluginWebApp {
        plugin_id: plugin_id.to_owned(),
    })
}

async fn web_app(client: &mut TestClient, plugin_id: &str) -> proto::PluginWebApp {
    match client.ok(get_web_app(plugin_id)).await {
        Reply::PluginWebApp(app) => app,
        other => panic!("not a web app: {other:?}"),
    }
}

async fn approved(client: &mut TestClient, plugin_id: &str) -> Vec<String> {
    web_app(client, plugin_id).await.domains
}

/// The review's grants as `(domain, granted)`.
fn grants(plugin: &proto::Plugin) -> Vec<(String, bool)> {
    plugin
        .web_domains
        .iter()
        .map(|grant| (grant.domain.clone(), grant.granted))
        .collect()
}

fn pair(domain: &str, granted: bool) -> (String, bool) {
    (domain.to_owned(), granted)
}

/// A server with its owner, and an admin session (seed 1) listing the
/// plugin channels feature.
async fn admin() -> (TestServer, TestClient, TestClient, String) {
    let server = TestServer::start().await;
    let (owner, _) = owner(&server).await;
    let (admin, ready) = session(&server, 1, None, &[FEATURE]).await;
    let token = media_token(&ready);
    (server, owner, admin, token)
}

/// A member (seed `seed`) without MANAGE_PLUGINS, listing the feature.
async fn member(server: &TestServer, admin: &mut TestClient, seed: u8) -> TestClient {
    let code = invite(admin, None).await;
    session(server, seed, Some(&code), &[FEATURE]).await.0
}

/// A `desk` channel of plugin `id`.
async fn desk(admin: &mut TestClient, id: &str) -> i64 {
    match admin
        .ok(Kind::CreateChannel(proto::CreateChannel {
            kind: proto::ChannelKind::Plugin as i32,
            name: "Desk".to_owned(),
            plugin_id: Some(id.to_owned()),
            type_key: Some("desk".to_owned()),
            ..Default::default()
        }))
        .await
    {
        Reply::Channel(channel) => channel.id,
        other => panic!("not a channel: {other:?}"),
    }
}

async fn open_view(client: &mut TestClient, channel_id: i64) -> proto::ViewOpened {
    let kind = Kind::OpenView(proto::OpenView {
        place: Some(proto::ViewPlace {
            kind: Some(proto::view_place::Kind::ChannelId(channel_id)),
        }),
        platform: "desktop".to_owned(),
    });
    match client.ok(kind).await {
        Reply::ViewOpened(opened) => opened,
        other => panic!("not opened: {other:?}"),
    }
}

// Fails if an update grants a new website without the admin, or the
// review doesn't list it as new and unapproved.
#[tokio::test]
async fn a_new_domain_waits_for_the_admin() {
    let (server, _owner, mut admin, token) = admin().await;
    let first = review(&server, &token, web_plugin("desk", "1.0.0", &["a.com"])).await;
    // A first install's websites start approved, as its permissions do.
    assert_eq!(
        grants(first.plugin.as_ref().unwrap()),
        [pair("a.com", true)]
    );
    assert!(first.new_web_domains.is_empty());
    admin.ok(confirm_domains(&first, &["a.com"])).await;
    wait_for_log(&mut admin, "desk", "started").await;
    assert_eq!(approved(&mut admin, "desk").await, ["a.com"]);

    let update = review(
        &server,
        &token,
        web_plugin("desk", "1.1.0", &["a.com", "b.com"]),
    )
    .await;
    assert_eq!(update.new_web_domains, ["b.com"]);
    assert_eq!(
        grants(update.plugin.as_ref().unwrap()),
        [pair("a.com", true), pair("b.com", false)]
    );
    assert_eq!(approved(&mut admin, "desk").await, ["a.com"]);

    let plugin = match admin
        .ok(confirm_domains(&update, &["a.com", "b.com"]))
        .await
    {
        Reply::Plugin(plugin) => plugin,
        other => panic!("not updated: {other:?}"),
    };
    assert_eq!(grants(&plugin), [pair("a.com", true), pair("b.com", true)]);
    assert_eq!(approved(&mut admin, "desk").await, ["a.com", "b.com"]);
}

// Fails if confirming approves every website rather than the ticked ones.
#[tokio::test]
async fn an_unticked_domain_is_not_approved() {
    let (server, _owner, mut admin, token) = admin().await;
    let plugin = install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com", "b.com"]),
        &["a.com"],
    )
    .await;
    assert_eq!(grants(&plugin), [pair("a.com", true), pair("b.com", false)]);
    assert_eq!(approved(&mut admin, "desk").await, ["a.com"]);

    // A website the plugin doesn't list can't be approved.
    let next = review(&server, &token, web_plugin("desk", "1.0.1", &["a.com"])).await;
    let error = admin.error(confirm_domains(&next, &["evil.com"])).await;
    assert_eq!(error.code, ErrorCode::InvalidArgument as i32);
    assert_eq!(error.message, "evil.com isn't a website of this plugin");
}

// Fails if a website an update drops keeps its approval: listed again
// later, it would come back approved without the admin.
#[tokio::test]
async fn removed_domains_lose_their_approval() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com", "b.com"]),
        &["a.com", "b.com"],
    )
    .await;
    let dropped = review(&server, &token, web_plugin("desk", "1.1.0", &["a.com"])).await;
    admin.ok(confirm_domains(&dropped, &["a.com"])).await;
    wait_for_log(&mut admin, "desk", "started").await;
    assert_eq!(approved(&mut admin, "desk").await, ["a.com"]);

    let back = review(
        &server,
        &token,
        web_plugin("desk", "1.2.0", &["a.com", "b.com"]),
    )
    .await;
    assert_eq!(back.new_web_domains, ["b.com"]);
    assert_eq!(
        grants(back.plugin.as_ref().unwrap()),
        [pair("a.com", true), pair("b.com", false)]
    );
}

// Fails if a dev push with a website the installed version didn't list
// installs without a review.
#[tokio::test]
async fn a_dev_push_with_a_new_domain_waits_for_review() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com"]),
        &["a.com"],
    )
    .await;
    let secret = match admin
        .ok(Kind::CreatePluginDevToken(proto::CreatePluginDevToken {
            plugin_id: "desk".to_owned(),
            days: 0,
        }))
        .await
    {
        Reply::CreatedPluginDevToken(created) => created.secret,
        other => panic!("no token: {other:?}"),
    };

    // The same websites: installed at once.
    let (status, reply) = push(&server, &secret, &web_plugin("desk", "1.0.1", &["a.com"])).await;
    assert_eq!(status, 200, "{reply:?}");
    assert!(matches!(reply, Reply::Plugin(_)), "{reply:?}");

    let (status, reply) = push(
        &server,
        &secret,
        &web_plugin("desk", "1.0.2", &["a.com", "b.com"]),
    )
    .await;
    assert_eq!(status, 202, "{reply:?}");
    let Reply::PluginReview(waiting) = reply else {
        panic!("{reply:?}")
    };
    assert_eq!(waiting.new_web_domains, ["b.com"]);
    assert_eq!(approved(&mut admin, "desk").await, ["a.com"]);
}

/// `PUT /plugins/dev/desk`, waiting out the push rate.
async fn push(server: &TestServer, secret: &str, zip: &[u8]) -> (u16, Reply) {
    loop {
        let (status, body) = server
            .send_http(
                "PUT",
                "/plugins/dev/desk",
                &[("Authorization", &format!("Bearer {secret}"))],
                zip,
            )
            .await;
        if status != 429 {
            return (status, decode_response(&body));
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
}

// Fails if a stopped plugin, or one never installed, answers a web app.
#[tokio::test]
async fn a_stopped_plugin_has_no_web_app() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com"]),
        &["a.com"],
    )
    .await;
    assert_eq!(approved(&mut admin, "desk").await, ["a.com"]);
    admin
        .ok(Kind::SetPluginRunning(proto::SetPluginRunning {
            plugin_id: "desk".to_owned(),
            running: false,
        }))
        .await;
    let error = admin.error(get_web_app("desk")).await;
    assert_eq!(error.code, ErrorCode::NotFound as i32);
    let error = admin.error(get_web_app("nowhere")).await;
    assert_eq!(error.code, ErrorCode::NotFound as i32);
}

// Fails if `dev` is set for a member who doesn't see errors, for a plugin
// that isn't a dev push, or not for an admin's view of a dev push.
#[tokio::test]
async fn dev_tools_only_for_those_who_see_errors() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &[]),
        &[],
    )
    .await;
    let channel = desk(&mut admin, "desk").await;
    let mut member = member(&server, &mut admin, 2).await;
    let signed = open_view(&mut admin, channel).await;
    assert!(signed.show_errors);
    assert!(!signed.dev, "an uploaded plugin isn't a dev push");

    let secret = match admin
        .ok(Kind::CreatePluginDevToken(proto::CreatePluginDevToken {
            plugin_id: "desk".to_owned(),
            days: 0,
        }))
        .await
    {
        Reply::CreatedPluginDevToken(created) => created.secret,
        other => panic!("no token: {other:?}"),
    };
    let (status, reply) = push(&server, &secret, &web_plugin("desk", "1.0.1", &[])).await;
    assert_eq!(status, 200, "{reply:?}");
    wait_for_log(&mut admin, "desk", "started").await;

    let opened = open_view(&mut admin, channel).await;
    assert!(opened.show_errors);
    assert!(opened.dev);
    let opened = open_view(&mut member, channel).await;
    assert!(!opened.show_errors);
    assert!(!opened.dev);
}

// Fails if asking for a web app needs MANAGE_PLUGINS, or the answer leaves
// out what the app shows in its popup.
#[tokio::test]
async fn any_member_may_ask_for_a_web_app() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com", "*.cdn.example.com"]),
        &["a.com", "*.cdn.example.com"],
    )
    .await;
    let mut member = member(&server, &mut admin, 2).await;
    let app = web_app(&mut member, "desk").await;
    assert_eq!(app.plugin_id, "desk");
    assert_eq!(app.name, "Web plugin");
    assert_eq!(app.author, "Tester");
    assert_eq!(app.api, 2);
    assert_eq!(app.entry, "web/index.html");
    assert_eq!(app.domains, ["a.com", "*.cdn.example.com"]);
    assert!(!app.verified);
    assert_eq!(app.icon_hash, "");

    // A plugin without `web` has no entry.
    let bot = package(&[
        (
            "manifest.lua",
            &manifest_with("bot", "1.0.0", &[], "").replace("api = 1", "api = 2"),
        ),
        (
            "server/main.luau",
            SERVER
                .replace(
                    "ui.register_channel_type(\"desk\", { name = \"Desk\" })",
                    "",
                )
                .as_str(),
        ),
    ]);
    install(&server, &mut admin, &token, bot, &[]).await;
    wait_for_log(&mut admin, "bot", "started").await;
    let app = web_app(&mut member, "bot").await;
    assert_eq!(app.api, 2);
    assert_eq!(app.entry, "");
    assert!(app.domains.is_empty());
}

// Fails if an api 2 plugin's views list client/ files instead of web/, or
// its web/ files can't be fetched.
#[tokio::test]
async fn web_files_are_served_and_client_files_are_not() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com", "b.com"]),
        &["b.com"],
    )
    .await;
    let channel = desk(&mut admin, "desk").await;
    let opened = open_view(&mut admin, channel).await;
    assert_eq!(opened.api, 2);
    assert_eq!(opened.entry, "web/index.html");
    assert_eq!(opened.web_domains, ["b.com"]);
    let paths: Vec<&str> = opened.files.iter().map(|file| file.path.as_str()).collect();
    assert_eq!(paths, ["assets/logo.png", "web/app.js", "web/index.html"]);

    let hash = hex::encode(Sha256::digest(PAGE.as_bytes()));
    let (status, headers, body) = server
        .send_http_full(
            "GET",
            &format!("/plugins/desk/assets/web/index.html?v={hash}"),
            &[("Authorization", &format!("Bearer {token}"))],
            b"",
        )
        .await;
    assert_eq!(status, 200);
    assert_eq!(body, PAGE.as_bytes());
    // Never a page on the server's own origin: the core types it.
    let header = |name: &str| {
        headers
            .iter()
            .find(|(key, _)| key == name)
            .map(|(_, value)| value.as_str())
    };
    assert_eq!(header("content-type"), Some("application/octet-stream"));
    assert_eq!(header("x-content-type-options"), Some("nosniff"));
}

// Fails if an api 1 plugin's views lose their client files.
#[tokio::test]
async fn an_api_1_plugin_still_serves_its_client_files() {
    let (server, _owner, mut admin, token) = admin().await;
    let client = "return { init = function() return {} end }";
    let zip = package(&[
        (
            "manifest.lua",
            &manifest_with(
                "old",
                "1.0.0",
                &["create_channel_types"],
                "client = \"client/main.luau\",",
            ),
        ),
        ("server/main.luau", SERVER),
        ("client/main.luau", client),
    ]);
    install(&server, &mut admin, &token, zip, &["create_channel_types"]).await;
    wait_for_log(&mut admin, "old", "started").await;
    let channel = desk(&mut admin, "old").await;
    let opened = open_view(&mut admin, channel).await;
    assert_eq!(opened.api, 1);
    assert_eq!(opened.entry, "client/main.luau");
    assert!(opened.web_domains.is_empty());
    let paths: Vec<&str> = opened.files.iter().map(|file| file.path.as_str()).collect();
    assert_eq!(paths, ["client/main.luau"]);
    let app = web_app(&mut admin, "old").await;
    assert_eq!((app.api, app.entry.as_str()), (1, ""));

    let (status, body) = server
        .send_http(
            "GET",
            "/plugins/old/assets/client/main.luau",
            &[("Authorization", &format!("Bearer {token}"))],
            b"",
        )
        .await;
    assert_eq!(status, 200);
    assert_eq!(body, client.as_bytes());
}

// Fails if SetPluginWebDomains needs no MANAGE_PLUGINS, approves a website
// the plugin doesn't list, or doesn't reach the next view.
#[tokio::test]
async fn an_admin_approves_a_domain_later() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("desk", "1.0.0", &["a.com", "b.com"]),
        &[],
    )
    .await;
    let channel = desk(&mut admin, "desk").await;
    assert!(approved(&mut admin, "desk").await.is_empty());
    let set = |granted: &[&str]| {
        Kind::SetPluginWebDomains(proto::SetPluginWebDomains {
            plugin_id: "desk".to_owned(),
            granted: granted.iter().map(|domain| (*domain).to_owned()).collect(),
        })
    };

    let mut member = member(&server, &mut admin, 2).await;
    let error = member.error(set(&["a.com"])).await;
    assert_eq!(error.code, ErrorCode::Forbidden as i32);
    assert!(approved(&mut admin, "desk").await.is_empty());

    let error = admin.error(set(&["evil.com"])).await;
    assert_eq!(error.code, ErrorCode::InvalidArgument as i32);

    let plugin = match admin.ok(set(&["b.com"])).await {
        Reply::Plugin(plugin) => plugin,
        other => panic!("not a plugin: {other:?}"),
    };
    assert_eq!(grants(&plugin), [pair("a.com", false), pair("b.com", true)]);
    assert_eq!(approved(&mut member, "desk").await, ["b.com"]);
    assert_eq!(open_view(&mut member, channel).await.web_domains, ["b.com"]);

    // Withdrawn, it's gone from the next view.
    admin.ok(set(&[])).await;
    assert!(approved(&mut member, "desk").await.is_empty());
    assert!(open_view(&mut member, channel).await.web_domains.is_empty());
}

// Fails if one plugin's approval of a website covers another's.
#[tokio::test]
async fn the_review_lists_domains_per_plugin() {
    let (server, _owner, mut admin, token) = admin().await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("first", "1.0.0", &["x.com"]),
        &["x.com"],
    )
    .await;
    install_web(
        &server,
        &mut admin,
        &token,
        web_plugin("second", "1.0.0", &["x.com"]),
        &[],
    )
    .await;
    assert_eq!(approved(&mut admin, "first").await, ["x.com"]);
    assert!(approved(&mut admin, "second").await.is_empty());

    let update = review(&server, &token, web_plugin("second", "1.1.0", &["x.com"])).await;
    assert!(update.new_web_domains.is_empty());
    assert_eq!(
        grants(update.plugin.as_ref().unwrap()),
        [pair("x.com", false)]
    );
}
