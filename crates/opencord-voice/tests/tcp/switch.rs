//! Voice over TCP (plan Task 9): "High quality voice connection" as a
//! switch on the connection. Off, no UDP packet leaves for voice; turned
//! off or on in a call, the call moves; a node that takes no TCP refuses
//! the switch off.

use std::sync::Arc;
use std::time::{Duration, Instant};

use opencord_media::transport::{
    ConnectOptions, MediaPath, TransportError, VoiceConnection, VoiceEvent, VoiceTarget,
};
use opencord_media::video::pattern::TestPattern;

use super::common::publisher::{Publisher, VIDEO, camera_layers};
use super::common::*;
use super::fallback::{
    APP, BOB, Log, Net, app, bob, connected, disconnected, hear_each_other, shared_runner, talk,
    widest_gap,
};

fn off(net: &Net) -> ConnectOptions {
    ConnectOptions {
        high_quality: false,
        ..net.options()
    }
}

fn on_tcp(event: &VoiceEvent) -> bool {
    matches!(event, VoiceEvent::PathChanged(MediaPath::Tcp))
}

fn on_udp(event: &VoiceEvent) -> bool {
    matches!(event, VoiceEvent::PathChanged(MediaPath::Udp))
}

#[tokio::test]
async fn with_the_switch_off_no_udp_leaves() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (connection, events) =
        VoiceConnection::connect_with(net.target(&node, APP, VIDEO), off(&net))
            .await
            .unwrap();
    let app = Publisher::start(
        connection,
        events,
        TestPattern::new("cam-app", camera_layers(), Instant::now()),
    )
    .await
    .unwrap();
    let began = Instant::now();
    while !app.saw(connected) && began.elapsed() < WAIT {
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(app.saw(connected), "not connected");
    let _talks = talk(Arc::clone(&app.connection));

    tokio::time::sleep_until((began + Duration::from_secs(3)).into()).await;
    app.connection.drop_gateway();
    tokio::time::sleep_until((began + Duration::from_secs(6)).into()).await;
    app.connection.simulate_network_change();
    tokio::time::sleep_until((began + Duration::from_secs(10)).into()).await;

    assert_eq!(net.udp.packets_from_app(), 0, "UDP packets in a 10 s call");
    assert!(app.saw(on_tcp));
    assert!(!app.saw(on_udp));
    assert!(!app.saw(disconnected), "MediaDisconnected");
}

