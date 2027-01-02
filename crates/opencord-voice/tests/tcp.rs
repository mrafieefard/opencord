//! Voice over TCP (plan Task 5): the node's media WebSocket. One binary
//! message is one packet; to the SFU the socket is one more address of the
//! same peer. The TCP clients here drive their own str0m over the socket;
//! the UDP ones are opencord-media's transport.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use futures_util::SinkExt;
use hmac::{Hmac, KeyInit, Mac};
use opencord_common::voice::close;
use opencord_media::transport::{AudioFrame, VoiceConnection, VoiceEvent};
use opencord_voice::node::NodeCommand;
use str0m::ice::{StunMessage, TransId};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::mpsc::UnboundedReceiver;
use tokio_tungstenite::tungstenite::Message;

mod common;
#[path = "tcp/fallback.rs"]
mod fallback;
#[path = "tcp/switch.rs"]
mod switch;
use common::publisher::camera_publisher;
use common::relay::{Direction, TcpRelay, UdpRelay};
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

/// A TCP viewer on a slow link (600 kbit/s, 300 ms round trip) watching a
/// UDP publisher's camera: the node pauses its video while its queue is
/// old (plan Decision 9), so it settles on the lowest layer within 20 s,
/// and from then on its sound comes on time.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[cfg_attr(
    windows,
    ignore = "the Windows media gap: video stalls or stays on its lowest layer (docs/plans/windows.md W5, W6)"
)]
async fn a_slow_tcp_viewer_gets_a_smaller_picture_and_whole_sound() {
    if std::env::var_os("OPENCORD_SHARED_RUNNER").is_some() {
        eprintln!("skipped: needs a machine of its own, not a shared runner");
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let relay = TcpRelay::start(media_address(&node)).await;
    relay.slow_media(600_000, Duration::from_millis(150));
    let alice = camera_publisher(&node, 1, "cam-1").await;
    let mut viewer = TcpClient::join_through(&node, 2, relay.address()).await;
    viewer.connected().await;
    let alice_ssrc = viewer.ready.participants[0].audio_ssrc;
    let camera = viewer.ready.participants[0].tracks[0].ssrc;
    viewer.want("cam-1", 720);

    // Alice talks all along; when each frame left is kept by its number.
    let sent = Arc::new(Mutex::new(Vec::<Instant>::new()));
    let talking = {
        let (connection, sent) = (Arc::clone(&alice.connection), Arc::clone(&sent));
        tokio::spawn(async move {
            let mut every = tokio::time::interval(FRAME);
            for index in 0..u16::MAX {
                every.tick().await;
                sent.lock().unwrap().push(Instant::now());
                connection.send_audio(frame(index, 120));
            }
        })
    };
    let started = Instant::now();
    let mut video: Vec<(Instant, u8)> = Vec::new();
    let mut heard: Vec<(u16, Instant)> = Vec::new();
    let record = |event: MediaEvent,
                  video: &mut Vec<(Instant, u8)>,
                  heard: &mut Vec<(u16, Instant)>| match event {
        MediaEvent::Video {
            ssrc,
            marking: Some(marking),
            at,
            ..
        } if ssrc == camera => video.push((at, marking.layer)),
        MediaEvent::Audio { ssrc, payload, at } if ssrc == alice_ssrc => {
            heard.push((u16::from_be_bytes([payload[2], payload[3]]), at));
        }
        MediaEvent::Closed(code) => panic!("the media socket closed: {code:?}"),
        _ => {}
    };
    // Settled: 2 s of video, all of it the lowest layer.
    let window = Duration::from_secs(2);
    let mut settled = None;
    let mut layers_before = Vec::new();
    while settled.is_none() && started.elapsed() < Duration::from_secs(25) {
        if let Ok(Some(event)) =
            tokio::time::timeout(Duration::from_millis(100), viewer.media.recv()).await
        {
            record(event, &mut video, &mut heard);
        }
        let now = Instant::now();
        let recent: Vec<u8> = video
            .iter()
            .filter(|(at, _)| now - *at < window)
            .map(|(_, layer)| *layer)
            .collect();
        let long_enough = video.first().is_some_and(|(at, _)| now - *at >= window);
        if long_enough && !recent.is_empty() && recent.iter().all(|layer| *layer == 0) {
            settled = Some(now);
        }
    }
    layers_before.extend(video.iter().map(|(_, layer)| *layer));
    let Some(settled) = settled else {
        let layers: Vec<(u128, u8)> = video
            .iter()
            .map(|(at, layer)| ((*at - started).as_millis(), *layer))
            .collect();
        panic!("never settled on the lowest layer: {layers:?}");
    };
    let measured_from = heard.len();
    let first_measured = sent.lock().unwrap().len();
    let end = tokio::time::Instant::now() + Duration::from_secs(10);
    while let Ok(Some(event)) = tokio::time::timeout_at(end, viewer.media.recv()).await {
        record(event, &mut video, &mut heard);
    }
    let sent_then = sent.lock().unwrap().clone();
    let heard_then = heard.len();
    // Then on, well past the time a pause lowers the budget for: the
    // picture must not stop once that ends.
    let end = tokio::time::Instant::now() + WATCHED_AFTER - Duration::from_secs(10);
    while let Ok(Some(event)) = tokio::time::timeout_at(end, viewer.media.recv()).await {
        record(event, &mut video, &mut heard);
    }
    talking.abort();

    let sent = sent_then;
    let heard = &heard[..heard_then];
    // Frames sent in the 10 s, but not in its last 800 ms: those may
    // still be on their way.
    let last_measured = sent
        .iter()
        .rposition(|at| *sent.last().unwrap() - *at >= Duration::from_millis(800))
        .unwrap();
    let measured = first_measured..=last_measured;
    let on_time = heard[measured_from..]
        .iter()
        .filter(|(index, at)| {
            let index = usize::from(*index);
            measured.contains(&index) && *at - sent[index] < Duration::from_millis(400)
        })
        .count();
    let count = measured.clone().count();
    let mut delays: Vec<Duration> = heard[measured_from..]
        .iter()
        .filter(|(index, _)| measured.contains(&usize::from(*index)))
        .map(|(index, at)| *at - sent[usize::from(*index)])
        .collect();
    delays.sort();
    let layers_after: Vec<u8> = video
        .iter()
        .filter(|(at, _)| *at > settled)
        .map(|(_, layer)| *layer)
        .collect();
    println!(
        "settled after {:?}; {on_time} of {count} frames within 400 ms; delay median {:?}, \
         worst {:?}; video packets before {} (by layer {:?}), after {} (by layer {:?})",
        settled - started,
        delays.get(delays.len() / 2),
        delays.last(),
        layers_before.len(),
        (0..3)
            .map(|layer| layers_before.iter().filter(|l| **l == layer).count())
            .collect::<Vec<_>>(),
        layers_after.len(),
        (0..3)
            .map(|layer| layers_after.iter().filter(|l| **l == layer).count())
            .collect::<Vec<_>>(),
    );
    assert!(
        settled - started <= Duration::from_secs(20),
        "the lowest layer after {:?}",
        settled - started
    );
    assert!(
        on_time * 100 >= count * 99,
        "{on_time} of {count} frames within 400 ms"
    );
    // Every 5 s after settling has video.
    let windows = (WATCHED_AFTER.as_secs() / 5) as u32;
    let empty: Vec<u32> = (0..windows)
        .filter(|window| {
            let from = settled + Duration::from_secs(5) * *window;
            let to = from + Duration::from_secs(5);
            !video.iter().any(|(at, _)| *at >= from && *at < to)
        })
        .collect();
    assert!(
        empty.is_empty(),
        "no video in these 5 s windows after settling: {empty:?}"
    );
}

/// How long the slow viewer is watched once settled: more than the 20 s
/// a pause lowers its budget for (`sfu/pause.rs`, `PAUSE_HOLD`), plus a
/// few seconds.
const WATCHED_AFTER: Duration = Duration::from_secs(30);

// The relays the tests above and later ones use (common/relay.rs).

/// A TCP server that sends back what it gets.
async fn tcp_echo() -> SocketAddr {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(async move {
                let (mut read, mut write) = stream.into_split();
                // Ends when either side does.
                let _ = tokio::io::copy(&mut read, &mut write).await;
            });
        }
    });
    address
}

