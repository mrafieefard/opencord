//! Replies, reactions and pins.

mod common;

use common::{TestClient, TestServer, channel_id, invite, join, owner, self_id};
use opencord_proto::v1 as proto;
use proto::event::Kind as Event;
use proto::request::Kind as Request;
use proto::response::Result as Response;

struct Pair {
    _server: TestServer,
    owner: TestClient,
    owner_id: i64,
    member: TestClient,
    member_id: i64,
    general: i64,
}

async fn pair() -> Pair {
    let server = TestServer::start().await;
    let (mut owner, owner_ready) = owner(&server).await;
    let code = invite(&mut owner, None).await;
    let (member, member_ready) = join(&server, 2, &code).await;
    Pair {
        general: channel_id(&owner_ready, "general"),
        owner_id: self_id(&owner_ready),
        member_id: self_id(&member_ready),
        _server: server,
        owner,
        member,
    }
}

fn send(channel_id: i64, content: &str, reply_to_id: Option<i64>) -> Request {
    Request::SendMessage(proto::SendMessage {
        channel_id,
        content: content.to_owned(),
        nonce: String::new(),
        attachment_ids: Vec::new(),
        reply_to_id,
    })
}

fn react(message_id: i64, emoji: &str) -> Request {
    Request::ToggleReaction(proto::ToggleReaction {
        message_id,
        emoji: emoji.to_owned(),
    })
}

fn pin(message_id: i64, pinned: bool) -> Request {
    Request::PinMessage(proto::PinMessage { message_id, pinned })
}

fn message(result: Response) -> proto::Message {
    match result {
        Response::Message(message) => message,
        other => panic!("expected a message, got {other:?}"),
    }
}

fn messages(result: Response) -> Vec<proto::Message> {
    match result {
        Response::Messages(list) => list.messages,
        other => panic!("expected messages, got {other:?}"),
    }
}

fn code(error: &proto::Error) -> proto::ErrorCode {
    proto::ErrorCode::try_from(error.code).unwrap()
}

fn history(channel_id: i64) -> Request {
    Request::FetchMessages(proto::FetchMessages {
        channel_id,
        before: None,
        limit: 0,
    })
}

#[tokio::test]
async fn a_reply_names_its_message_and_survives_history() {
    let Pair {
        mut owner,
        mut member,
        general,
        ..
    } = pair().await;
    let first = message(owner.ok(send(general, "question", None)).await);

    let reply = message(member.ok(send(general, "answer", Some(first.id))).await);
    let seen = messages(owner.ok(history(general)).await);

    assert_eq!(reply.reply_to_id, Some(first.id));
    let stored = seen.iter().find(|m| m.id == reply.id).unwrap();
    assert_eq!(stored.reply_to_id, Some(first.id));
}

#[tokio::test]
async fn a_reply_needs_a_live_message_in_the_same_channel() {
    let Pair {
        mut owner, general, ..
    } = pair().await;
    let other = match owner
        .ok(Request::CreateChannel(proto::CreateChannel {
            kind: proto::ChannelKind::Text as i32,
            name: "other".to_owned(),
            topic: None,
            parent_id: None,
            plugin_id: None,
            type_key: None,
        }))
        .await
    {
        Response::Channel(channel) => channel.id,
        other => panic!("expected a channel, got {other:?}"),
    };
    let elsewhere = message(owner.ok(send(other, "there", None)).await);
    let gone = message(owner.ok(send(general, "gone", None)).await);
    owner
        .ok(Request::DeleteMessage(proto::DeleteMessage {
            message_id: gone.id,
        }))
        .await;

    let wrong_channel = owner.error(send(general, "x", Some(elsewhere.id))).await;
    let deleted = owner.error(send(general, "x", Some(gone.id))).await;
    let unknown = owner.error(send(general, "x", Some(1))).await;

    for error in [wrong_channel, deleted, unknown] {
        assert_eq!(code(&error), proto::ErrorCode::InvalidArgument);
    }
}

#[tokio::test]
async fn reactions_toggle_and_reach_the_channel_with_the_full_list() {
    let Pair {
        mut owner,
        mut member,
        general,
        owner_id,
        member_id,
        ..
    } = pair().await;
    let sent = message(owner.ok(send(general, "hi", None)).await);

    owner.ok(react(sent.id, "👍")).await;
    member.ok(react(sent.id, "👍")).await;
    member.ok(react(sent.id, "🎉")).await;
    let both = member
        .wait_for(|event| match event {
            Event::MessageReactions(r) if r.reactions.len() == 2 => Some(r.clone()),
            _ => None,
        })
        .await;
    owner.ok(react(sent.id, "👍")).await;
    let stored = messages(owner.ok(history(general)).await);

    assert_eq!(both.message_id, sent.id);
    assert_eq!(both.reactions[0].emoji, "👍");
    assert_eq!(both.reactions[0].user_ids, [owner_id, member_id]);
    assert_eq!(both.reactions[1].user_ids, [member_id]);
    // The owner took theirs back.
    let after = &stored[0].reactions;
    assert_eq!(after[0].emoji, "👍");
    assert_eq!(after[0].user_ids, [member_id]);
}

