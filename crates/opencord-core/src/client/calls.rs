//! This device's voice calls (voice tabs spec §5.1): at most one per server,
//! each with the self flags its server should hold, and the app's focus:
//! which call has the microphone and which are heard. Without a focus (the
//! phone apps, or after `voice_join`), the one call has the microphone and
//! follows `set_voice_self`, as before tabs.

use std::collections::HashMap;
use std::collections::hash_map::Entry;

use opencord_proto::v1 as proto;

use crate::api::types::{VoiceFocus, VoiceState};
use crate::media::{MediaCall, MediaFocus};

/// The most calls a focus may name.
pub(super) const MAX_FOCUS_CALLS: usize = 32;

/// A focus as the session log shows it: which call has the microphone,
/// and whether each call is heard. Servers appear by their log names
/// only.
pub(super) fn describe_focus(focus: &VoiceFocus) -> String {
    use crate::log::alias;

    let mic = focus.mic_server.as_deref().map_or_else(
        || "no microphone".to_owned(),
        |key| format!("microphone in {}", alias::server(key)),
    );
    let calls: Vec<String> = focus
        .calls
        .iter()
        .map(|call| {
            let heard = if call.audible { "heard" } else { "not heard" };
            format!("{} {heard}", alias::server(&call.server_key))
        })
        .collect();
    let calls = if calls.is_empty() {
        "no calls".to_owned()
    } else {
        calls.join(", ")
    };
    format!("{mic}; {calls}")
}

/// One server's call.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct Call {
    pub channel_id: i64,
    /// The self flags this device wants its server to hold.
    pub mute: bool,
    pub deaf: bool,
    /// This device's camera is on in this call.
    pub video: bool,
    /// This device's camera and screen share in this call are paused: the
    /// call doesn't have the microphone (spec §3.9).
    pub video_paused: bool,
    pub stream_paused: bool,
    /// Heard: in the mix.
    pub audible: bool,
    /// The server's side of this device's voice state.
    pub server_mute: bool,
    pub server_deaf: bool,
    pub suppress: bool,
    /// The self flags changed since they were last sent.
    pub self_dirty: bool,
    /// A task is sending them until the server holds them.
    pub self_syncing: bool,
}

impl Call {
    /// A call joined with these self flags: not heard until a focus says.
    pub fn joined(channel_id: i64, mute: bool, deaf: bool) -> Self {
        Self {
            channel_id,
            mute,
            deaf,
            ..Self::default()
        }
    }

    /// The update asking the server for this call's channel and flags; the
    /// pause flags go with the self flags, in the same request.
    pub fn update(&self) -> proto::UpdateVoiceState {
        proto::UpdateVoiceState {
            channel_id: Some(self.channel_id),
            self_mute: self.mute,
            self_deaf: self.deaf,
            self_video: self.video,
            self_stream: false,
            self_video_paused: self.video_paused,
            self_stream_paused: self.stream_paused,
        }
    }

    /// Whether the server holds what this call wants. It keeps a pause
    /// only while the camera is on, or the stream live.
    pub fn held_by(&self, state: &proto::VoiceState) -> bool {
        (state.self_mute, state.self_deaf, state.self_video) == (self.mute, self.deaf, self.video)
            && state.self_video_paused == (self.video && self.video_paused)
            && state.self_stream_paused == (state.self_stream && self.stream_paused)
    }

    /// Takes the server's flags for this call, now in `state`'s channel.
    /// Returns whether it turned the camera off: the AFK channel does, to
    /// someone moved there or whose channel became it.
    pub fn follow(&mut self, channel_id: i64, state: &VoiceState) -> bool {
        let entered = self.channel_id != channel_id || !self.suppress;
        let camera_off = entered && self.drop_refused_camera(state.suppress, state.self_video);
        self.channel_id = channel_id;
        self.server_mute = state.server_mute;
        self.server_deaf = state.server_deaf;
        self.suppress = state.suppress;
        camera_off
    }

    /// The server suppressed this call and holds its camera off though it
    /// was asked on: the AFK channel. Turns it off here too, or it would be
    /// asked for again and again. Returns whether it did.
    pub fn drop_refused_camera(&mut self, suppress: bool, self_video: bool) -> bool {
        let refused = suppress && self.video && !self_video;
        if refused {
            self.video = false;
            self.video_paused = false;
        }
        refused
    }

    /// Mute and deafen as media applies them: the server's too.
    fn effective(&self) -> (bool, bool) {
        (
            self.mute || self.server_mute || self.suppress,
            self.deaf || self.server_deaf,
        )
    }
}