/// The switch goes off in a call on UDP. Bob hears the app right up to
/// the move (if TCP answers) and the app sends no UDP packet from 3 s
/// after the switch (Decision 5), TCP answering or not.
async fn turning_it_off_mid_call(tcp_answers: bool) {
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let (app, log, _task) = app(&node, &net, net.options()).await;
    log.connected().await;
    let _talkers = [talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    hear_each_other(&log, &bob_log, Instant::now(), WAIT).await;
    assert_eq!(log.paths(), [MediaPath::Udp]);
    assert!(net.udp.packets_from_app() > 0, "UDP carried the call");

    net.tcp.refuse_media(!tcp_answers);
    let off_at = Instant::now();
    app.set_high_quality(false);
    tokio::time::sleep(Duration::from_secs(3) + Duration::from_millis(500)).await;
    let still = net.udp.packets_from_app();
    let checked = Instant::now();
    tokio::time::sleep(Duration::from_secs(4)).await;
    let later = net.udp.packets_from_app();
    eprintln!(
        "tcp_answers {tcp_answers}: UDP packets {still} at {:?}, {later} at {:?}",
        checked - off_at,
        Instant::now() - off_at
    );
    assert_eq!(later, still, "UDP packets after the switch was off for 3 s");

    if tcp_answers {
        assert_eq!(log.paths(), [MediaPath::Udp, MediaPath::Tcp]);
        let end = Instant::now();
        let gaps = (
            widest_gap(&log.heard(BOB, off_at), off_at, end),
            widest_gap(&bob_log.heard(APP, off_at), off_at, end),
        );
        eprintln!("widest gaps: the app heard {:?}, Bob {:?}", gaps.0, gaps.1);
        let most = Duration::from_millis(500);
        assert!(gaps.0 <= most && gaps.1 <= most, "{gaps:?}");
        assert!(log.all(disconnected).is_empty(), "MediaDisconnected");
    } else {
        // Nothing carries the call: the app says so after LOST_AFTER (20 s).
        let lost = log
            .until_after(off_at, Duration::from_secs(25), disconnected)
            .await
            .expect("MediaDisconnected");
        eprintln!("MediaDisconnected {:?} after the switch", lost - off_at);
        assert_eq!(net.udp.packets_from_app(), still, "UDP packets while lost");
    }
}

#[tokio::test]
async fn turning_it_off_mid_call_moves_to_tcp() {
    if shared_runner() {
        return;
    }
    turning_it_off_mid_call(true).await;
}

#[tokio::test]
async fn turning_it_off_mid_call_stops_udp_also_when_tcp_is_refused() {
    if shared_runner() {
        return;
    }
    turning_it_off_mid_call(false).await;
}

#[tokio::test]
async fn turning_it_on_mid_call_goes_back_to_udp() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let (app, log, _task) = app(&node, &net, off(&net)).await;
    log.connected().await;
    let _talkers = [talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    hear_each_other(&log, &bob_log, Instant::now(), WAIT).await;
    assert_eq!(log.paths(), [MediaPath::Tcp]);
    assert_eq!(net.udp.packets_from_app(), 0);

    let on_at = Instant::now();
    app.set_high_quality(true);
    // UDP is tried at once and used after 10 s of answers (Decision 3).
    let back = log
        .until_after(on_at, Duration::from_secs(30), on_udp)
        .await
        .expect("back on UDP");
    tokio::time::sleep(Duration::from_secs(3)).await;
    let end = Instant::now();
    let gaps = (
        widest_gap(&log.heard(BOB, on_at), on_at, end),
        widest_gap(&bob_log.heard(APP, on_at), on_at, end),
    );
    eprintln!(
        "back on UDP {:?} after the switch; widest gaps: the app heard {:?}, Bob {:?}",
        back - on_at,
        gaps.0,
        gaps.1
    );
    assert!(net.udp.packets_from_app() > 0, "UDP was tried");
    assert_eq!(log.paths(), [MediaPath::Tcp, MediaPath::Udp]);
    let most = Duration::from_millis(200);
    assert!(gaps.0 <= most && gaps.1 <= most, "{gaps:?}");
    assert!(log.all(disconnected).is_empty(), "MediaDisconnected");
}

#[tokio::test]
async fn off_on_an_old_node_is_refused() {
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (gateway_url, media_sockets) = old_gateway(&node).await;
    let target = VoiceTarget {
        gateway_url,
        ..net.target(&node, APP, CONNECT)
    };

    let refused = VoiceConnection::connect_with(target, off(&net)).await.err();

    assert!(
        matches!(refused, Some(TransportError::NoTcp)),
        "{refused:?}"
    );
    assert_eq!(
        refused.unwrap().to_string(),
        "This server doesn't support TCP voice yet."
    );
    assert_eq!(net.udp.packets_from_app(), 0, "UDP packets");
    assert_eq!(
        media_sockets.load(std::sync::atomic::Ordering::SeqCst),
        0,
        "media sockets"
    );
}

#[tokio::test]
async fn turning_it_off_on_an_old_node_ends_the_connection() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let (gateway_url, _) = old_gateway(&node).await;
    let target = VoiceTarget {
        gateway_url,
        ..net.target(&node, APP, CONNECT)
    };
    let (connection, events) = VoiceConnection::connect_with(target, net.options())
        .await
        .unwrap();
    let (log, _task) = Log::start(events);
    let app = Arc::new(connection);
    log.connected().await;
    let _talkers = [talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    hear_each_other(&log, &bob_log, Instant::now(), WAIT).await;

    // On again, with nothing to change, changes nothing.
    app.set_high_quality(true);
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert!(log.all(no_tcp).is_empty());

    let off_at = Instant::now();
    app.set_high_quality(false);
    let told = log
        .until_after(off_at, Duration::from_secs(2), no_tcp)
        .await
        .expect("NoTcp");
    let closed = log
        .until_after(off_at, Duration::from_secs(2), |event| {
            matches!(event, VoiceEvent::Closed { code: None })
        })
        .await
        .expect("Closed");
    eprintln!(
        "NoTcp {:?}, Closed {:?} after the switch",
        told - off_at,
        closed - off_at
    );
    assert!(told <= closed);
    assert!(log.all(disconnected).is_empty(), "MediaDisconnected");
}

fn no_tcp(event: &VoiceEvent) -> bool {
    matches!(event, VoiceEvent::NoTcp)
}