const MEDIA_REQUEST: &[u8] = b"GET /voice/media HTTP/1.1\r\nHost: node\r\n\r\n";
const OTHER_REQUEST: &[u8] = b"GET /voice HTTP/1.1\r\nHost: node\r\n\r\n";

/// Connects through the relay and sends `request` first; its echo is read.
async fn through(relay: &TcpRelay, request: &[u8]) -> tokio::net::TcpStream {
    let mut stream = tokio::net::TcpStream::connect(relay.address())
        .await
        .unwrap();
    stream.write_all(request).await.unwrap();
    let mut echo = vec![0; request.len()];
    tokio::time::timeout(WAIT, stream.read_exact(&mut echo))
        .await
        .unwrap()
        .unwrap();
    stream
}

/// Sends `size` bytes and reads them back; how long that took, or `None`
/// if the connection ended or nothing came within `within`.
async fn round_trip(
    stream: &mut tokio::net::TcpStream,
    size: usize,
    within: Duration,
) -> Option<Duration> {
    let started = Instant::now();
    let (mut read, mut write) = stream.split();
    let data = vec![7; size];
    let writing = async {
        // A frozen link may never take it all.
        let _ = write.write_all(&data).await;
        std::future::pending::<()>().await
    };
    let mut back = vec![0; size];
    let reading = read.read_exact(&mut back);
    tokio::select! {
        () = writing => unreachable!(),
        read = tokio::time::timeout(within, reading) => match read {
            Ok(Ok(_)) => Some(started.elapsed()),
            _ => None,
        },
    }
}