#[tokio::test]
async fn a_reaction_must_be_one_emoji_and_a_message_holds_twenty() {
    let Pair {
        mut owner, general, ..
    } = pair().await;
    let sent = message(owner.ok(send(general, "hi", None)).await);

    let text = owner.error(react(sent.id, "hello")).await;
    let none = owner.error(react(sent.id, "")).await;
    let unknown = owner.error(react(1, "👍")).await;
    let faces = [
        "😀", "😃", "😄", "😁", "😆", "😅", "😂", "🤣", "😊", "😇", "🙂", "🙃", "😉", "😌", "😍",
        "🥰", "😘", "😗", "😙", "😚",
    ];
    for face in faces {
        owner.ok(react(sent.id, face)).await;
    }
    let full = owner.error(react(sent.id, "🤩")).await;

    assert_eq!(code(&text), proto::ErrorCode::InvalidArgument);
    assert_eq!(code(&none), proto::ErrorCode::InvalidArgument);
    assert_eq!(code(&unknown), proto::ErrorCode::NotFound);
    assert_eq!(code(&full), proto::ErrorCode::InvalidArgument);
}

#[tokio::test]
async fn pinning_needs_manage_messages_and_leaves_a_notice() {
    let Pair {
        mut owner,
        mut member,
        general,
        owner_id,
        ..
    } = pair().await;
    let sent = message(member.ok(send(general, "keep this", None)).await);

    let refused = member.error(pin(sent.id, true)).await;
    owner.ok(pin(sent.id, true)).await;
    let notice = member
        .wait_for(|event| match event {
            Event::MessageCreate(c) => c
                .message
                .clone()
                .filter(|m| m.system == proto::SystemKind::Pinned as i32),
            _ => None,
        })
        .await;
    let pins = messages(
        owner
            .ok(Request::FetchPins(proto::FetchPins {
                channel_id: general,
            }))
            .await,
    );
    let all = messages(member.ok(history(general)).await);

    assert_eq!(code(&refused), proto::ErrorCode::Forbidden);
    assert_eq!(notice.author_id, owner_id);
    assert_eq!(notice.reply_to_id, Some(sent.id));
    assert_eq!(pins.len(), 1);
    assert!(pins[0].pinned);
    assert!(all.iter().any(|m| m.id == notice.id && m.system != 0));
    assert!(all.iter().find(|m| m.id == sent.id).unwrap().pinned);
}

#[tokio::test]
async fn unpinning_leaves_no_notice_and_pinning_twice_is_a_no_op() {
    let Pair {
        mut owner, general, ..
    } = pair().await;
    let sent = message(owner.ok(send(general, "x", None)).await);

    owner.ok(pin(sent.id, true)).await;
    owner.ok(pin(sent.id, true)).await;
    owner.ok(pin(sent.id, false)).await;
    let pins = messages(
        owner
            .ok(Request::FetchPins(proto::FetchPins {
                channel_id: general,
            }))
            .await,
    );
    let all = messages(owner.ok(history(general)).await);

    assert!(pins.is_empty());
    assert_eq!(all.iter().filter(|m| m.system != 0).count(), 1);
}

#[tokio::test]
async fn notices_cannot_be_edited_reacted_to_or_pinned() {
    let Pair {
        mut owner, general, ..
    } = pair().await;
    let sent = message(owner.ok(send(general, "x", None)).await);
    owner.ok(pin(sent.id, true)).await;
    let notice = messages(owner.ok(history(general)).await)
        .into_iter()
        .find(|m| m.system != 0)
        .unwrap();

    let edit = owner
        .error(Request::EditMessage(proto::EditMessage {
            message_id: notice.id,
            content: "x".to_owned(),
        }))
        .await;
    let reaction = owner.error(react(notice.id, "👍")).await;
    let pinned = owner.error(pin(notice.id, true)).await;

    assert_eq!(code(&edit), proto::ErrorCode::Forbidden);
    assert_eq!(code(&reaction), proto::ErrorCode::NotFound);
    assert_eq!(code(&pinned), proto::ErrorCode::NotFound);
}

#[tokio::test]
async fn a_channel_keeps_at_most_fifty_pins() {
    let Pair {
        mut owner, general, ..
    } = pair().await;
    let mut ids = Vec::new();
    for n in 0..51 {
        ids.push(message(owner.ok_paced(send(general, &format!("m{n}"), None)).await).id);
    }
    for id in &ids[..50] {
        owner.ok_paced(pin(*id, true)).await;
    }

    let over = owner.error_paced(pin(ids[50], true)).await;

    assert_eq!(code(&over), proto::ErrorCode::InvalidArgument);
}
