//! The media WebSocket (voice over TCP): `/voice/media`, where one binary
//! message is one packet (ICE, DTLS or SRTP), as one datagram is on UDP.
//!
//! Its first message is a `MediaHello` naming a voice session and its
//! media secret. From then on its packets enter the SFU from a made-up
//! address, a label (plan Decision 10), bound to that session's peer, and
//! what the SFU sends to that label goes back through an age-limited queue
//! ([`SharedQueue`]). To the SFU the socket is one more address of the
//! same peer.
//!
//! The runtime never waits for a socket: a reader task hands packets over
//! through a bounded channel that drops when full, and a writer task
//! empties the queue. While a queue holds video older than
//! [`VIDEO_PAUSE_AGE`], its peer is behind and gets no video until the
//! queue holds none (plan Decision 9, `Sfu::set_video_behind`).

use std::collections::HashMap;
use std::net::{IpAddr, Ipv6Addr, SocketAddr};
use std::time::{Duration, Instant};

use axum::extract::ws::{CloseFrame, Message, WebSocket};
use bytes::Bytes;
use futures_util::stream::{SplitSink, SplitStream};
use futures_util::{SinkExt, StreamExt};
use opencord_common::media_queue::{SharedQueue, VIDEO_PAUSE_AGE};
use opencord_common::voice::{MAX_MEDIA_PACKET, close};
use opencord_proto::voice::v1 as voice;
use prost::Message as _;
use tokio::sync::mpsc::error::TrySendError;
use tokio::sync::oneshot;

use super::VoiceNode;
use super::gateway::{CLOSE_GRACE, HANDSHAKE_TIMEOUT};
use super::runtime::{Command, Runtime};
use crate::sfu::{PeerId, Transmit};

/// Packets from every media socket waiting for the runtime; more are
/// dropped, as a full UDP receive buffer would.
pub const PACKET_QUEUE: usize = 512;
/// A write that makes no progress for this long closes the socket.
const WRITE_STALL: Duration = Duration::from_secs(10);
/// Labels are `2001:db8:7463::<n>` (a documentation range, never routed),
/// port 9.
const LABEL_PREFIX: [u16; 4] = [0x2001, 0x0db8, 0x7463, 0];
const LABEL_PORT: u16 = 9;
/// How often queues are looked at while any holds video: well under
/// [`VIDEO_PAUSE_AGE`].
const BEHIND_CHECK_EVERY: Duration = Duration::from_millis(20);

/// Whether `address` is in the node's label range. A real datagram from
/// there is dropped: only a media socket speaks from a label.
pub fn is_label(address: SocketAddr) -> bool {
    match address.ip() {
        IpAddr::V6(ip) => ip.segments()[..4] == LABEL_PREFIX,
        IpAddr::V4(_) => false,
    }
}

/// The `n`th label.
fn label(n: u64) -> SocketAddr {
    let part = |shift: u32| (n >> shift) as u16;
    let [a, b, c, d] = LABEL_PREFIX;
    let ip = Ipv6Addr::new(a, b, c, d, part(48), part(32), part(16), part(0));
    SocketAddr::new(IpAddr::V6(ip), LABEL_PORT)
}

/// A packet a media socket received, stamped as it was read: bandwidth
/// estimation needs arrival times as they were.
#[derive(Debug)]
pub struct MediaPacket {
    pub label: SocketAddr,
    pub at: Instant,
    pub data: Bytes,
}

/// What a media socket gets once its `MediaHello` is accepted.
pub struct Attached {
    label: SocketAddr,
    queue: SharedQueue,
    /// The code the node closes the socket with.
    closed: oneshot::Receiver<u16>,
}

/// A session's live media socket, as the runtime sees it.
struct Link {
    session: String,
    peer: PeerId,
    queue: SharedQueue,
    close: oneshot::Sender<u16>,
    /// Its video is too old: its peer gets none until the queue is empty.
    behind: bool,
}

/// Every live media socket, by label. A label is never reused, so it also
/// names the socket: a socket that ended can release only its own link.
#[derive(Default)]
pub struct MediaLinks {
    /// The last label handed out.
    labels: u64,
    links: HashMap<SocketAddr, Link>,
    /// Some queue held video at the last look.
    watching: bool,
}

impl MediaLinks {
    fn label_of(&self, session: &str) -> Option<SocketAddr> {
        self.links
            .iter()
            .find(|(_, link)| link.session == session)
            .map(|(label, _)| *label)
    }

