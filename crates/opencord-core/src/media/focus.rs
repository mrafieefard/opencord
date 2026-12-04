//! Which calls are heard and which one gets the microphone (voice tabs,
//! spec §3.5, §5.1). One audio engine serves every call: its frames go to
//! the microphone's call alone, and what it hears about who speaks goes to
//! the call it came from. The engine's thread calls [`Route`], so nothing
//! here waits.

use std::collections::HashMap;

use opencord_media::audio::capture::EncodedFrame;
use opencord_media::audio::engine::{CallSlot, EngineEvent};
use tokio::sync::mpsc;

/// A call this device is in, as media sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaCall {
    pub server_key: String,
    pub channel_id: i64,
    /// Played: its voices, streams and music are in the mix.
    pub audible: bool,
}

/// Every call, which one gets the microphone, and how it sends.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct MediaFocus {
    pub calls: Vec<MediaCall>,
    /// The server key of the call that gets the microphone's frames.
    pub mic: Option<String>,
    /// The microphone call's mute: self mute, server mute or no Speak
    /// permission.
    pub muted: bool,
    /// The master switch: nothing from any call is heard, and nothing is
    /// sent.
    pub deafened: bool,
}

impl MediaFocus {
    pub fn call(&self, server_key: &str) -> Option<&MediaCall> {
        self.calls.iter().find(|call| call.server_key == server_key)
    }

    /// The microphone's call.
    pub fn mic_call(&self) -> Option<&MediaCall> {
        self.mic.as_deref().and_then(|key| self.call(key))
    }
}

/// What media tells the client, which keeps each server's voice state.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum MediaNotice {
    /// The talk key was down when the microphone moved to this call:
    /// nothing is sent until it is let go and pressed again.
    TalkKeyNeedsRelease { server_key: String, channel_id: i64 },
    /// What of this device's camera and screen share is paused in that
    /// call now.
    PauseChanged {
        server_key: String,
        camera: bool,
        screen: bool,
    },
    /// This device's camera went off by itself in that call (it could not
    /// start again after a pause).
    CameraOff { server_key: String },
}

/// One session's ends of the shared engine.
pub(super) struct Link {
    pub slot: CallSlot,
    pub frames: mpsc::UnboundedSender<EncodedFrame>,
    pub events: mpsc::UnboundedSender<EngineEvent>,
}

/// Where the shared engine's frames and news go.
pub(super) struct Route {
    links: HashMap<String, Link>,
    /// The call with the microphone, by server key.
    mic: Option<String>,
    /// The microphone moved: frames wait for a new talk spurt, so no
    /// spurt is split between two calls.
    fresh_spurt: bool,
    /// The talk key was down when the microphone moved: nothing goes out
    /// until it is let go.
    held_across: bool,
    /// Whether the microphone's call was last told this device talks.
    talking: bool,
    /// News for the whole engine (devices, levels, who speaks): the engine
    /// task's.
    engine: mpsc::UnboundedSender<EngineEvent>,
}

/// Sends to a session or task that may have ended: what was on its way
/// there has nowhere to go, which is fine.
fn deliver<T>(to: &mpsc::UnboundedSender<T>, value: T) {
    if to.send(value).is_err() {
        tracing::trace!(target: "opencord_core::voice", "news for a call that ended");
    }
}

impl Route {
    pub fn new(engine: mpsc::UnboundedSender<EngineEvent>) -> Self {
        Self {
            links: HashMap::new(),
            mic: None,
            fresh_spurt: false,
            held_across: false,
            talking: false,
            engine,
        }
    }

    pub fn link(&mut self, server_key: &str, link: Link) {
        self.links.insert(server_key.to_owned(), link);
    }

    pub fn unlink(&mut self, server_key: &str) {
        self.links.remove(server_key);
    }

    /// The microphone goes to `mic` now; `held`: the talk key is down.
    /// Says whether it moved.
    pub fn set_mic(&mut self, mic: Option<&str>, held: bool) -> bool {
        if self.mic.as_deref() == mic {
            return false;
        }
        // The call it leaves stops showing this device speaking.
        if self.talking
            && let Some(link) = self.mic.as_ref().and_then(|key| self.links.get(key))
        {
            deliver(
                &link.events,
                EngineEvent::Talking {
                    talking: false,
                    priority: false,
                },
            );
        }
        self.talking = false;
        self.mic = mic.map(str::to_owned);
        self.fresh_spurt = true;
        self.held_across |= held;
        true
    }