/// The app's focus, once it set one.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct Focus {
    /// The call with the microphone, by server.
    pub mic: Option<String>,
}

/// This device's voice on every server.
#[derive(Debug, Default)]
pub(super) struct Voice {
    /// The calls this device is in, or is getting back into, by server.
    pub calls: HashMap<String, Call>,
    /// Self mute and deafen outside voice: what a call joined with
    /// `voice_join` starts with.
    pub mute: bool,
    pub deaf: bool,
    /// `None` until the app sets one, and again after `voice_join` or
    /// leaving every call.
    pub focus: Option<Focus>,
    /// The user's id on each server, from its last `Ready`.
    pub self_ids: HashMap<String, i64>,
    /// The portal's token for the last screen shared, so sharing it again
    /// can skip the picker.
    pub screen_restore_token: Option<String>,
}

impl Voice {
    /// The call with the microphone: the focus's, or without one the one
    /// call.
    pub fn mic(&self) -> Option<&str> {
        match &self.focus {
            Some(focus) => focus
                .mic
                .as_deref()
                .filter(|key| self.calls.contains_key(*key)),
            None if self.calls.len() == 1 => self.calls.keys().next().map(String::as_str),
            None => None,
        }
    }

    /// The microphone's call, with its server.
    pub fn mic_call(&self) -> Option<(String, &Call)> {
        let key = self.mic()?;
        self.calls.get(key).map(|call| (key.to_owned(), call))
    }

    /// Whether this device is in `channel_id` on `server_key`.
    pub fn in_call(&self, server_key: &str, channel_id: i64) -> bool {
        self.calls
            .get(server_key)
            .is_some_and(|call| call.channel_id == channel_id)
    }

    /// What voice media needs: every call, which are heard and which one
    /// gets the microphone. Without a focus the one call has it and is
    /// heard, with the self flags `set_voice_self` gave.
    pub fn media_focus(&self) -> MediaFocus {
        let without_focus = self.focus.is_none();
        let calls = self
            .calls
            .iter()
            .map(|(key, call)| MediaCall {
                server_key: key.clone(),
                channel_id: call.channel_id,
                audible: without_focus || call.audible,
            })
            .collect();
        let mic = self.mic_call();
        let (muted, deafened) = mic
            .as_ref()
            .map_or((true, false), |(_, call)| call.effective());
        MediaFocus {
            calls,
            mic: mic.map(|(key, _)| key),
            muted,
            deafened,
        }
    }

    /// Self mute and deafen, outside voice and for the next join; without
    /// a focus, the one call's too. The servers whose flags changed.
    pub fn set_self(&mut self, mute: Option<bool>, deaf: Option<bool>) -> Vec<String> {
        self.mute = mute.unwrap_or(self.mute);
        self.deaf = deaf.unwrap_or(self.deaf);
        if self.focus.is_some() {
            return Vec::new();
        }
        let (mute, deaf) = (self.mute, self.deaf);
        self.calls
            .iter_mut()
            .filter_map(|(key, call)| {
                let changed = (call.mute, call.deaf) != (mute, deaf);
                (call.mute, call.deaf) = (mute, deaf);
                changed.then(|| key.clone())
            })
            .collect()
    }

    /// The app's focus: each call's self flags and whether it is heard,
    /// and the microphone's call. Calls it doesn't name keep theirs. The
    /// servers whose flags changed.
    pub fn set_focus(&mut self, focus: VoiceFocus) -> Vec<String> {
        self.focus = Some(Focus {
            mic: focus.mic_server,
        });
        let mut changed = Vec::new();
        for named in focus.calls {
            let Some(call) = self.calls.get_mut(&named.server_key) else {
                continue;
            };
            call.audible = named.audible;
            if (call.mute, call.deaf) != (named.self_mute, named.self_deaf) {
                (call.mute, call.deaf) = (named.self_mute, named.self_deaf);
                if !changed.contains(&named.server_key) {
                    changed.push(named.server_key);
                }
            }
        }
        changed
    }

    /// A call joined in the background (`voice_join_call`): the
    /// microphone stays where it was until a focus names the new call.
    pub fn keep_focus_for_join(&mut self) {
        if self.focus.is_none() {
            self.focus = Some(Focus {
                mic: self.mic().map(str::to_owned),
            });
        }
    }