    /// Peers whose queue went over [`VIDEO_PAUSE_AGE`] (`true`), or
    /// emptied of video (`false`), since the last look. A link counts
    /// only while `current(peer, label)` says its peer's media goes there:
    /// a queue stuck on a socket the peer moved away from must not stop
    /// its video on the path it uses now.
    fn behind_changes(
        &mut self,
        now: Instant,
        current: impl Fn(PeerId, SocketAddr) -> bool,
    ) -> Vec<(PeerId, bool)> {
        let mut changes = Vec::new();
        self.watching = false;
        for (label, link) in &mut self.links {
            let age = link.queue.video_age(now);
            self.watching |= !age.is_zero();
            let behind = if !current(link.peer, *label) {
                false
            } else if link.behind {
                !age.is_zero()
            } else {
                age > VIDEO_PAUSE_AGE
            };
            if behind != link.behind {
                link.behind = behind;
                changes.push((link.peer, behind));
            }
        }
        changes
    }

    /// When the queues are next looked at, while any holds video.
    pub fn next_check(&self, now: Instant) -> Option<Instant> {
        self.watching.then(|| now + BEHIND_CHECK_EVERY)
    }

    /// Queues what the SFU sent to a label; `false` if no socket has it
    /// (it closed), and the packet is dropped.
    pub fn send(&self, transmit: Transmit, now: Instant) -> bool {
        let Some(link) = self.links.get(&transmit.destination) else {
            return false;
        };
        link.queue.push(now, transmit.contents);
        true
    }
}

impl Runtime {
    /// A `MediaHello`: binds a new label to the session's peer and replaces
    /// the session's older socket, if any. An unknown session and a wrong
    /// secret get the same answer, so neither can be told from the other.
    pub(super) fn attach_media(
        &mut self,
        session_id: &str,
        secret: &[u8],
        reply: oneshot::Sender<Option<Attached>>,
    ) {
        let peer = self
            .sessions
            .get(session_id)
            .filter(|session| session.media_secret_matches(secret))
            .map(|session| session.peer);
        let Some(peer) = peer else {
            if reply.send(None).is_err() {
                tracing::debug!("a refused media socket closed before its answer");
            }
            return;
        };
        self.close_media(session_id, close::SESSION_REPLACED);
        self.media.labels += 1;
        let label = label(self.media.labels);
        let queue = SharedQueue::new();
        let (close, closed) = oneshot::channel();
        self.sfu.bind_source(label, peer);
        self.media.links.insert(
            label,
            Link {
                session: session_id.to_owned(),
                peer,
                queue: queue.clone(),
                close,
                behind: false,
            },
        );
        let attached = Attached {
            label,
            queue,
            closed,
        };
        if reply.send(Some(attached)).is_err() {
            tracing::debug!("a media socket closed before it was attached");
            self.detach_media(label);
        }
    }

    /// The socket with `label` ended on its own side.
    pub(super) fn detach_media(&mut self, label: SocketAddr) {
        if let Some(link) = self.media.links.remove(&label) {
            self.sfu.unbind_source(label);
            self.caught_up(&link);
            link.queue.close();
        }
    }

    /// Tells the SFU whose media sockets fell behind or caught up since
    /// the last look; whether anyone did.
    pub(super) fn check_behind(&mut self, now: Instant) -> bool {
        let sfu = &self.sfu;
        let changes = self
            .media
            .behind_changes(now, |peer, label| sfu.sends_to(peer, label));
        for (peer, behind) in &changes {
            self.sfu.set_video_behind(now, *peer, *behind);
        }
        !changes.is_empty()
    }

    /// A socket is gone: its peer isn't behind any more, and what its
    /// pauses lowered is lifted.
    fn caught_up(&mut self, link: &Link) {
        self.sfu.leave_pause(Instant::now(), link.peer);
    }

    /// Closes the session's media socket, if it has one, with `code`.
    pub(super) fn close_media(&mut self, session_id: &str, code: u16) {
        let Some(label) = self.media.label_of(session_id) else {
            return;
        };
        let Some(link) = self.media.links.remove(&label) else {
            return;
        };
        self.sfu.unbind_source(label);
        self.caught_up(&link);
        // The code goes first: the writer reads it before it sees the
        // queue closed.
        if link.close.send(code).is_err() {
            tracing::debug!("a media socket was already closing");
        }
        link.queue.close();
    }

    /// A packet from a media socket. One from a socket that was closed or
    /// replaced meanwhile is dropped: its label is bound to nobody.
    pub(super) fn media_packet(&mut self, packet: &MediaPacket) {
        if !self.media.links.contains_key(&packet.label) {
            return;
        }
        self.counters.received(packet.data.len());
        self.sfu
            .handle_receive(packet.at, packet.label, &packet.data);
    }
}

