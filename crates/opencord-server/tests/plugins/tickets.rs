// SPDX-License-Identifier: MPL-2.0

//! End-to-end tests for the ticket system example plugin (plan M2 Task 26).

use std::path::Path;
use std::time::Duration;

use opencord_plugins::package::Package;
use opencord_proto::v1 as proto;
use proto::event::Kind as Event;
use proto::request::Kind;
use proto::response::Result as Reply;

use crate::common::{TestClient, TestServer, channel_id, invite, media_token, owner, self_id};
use crate::support::{install_with_config, session, wait_for_log};

const FEATURE: &str = "plugin_channels";

fn open(channel_id: i64) -> Kind {
    Kind::OpenView(proto::OpenView {
        place: Some(proto::ViewPlace {
            kind: Some(proto::view_place::Kind::ChannelId(channel_id)),
        }),
        platform: "desktop".to_owned(),
    })
}

async fn open_view(client: &mut TestClient, channel_id: i64) -> proto::ViewOpened {
    match client.ok(open(channel_id)).await {
        Reply::ViewOpened(opened) => opened,
        other => panic!("not opened: {other:?}"),
    }
}

fn send(view_id: i64, name: &str, data_json: &str) -> Kind {
    Kind::SendViewEvent(proto::SendViewEvent {
        view_id,
        name: name.to_owned(),
        data_json: data_json.to_owned(),
    })
}

async fn within<T>(client: &mut TestClient, pick: impl FnMut(&Event) -> Option<T>) -> T {
    tokio::time::timeout(Duration::from_secs(5), client.wait_for(pick))
        .await
        .expect("the event never came")
}

async fn message(client: &mut TestClient, name: &str) -> proto::ViewMessage {
    within(client, |event| match event {
        Event::ViewClosed(closed) => panic!("the view closed: {closed:?}"),
        Event::ViewMessage(message) if message.name == name => Some(message.clone()),
        _ => None,
    })
    .await
}