    /// The talk key was let go: a fresh press talks again.
    pub fn released(&mut self) {
        self.held_across = false;
    }

    /// A frame from the microphone: to the microphone's call only.
    pub fn frame(&mut self, frame: EncodedFrame) {
        if self.held_across {
            return;
        }
        if self.fresh_spurt {
            if !frame.marker {
                return;
            }
            self.fresh_spurt = false;
        }
        if let Some(link) = self.mic.as_ref().and_then(|key| self.links.get(key)) {
            deliver(&link.frames, frame);
        }
    }

    /// The engine's news: talking to the microphone's call, who speaks and
    /// stream delays to their own call, the rest to the engine task.
    pub fn event(&mut self, event: EngineEvent) {
        match event {
            EngineEvent::Talking { talking, .. } => {
                let mic = self.mic.as_ref().and_then(|key| self.links.get(key));
                if let Some(link) = mic {
                    self.talking = talking;
                    deliver(&link.events, event.clone());
                }
                deliver(&self.engine, event);
            }
            EngineEvent::Speaking(changes) => {
                for link in self.links.values() {
                    let own: Vec<_> = changes
                        .iter()
                        .copied()
                        .filter(|(call, _, _)| *call == link.slot)
                        .collect();
                    if !own.is_empty() {
                        deliver(&link.events, EngineEvent::Speaking(own));
                    }
                }
                deliver(&self.engine, EngineEvent::Speaking(changes));
            }
            EngineEvent::StreamDelay { call, .. } => {
                if let Some(link) = self.links.values().find(|link| link.slot == call) {
                    deliver(&link.events, event);
                }
            }
            other => deliver(&self.engine, other),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(position: u64, marker: bool) -> EncodedFrame {
        EncodedFrame {
            payload: vec![1, 2, 3],
            position,
            marker,
            audio_level: 30,
        }
    }

    struct Ends {
        frames: mpsc::UnboundedReceiver<EncodedFrame>,
        events: mpsc::UnboundedReceiver<EngineEvent>,
    }

    impl Ends {
        fn frames(&mut self) -> Vec<u64> {
            std::iter::from_fn(|| self.frames.try_recv().ok())
                .map(|frame| frame.position)
                .collect()
        }

        fn events(&mut self) -> Vec<EngineEvent> {
            std::iter::from_fn(|| self.events.try_recv().ok()).collect()
        }
    }

    fn linked(route: &mut Route, key: &str, slot: u32) -> Ends {
        let (frames, frames_received) = mpsc::unbounded_channel();
        let (events, events_received) = mpsc::unbounded_channel();
        route.link(
            key,
            Link {
                slot: CallSlot(slot),
                frames,
                events,
            },
        );
        Ends {
            frames: frames_received,
            events: events_received,
        }
    }

    #[test]
    fn a_spurt_going_on_when_the_microphone_moves_reaches_neither_call_after() {
        let (engine, _engine_events) = mpsc::unbounded_channel();
        let mut route = Route::new(engine);
        let mut a = linked(&mut route, "a", 1);
        let mut b = linked(&mut route, "b", 2);
        route.set_mic(Some("a"), false);
        route.frame(frame(0, true));
        route.frame(frame(960, false));

        route.set_mic(Some("b"), false);
        route.frame(frame(1_920, false));
        route.frame(frame(2_880, true));

        assert_eq!(a.frames(), [0, 960], "the spurt before the move");
        assert_eq!(b.frames(), [2_880], "only a new spurt reaches the new call");
    }

    #[test]
    fn who_speaks_goes_to_their_own_call() {
        let (engine, mut engine_events) = mpsc::unbounded_channel();
        let mut route = Route::new(engine);
        let mut a = linked(&mut route, "a", 1);
        let mut b = linked(&mut route, "b", 2);

        route.event(EngineEvent::Speaking(vec![
            (CallSlot(1), 7, true),
            (CallSlot(2), 7, false),
        ]));

        assert_eq!(
            a.events(),
            [EngineEvent::Speaking(vec![(CallSlot(1), 7, true)])]
        );
        assert_eq!(
            b.events(),
            [EngineEvent::Speaking(vec![(CallSlot(2), 7, false)])]
        );
        assert!(matches!(
            engine_events.try_recv(),
            Ok(EngineEvent::Speaking(all)) if all.len() == 2
        ));
    }
}