#[tokio::test]
async fn the_tcp_relay_slows_media_connections_only() {
    let relay = TcpRelay::start(tcp_echo().await).await;
    let mut media = through(&relay, MEDIA_REQUEST).await;
    let mut other = through(&relay, OTHER_REQUEST).await;
    assert!(round_trip(&mut media, 1000, WAIT).await.is_some());

    relay.slow_media(800_000, Duration::from_millis(100));
    // 50 kB at 800 kbit/s is 500 ms each way, overlapping, plus 200 ms.
    let slow = round_trip(&mut media, 50_000, WAIT).await.unwrap();
    let fast = round_trip(&mut other, 50_000, WAIT).await.unwrap();

    assert!(slow >= Duration::from_millis(650), "{slow:?}");
    assert!(slow < Duration::from_secs(3), "{slow:?}");
    assert!(fast < Duration::from_millis(300), "{fast:?}");
}

#[tokio::test]
async fn the_tcp_relay_cuts_freezes_and_refuses_media_connections_only() {
    let relay = TcpRelay::start(tcp_echo().await).await;
    let mut other = through(&relay, OTHER_REQUEST).await;

    let mut cut = through(&relay, MEDIA_REQUEST).await;
    relay.cut_media();
    let mut rest = [0; 16];
    let ended = tokio::time::timeout(WAIT, cut.read(&mut rest))
        .await
        .unwrap();
    assert!(matches!(ended, Ok(0) | Err(_)), "{ended:?}");

    let mut frozen = through(&relay, MEDIA_REQUEST).await;
    relay.freeze_media();
    assert_eq!(
        round_trip(&mut frozen, 100, Duration::from_millis(500)).await,
        None
    );
    let still_open = tokio::time::timeout(Duration::from_millis(300), frozen.read(&mut rest)).await;
    assert!(still_open.is_err(), "the frozen one ended: {still_open:?}");
    let mut later = through(&relay, MEDIA_REQUEST).await;
    assert!(round_trip(&mut later, 100, WAIT).await.is_some());

    relay.refuse_media(true);
    let mut refused = tokio::net::TcpStream::connect(relay.address())
        .await
        .unwrap();
    refused.write_all(MEDIA_REQUEST).await.unwrap();
    let answer = tokio::time::timeout(WAIT, refused.read(&mut rest))
        .await
        .unwrap();
    assert!(matches!(answer, Ok(0) | Err(_)), "{answer:?}");
    relay.refuse_media(false);
    let mut allowed = through(&relay, MEDIA_REQUEST).await;
    assert!(round_trip(&mut allowed, 100, WAIT).await.is_some());

    assert!(round_trip(&mut other, 100, WAIT).await.is_some());
}

