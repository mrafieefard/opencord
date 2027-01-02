//! The app's media socket (voice over TCP, plan Task 8): a WebSocket to the
//! voice gateway's host at the gateway's path plus `/media`, with the
//! gateway's certificate checks. One binary message is one packet. To
//! str0m the socket is one more ICE path between made-up addresses
//! (Decision 10): local `198.51.100.1:<n>`, remote `203.0.113.1:443`.
//!
//! What goes out waits in a [`SharedQueue`], which drops sound and video
//! that waited too long, and the kernel holds little of it
//! ([`limit_unsent`]).

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::time::{Duration, Instant};

use futures_util::{SinkExt, StreamExt};
use opencord_common::low_delay::{SEND_BUFFER, limit_unsent};
use opencord_common::media_queue::{SharedQueue, VIDEO_PAUSE_AGE};
use opencord_common::voice::{MAX_MEDIA_PACKET, MEDIA_PATH};
use opencord_proto::voice::v1 as voice;
use prost::Message as _;
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio_tungstenite::tungstenite::Message;

use super::TransportError;
use super::gateway::{self, GatewayUrl, Socket};

/// The made-up remote address of every media socket.
pub(super) const LABEL_REMOTE: SocketAddr =
    SocketAddr::new(IpAddr::V4(Ipv4Addr::new(203, 0, 113, 1)), 443);
/// The made-up local address of the `n`th media socket.
pub(super) fn label(n: u16) -> SocketAddr {
    SocketAddr::new(IpAddr::V4(Ipv4Addr::new(198, 51, 100, 1)), n)
}

/// Packets read and not yet taken by the connection. A full channel drops
/// what comes, as a full socket buffer would.
const INCOMING: usize = 1024;
/// A layer skipping frames asks for a keyframe at most this often.
const KEYFRAME_EVERY: Duration = Duration::from_secs(5);

/// Packets read from a media socket, with when each arrived.
pub(super) type Incoming = mpsc::Receiver<(Vec<u8>, Instant)>;

/// An open media socket. Dropping it closes it.
pub(super) struct MediaSocket {
    /// What to send; the writer takes it in the queue's order.
    pub queue: SharedQueue,
    /// Each packet as it was read, and when. Ends when the socket closed.
    pub incoming: Incoming,
    task: JoinHandle<()>,
    /// The socket itself, for its send buffer (not on Linux and Android,
    /// where `TCP_NOTSENT_LOWAT` keeps what it holds small whatever the
    /// buffer).
    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    tuning: Option<socket2::Socket>,
}

impl Drop for MediaSocket {
    fn drop(&mut self) {
        self.queue.close();
        // A writer on a frozen socket would wait for ever.
        self.task.abort();
    }
}

impl MediaSocket {
    /// Sets the send buffer to `bytes`, where the buffer is what holds
    /// unsent data (not on Linux and Android).
    #[cfg_attr(
        any(target_os = "linux", target_os = "android"),
        allow(unused_variables, clippy::unused_self)
    )]
    pub fn set_send_buffer(&self, bytes: usize) {
        #[cfg(not(any(target_os = "linux", target_os = "android")))]
        if let Some(socket) = &self.tuning
            && let Err(error) = socket.set_send_buffer_size(bytes)
        {
            tracing::debug!(%error, bytes, "the media socket's send buffer stays as it was");
        }
    }
}

/// Opens the media socket for the voice session `session_id` and says
/// hello with its `secret`.
pub(super) async fn open(
    url: &GatewayUrl,
    fingerprint: Option<[u8; 32]>,
    authority: Option<super::Authority>,
    session_id: &str,
    secret: &[u8],
) -> Result<MediaSocket, TransportError> {
    let media = GatewayUrl {
        path: format!("{}{MEDIA_PATH}", url.path),
        ..url.clone()
    };
    #[cfg_attr(
        any(target_os = "linux", target_os = "android"),
        allow(unused_mut, unused_variables)
    )]
    let mut tuning: Option<socket2::Socket> = None;
    let mut socket = gateway::open_with(&media, fingerprint, authority, MAX_MEDIA_PACKET, |tcp| {
        if let Err(error) = tcp.set_nodelay(true) {
            tracing::warn!(%error, "the media socket keeps Nagle's delay");
        }
        let socket = socket2::SockRef::from(tcp);
        if let Err(error) = limit_unsent(socket, SEND_BUFFER.least) {
            tracing::warn!(%error, "the media socket may hold old packets");
        }
        #[cfg(not(any(target_os = "linux", target_os = "android")))]
        match socket2::SockRef::from(tcp).try_clone() {
            Ok(copy) => tuning = Some(copy),
            Err(error) => {
                tracing::warn!(%error, "the media socket's send buffer can't follow the uplink");
            }
        }
    })
    .await?;
    let hello = voice::MediaHello {
        voice_session_id: session_id.to_owned(),
        media_secret: secret.to_vec(),
    };
    socket
        .send(Message::Binary(hello.encode_to_vec().into()))
        .await
        .map_err(|error| TransportError::Connect(error.to_string()))?;
    let queue = SharedQueue::new();
    let (sender, incoming) = mpsc::channel(INCOMING);
    let task = tokio::spawn(carry(socket, queue.clone(), sender));
    Ok(MediaSocket {
        queue,
        incoming,
        task,
        #[cfg(not(any(target_os = "linux", target_os = "android")))]
        tuning,
    })
}

