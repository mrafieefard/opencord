//! Tells the owner, once, when voice is on and no voice node is left to
//! carry a call (server settings plan, Task 11).
//!
//! The notice goes out when voice is on, other voice nodes are configured,
//! local voice isn't running, and no node has been online for the grace
//! period without a break. The wait counts from the server's start, and
//! starts again each time a node connects, local voice runs, or voice or
//! its nodes are switched off. A node connecting also allows the next
//! notice.

use std::sync::{Arc, Weak};
use std::time::Duration;

use opencord_proto::v1 as proto;
use tokio::task::JoinHandle;
use tokio::time::Instant;
use tokio_util::sync::CancellationToken;

use crate::state::{AppState, Audience};

/// How long every node must be gone before the owner hears of it.
pub const GRACE: Duration = Duration::from_secs(30);

/// How often the watcher looks.
pub const CHECK_EVERY: Duration = Duration::from_secs(1);

/// The notice's key: a newer one replaces an older one in the app.
pub const KEY: &str = "voice.offline";

/// What the watcher sees at one look.
#[derive(Debug, Clone, Copy)]
struct Look {
    /// Voice is on and other nodes are configured.
    expects_nodes: bool,
    local_running: bool,
    node_online: bool,
}

/// When the wait began, and whether this wait already told the owner.
#[derive(Debug)]
struct Wait {
    since: Instant,
    told: bool,
}

impl Wait {
    fn new(now: Instant) -> Self {
        Self {
            since: now,
            told: false,
        }
    }

    /// Whether the owner is told now.
    fn look(&mut self, now: Instant, grace: Duration, look: Look) -> bool {
        if look.node_online || look.local_running || !look.expects_nodes {
            *self = Self::new(now);
            return false;
        }
        if self.told || now.duration_since(self.since) < grace {
            return false;
        }
        self.told = true;
        true
    }
}

/// Starts the watcher with the usual times. It ends with the server.
pub fn start(state: &Arc<AppState>) {
    watch(state, GRACE, CHECK_EVERY);
}

/// Watches until the server shuts down. Holds the state weakly, so the
/// watcher alone never keeps it alive.
pub fn watch(state: &Arc<AppState>, grace: Duration, every: Duration) -> JoinHandle<()> {
    tokio::spawn(run(
        Arc::downgrade(state),
        state.shutdown.clone(),
        grace,
        every,
    ))
}

async fn run(state: Weak<AppState>, shutdown: CancellationToken, grace: Duration, every: Duration) {
    let mut wait = Wait::new(Instant::now());
    let mut interval = tokio::time::interval(every);
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        tokio::select! {
            _ = interval.tick() => {}
            () = shutdown.cancelled() => return,
        }
        let Some(state) = state.upgrade() else {
            return;
        };
        let config = state.config();
        let look = Look {
            expects_nodes: config.voice.enabled && !config.voice.external_nodes.is_empty(),
            local_running: state.voice_nodes.embedded().is_some(),
            node_online: state.voice_nodes.external_online() > 0,
        };
        if wait.look(Instant::now(), grace, look) {
            tell_owner(&state);
        }
    }
}

fn tell_owner(state: &AppState) {
    let Some(owner) = state.guild().meta.owner_id else {
        return;
    };
    tracing::warn!("no voice node is online; the owner is told");
    state.broadcast(
        proto::event::Kind::ServerNotice(proto::ServerNotice {
            key: KEY.to_owned(),
            severity: proto::NoticeSeverity::Warning as i32,
            title: "No voice node is online".to_owned(),
            body: "Nobody can join a call until one connects.".to_owned(),
            action: proto::NoticeAction::TurnOnLocalVoice as i32,
        }),
        Audience::User(owner),
    );
}