// Fails if the ticket system plugin cannot be installed, if tickets channel cannot
// be opened, if support member does not receive ticket updates, if a regular member
// sees someone else's tickets, or if closing by a non-support member is not refused.
#[tokio::test]
async fn the_ticket_system_works_end_to_end() {
    let example_path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/plugins/tickets");
    let package = Package::from_dir(&example_path).expect("tickets folder packs");
    let zip = package.write_zip();

    let server = TestServer::start().await;
    let (mut owner_client, _) = owner(&server).await;
    let (mut admin, admin_ready) = session(&server, 1, None, &[FEATURE]).await;
    let _admin_id = self_id(&admin_ready);
    let general_id = channel_id(&admin_ready, "general");

    // 1. Create a "Support" role
    let support_role_id = match admin
        .ok(Kind::CreateRole(proto::CreateRole {
            name: "Support".to_owned(),
            ..Default::default()
        }))
        .await
    {
        Reply::Role(role) => role.id,
        other => panic!("not a role: {other:?}"),
    };

    // 2. Invite member 2 (support) and member 3 (regular)
    let code = invite(&mut admin, None).await;
    let (mut member2, member2_ready) = session(&server, 2, Some(&code), &[FEATURE]).await;
    let member2_id = self_id(&member2_ready);

    // Assign "Support" role to member 2
    admin
        .ok(Kind::AddMemberRole(proto::AddMemberRole {
            user_id: member2_id,
            role_id: support_role_id,
        }))
        .await;

    let (mut member3, member3_ready) = session(&server, 3, Some(&code), &[FEATURE]).await;
    let member3_id = self_id(&member3_ready);

    // 3. Install tickets plugin with config
    let plugin = install_with_config(
        &server,
        &mut admin,
        &media_token(&admin_ready),
        zip,
        &[
            "create_channel_types",
            "send_messages",
            "read_roles",
            "accept_uploads",
        ],
        vec![
            proto::PluginConfigValue {
                key: "support_role".to_owned(),
                value: support_role_id.to_string(),
                has_value: true,
            },
            proto::PluginConfigValue {
                key: "log_channel".to_owned(),
                value: general_id.to_string(),
                has_value: true,
            },
        ],
    )
    .await;

    wait_for_log(&mut admin, &plugin.id, "tickets plugin started").await;

    // 4. Create tickets channel
    let channel_id = match admin
        .ok(Kind::CreateChannel(proto::CreateChannel {
            kind: proto::ChannelKind::Plugin as i32,
            name: "support-desk".to_owned(),
            plugin_id: Some("tickets".to_owned()),
            type_key: Some("tickets".to_owned()),
            ..Default::default()
        }))
        .await
    {
        Reply::Channel(channel) => channel.id,
        other => panic!("not a channel: {other:?}"),
    };

    // 5. Open views as admin (member 1) and support member (member 2)
    let _view1 = open_view(&mut admin, channel_id).await;
    let view2 = open_view(&mut member2, channel_id).await;

    // The page learns who is viewing only from the script: a `hello` with
    // the viewer's id, name and roles.
    let hello: serde_json::Value =
        serde_json::from_str(&message(&mut member2, "hello").await.data_json)
            .expect("valid hello json");
    assert_eq!(hello["id"], member2_id.to_string());
    assert!(hello["name"].as_str().is_some_and(|name| !name.is_empty()));
    let roles = serde_json::to_string(&hello["roles"]).unwrap();
    assert!(
        roles.contains(&support_role_id.to_string()),
        "hello names the viewer's roles: {roles}"
    );

    // 6. Member 2 (support member) creates a ticket from view2
    // Change that must fail it: adding ui.send_role(config.get("support_role"), "ticket.created", ...)
    // in server/main.luau ticket.create causes member 2 to receive duplicate ticket.created.
    member2
        .ok(send(
            view2.view_id,
            "ticket.create",
            &serde_json::json!({
                "title": "Need assistance",
                "body": "Cannot access server dashboard",
                "priority": "high",
            })
            .to_string(),
        ))
        .await;

    // Support member author (member 2) gets ticket.created
    let msg2 = message(&mut member2, "ticket.created").await;
    let created2: serde_json::Value =
        serde_json::from_str(&msg2.data_json).expect("valid ticket.created json");
    let ticket = &created2["ticket"];
    assert_eq!(ticket["title"], "Need assistance");
    assert_eq!(ticket["body"], "Cannot access server dashboard");
    assert_eq!(ticket["author_id"], member2_id.to_string());
    assert_eq!(ticket["priority"], "high");
    assert_eq!(ticket["state"], "open");
    let ticket_id = ticket["id"]
        .as_i64()
        .or_else(|| ticket["id"].as_str().and_then(|s| s.parse().ok()))
        .expect("ticket id");

    // Member 2 receives ticket.created only once (even though they are author and hold the support role)
    let second_for_member2 = tokio::time::timeout(
        std::time::Duration::from_millis(100),
        message(&mut member2, "ticket.created"),
    )
    .await;
    assert!(
        second_for_member2.is_err(),
        "support member author must receive ticket.created only once"
    );

    // Admin (member 1, not holding support role and not author) receives no ticket.created
    let for_admin = tokio::time::timeout(
        std::time::Duration::from_millis(100),
        message(&mut admin, "ticket.created"),
    )
    .await;
    assert!(
        for_admin.is_err(),
        "admin without support role receives no ticket.created for another's ticket"
    );

    // log_channel receives "Ticket #{id} opened by {name}: {title}"
    let log_msg = owner_client
        .wait_for(|event| match event {
            Event::MessageCreate(create) => create
                .message
                .clone()
                .filter(|m| m.channel_id == general_id && m.content.starts_with("Ticket #")),
            _ => None,
        })
        .await;
    assert!(log_msg.content.contains("opened by"));
    assert!(log_msg.content.contains("Need assistance"));

    // 7. Member 3 (other member) opens view and lists tickets: does not see someone else's ticket
    let view3 = open_view(&mut member3, channel_id).await;
    member3.ok(send(view3.view_id, "ticket.list", "{}")).await;
    let msg3 = message(&mut member3, "ticket.list").await;
    let list3: serde_json::Value =
        serde_json::from_str(&msg3.data_json).expect("valid ticket.list json");
    // None is an empty list, not `{}`: the page loops over it.
    assert_eq!(
        list3["tickets"],
        serde_json::json!([]),
        "other member must not see someone else's ticket: {list3:?}"
    );

    // 7b. Member 3 (regular) creates a ticket: member 2 (support, not the
    // author, on another view) gets it; the admin (neither) doesn't.
    // Change that must fail it: `if is_support or (author_id …` →
    // `if (is_support and false) or (author_id …` in server/main.luau's
    // broadcast_ticket_event.
    member3
        .ok(send(
            view3.view_id,
            "ticket.create",
            &serde_json::json!({
                "title": "Printer on fire",
                "body": "Smoke from tray 2",
                "priority": "low",
            })
            .to_string(),
        ))
        .await;
    let own3 = message(&mut member3, "ticket.created").await;
    let own3: serde_json::Value =
        serde_json::from_str(&own3.data_json).expect("valid ticket.created json");
    assert_eq!(own3["ticket"]["author_id"], member3_id.to_string());
    let for_support = message(&mut member2, "ticket.created").await;
    let for_support: serde_json::Value =
        serde_json::from_str(&for_support.data_json).expect("valid ticket.created json");
    assert_eq!(for_support["ticket"]["id"], own3["ticket"]["id"]);
    assert_eq!(for_support["ticket"]["author_id"], member3_id.to_string());
    let third_party = tokio::time::timeout(
        std::time::Duration::from_millis(100),
        message(&mut admin, "ticket.created"),
    )
    .await;
    assert!(
        third_party.is_err(),
        "admin without support role receives no ticket.created for member 3's ticket"
    );

    // 7c. A ticket nobody answered has an empty list of replies, not `{}`.
    member3
        .ok(send(
            view3.view_id,
            "ticket.open",
            &serde_json::json!({ "id": own3["ticket"]["id"] }).to_string(),
        ))
        .await;
    let detail = message(&mut member3, "ticket.detail").await;
    let detail: serde_json::Value =
        serde_json::from_str(&detail.data_json).expect("valid ticket.detail json");
    assert_eq!(detail["replies"], serde_json::json!([]));

    // 8. Closing by a non-support member (member 3) is refused
    member3
        .ok(send(
            view3.view_id,
            "ticket.close",
            &serde_json::json!({ "id": ticket_id }).to_string(),
        ))
        .await;
    let err3 = message(&mut member3, "ticket.error").await;
    assert!(
        err3.data_json.contains("support"),
        "non-support member close must be refused"
    );

    // 9. Closing by support member (member 2) succeeds
    member2
        .ok(send(
            view2.view_id,
            "ticket.close",
            &serde_json::json!({ "id": ticket_id }).to_string(),
        ))
        .await;

    let closed2 = message(&mut member2, "ticket.closed").await;
    let closed2_json: serde_json::Value =
        serde_json::from_str(&closed2.data_json).expect("valid ticket.closed json");
    assert_eq!(closed2_json["ticket"]["id"], ticket_id);
    assert_eq!(closed2_json["ticket"]["state"], "closed");

    // Closer (member 2) receives ticket.closed only once
    let second_closed2 = tokio::time::timeout(
        std::time::Duration::from_millis(100),
        message(&mut member2, "ticket.closed"),
    )
    .await;
    assert!(
        second_closed2.is_err(),
        "closer support author must receive ticket.closed only once"
    );

    // Admin (not author, not support) does not receive ticket.closed
    let closed1 = tokio::time::timeout(
        std::time::Duration::from_millis(100),
        message(&mut admin, "ticket.closed"),
    )
    .await;
    assert!(
        closed1.is_err(),
        "non-support non-author receives no ticket.closed"
    );
}