/// Writes what the queue gives and reads what comes, until either side
/// ends; the incoming channel closes then.
async fn carry(socket: Socket, queue: SharedQueue, incoming: mpsc::Sender<(Vec<u8>, Instant)>) {
    let (mut sink, mut stream) = socket.split();
    let writing = async {
        while let Some(packet) = queue.next().await {
            if let Err(error) = sink.send(Message::Binary(packet.into())).await {
                tracing::debug!(%error, "the media socket could not be written");
                return;
            }
        }
    };
    let reading = async {
        loop {
            match stream.next().await {
                Some(Ok(Message::Binary(data))) => {
                    match incoming.try_send((data.to_vec(), Instant::now())) {
                        Ok(()) => {}
                        Err(mpsc::error::TrySendError::Full(_)) => {
                            tracing::trace!("the connection is behind: a media packet was dropped");
                        }
                        Err(mpsc::error::TrySendError::Closed(_)) => return,
                    }
                }
                Some(Ok(Message::Close(frame))) => {
                    let code = frame.map(|frame| u16::from(frame.code));
                    tracing::info!(?code, "the node closed the media socket");
                    return;
                }
                Some(Ok(_)) => {}
                Some(Err(error)) => {
                    tracing::info!(%error, "the media socket broke");
                    return;
                }
                None => {
                    tracing::info!("the media socket ended");
                    return;
                }
            }
        }
    };
    tokio::select! {
        () = writing => {}
        () = reading => {}
    }
}

/// Whether the send buffer should follow an uplink estimate that is now
/// `estimate`, last followed at `last`: on a change by a quarter or more.
pub(super) fn follows_estimate(last: Option<u64>, estimate: u64) -> bool {
    last.is_none_or(|last| estimate.abs_diff(last) as f64 >= last as f64 * 0.25)
}

/// One layer's frames while the media socket carries the call (plan
/// Decision 9): once its video has waited [`VIDEO_PAUSE_AGE`], frames are
/// skipped before they become packets, and flow again with a keyframe
/// once no video waits.
#[derive(Debug, Default)]
pub(super) struct VideoGate {
    skipping: bool,
    asked: Option<Instant>,
}

/// What to do with one frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) struct Admit {
    pub send: bool,
    /// Ask the encoder for a keyframe of this layer.
    pub keyframe: bool,
}

impl VideoGate {
    /// A frame of this layer; `waiting` is how old the oldest video in the
    /// media socket's queue is, `None` when the call isn't on it.
    pub fn admit(&mut self, now: Instant, keyframe: bool, waiting: Option<Duration>) -> Admit {
        let send = Admit {
            send: true,
            keyframe: false,
        };
        let Some(age) = waiting else {
            self.skipping = false;
            return send;
        };
        if !self.skipping && age > VIDEO_PAUSE_AGE {
            self.skipping = true;
        }
        if !self.skipping {
            return send;
        }
        if age.is_zero() && keyframe {
            self.skipping = false;
            return send;
        }
        let ask = self
            .asked
            .is_none_or(|at| now.saturating_duration_since(at) >= KEYFRAME_EVERY);
        if ask {
            self.asked = Some(now);
        }
        Admit {
            send: false,
            keyframe: ask,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MS: Duration = Duration::from_millis(1);

    #[test]
    fn labels_are_the_made_up_addresses() {
        assert_eq!(label(1).to_string(), "198.51.100.1:1");
        assert_eq!(LABEL_REMOTE.to_string(), "203.0.113.1:443");
    }

    #[test]
    fn the_send_buffer_follows_changes_of_a_quarter() {
        assert!(follows_estimate(None, 1));
        assert!(!follows_estimate(Some(1_000_000), 1_200_000));
        assert!(!follows_estimate(Some(1_000_000), 800_001));
        assert!(follows_estimate(Some(1_000_000), 1_250_000));
        assert!(follows_estimate(Some(1_000_000), 750_000));
    }

    #[test]
    fn video_off_the_media_socket_always_goes() {
        let mut gate = VideoGate::default();
        let now = Instant::now();

        for keyframe in [false, true] {
            assert!(gate.admit(now, keyframe, None).send);
        }
    }

    #[test]
    fn old_video_skips_frames_until_none_waits_then_starts_at_a_keyframe() {
        let mut gate = VideoGate::default();
        let start = Instant::now();
        let at = |ms: u64| start + Duration::from_millis(ms);

        assert!(
            gate.admit(at(0), false, Some(250 * MS)).send,
            "at the limit"
        );
        assert_eq!(
            gate.admit(at(10), false, Some(251 * MS)),
            Admit {
                send: false,
                keyframe: true
            }
        );
        // Still behind, then caught up, but this one isn't a keyframe.
        assert!(!gate.admit(at(50), true, Some(100 * MS)).send);
        assert_eq!(
            gate.admit(at(100), false, Some(Duration::ZERO)),
            Admit {
                send: false,
                keyframe: false
            },
            "one request in 5 s"
        );
        assert!(gate.admit(at(150), true, Some(Duration::ZERO)).send);
        assert!(gate.admit(at(200), false, Some(100 * MS)).send);
    }

    #[test]
    fn a_layer_that_stays_behind_asks_again_after_5_s() {
        let mut gate = VideoGate::default();
        let start = Instant::now();
        let behind = Some(300 * MS);

        let asks: Vec<bool> = [0, 4_999, 5_010, 9_000, 10_010]
            .into_iter()
            .map(|ms| {
                gate.admit(start + Duration::from_millis(ms), false, behind)
                    .keyframe
            })
            .collect();

        assert_eq!(asks, [true, false, true, false, true]);
    }
}
