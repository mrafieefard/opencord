//! Voice over TCP (plan Task 5): the node's media WebSocket. One binary
//! message is one packet; to the SFU the socket is one more address of the
//! same peer. The TCP clients here drive their own str0m over the socket;
//! the UDP ones are opencord-media's transport.

use std::time::{Duration, Instant};

use futures_util::SinkExt;
use hmac::{Hmac, KeyInit, Mac};
use opencord_common::voice::close;
use opencord_media::transport::{AudioFrame, VoiceConnection, VoiceEvent};
use opencord_voice::node::NodeCommand;
use str0m::ice::{StunMessage, TransId};
use tokio::sync::mpsc::UnboundedReceiver;
use tokio_tungstenite::tungstenite::Message;

mod common;
use common::*;

const FRAME: Duration = Duration::from_millis(20);

/// A payload saying who sent it and its number.
fn payload(from: u8, index: u16, size: usize) -> Vec<u8> {
    let mut payload = vec![0xf8, from];
    payload.extend_from_slice(&index.to_be_bytes());
    payload.resize(size.max(4), 0xfe);
    payload
}

fn frame(index: u16, size: usize) -> AudioFrame {
    AudioFrame {
        payload: payload(0, index, size),
        position: u64::from(index) * 960,
        marker: index == 0,
        audio_level: -30,
        voice_activity: true,
    }
}

/// Audio from `user_id` a UDP client hears within `within`: when.
async fn udp_heard(
    events: &mut UnboundedReceiver<VoiceEvent>,
    user_id: i64,
    within: Duration,
) -> Vec<Instant> {
    let mut heard = Vec::new();
    let end = tokio::time::Instant::now() + within;
    while let Ok(Some(event)) = tokio::time::timeout_at(end, events.recv()).await {
        if let VoiceEvent::Audio(audio) = event
            && audio.user_id == user_id
        {
            heard.push(audio.arrived);
        }
    }
    heard
}

/// `count` frames, one every 20 ms, from the TCP client.
async fn tcp_talks(client: &TcpClient, count: u16) {
    let mut every = tokio::time::interval(FRAME);
    for index in 0..count {
        every.tick().await;
        client.talk(payload(1, index, 4));
    }
}

async fn udp_talks(connection: &VoiceConnection, count: u16) {
    let mut every = tokio::time::interval(FRAME);
    for index in 0..count {
        every.tick().await;
        connection.send_audio(frame(index, 4));
    }
}

/// A UDP client, then a TCP one that hears it; both connected.
async fn udp_and_tcp(
    node: &Node,
) -> (
    VoiceConnection,
    UnboundedReceiver<VoiceEvent>,
    TcpClient,
    u32,
) {
    let (udp, mut udp_events) = join(node, 2).await;
    let mut tcp = TcpClient::join(node, 1).await;
    tcp.connected().await;
    wait_for(&mut udp_events, |event| {
        matches!(event, VoiceEvent::ClientConnected { user_id: 1, .. })
    })
    .await;
    let udp_ssrc = tcp.ready.participants[0].audio_ssrc;
    (udp, udp_events, tcp, udp_ssrc)
}

/// Sound goes both ways between the TCP client and the UDP one.
async fn assert_both_ways(
    tcp: &mut TcpClient,
    udp: &VoiceConnection,
    udp_events: &mut UnboundedReceiver<VoiceEvent>,
    udp_ssrc: u32,
) {
    tcp_talks(tcp, 10).await;
    let udp_heard = udp_heard(udp_events, 1, Duration::from_millis(300)).await;
    udp_talks(udp, 10).await;
    let (tcp_heard, closed) = tcp.heard(Duration::from_millis(300)).await;

    assert!(udp_heard.len() >= 9, "UDP heard {} of 10", udp_heard.len());
    let from_udp = tcp_heard
        .iter()
        .filter(|(ssrc, ..)| *ssrc == udp_ssrc)
        .count();
    assert!(from_udp >= 9, "TCP heard {from_udp} of 10");
    assert!(!closed, "the media socket closed");
}

#[tokio::test]
async fn a_call_connects_over_the_media_socket_alone() {
    let node = node().await;
    let (udp, mut udp_events, mut tcp, udp_ssrc) = udp_and_tcp(&node).await;

    assert_both_ways(&mut tcp, &udp, &mut udp_events, udp_ssrc).await;
}

#[tokio::test]
async fn a_wrong_secret_and_an_unknown_session_look_the_same() {
    let node = node().await;
    let (udp, mut udp_events, mut tcp, udp_ssrc) = udp_and_tcp(&node).await;
    let mut wrong_secret = tcp.ready.media_secret.clone();
    wrong_secret[0] ^= 1;

    let mut wrong = open_media(&node, &tcp.ready.voice_session_id, &wrong_secret, None).await;
    let mut unknown = open_media(
        &node,
        "00112233445566778899aabbccddeeff",
        &tcp.ready.media_secret,
        None,
    )
    .await;

    assert_eq!(close_code(&mut wrong).await, Some(close::SESSION_INVALID));
    assert_eq!(close_code(&mut unknown).await, Some(close::SESSION_INVALID));
    assert_both_ways(&mut tcp, &udp, &mut udp_events, udp_ssrc).await;
}