    /// The server took `joining` on `server_key`: its channel and self
    /// flags. A call already there (a move, or one its voice state put
    /// there first) keeps the server's flags and whether it is heard.
    /// Without a focus, the call follows the self flags as they are now,
    /// changed during the join or not. The focus stays as it is.
    pub fn joined(&mut self, server_key: &str, joining: Call) -> &mut Call {
        let outside = self.focus.is_none().then_some((self.mute, self.deaf));
        let call = match self.calls.entry(server_key.to_owned()) {
            Entry::Occupied(entry) => {
                let call = entry.into_mut();
                call.channel_id = joining.channel_id;
                (call.mute, call.deaf, call.video) = (joining.mute, joining.deaf, joining.video);
                call
            }
            Entry::Vacant(entry) => entry.insert(joining),
        };
        if let Some((mute, deaf)) = outside {
            (call.mute, call.deaf) = (mute, deaf);
        }
        call
    }

    /// What of this device's video media says is paused in `server_key`'s
    /// call; whether that changed its flags.
    pub fn set_paused(&mut self, server_key: &str, camera: bool, screen: bool) -> bool {
        let Some(call) = self.calls.get_mut(server_key) else {
            return false;
        };
        let changed = (call.video_paused, call.stream_paused) != (camera, screen);
        (call.video_paused, call.stream_paused) = (camera, screen);
        changed
    }