/// Serves one media WebSocket until it closes.
pub async fn serve(node: VoiceNode, socket: WebSocket) {
    let (mut sink, mut stream) = socket.split();
    let attached = match hello(&node, &mut stream).await {
        Ok(attached) => attached,
        Err(Refused::Gone) => return,
        Err(Refused::Close(code)) => {
            send_close(&mut sink, code).await;
            read_until_close(&mut stream).await;
            return;
        }
    };
    let label = attached.label;
    let (refuse, refused) = oneshot::channel();
    let mut writer = tokio::spawn(write_packets(
        sink,
        attached.queue,
        attached.closed,
        refused,
    ));
    let (refusal, written) = tokio::select! {
        refusal = read_packets(&node, &mut stream, label) => (refusal, None),
        written = &mut writer => (None, Some(written)),
    };
    if let Some(code) = refusal
        && refuse.send(code).is_err()
    {
        tracing::debug!("a media socket's writer ended before its close");
    }
    node.command(Command::MediaDetached { label });
    let written = match written {
        Some(written) => Some(written),
        // The writer sends the close, or stops at the detach.
        None => tokio::time::timeout(CLOSE_GRACE + WRITE_STALL, &mut writer)
            .await
            .ok(),
    };
    match written {
        Some(Ok(())) => {}
        Some(Err(error)) => tracing::warn!(%error, "a media socket's writer failed"),
        None => {
            tracing::debug!("a media socket's writer did not stop: aborted");
            writer.abort();
        }
    }
    read_until_close(&mut stream).await;
}

enum Refused {
    Close(u16),
    /// The client went away first.
    Gone,
}

/// The first message, a `MediaHello`, and the runtime's answer to it.
async fn hello(node: &VoiceNode, stream: &mut SplitStream<WebSocket>) -> Result<Attached, Refused> {
    let first = tokio::time::timeout(HANDSHAKE_TIMEOUT, next_packet(stream))
        .await
        .map_err(|_| Refused::Close(close::HANDSHAKE_TIMEOUT))?;
    let data = match first {
        Next::Packet(data) => data,
        Next::Invalid => return Err(Refused::Close(close::INVALID_FRAME)),
        Next::Closed => return Err(Refused::Gone),
    };
    let hello =
        voice::MediaHello::decode(data).map_err(|_| Refused::Close(close::INVALID_FRAME))?;
    let (reply, answer) = oneshot::channel();
    node.command(Command::MediaAttach {
        session: hello.voice_session_id,
        secret: hello.media_secret,
        reply,
    });
    match answer.await {
        Ok(Some(attached)) => Ok(attached),
        Ok(None) => Err(Refused::Close(close::SESSION_INVALID)),
        Err(_) => Err(Refused::Close(close::NODE_SHUTDOWN)),
    }
}

/// Hands each packet to the runtime until the socket ends; returns the
/// close code to send when the client broke the rules.
async fn read_packets(
    node: &VoiceNode,
    stream: &mut SplitStream<WebSocket>,
    label: SocketAddr,
) -> Option<u16> {
    loop {
        let data = match next_packet(stream).await {
            Next::Packet(data) => data,
            Next::Invalid => return Some(close::INVALID_FRAME),
            Next::Closed => return None,
        };
        let packet = MediaPacket {
            label,
            at: Instant::now(),
            data,
        };
        match node.inner.media_packets.try_send(packet) {
            Ok(()) => {}
            Err(TrySendError::Full(_)) => {
                tracing::trace!("the node is behind: a media socket's packet was dropped");
            }
            // The node stopped; it closes its sockets as it goes.
            Err(TrySendError::Closed(_)) => return None,
        }
    }
}