/// Not a `MediaHello`, text, or too big: the socket is closed.
#[tokio::test]
async fn a_media_socket_starts_with_a_hello() {
    let node = node().await;
    let (ready, _gateway) = ready_of(&node, 1).await;
    let open = || async {
        let (socket, _) = tokio_tungstenite::connect_async(node.media.as_str())
            .await
            .unwrap();
        socket
    };

    let mut text = open().await;
    text.send(Message::text("hello")).await.unwrap();
    let mut garbage = open().await;
    garbage
        .send(Message::Binary(vec![0xff; 8].into()))
        .await
        .unwrap();
    let mut too_big = open().await;
    let mut hello = media_hello(&ready.voice_session_id, &ready.media_secret);
    hello.resize(opencord_common::voice::MAX_MEDIA_PACKET + 1, 0);
    too_big.send(Message::Binary(hello.into())).await.unwrap();

    assert_eq!(close_code(&mut text).await, Some(close::INVALID_FRAME));
    assert_eq!(close_code(&mut garbage).await, Some(close::INVALID_FRAME));
    assert_eq!(close_code(&mut too_big).await, Some(close::INVALID_FRAME));
}

#[tokio::test]
async fn a_newer_media_socket_replaces_the_older() {
    let node = node().await;
    let (udp, mut udp_events, mut tcp, udp_ssrc) = udp_and_tcp(&node).await;

    let newer = tcp.open_media(&node).await;
    let closed = tcp
        .next_event(|event| matches!(event, MediaEvent::Closed(_)))
        .await;
    tcp.switch(newer);

    assert!(
        matches!(closed, MediaEvent::Closed(Some(close::SESSION_REPLACED))),
        "{closed:?}"
    );
    // The node follows the new socket at the client's next check.
    let back = tokio::time::timeout(WAIT, async {
        loop {
            udp_talks(&udp, 5).await;
            let (heard, _) = tcp.heard(Duration::from_millis(100)).await;
            if heard.iter().any(|(ssrc, ..)| *ssrc == udp_ssrc) {
                return;
            }
        }
    })
    .await;
    assert!(back.is_ok(), "nothing came over the newer socket");
    assert_both_ways(&mut tcp, &udp, &mut udp_events, udp_ssrc).await;
}

#[tokio::test]
async fn the_media_socket_survives_a_gateway_resume() {
    let node = node().await;
    let (udp, mut udp_events, mut tcp, udp_ssrc) = udp_and_tcp(&node).await;

    tcp.drop_gateway();
    tcp_talks(&tcp, 20).await;
    let heard_meanwhile = udp_heard(&mut udp_events, 1, Duration::from_millis(300)).await;
    tcp.resume(&node).await;

    assert!(
        heard_meanwhile.len() >= 18,
        "UDP heard {} of 20 while the gateway was down",
        heard_meanwhile.len()
    );
    assert_both_ways(&mut tcp, &udp, &mut udp_events, udp_ssrc).await;
    // The secret from the first Ready still opens a media socket.
    let mut newer = tcp.open_media(&node).await;
    let closed = tcp
        .next_event(|event| matches!(event, MediaEvent::Closed(_)))
        .await;
    assert!(
        matches!(closed, MediaEvent::Closed(Some(close::SESSION_REPLACED))),
        "{closed:?}"
    );
    assert!(stays_open(&mut newer, Duration::from_millis(500)).await);
}

#[tokio::test]
async fn leaving_closes_the_media_socket() {
    let node = node().await;
    let mut alice = TcpClient::join(&node, 1).await;
    let mut bob = TcpClient::join(&node, 2).await;
    alice.connected().await;
    bob.connected().await;

    node.node.send(NodeCommand::Disconnect {
        user_id: 1,
        channel_id: CHANNEL,
    });
    let left = alice
        .next_event(|event| matches!(event, MediaEvent::Closed(_)))
        .await;
    node.node.shutdown();
    let stopped = bob
        .next_event(|event| matches!(event, MediaEvent::Closed(_)))
        .await;

    assert!(
        matches!(left, MediaEvent::Closed(Some(close::SESSION_INVALID))),
        "{left:?}"
    );
    assert!(
        matches!(stopped, MediaEvent::Closed(Some(close::NODE_SHUTDOWN))),
        "{stopped:?}"
    );
}

fn hmac_sha1(key: &[u8], parts: &[&[u8]]) -> [u8; 20] {
    let mut mac = Hmac::<sha1::Sha1>::new_from_slice(key).unwrap();
    for part in parts {
        mac.update(part);
    }
    mac.finalize().into_bytes().into()
}