#[tokio::test]
async fn a_cut_resets_at_once_and_delivers_nothing_queued() {
    let relay = TcpRelay::start(tcp_echo().await).await;
    let mut media = through(&relay, MEDIA_REQUEST).await;
    relay.slow_media(1_000_000, Duration::from_millis(300));
    // On its way: 300 ms to the echo, 300 ms back.
    media.write_all(&[7; 1000]).await.unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;

    let cut_at = Instant::now();
    relay.cut_media();
    let mut rest = [0; 1000];
    let ended = tokio::time::timeout(WAIT, media.read(&mut rest))
        .await
        .unwrap();
    let after = cut_at.elapsed();

    assert!(
        matches!(&ended, Err(error) if error.kind() == std::io::ErrorKind::ConnectionReset),
        "{ended:?}"
    );
    assert!(after < Duration::from_millis(100), "after {after:?}");
}

/// A node-side server that writes as fast as it may, counting what its
/// socket took.
async fn tcp_firehose() -> (SocketAddr, Arc<std::sync::atomic::AtomicU64>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let written = Arc::new(std::sync::atomic::AtomicU64::new(0));
    let count = Arc::clone(&written);
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        socket2::SockRef::from(&stream)
            .set_send_buffer_size(4096)
            .unwrap();
        let mut request = vec![0; 4096];
        assert!(stream.read(&mut request).await.unwrap() > 0, "no request");
        let chunk = vec![7; 1500];
        while stream.write_all(&chunk).await.is_ok() {
            count.fetch_add(1500, std::sync::atomic::Ordering::Relaxed);
        }
    });
    (address, written)
}

#[tokio::test]
async fn an_app_that_stops_reading_backs_up_to_the_node() {
    let (node, written) = tcp_firehose().await;
    let relay = TcpRelay::start(node).await;
    relay.slow_media(8_000_000, Duration::from_millis(50));
    let socket = tokio::net::TcpSocket::new_v4().unwrap();
    socket.set_recv_buffer_size(4096).unwrap();
    let mut app = socket.connect(relay.address()).await.unwrap();
    app.write_all(MEDIA_REQUEST).await.unwrap();
    // The app reads nothing from here on.

    // Kernels differ in how far they honour small socket buffers (macOS
    // grows loopback buffers past what is asked), so how much the chain
    // holds differs too. What doesn't differ: it holds a bounded amount,
    // so once it is full a whole second goes by with nothing written. An
    // unbounded relay takes 1 MB every second at 8 Mbit/s, for ever.
    let written_now = || written.load(std::sync::atomic::Ordering::Relaxed);
    let mut seconds = Vec::new();
    let mut last = written_now();
    let stalled = loop {
        tokio::time::sleep(Duration::from_secs(1)).await;
        let now = written_now();
        seconds.push(now - last);
        last = now;
        if *seconds.last().unwrap() <= 3_000 {
            break true;
        }
        if seconds.len() >= 15 {
            break false;
        }
    };

    assert!(
        stalled,
        "the node kept writing; bytes taken each second: {seconds:?}"
    );
    assert!(last < 16_000_000, "the chain took {last} bytes");
    drop(app);
}

