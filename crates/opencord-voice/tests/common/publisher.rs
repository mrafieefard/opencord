//! A client publishing the synthetic test pattern, for the tests that
//! need video.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use opencord_common::permissions::Permissions;
use opencord_media::transport::ConnectOptions;
use opencord_media::transport::{Layer, TrackError, TrackKind, VoiceConnection, VoiceEvent};
use opencord_media::video::pattern::TestPattern;
use tokio::sync::mpsc::UnboundedReceiver;
use tokio::task::JoinHandle;

use super::{CONNECT, Node, join_with, token_with};

pub const VIDEO: u64 = CONNECT | Permissions::VIDEO.bits();

pub fn camera_layers() -> Vec<Layer> {
    let layer = |rid: &str, width, height, fps, max_bitrate| Layer {
        rid: rid.to_owned(),
        width,
        height,
        fps,
        max_bitrate,
    };
    vec![
        layer("l", 320, 180, 15, 150_000),
        layer("m", 640, 360, 30, 500_000),
        layer("h", 1280, 720, 30, 1_500_000),
    ]
}

/// A client sending the test pattern as the node asks: the layers it
/// wants, keyframes on request.
pub struct Publisher {
    pub connection: Arc<VoiceConnection>,
    pub pattern: Arc<Mutex<TestPattern>>,
    /// Every other event it got.
    seen: Arc<Mutex<Vec<VoiceEvent>>>,
    task: JoinHandle<()>,
}

impl Publisher {
    pub async fn start(
        connection: VoiceConnection,
        events: UnboundedReceiver<VoiceEvent>,
        pattern: TestPattern,
    ) -> Result<Self, TrackError> {
        Self::start_as(connection, events, pattern, TrackKind::Camera).await
    }

    pub async fn start_as(
        connection: VoiceConnection,
        mut events: UnboundedReceiver<VoiceEvent>,
        pattern: TestPattern,
        kind: TrackKind,
    ) -> Result<Self, TrackError> {
        connection.publish_track(pattern.request(kind)).await?;
        let connection = Arc::new(connection);
        let pattern = Arc::new(Mutex::new(pattern));
        let seen = Arc::new(Mutex::new(Vec::new()));
        let task = {
            let (connection, pattern, seen) = (
                Arc::clone(&connection),
                Arc::clone(&pattern),
                Arc::clone(&seen),
            );
            tokio::spawn(async move {
                loop {
                    let due = pattern.lock().unwrap().next_due();
                    let wake = due.unwrap_or_else(|| Instant::now() + Duration::from_millis(50));
                    tokio::select! {
                        event = events.recv() => match event {
                            Some(VoiceEvent::Encode { layers, fps_scale, size_scale, .. }) => {
                                pattern.lock().unwrap().encode(&layers, fps_scale, size_scale);
                            }
                            Some(VoiceEvent::KeyframeRequested { layer, .. }) => {
                                pattern.lock().unwrap().keyframe(layer);
                            }
                            Some(other) => seen.lock().unwrap().push(other),
                            None => return,
                        },
                        () = tokio::time::sleep_until(wake.into()) => {
                            let frames = pattern.lock().unwrap().frames(Instant::now());
                            for frame in frames {
                                connection.send_video(frame);
                            }
                        }
                    }
                }
            })
        };
        Ok(Self {
            connection,
            pattern,
            seen,
            task,
        })
    }

    pub fn saw(&self, pick: impl Fn(&VoiceEvent) -> bool) -> bool {
        self.seen.lock().unwrap().iter().any(pick)
    }
}

impl Drop for Publisher {
    fn drop(&mut self) {
        self.task.abort();
    }
}

pub async fn camera_publisher(node: &Node, user_id: i64, track_id: &str) -> Publisher {
    let (connection, events) = join_with(
        node,
        user_id,
        token_with(node, user_id, VIDEO, None),
        ConnectOptions::default(),
    )
    .await;
    Publisher::start(
        connection,
        events,
        TestPattern::new(track_id, camera_layers(), Instant::now()),
    )
    .await
    .unwrap()
}