/// Sends what the runtime queues for the socket, one message per packet,
/// each flushed, until the node or the reader closes it, a write fails, or
/// a write makes no progress for [`WRITE_STALL`].
async fn write_packets(
    mut sink: SplitSink<WebSocket, Message>,
    queue: SharedQueue,
    mut closed: oneshot::Receiver<u16>,
    mut refused: oneshot::Receiver<u16>,
) {
    loop {
        let next = tokio::select! {
            biased;
            code = &mut closed => Err(code.ok()),
            code = &mut refused => Err(code.ok()),
            packet = queue.next() => packet.ok_or(None),
        };
        let packet = match next {
            Ok(packet) => packet,
            Err(Some(code)) => {
                tokio::time::timeout(WRITE_STALL, send_close(&mut sink, code))
                    .await
                    .unwrap_or_else(|_| tracing::debug!("a media socket's close stalled"));
                return;
            }
            // Detached from its side: the client closed.
            Err(None) => {
                match tokio::time::timeout(WRITE_STALL, sink.close()).await {
                    Ok(Ok(())) => {}
                    Ok(Err(error)) => {
                        tracing::debug!(%error, "a media socket did not close cleanly")
                    }
                    Err(_) => tracing::debug!("a media socket's close stalled"),
                }
                return;
            }
        };
        match tokio::time::timeout(WRITE_STALL, sink.send(Message::Binary(packet.into()))).await {
            Ok(Ok(())) => {}
            Ok(Err(error)) => {
                tracing::debug!(%error, "a media socket could not be written");
                return;
            }
            Err(_) => {
                tracing::debug!("a media socket made no progress: closed");
                return;
            }
        }
    }
}

async fn send_close(sink: &mut SplitSink<WebSocket, Message>, code: u16) {
    let frame = CloseFrame {
        code,
        reason: "".into(),
    };
    if let Err(error) = sink.send(Message::Close(Some(frame))).await {
        tracing::debug!(%error, code, "a media socket's close could not be sent");
        return;
    }
    if let Err(error) = sink.close().await {
        tracing::debug!(%error, "a media socket did not close cleanly");
    }
}

/// Reads on until the client answers the close (RFC 6455 §7.1.1), as the
/// voice gateway does, so the close frame isn't lost to a reset.
async fn read_until_close(stream: &mut SplitStream<WebSocket>) {
    let answered = tokio::time::timeout(CLOSE_GRACE, async {
        while let Some(Ok(message)) = stream.next().await {
            if matches!(message, Message::Close(_)) {
                break;
            }
        }
    })
    .await;
    if answered.is_err() {
        tracing::trace!("a media socket's client did not answer its close");
    }
}

enum Next {
    Packet(Bytes),
    Invalid,
    Closed,
}

/// The next binary message, at most [`MAX_MEDIA_PACKET`] bytes; text is
/// not a packet.
async fn next_packet(stream: &mut SplitStream<WebSocket>) -> Next {
    loop {
        match stream.next().await {
            Some(Ok(Message::Binary(data))) if data.len() <= MAX_MEDIA_PACKET => {
                return Next::Packet(data);
            }
            Some(Ok(Message::Binary(_) | Message::Text(_))) => return Next::Invalid,
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
            // A message over the upgrade's limit is an error; so is a broken
            // connection, where the close then goes nowhere.
            Some(Err(error)) => {
                tracing::debug!(%error, "a media socket could not be read");
                return Next::Invalid;
            }
            Some(Ok(Message::Close(_))) | None => return Next::Closed,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn labels_count_up_in_their_own_range() {
        let first = label(1);
        let far = label(u64::MAX);

        assert_eq!(first.to_string(), "[2001:db8:7463::1]:9");
        assert_eq!(far.to_string(), "[2001:db8:7463:0:ffff:ffff:ffff:ffff]:9");
        assert!(is_label(first) && is_label(far));
        assert!(!is_label(SocketAddr::new(super::super::LABEL_V6, 9)));
        assert!(!is_label("[2001:db8:7464::1]:9".parse().unwrap()));
        assert!(!is_label("192.0.2.1:9".parse().unwrap()));
    }

    /// One link for peer 7 whose queue holds video 300 ms old.
    fn links_with_old_video(now: Instant) -> (MediaLinks, SocketAddr) {
        let queue = SharedQueue::new();
        let video = vec![0x80, opencord_common::video::H264_PAYLOAD_TYPE, 0, 1];
        queue.push(now - Duration::from_millis(300), video);
        let (close, _closed) = oneshot::channel();
        let mut links = MediaLinks::default();
        links.links.insert(
            label(1),
            Link {
                session: "s".to_owned(),
                peer: 7,
                queue,
                close,
                behind: false,
            },
        );
        (links, label(1))
    }

    #[test]
    fn a_stuck_socket_the_peer_moved_away_from_pauses_nothing() {
        let now = Instant::now();
        let (mut links, label) = links_with_old_video(now);

        assert_eq!(links.behind_changes(now, |_, _| false), vec![]);
        assert_eq!(
            links.behind_changes(now, |peer, at| peer == 7 && at == label),
            vec![(7, true)]
        );
        // Moved to UDP while behind: no longer behind, whatever it holds.
        assert_eq!(links.behind_changes(now, |_, _| false), vec![(7, false)]);
    }
}