    /// The call on `server_key` ended here; with the last one, the focus
    /// goes too.
    pub fn remove(&mut self, server_key: &str) -> Option<Call> {
        let call = self.calls.remove(server_key);
        if self.calls.is_empty() {
            self.focus = None;
        }
        call
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::types::VoiceFocusCall;
    use crate::log::alias;

    fn focus_call(key: &str, mute: bool, deaf: bool, audible: bool) -> VoiceFocusCall {
        VoiceFocusCall {
            server_key: key.to_owned(),
            self_mute: mute,
            self_deaf: deaf,
            audible,
        }
    }

    /// The phone path, and the desktop before its first focus.
    #[test]
    fn joining_where_the_camera_is_refused_leaves_nothing_to_send_again() {
        let mut voice = Voice::default();
        let mut joining = Call::joined(2, false, false);
        joining.video = true;
        let answer = proto::VoiceState {
            channel_id: Some(2),
            suppress: true,
            ..proto::VoiceState::default()
        };
        let call = voice.joined("a", joining);
        assert!(!call.held_by(&answer));
        assert!(call.drop_refused_camera(answer.suppress, answer.self_video));
        assert!(call.held_by(&answer));
    }

    #[test]
    fn being_suppressed_elsewhere_turns_the_camera_off() {
        let mut call = Call::joined(1, false, false);
        call.video = true;
        // A state from before the server heard of the camera changes nothing.
        let mut state = VoiceState {
            user_id: 1,
            channel_id: Some(1),
            self_mute: false,
            self_deaf: false,
            self_video: false,
            self_stream: false,
            server_mute: false,
            server_deaf: false,
            suppress: false,
            self_video_paused: false,
            self_stream_paused: false,
            this_device: true,
        };
        assert!(!call.follow(1, &state));
        assert!(call.video);
        // Moved to where the server keeps it off.
        state.suppress = true;
        assert!(call.follow(2, &state));
        assert!(!call.video);
        assert_eq!(call.channel_id, 2);
        // Without Speak but with the camera allowed, it stays.
        call.video = true;
        state.self_video = true;
        assert!(!call.follow(3, &state));
        assert!(call.video);
    }

    #[test]
    fn a_call_without_a_focus_behaves_as_before() {
        let mut voice = Voice::default();
        voice
            .calls
            .insert("a".to_owned(), Call::joined(5, false, false));

        let before = voice.media_focus();
        let changed = voice.set_self(Some(true), None);
        let after = voice.media_focus();

        assert_eq!(
            before.mic.as_deref(),
            Some("a"),
            "the one call has the microphone"
        );
        assert!(!before.muted && before.calls[0].audible);
        assert_eq!(changed, ["a"]);
        assert_eq!(after.mic.as_deref(), Some("a"));
        assert!(after.muted, "muted: nothing is sent");
    }

    #[test]
    fn a_joining_call_gets_no_frames_until_the_focus_names_it() {
        let mut voice = Voice::default();
        voice
            .calls
            .insert("a".to_owned(), Call::joined(5, false, false));
        voice.set_focus(VoiceFocus {
            calls: vec![focus_call("a", false, false, true)],
            mic_server: Some("a".to_owned()),
        });

        voice.keep_focus_for_join();
        voice.joined("b", Call::joined(6, false, false));
        let joining = voice.media_focus();
        voice.set_focus(VoiceFocus {
            calls: vec![
                focus_call("a", true, true, false),
                focus_call("b", false, false, true),
            ],
            mic_server: Some("b".to_owned()),
        });
        let named = voice.media_focus();

        assert_eq!(joining.mic.as_deref(), Some("a"), "the microphone stays");
        let b = joining.call("b").unwrap();
        assert!(!b.audible, "the new call isn't heard yet");
        assert_eq!(named.mic.as_deref(), Some("b"));
    }

    #[test]
    fn a_first_call_joined_in_the_background_has_no_microphone_yet() {
        let mut voice = Voice::default();

        voice.keep_focus_for_join();
        voice.joined("a", Call::joined(5, false, false));

        assert_eq!(voice.media_focus().mic, None);
    }

    #[test]
    fn pausing_sends_the_pause_flags_with_the_self_flags() {
        let mut voice = Voice::default();
        let mut a = Call::joined(5, false, false);
        a.video = true;
        voice.calls.insert("a".to_owned(), a);
        voice
            .calls
            .insert("b".to_owned(), Call::joined(6, true, true));

        // The microphone moves to b: a is muted and deafened, and its
        // camera pauses.
        let flags = voice.set_focus(VoiceFocus {
            calls: vec![
                focus_call("a", true, true, false),
                focus_call("b", false, false, true),
            ],
            mic_server: Some("b".to_owned()),
        });
        let paused = voice.set_paused("a", true, false);
        let update = voice.calls["a"].update();

        assert_eq!(flags, ["a", "b"]);
        assert!(paused);
        assert_eq!(
            (
                update.self_mute,
                update.self_deaf,
                update.self_video,
                update.self_video_paused
            ),
            (true, true, true, true),
            "one update carries both"
        );
    }

    #[test]
    fn the_server_holds_a_pause_only_with_its_camera_or_stream() {
        let mut call = Call::joined(5, false, false);
        call.video_paused = true;
        call.stream_paused = true;
        let state = proto::VoiceState {
            self_video: false,
            self_video_paused: false,
            self_stream: false,
            self_stream_paused: false,
            ..proto::VoiceState::default()
        };

        assert!(
            call.held_by(&state),
            "no camera, no stream: no pause to hold"
        );
        call.video = true;
        assert!(!call.held_by(&proto::VoiceState {
            self_video: true,
            ..state.clone()
        }));
    }

    #[test]
    fn a_call_moved_to_another_channel_takes_the_flags_it_joined_with() {
        let mut voice = Voice::default();
        let mut a = Call::joined(5, false, false);
        (a.video, a.server_mute, a.audible) = (true, true, true);
        voice.calls.insert("a".to_owned(), a);
        voice.keep_focus_for_join();

        let moved = voice.joined(
            "a",
            Call {
                video: true,
                ..Call::joined(6, true, true)
            },
        );

        assert_eq!(moved.channel_id, 6);
        assert_eq!((moved.mute, moved.deaf, moved.video), (true, true, true));
        assert!(
            moved.server_mute && moved.audible,
            "the server's and the focus's stay"
        );
    }

    #[test]
    fn a_focus_is_logged_by_server_alias_with_the_microphone_and_who_is_heard() {
        let (home, work) = ("home.example:7710", "work.example:7710");
        let focus = VoiceFocus {
            calls: vec![
                focus_call(home, true, true, false),
                focus_call(work, false, false, true),
            ],
            mic_server: Some(work.to_owned()),
        };
        let none = VoiceFocus {
            calls: Vec::new(),
            mic_server: None,
        };
        let (home, work) = (alias::server(home), alias::server(work));

        let line = describe_focus(&focus);

        assert_eq!(
            line,
            format!("microphone in {work}; {home} not heard, {work} heard")
        );
        assert!(!line.contains("example"), "no addresses: {line}");
        assert_eq!(describe_focus(&none), "no microphone; no calls");
    }

    #[test]
    fn leaving_the_last_call_forgets_the_focus() {
        let mut voice = Voice::default();
        voice
            .calls
            .insert("a".to_owned(), Call::joined(5, false, false));
        voice.set_focus(VoiceFocus {
            calls: Vec::new(),
            mic_server: Some("a".to_owned()),
        });

        voice.remove("a");

        assert_eq!(voice.focus, None);
    }
}