/// A packet on A's socket built with B's ICE credentials (signed, and
/// choosing that path) goes to A's peer, which refuses it; B's peer never
/// sees it, so nothing answers it.
#[tokio::test]
async fn one_sessions_socket_cannot_speak_for_another() {
    let node = node().await;
    let mut bob = TcpClient::join(&node, 2).await;
    bob.connected().await;
    let (alice, _alice_gateway) = ready_of(&node, 1).await;
    let mut alice_media =
        open_media(&node, &alice.voice_session_id, &alice.media_secret, None).await;

    let trans_id = TransId::new();
    let username = format!("{}:{}", bob.ready.ice_ufrag, bob.ice_ufrag);
    let request = StunMessage::binding_request(&username, trans_id, true, 7, 1 << 24, true);
    let mut forged = vec![0; 512];
    let size = request
        .to_bytes(Some(bob.ready.ice_pwd.as_bytes()), &mut forged, hmac_sha1)
        .unwrap();
    forged.truncate(size);
    alice_media
        .send(Message::Binary(forged.into()))
        .await
        .unwrap();
    // What A's socket gets within 1 s: an answer, its end, or nothing.
    let outcome = tokio::time::timeout(Duration::from_secs(1), async {
        use futures_util::StreamExt;
        loop {
            match alice_media.next().await {
                Some(Ok(Message::Binary(data)))
                    if StunMessage::parse(&data)
                        .is_ok_and(|answer| answer.trans_id() == trans_id) =>
                {
                    return "answered";
                }
                Some(Ok(Message::Close(_)) | Err(_)) | None => return "closed",
                Some(Ok(_)) => {}
            }
        }
    })
    .await;

    assert_ne!(
        outcome,
        Ok("answered"),
        "B's peer answered a packet from A's socket"
    );
    assert!(outcome.is_err(), "A's socket closed: {outcome:?}");
}

/// A TCP client that stops reading fills its own queue at the node; the
/// node's loop never waits for it, so two people on UDP in the same
/// channel hear each other without a gap.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_reader_that_stops_reading_slows_nobody() {
    if std::env::var_os("OPENCORD_SHARED_RUNNER").is_some() {
        eprintln!("skipped: needs a machine of its own, not a shared runner");
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let (alice, mut alice_events) = join(&node, 1).await;
    let (bob, mut bob_events) = join(&node, 2).await;
    // A small receive buffer, so what the node sends it backs up at once.
    let mut slow = TcpClient::join_with(&node, 3, Some(4096)).await;
    slow.connected().await;
    wait_for(&mut alice_events, |event| {
        matches!(event, VoiceEvent::ClientConnected { user_id: 2, .. })
    })
    .await;

    slow.pause_reading(Duration::from_secs(5));
    let started = Instant::now();
    // 6 s of both talking, 400 bytes a frame: 40 kB/s towards the slow one.
    let frames = 300;
    let talking = tokio::spawn(async move {
        let mut every = tokio::time::interval(FRAME);
        for index in 0..frames {
            every.tick().await;
            alice.send_audio(frame(index, 400));
            bob.send_audio(frame(index, 400));
        }
        (alice, bob)
    });
    let listening = tokio::spawn(async move {
        let heard = udp_heard(&mut alice_events, 2, Duration::from_millis(6_300)).await;
        (heard, alice_events)
    });
    let bob_heard = udp_heard(&mut bob_events, 1, Duration::from_millis(6_300)).await;
    let (alice_heard, _) = listening.await.unwrap();
    let _people = talking.await.unwrap();
    let (slow_heard, slow_closed) = slow.heard(Duration::from_secs(1)).await;

    println!(
        "the slow reader got {} of {} frames after its pause",
        slow_heard.len(),
        2 * frames
    );
    for (who, heard) in [("Bob", bob_heard), ("Alice", alice_heard)] {
        assert!(
            heard.len() >= 290,
            "{who} heard {} of {frames}",
            heard.len()
        );
        let mut arrivals = heard;
        arrivals.sort();
        arrivals.insert(0, started);
        let longest = arrivals
            .windows(2)
            .map(|pair| pair[1] - pair[0])
            .max()
            .unwrap();
        assert!(
            longest <= Duration::from_millis(60),
            "{who} heard a gap of {longest:?}"
        );
    }
    assert!(
        slow_heard.len() < usize::from(2 * frames),
        "nothing backed up at the node: the test proved nothing"
    );
    assert!(!slow_closed, "5 s without reading closed the slow socket");
    assert!(
        !slow_heard.is_empty(),
        "the slow reader heard nothing after"
    );
}

#[tokio::test]
async fn a_node_without_ipv6_takes_media_over_tcp() {
    // The node binds its IPv6 socket on its IPv4 port; with that taken, it
    // runs on IPv4 alone (on a machine without IPv6 it would anyway).
    let taken = opencord_voice::bind_v6_only(0).ok();
    let port = taken
        .as_ref()
        .map_or(0, |socket| socket.local_addr().unwrap().port());
    let node = start_node_on(true, port).await;
    if taken.is_some() {
        assert!(opencord_voice::bind_v6_only(port).is_err());
    }
    let (udp, mut udp_events, mut tcp, udp_ssrc) = udp_and_tcp(&node).await;

    assert_both_ways(&mut tcp, &udp, &mut udp_events, udp_ssrc).await;
}