/// A UDP server that sends back what it gets, and the sources it saw.
async fn udp_echo() -> (SocketAddr, Arc<Mutex<Vec<SocketAddr>>>) {
    let socket = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let address = socket.local_addr().unwrap();
    let sources = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&sources);
    tokio::spawn(async move {
        let mut buffer = vec![0; 2048];
        while let Ok((size, source)) = socket.recv_from(&mut buffer).await {
            seen.lock().unwrap().push(source);
            if socket.send_to(&buffer[..size], source).await.is_err() {
                return;
            }
        }
    });
    (address, sources)
}

async fn app_socket(relay: &UdpRelay) -> tokio::net::UdpSocket {
    let socket = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    socket.connect(relay.address()).await.unwrap();
    socket
}

/// Sends `datagram` and waits up to 300 ms for it to come back.
async fn echoed(socket: &tokio::net::UdpSocket, datagram: &[u8]) -> bool {
    socket.send(datagram).await.unwrap();
    let mut buffer = vec![0; 2048];
    matches!(
        tokio::time::timeout(Duration::from_millis(300), socket.recv(&mut buffer)).await,
        Ok(Ok(size)) if buffer[..size] == *datagram
    )
}

/// A binding request's first 20 bytes: type, length, magic cookie, id.
const STUN: [u8; 20] = [
    0, 1, 0, 0, 0x21, 0x12, 0xa4, 0x42, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
];

#[tokio::test]
async fn the_udp_relay_gives_each_app_address_its_own_socket() {
    let (node, sources) = udp_echo().await;
    let relay = UdpRelay::start(node).await;
    let first = app_socket(&relay).await;
    let second = app_socket(&relay).await;

    assert!(echoed(&first, b"one").await);
    assert!(echoed(&second, b"two").await);
    assert!(echoed(&first, b"three").await);

    let sources = sources.lock().unwrap().clone();
    assert_eq!(sources.len(), 3);
    assert_ne!(sources[0], sources[1]);
    assert_eq!(sources[0], sources[2]);
    assert_eq!(relay.packets_from_app(), 3);
}

#[tokio::test]
async fn the_udp_relay_blocks_each_way() {
    let (node, sources) = udp_echo().await;
    let relay = UdpRelay::start(node).await;
    let app = app_socket(&relay).await;
    let reached = || sources.lock().unwrap().len();
    assert!(echoed(&app, b"media").await);

    relay.block(Direction::ToNode);
    assert!(!echoed(&app, b"media").await);
    assert_eq!(reached(), 1);
    relay.block(Direction::ToApp);
    assert!(!echoed(&app, b"media").await);
    assert_eq!(reached(), 2);
    relay.block(Direction::Both);
    assert!(!echoed(&app, &STUN).await);
    assert_eq!(reached(), 2);
    relay.block(Direction::AllButStun);
    assert!(echoed(&app, &STUN).await);
    assert!(!echoed(&app, b"media").await);
    assert_eq!(reached(), 3);
    relay.unblock();
    assert!(echoed(&app, b"media").await);

    assert_eq!(relay.packets_from_app(), 7);
}

#[tokio::test]
async fn a_refused_udp_relay_makes_the_apps_sends_fail() {
    let (node, _) = udp_echo().await;
    let relay = UdpRelay::start(node).await;
    let app = app_socket(&relay).await;
    assert!(echoed(&app, b"media").await);

    relay.refuse();
    // The port is closed: the system's answer to a send surfaces as an
    // error on a later send or receive.
    let failed = tokio::time::timeout(WAIT, async {
        let mut buffer = vec![0; 2048];
        loop {
            if app.send(b"media").await.is_err() {
                return;
            }
            if let Ok(Err(_)) =
                tokio::time::timeout(Duration::from_millis(100), app.recv(&mut buffer)).await
            {
                return;
            }
        }
    })
    .await;
    assert!(failed.is_ok(), "sends to a closed port kept succeeding");
}
