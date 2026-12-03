# Voice Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tabs in the desktop title row, each with its own place and its own voice call, so one person can be in several calls (on different servers) with exactly one live call that hears and gets the microphone.

**Architecture:** The core keeps several calls by server key, all sharing one audio engine (one capture, one mix with 200 ms crossfades, one echo canceller). The app tells it, in one call (`setVoiceFocus`), which call gets the microphone and which are heard. Camera and screen share pause with their call and resume with it, through two new voice-state flags the server relays. Tabs live in the app only: a calls provider in `core/providers` holds every call, its tab and the live-call rule. The tab feature in `features/tabs` swaps navigation snapshots in and out of the existing providers and draws the strip. `voiceSessionProvider` becomes the live call's view, so most of the app doesn't change.

**Tech Stack:** Rust (`opencord-core`, `opencord-media`, `opencord-server`, protobuf via protox, flutter_rust_bridge), Flutter with Riverpod, the app's design system (`OcIcons`, `OcText`, `context.oc`, `OcSpring`, `OcMenu`).

**Spec:** `docs/superpowers/specs/2026-12-03-voice-tabs-design.md` (behaviour; section numbers below refer to it). Prototype: `docs/superpowers/specs/2026-12-02-voice-tabs-prototype.html` (motion and layout; open it in a browser, it runs on its own).

## Global Constraints

- **Two tracks, two branches:**
  - **Sonnet** works on `feat/voice-tabs` (already made from `origin/beta`, holds the design and prototype) in the main working copy. It opens one **draft** pull request into `beta` at CP1, kept open to the end. Never merge it; the owner merges with a merge commit.
  - **Opus** builds the core on `feat/voice-tabs-core`, branched from CP1's commit, in the worktree `../opencord-voice-core`. Sonnet merges it in at Task 15.
- Every `cargo`, `flutter`, `dart` and `flutter_rust_bridge_codegen` command starts with `source .superpowers/sdd/media/env.sh &&` (each shell is fresh). Run `df -h /` before `.github/check.sh` (the disk is ~98 % full). Never run `cargo clean`.
- After changing `crates/opencord-core/src/api/`, regenerate: `source .superpowers/sdd/media/env.sh && cd app && flutter_rust_bridge_codegen generate`, and commit the generated files with the change. Only the core track does this, before Task 15.
- **You are Sonnet 5.5 in Claude Code. `CLAUDE.md` loads by itself; `GEMINI.md` doesn't.** Read and follow these `GEMINI.md` sections as standing rules: "How to write code here" (all subsections), "Write docs from the code, not from memory", "Reports and the ledger". Ignore its "Current work" and "When you're stuck: ask Claude" (see Working Rules). Don't edit `GEMINI.md`.
- The phone apps don't change. `voice_join` (core) and `joinVoice` (Dart repository) keep their meaning: leave every other call, then join. Nothing in `crates/opencord-mobile/` or `mobile/` changes.
- **One server change only:** Task 1's two pause flags (spec §5.1a). The server still holds one voice state per person per server.
- **Until Task 15 the real app holds one call:** `RustRepository` maps the new methods onto today's core. Judge tabs by tests and showcase scenes on the mock, never by running the real app, until then.
- Design system only:
  - icons: `OcIcons` (all needed exist: `add`, `close`, `graphicEq`, `headphones`, `headsetOff`, `mic`, `micOff`, `volumeUp`, `tag`, `group`, `sync`);
  - text: `OcText`;
  - colours: `context.oc`;
  - shadows: `OcShadows`;
  - motion: `OcSpring` presets;
  - menus: `showOcMenu` / `OcMenuItem` / `OcMenuDivider`;
  - pointer: `Hoverable`.

  No Material `Icons.*`, `InkWell`, `PopupMenuButton` or literal colours.
- Motion rules (owner):
  - layout never overshoots: positions and widths use bounce-0 springs;
  - text never rewraps or re-truncates while it moves: name limits are set at once;
  - closing is faster than opening (`paneOut` 0.2 s vs `move` 0.3 s);
  - no spring on hover.
- Exact copy (no other wording):
  - `New tab`, `Six tabs is the most`, `Close tab`, `Hear in background`, `In another tab`
  - `Your {server name} call moved to this tab. A server holds one call per person.`
  - `Let go and press again to talk in {channel name}.`
  - `Camera paused`, `Screen share paused`, `Camera and screen share paused`, `PAUSED`
  - macOS Window menu: `New Tab`, `Reopen Closed Tab`, `Close Tab` / `Close Window`, `Show Previous Tab`, `Show Next Tab`
  - tooltips as in §3.1: `{channel} · {server}`, then on the next line one of:
    - `Live: others hear you`
    - `Hold {key} to talk in this call`
    - `Talking: only this call hears you`
    - `You muted this call`
    - `You deafened this call`
    - `You hear this call. Your mic stays with the front tab, so it sees you muted`
    - `Set to Hear, but you are deafened`
    - `Deafened while another tab is in front. Right-click to hear it`
    - `Reconnecting`

    then, if paused, a third line with the pause copy above.
- Decisions entry: **D101** in `docs/decisions.md` (D100 is taken by another branch).

## Review Focus

1. **Rapid switching between two calls** (ten switches in two seconds): each server must end holding the flags of the last state, no update may be left refused, and the audio must never jump (each fade reverses from where it is). Tested in Task 5 (`focus_bursts_end_on_the_last_flags_per_server`) and Task 3 (`a_fade_reversed_midway_continues_from_where_it_is`).
2. **Leaving or closing the live call while push to talk is held:** the call that becomes live must get nothing until a fresh press. Tested in Task 4 (`leaving_the_mic_call_while_talking_sends_nothing_to_the_next`).
3. **A camera that can't restart on resume** (unplugged or taken while paused): the camera must go off with today's error, and others must see it off, not stuck on "paused". Tested in Task 4 (`a_camera_that_cannot_resume_goes_off`) and Task 1 (`video_off_clears_its_pause`).
4. **A background call's connection dropping:** it reconnects quietly, its tab shows `sync`, and the live call, the reconnect bar and the sounds don't react. Tested in Task 6 (`a_background_call_reconnecting_leaves_the_live_call_alone`) and Task 13 (badge).
5. **Global mute or deafen hotkey while the front tab has no call:** it must act on the live call from another tab, not on the outside-voice flags. Tested in Task 8 (`mute_in_a_tab_without_a_call_mutes_the_live_call`).
6. **Six tabs at the minimum window width (940 px)** on every platform layout: names shrink, nothing overlaps the `+` or the window buttons. Tested in Task 12 (`six_tabs_fit_at_the_minimum_width`).

## Working Rules

1. **Owners.** Each task has a score (1–5) and an owner.
   - 4–5 belong to Claude Opus, the planner: threads, real time, audio, video, FFI.
   - 1–3 belong to Sonnet 5.5, the implementer.

   Sonnet never starts an Opus task.
2. **Order.**
   - **Sonnet's track:** Tasks 1, 2, CP1, then 6–14 (with CP2 and CP3), without waiting for Opus. Tasks 6–14 depend only on Task 2's interface and mock.
   - **Before Task 15**, Sonnet waits until the ledger says `Core track done at <commit>`. If it doesn't yet, stop and report "waiting for the core track (Tasks 3–5, Opus)".
   - **Opus's track** (Tasks 3–5) starts from CP1's commit and runs alongside Sonnet's.
3. **Ledger:** `.superpowers/sdd/voice-tabs/ledger.md` in the main working copy (git-ignored; created at Task 1). Opus writes to it by its absolute path. One entry per task:
   - the commit;
   - the test command and its RED and GREEN output, pasted;
   - each claimed mutation with its failing output, pasted (or don't claim it);
   - deviations: behaviour, copy, interface or dependency that differs from this plan, or "none".
4. **Mutations.** Every test in this plan names the mutation that must fail it. Run it (make the change, run the test, see it fail, undo) and paste the failure in the ledger.
5. **Checkpoints** CP1–CP4 end Sonnet's milestones. At each:
   - run `source .superpowers/sdd/media/env.sh && .github/check.sh client`; CP1 and CP4 run `.github/check.sh` with no argument, which adds the server's crates;
   - push the branch, and at CP1 open the draft PR (`gh pr create --draft --base beta`);
   - wait for `gh pr checks` to **finish**, read every failure with `gh run view --log-failed`, fix it on the branch;
   - paste the finished checks in the ledger;
   - stop for Opus's review. The next milestone starts only after its PASS.
6. **Greps.** Where a step gives a grep that must come back empty, run it and paste the output (empty) in the ledger.
7. **When stuck** (the same step fails three times, or the plan and the code disagree), stop and write the question at the end of the ledger, then report. Don't guess around it.
8. **Commits:** Conventional Commits (`feat(app): …`, `feat(core): …`, `feat(server): …`, `test(app): …`), each ending with the `Co-Authored-By` line Claude Code gives you.

## Milestones

| Task | What | Score | Owner |
|---|---|---|---|
| **M1 Foundations** | | | |
| 1 | Pause flags in the protocol and the server | 3 | Sonnet |
| 2 | Dart repository interface and mock: `joinCall`, `leaveCall`, `setVoiceFocus`, pause flags; `RustRepository` on today's core | 3 | Sonnet |
| CP1 | | | |
| **Core track** (alongside M2 and M3, on `feat/voice-tabs-core`) | | | |
| 3 | Engine: sources by call, 200 ms crossfades | 5 | Opus |
| 4 | Media: one engine, many sessions, frames to the mic call, push-to-talk release, pause and resume | 5 | Opus |
| 5 | Client and API: calls by server, join/leave one, focus, flags per server; codegen | 5 | Opus |
| **M2 App: calls and tabs state** | | | |
| 6 | `voiceCallsProvider`: calls by tab, live-call rule, Hear, focus | 3 | Sonnet |
| 7 | `voiceTabsProvider`: tabs, navigation snapshots, text places, reopen, next/previous | 3 | Sonnet |
| 8 | `voiceSessionProvider` as the live call; consumers; focus sync | 3 | Sonnet |
| 9 | Sounds for hearing changes | 2 | Sonnet |
| 10 | Voice card, voice rows, toasts | 2 | Sonnet |
| 11 | Paused camera and screen share on tiles and badges | 2 | Sonnet |
| CP2 | | | |
| **M3 The title row** | | | |
| 12 | `+`, divider, strip bounds, tab layout math, keys and the macOS menu | 3 | Sonnet |
| 13 | The tab strip: crumb morph, birth, close, badges | 3 | Sonnet |
| 14 | The tab menu | 2 | Sonnet |
| CP3 | | | |
| **M4 Together** | | | |
| 15 | Merge the core track; `RustRepository` on the new core | 2 | Sonnet |
| 16 | Update restart with tabs and calls | 3 | Sonnet |
| 17 | Review scenes, D101 | 2 | Sonnet |
| 18 | Live check on two servers with mixed latency; final review | 5 | Opus |
| CP4 | | | |

## File Map

Protocol and server:
- `proto/opencord/v1/models.proto` (`VoiceState`), `requests.proto` (`UpdateVoiceState`).
- `crates/opencord-server/src/voice/states.rs`, `handlers/voice.rs`, `voice/streams.rs`.

Rust client (core track):
- `crates/opencord-media/src/audio/engine.rs`, `playback.rs`, `mixer.rs`: sources keyed by `(CallSlot, user_id)`; `set_call_audible` with fades; `remove_call`.
- `crates/opencord-core/src/media.rs`: becomes `media/mod.rs` with `media/session.rs` (one call's node connection and task) and `media/focus.rs` (which call gets frames, push-to-talk release, pause and resume). It's 1,538 lines now.
- `crates/opencord-core/src/video.rs`: pause and resume for the camera and the screen share.
- `crates/opencord-core/src/client.rs`: `Voice` holds calls by server key; join/leave one; focus; flags per server, pause flags with them.
- `crates/opencord-core/src/api/client.rs`, `api/types.rs`: `voice_join_call`, `voice_leave_call`, `voice_set_focus`, `VoiceFocus`, `VoiceFocusCall`, the pause fields on `VoiceState`, event `TalkKeyNeedsRelease`, server keys on this device's camera and screen events.

Dart:
- `app/lib/core/model/voice.dart` (`VoiceFocus`, `VoiceFocusCall`), `misc.dart` (`VoiceParticipant` pause fields).
- `app/lib/core/repository/repository.dart`, `events.dart`, `app/lib/core/rust/rust_repository.dart`, `app/lib/core/mock/mock_repository.dart`.
- Create `app/lib/core/providers/voice_calls.dart`: `OwnCall`, `VoiceCallsState`, `VoiceCallsNotifier`, `voiceCallsProvider`, `focusOf`.
- Modify `app/lib/core/providers/providers.dart`: `voiceSessionProvider` projects the live call.
- `app/lib/core/providers/voice_cues.dart`: hearing scene and `focusCue`.
- Create `app/lib/features/tabs/`:
  - `voice_tabs.dart`: `VoiceTab`, `TextPlace`, `VoiceTabsNotifier`, `voiceTabsProvider`;
  - `tab_layout.dart`: pure layout;
  - `new_tab_button.dart`;
  - `tab_strip.dart`: the widget;
  - `tab_badge.dart`;
  - `tab_menu.dart`.
- `app/lib/features/window/app_title_bar.dart`, `app/lib/features/shell/desktop_shell.dart`, `shortcuts.dart`, `mac_menu_bar.dart`, `navigation.dart`, `navigation_history.dart`, `title_crumb.dart`.
- `app/lib/features/channels/voice_panel.dart`, `voice_channel_row.dart`; `app/lib/features/voice/voice_tile.dart`.
- `app/lib/ui/theme/oc_theme.dart` (`OcShadows.tab`).
- `app/lib/features/updates/restart_note.dart`, `restart_handoff.dart`, `voice_rejoin.dart`.
- Tests under `app/test/unit/voice/`, `app/test/unit/shell/`, `app/test/unit/mock/`, `app/test/widget/shell/`, `app/test/widget/voice/`, `app/test/showcase/voice_tabs_review_test.dart`.

---

## M1 Foundations

### Task 1 (Sonnet, 3): Pause flags in the protocol and the server

**Files:**
- Modify:
  - `proto/opencord/v1/models.proto`
  - `proto/opencord/v1/requests.proto`
  - `crates/opencord-server/src/voice/states.rs`
  - `crates/opencord-server/src/handlers/voice.rs`
  - `crates/opencord-server/src/voice/streams.rs`
  - every struct literal of these messages in other crates (to keep the workspace building)
- Test: the server's voice handler tests (the module holding `joining_needs_connect_and_a_voice_channel` in `voice/states.rs`, or the handler's own tests), using `crates/opencord-server/src/testing/server.rs` (`join(server, seed, invite)`)

**Interfaces:**
- Produces:
  - `VoiceState` gains `bool self_video_paused = 11;` and `bool self_stream_paused = 12;`, each with a comment: "Set while the camera (screen share) is on but paused: its call isn't the one in front on the user's device."
  - `UpdateVoiceState` gains `bool self_video_paused = 6;` and `bool self_stream_paused = 7;`.
  - The server's voice state struct (`states.rs`) gains `self_video_paused: bool, self_stream_paused: bool`, stored from the update and sent in `to_proto`.
- Rules (spec §5.1a):
  - `self_video_paused` is stored as `request.self_video && request.self_video_paused`.
  - `self_stream_paused` is stored only while `self_stream` is true.
  - The function in `streams.rs` that sets `self_stream` to false (line ~256) also sets `self_stream_paused` to false.
  - A change of either flag alone is announced like any other flag change.
- Other crates: `rg -n "UpdateVoiceState \{|proto::VoiceState \{|VoiceState \{" crates/` lists every literal. Add the two fields as `false` (or use `..Default::default()` where the file already does). The core's real use of the flags is Task 5's.

- [ ] **Step 1: Create the ledger** `.superpowers/sdd/voice-tabs/ledger.md` with a header naming this plan; start the Task 1 entry.
- [ ] **Step 2: Write the failing tests**, driving two test clients through real requests and reading the other client's events:
  - `paused_flags_reach_the_others`: A sends `self_video: true, self_video_paused: true`; B's voice state event for A has `self_video_paused == true`. Mutation: don't copy the flag in `to_proto`.
  - `video_off_clears_its_pause`: A sends `self_video: false, self_video_paused: true`; the stored and announced state has `self_video_paused == false`. Mutation: store the request's flag as is.
  - `ending_a_stream_clears_its_pause`: A goes live, sends `self_stream_paused: true`, then the stream ends through the existing stop request; B sees `self_stream == false && self_stream_paused == false`. Mutation: skip the clear in `streams.rs`.
- [ ] **Step 3: Run, see them fail** — `source .superpowers/sdd/media/env.sh && cargo test -p opencord-server voice`
- [ ] **Step 4: Implement**; then `cargo check --workspace --all-targets` (every literal updated).
- [ ] **Step 5: Run** the server tests and `cargo clippy --workspace --all-targets -- -D warnings`.
- [ ] **Step 6: Commit** `feat(server): voice states say when a camera or a screen share is paused`

### Task 2 (Sonnet, 3): Dart repository interface and mock

**Files:**
- Modify:
  - `app/lib/core/model/voice.dart`
  - `app/lib/core/model/misc.dart`
  - `app/lib/core/repository/repository.dart`
  - `app/lib/core/repository/events.dart`
  - `app/lib/core/rust/rust_repository.dart`
  - `app/lib/core/mock/mock_repository.dart`
- Test: `app/test/unit/mock/mock_calls_test.dart` (new)

**Interfaces:**
- Produces:
  - In `voice.dart`:
    - `@immutable class VoiceFocusCall { const VoiceFocusCall({required this.serverKey, required this.selfMute, required this.selfDeaf, required this.audible}); }`
    - `@immutable class VoiceFocus { const VoiceFocus({this.calls = const [], this.micServer}); final List<VoiceFocusCall> calls; final String? micServer; }`
    - both with `==` and `hashCode`.
  - `VoiceParticipant` (`misc.dart`) gains `final bool cameraPaused;` and `final bool screenPaused;` (default false).
  - In `OpencordRepository`:
    - `Future<void> joinCall(String serverKey, int channelId, {required bool muted, required bool deafened});`
    - `Future<void> leaveCall(String serverKey);`
    - `void setVoiceFocus(VoiceFocus focus);`
    - `joinVoice` and `leaveVoice` stay as they are.
  - In `events.dart`:
    - `final class TalkKeyNeedsRelease extends RepoEvent { const TalkKeyNeedsRelease(super.serverKey, this.channelId); final int channelId; }`
    - `OwnCameraChanged`, `CameraStopped` and `OwnScreenShareChanged` take the call's server key as their first argument (`super.serverKey`) instead of `''`. Update every constructor call.
    - A pause is never sent as `OwnCameraChanged(null)` or `OwnScreenShareChanged(null)`: it shows only in `VoiceParticipant.cameraPaused`/`screenPaused`.
- `RustRepository`, until Task 15, on today's core (one call). Import the generated types with the file's existing `as core` prefix.
  - `joinCall` sets self mute and deafen, then calls the existing join.
  - `leaveCall` leaves if that server holds the call.
  - `setVoiceFocus` sets self mute and deafen from the call named by `micServer`.
  - The pause fields stay false. The camera and screen events use the current call's server key.
  - Each interim body carries the comment `// Until the core holds several calls (voice tabs Task 15).`
- Mock behaviour:
  - `_voice` (one call) becomes calls by server key.
  - `joinCall` keeps calls on other servers. On a server with a call, it moves it and emits the voice state as the real server does.
  - `leaveCall` leaves one.
  - `setVoiceFocus` sets each call's participant flags for this user (`selfMute`, `selfDeaf`). Its camera and screen share are paused in calls other than `micServer` and resumed in it. It emits the voice update.
  - `joinVoice` still leaves every call first.
  - The mock's speaking simulation runs only in the focus's `micServer` call.
  - The mock can emit `TalkKeyNeedsRelease` through a test hook, as it does for other simulated events.

- [ ] **Step 1: Start the Task 2 entry in the ledger.**
- [ ] **Step 2: Write the failing tests** in `mock_calls_test.dart`, driving `MockRepository` through its public methods and reading its events (never by building events by hand):

```dart
test('joinCall keeps a call on another server', ...);          // both participants lists hold the user
test('joinCall on a server with a call moves it', ...);         // old channel empty, new one has the user
test('joinVoice still leaves every call', ...);
test('leaveCall leaves only that server', ...);
test('setVoiceFocus shows a heard call muted and the others deafened', ...);
test('setVoiceFocus pauses the camera of a call without the mic and resumes it', ...); // participant.cameraPaused; no OwnCameraChanged(null)
test('own camera and screen events carry their call\'s server key', ...);
```

  Mutations: make `joinCall` call `_leaveVoiceNow()`; make `setVoiceFocus` a no-op; send a pause as `OwnCameraChanged(null)`.
- [ ] **Step 3: Run, see them fail** — `source .superpowers/sdd/media/env.sh && cd app && flutter test test/unit/mock/mock_calls_test.dart`
- [ ] **Step 4: Implement** the model, interface, events, the interim `RustRepository` and the mock.
- [ ] **Step 5: Run** the new tests and `flutter test test/unit test/widget` (all still pass), then `flutter analyze`.
- [ ] **Step 6: Commit** `feat(app): join and leave single calls and set the voice focus`

**CP1.** Run the checks (`.github/check.sh` with no argument, server included) and open the draft PR (Working Rule 5). Its description: what M1 adds, the protocol change, that the core arrives on `feat/voice-tabs-core` at Task 15, and that the PR stays draft until CP4. Opus's review of CP1 starts the core track.

---

## Core track (Opus)

Done in `../opencord-voice-core` on `feat/voice-tabs-core`, from CP1's commit. The worktree shares the target directory: after each merge or branch switch, `touch` the changed crates' `lib.rs` before building, as the shared target can compile against the other checkout's crate. Each task is logged in the main working copy's ledger.

When all three pass, Opus:
- runs `.github/check.sh` in the worktree;
- reviews the track;
- writes `Core track done at <commit>` in the ledger.

### Task 3 (Opus, 5): Engine sources by call, crossfades

**Files:**
- Modify: `crates/opencord-media/src/audio/engine.rs`, `playback.rs`, `mixer.rs` (and any `Command` users)
- Test: the `tests` modules of `engine.rs` / `playback.rs`

**Interfaces:**
- Produces:
  - `pub struct CallSlot(pub u32)` in `audio::engine` (`Copy, Clone, Eq, Hash, Debug`).
  - `AudioEngine::{receive, remove_user, receive_stream, remove_stream, set_stream_volume, set_stream_mute, set_user_volume, set_local_mute, set_priority, receive_music, remove_music}` take `call: CallSlot` as their first argument, other parameters unchanged.
  - New `AudioEngine::set_call_audible(&self, call: CallSlot, audible: bool)`: the call's gain moves over 200 ms, in on `sin(π/2·t)`, out on `cos(π/2·t)`; a reversal midway continues from the current gain (spec §3.5). A new call starts audible at full gain.
  - New `AudioEngine::remove_call(&self, call: CallSlot)`: drops the call's voices, streams and music.
  - `set_deafened` stays the master switch, instant: deafened, nothing from any call is played.
- The echo canceller's reference stays everything played (`Processor::play`), so heard calls are cancelled from the microphone.

- [ ] **Step 1: Write the failing tests**
  - `the_same_user_on_two_calls_is_two_voices`: user 7 on `CallSlot(1)` and user 7 on `CallSlot(2)` with different tones; both are in the mix. Mutation: key sources by user only.
  - `an_inaudible_call_is_not_in_the_mix`: after 200 ms, `set_call_audible(CallSlot(2), false)` has removed call 2's tone and kept call 1's. Mutation: ignore the flag in the mixer.
  - `a_switch_crossfades_over_200_ms`: A goes out and B comes in at t0. Their gains at 0, 100 and 200 ms are (1, 0), (0.707, 0.707) and (0, 1), each ±0.02. Mutation: switch the gain in one step.
  - `a_fade_reversed_midway_continues_from_where_it_is`: reversed at 100 ms, the gain never moves by more than 0.08 between 10 ms blocks. Mutation: restart the ramp from its end value.
  - `removing_a_call_drops_its_voices_streams_and_music`. Mutation: skip music in `remove_call`.
  - `an_inaudible_call_is_not_an_echo_reference`: an inaudible call's sound isn't fed to `processing.render`. Mutation: render before applying the gain.
- [ ] **Step 2: Run them, see them fail** — `source .superpowers/sdd/media/env.sh && cargo test -p opencord-media --lib audio::`
- [ ] **Step 3: Implement**, keeping every existing engine test passing. Update every caller so each commit builds. Today that is `crates/opencord-core/src/media.rs` (`rg -n "AudioEngine|\.receive\(|receive_music|set_user_volume|set_local_mute|receive_stream|remove_user" crates/`). Callers pass a fixed `CallSlot(0)` until Task 4.
- [ ] **Step 4: Run** `cargo test -p opencord-media`, `cargo check --workspace --all-targets` and `cargo clippy --workspace --all-targets -- -D warnings`.
- [ ] **Step 5: Commit** `feat(media): voices from several calls in one engine, crossfaded`

### Task 4 (Opus, 5): One engine, many sessions, pause and resume

**Files:**
- Split `crates/opencord-core/src/media.rs` into `media/mod.rs`, `media/session.rs`, `media/focus.rs`
- Modify `crates/opencord-core/src/video.rs` (pause and resume)
- Test: the tests modules in `media/mod.rs`, `media/focus.rs` and `video.rs`

**Interfaces:**
- Consumes: Tasks 1, 3.
- Produces:
  - `pub struct MediaCall { pub server_key: String, pub channel_id: i64, pub audible: bool }`
  - `pub struct MediaFocus { pub calls: Vec<MediaCall>, pub mic: Option<String>, pub muted: bool, pub deafened: bool }`. `mic` is a server key. `muted` and `deafened` are the mic call's effective flags, server mute and suppress included. `deafened` is the master switch.
  - `Media::on_focus(&self, client: &Client, focus: MediaFocus)` replaces `on_target`. It is applied atomically under the state lock.
  - `MediaEvent::TalkKeyNeedsRelease { server_key: String, channel_id: i64 }`
  - `MediaEvent::PauseChanged { server_key: String, camera: bool, screen: bool }`: what is paused on that call now. The client sends it with the call's self flags (Task 5).
  - `Media::call_engine()` returns the shared engine while any call exists.
- Behaviour:
  - One `AudioEngine` from the first call to the last.
  - A `CallSlot` per server key; a session per call.
  - Encoded frames go to the `mic` session only; none when `mic` is `None`.
  - When `mic` changes:
    - the old connection's speaking flag is cleared (`set_speaking(0)`);
    - the old call's camera and screen share **pause**, and the new call's paused ones **resume** (spec §3.9):
      - camera pause stops capture (`Video::pause_camera`) and keeps the device choice; resume restarts it (`Video::resume_camera`). If it can't start, it goes off as `stop_camera` does today and sends today's camera-ended event;
      - screen pause stops encoding and sending but keeps the capture session (`Video::pause_screen`); resume forces a keyframe first (`Video::resume_screen`);
      - each change sends `PauseChanged`;
    - if push to talk is held, sending stops and stays stopped until a release reaches `set_push_to_talk(false)`, from either path (`on_hotkey` or the API), and `TalkKeyNeedsRelease` is sent once.
  - The soundboard, the recorder's capture tap, local media, `video.set_audio_engine` and the mic test use the shared engine.

- [ ] **Step 1: Write the failing tests**
  - `frames_reach_only_the_mic_call`: two sessions; focus `mic = a`; frames go to `a` only; focus `mic = b`; to `b` only. Mutation: send to every session.
  - `a_held_talk_key_needs_a_fresh_press_after_the_mic_moves`: hold, move `mic`, assert no frames on either, release, press, frames on the new one; `TalkKeyNeedsRelease` once. Mutation: carry `push_to_talk_held` over.
  - `leaving_the_mic_call_while_talking_sends_nothing_to_the_next` (Review Focus 2). Mutation: reset the guard on leave.
  - `the_old_mic_call_stops_showing_speaking`. Mutation: skip `set_speaking(0)`.
  - `the_engine_lives_from_the_first_call_to_the_last`. Mutation: stop it when one of two calls leaves.
  - `the_camera_pauses_with_its_call_and_resumes_after`: on the test pattern source, frames stop and the capture is closed while paused, then frames come back; `PauseChanged` both ways. Mutation: stop the camera instead of pausing.
  - `a_paused_screen_share_resumes_with_a_keyframe`: the first picture sent after resume is a keyframe; no picker or new capture opened. Mutation: resume without forcing one.
  - `a_camera_that_cannot_resume_goes_off` (Review Focus 3): the resume fails; the camera-ended event fires and `PauseChanged { camera: false }`. Mutation: leave it paused.
- [ ] **Step 2: Run them, see them fail** — `cargo test -p opencord-core --lib media:: video::`
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `cargo test -p opencord-core --lib` and clippy.
- [ ] **Step 5: Commit** `feat(core): several voice sessions on one audio engine; video pauses with its call`

### Task 5 (Opus, 5): Calls by server, focus, flags per server

**Files:**
- Modify: `crates/opencord-core/src/client.rs`, `convert.rs`, `api/client.rs`, `api/types.rs` (`CoreEventPayload`, `VoiceState`), and the generated bindings
- Test: client tests; core integration tests against the test server where voice already has some

**Interfaces:**
- Consumes: Tasks 1, 4.
- Produces (FRB):
  - `pub async fn voice_join_call(server_key: String, channel_id: i64, muted: bool, deafened: bool) -> Result<VoiceState, CoreError>`
  - `pub async fn voice_leave_call(server_key: String) -> Result<(), CoreError>`
  - `pub fn voice_set_focus(focus: VoiceFocus) -> Result<(), CoreError>`
  - `pub struct VoiceFocus { pub calls: Vec<VoiceFocusCall>, pub mic_server: Option<String> }`
  - `pub struct VoiceFocusCall { pub server_key: String, pub self_mute: bool, pub self_deaf: bool, pub audible: bool }`
  - The API `VoiceState` gains `self_video_paused: bool` and `self_stream_paused: bool`, from the protocol.
  - `CoreEventPayload::TalkKeyNeedsRelease { channel_id: i64 }`, with the server key carried the way other per-server events carry it.
  - This device's camera and screen-share events carry the server key of their call (Task 2's Dart events expect it).
- Behaviour:
  - `Voice` holds calls by server key, each with its channel, server-side flags, pause flags and its own self-flag sync state (`self_dirty`, `self_syncing`).
  - `send_self_flags` / `sync_self_flags` (D98) run per server, with their coalescing and retry. The pause flags ride in the same `UpdateVoiceState`.
  - `voice_join` keeps leaving every other call (the phone path).
  - `voice_set_focus` stores each call's wanted flags, sends the ones that changed, and gives media its `MediaFocus`.
  - **Without a focus** (none set yet, or reset by `voice_join`), media derives it from the one call as today: mic, audible, `set_voice_self`'s flags. This is the phone path and the desktop's start-up rejoin.
  - **A `voice_join_call` in flight:** the new call joins with the flags given, is inaudible and gets no frames. The mic stays with the old focus's call until a focus names the new one.
  - `voice_leave` leaves all.
  - `OwnVoiceChanged` stays per server.
  - The idle reporter reports to every server with a call.

- [ ] **Step 1: Write the failing tests**
  - `joining_a_call_keeps_calls_on_other_servers`. Mutation: leave the other.
  - `voice_join_still_leaves_every_other_call`. Mutation: make it keep them.
  - `leaving_one_call_keeps_the_others`.
  - `focus_sends_each_server_its_own_flags` (live: own flags; heard: mute; other: mute and deaf, per spec §3.5's table).
  - `focus_bursts_end_on_the_last_flags_per_server` (Review Focus 1: ten focus changes in 2 s, the server's state equals the last). Mutation: drop the coalescing.
  - `a_call_without_a_focus_behaves_as_before`: `voice_join` then `set_voice_self(mute)`; frames flow unmuted before, none after. Mutation: never derive the default.
  - `a_joining_call_gets_no_frames_until_the_focus_names_it`. Mutation: make a new call the mic on join.
  - `pausing_sends_the_pause_flags_with_the_self_flags`: one `UpdateVoiceState` carries both. Mutation: send pause flags in a request of their own.
- [ ] **Step 2: Run, see them fail.**
- [ ] **Step 3: Implement; regenerate bindings** (`cd app && flutter_rust_bridge_codegen generate`). The interim `RustRepository` may need the generated names it already uses kept; don't change Dart beyond what codegen writes.
- [ ] **Step 4: Run** `cargo test -p opencord-core` and clippy; `cd app && flutter analyze` (the generated Dart compiles).
- [ ] **Step 5: Commit** `feat(core): several calls, a voice focus and self flags per server`

---

## M2 App: calls and tabs state

### Task 6 (Sonnet, 3): Calls by tab and the live call

**Files:**
- Create: `app/lib/core/providers/voice_calls.dart`
- Test: `app/test/unit/voice/voice_calls_test.dart`

**Interfaces:**
- Consumes: Task 2.
- Produces:
  - `@immutable class OwnCall` with `copyWith`:
    - `tabId` (int), `serverKey`, `channelId`;
    - `muted`, `deafened`, `mutedBeforeDeafen`, `hear`;
    - `camera`, `screensharing` (what the user turned on in this call);
    - `reconnecting`.
  - `@immutable class VoiceCallsState`:
    - fields: `Map<int, OwnCall> byTab`, `int frontTab`, `List<int> liveOrder` (tab ids, newest first), and the outside-voice flags `muted`, `deafened`, `mutedBeforeDeafen`;
    - getters: `OwnCall? get live`, `bool hears(OwnCall c)`, `OwnCall? onServer(String key)`, `OwnCall? inChannel(String key, int channelId)`.
  - `VoiceFocus focusOf(VoiceCallsState s)`, a top-level pure function.
  - `class VoiceCallsNotifier extends Notifier<VoiceCallsState>` with:
    - `Future<bool> join(int tabId, String serverKey, int channelId)`; returns whether a call moved between tabs.
    - `Future<void> leave(int tabId)`
    - `Future<void> leaveAll()`
    - `void setFront(int tabId)`
    - `void removeTab(int tabId)` (leaves its call)
    - `Future<void> toggleMute()`, `Future<void> toggleDeafen()`
    - `void setHear(int tabId, bool on)`
    - `void apply(OwnVoiceChanged e)`
    - `void connectionChanged(String serverKey, bool reconnecting)`
    - `void cameraChanged(String serverKey, {required bool on})`, `void screenShareChanged(String serverKey, {required bool on})`
    - `Future<void> restoreSelf({required bool muted, required bool deafened})`
  - `voiceCallsProvider`.
- Rules (spec §3.4, §3.5), each a test:
  - **live** = the front tab's call; else the first id in `liveOrder` whose tab has a call. Every time the front tab holds a call, it moves to the head of `liveOrder`.
  - **`hears`**: the live call unless it is deafened; another call when `hear` is on and the live call (or, with none, the outside flags) isn't deafened.
  - **`focusOf`**: one `VoiceFocusCall` per call. Live: its own `muted`/`deafened`. Heard: `selfMute: true, selfDeaf: false`. Other: both true. `audible` = `hears`. `micServer` = the live call's server.
  - **`join`**:
    - a tab with a call in this exact channel: nothing (the caller switches tabs, Task 10);
    - a call on the same server in another tab: it moves to `tabId` with its flags, `hear`, `camera` and `screensharing`, through `joinCall` (the server moves it);
    - `tabId` holds a call on another server: `leaveCall` first;
    - a new call starts with the outside flags and camera and screen share off.
  - **`toggleMute` / `toggleDeafen`** act on `live` (outside flags when none), with today's rules: unmuting while deafened undeafens; deafening remembers mute; undeafening restores it.
  - **`apply(OwnVoiceChanged)`**: the call on that server moves channel, or goes.
  - **Camera and screen share stay on** for a call that loses the live spot. The core pauses them; the call remembers them.

- [ ] **Step 1: Write the failing tests** (a `ProviderContainer` with the mock repository; assert on state and on the mock's recorded calls):

```dart
test('the front tab\'s call is live', ...);
test('a tab without a call keeps the last live call live', ...);           // spec §3.5, owner rule 11
test('leaving the live call makes the one before it live', ...);
test('deafening the live call silences heard calls', ...);                 // hears() false for a heard call
test('focusOf: live own flags, heard mute only, others mute and deaf', ...);
test('joining on a server with a call in another tab moves it there', ...);
test('mute in a tab without a call mutes the live call', ...);             // Review Focus 5 (named in Task 8 too)
test('a background call reconnecting leaves the live call alone', ...);    // Review Focus 4: live unchanged, reconnecting flag set
test('a call that loses the live spot keeps its camera on', ...);
```

  Mutations: `live` ignores `liveOrder`; `hears` ignores the live call's deafen; `focusOf` sends `selfDeaf: false` for unheard calls.
- [ ] **Step 2: Run, see them fail** — `flutter test test/unit/voice/voice_calls_test.dart`
- [ ] **Step 3: Implement.** `connectionChanged` is fed from `VoiceConnectionChanged` for calls that aren't live, and `cameraChanged`/`screenShareChanged` from the camera and screen events by server key (Task 8 wires them).
- [ ] **Step 4: Run, pass.**
- [ ] **Step 5: Commit** `feat(app): calls by tab and the live call rule`

### Task 7 (Sonnet, 3): Tabs and navigation snapshots

**Files:**
- Create: `app/lib/features/tabs/voice_tabs.dart`
- Modify: `app/lib/features/shell/navigation.dart`, `navigation_history.dart`
- Test: `app/test/unit/shell/voice_tabs_test.dart`

**Interfaces:**
- Consumes: Task 6 (`setFront`, `removeTab`, `join`).
- Produces:
  - `sealed class TextPlace` with `ChannelPlace(serverKey, channelId)`, `ConversationPlace(peer)`, `FriendsPlace()`.
  - `@immutable class VoiceTab { id (int), TextPlace? text, Selection selection, HistoryState history, FriendsTab friendsTab }`.
  - `@immutable class VoiceTabsState { List<VoiceTab> tabs; int front; }`, where `tabs[0]` exists from the start with id 1.
  - `class VoiceTabsNotifier extends Notifier<VoiceTabsState>` with:
    - `int add()`: a new tab after the last, in front. Refused at 6 (returns -1).
    - `void activate(int id)`
    - `void activateIndex(int index)`: 0–7 by position; `8` means the last tab. Past the end, nothing.
    - `void next()`, `void previous()`: wrapping.
    - `void close(int id)`: refused when it is the only tab. If it is in front, its right neighbour comes to the front, else its left. It pushes a closed-tab record and calls `voiceCalls.removeTab`.
    - `int reopenClosed()`: the last record, at its old index (clamped), with its place, history and text place. Refused at 6 tabs or with no records (returns -1). Its call is rejoined (`voiceCalls.join` with the call's flags and `hear`) unless another tab has a call on that server (spec §3.10).
  - `voiceTabsProvider`.
  - `const maxTabs = 6, maxClosedTabs = 10;`
  - In `navigation.dart`: `NavigationNotifier.restore(Selection s)` (sets and saves).
  - In `navigation_history.dart`: `NavigationHistory.restore(HistoryState s)`. It must not push an entry: set `_stepping` around it, as `_applyEntry` does.
- Behaviour:
  - The front tab's place lives in `navigationProvider`, `friendsTabProvider` and `navigationHistoryProvider`. `VoiceTab.selection`, `.history` and `.friendsTab` are only read for tabs not in front.
  - `activate`:
    - saves the three into the outgoing tab;
    - restores the incoming tab's;
    - calls `voiceCalls.setFront(id)`.
  - `add`:
    - the new tab's selection opens the outgoing tab's text place (a `ChannelPlace` opens that channel; a conversation opens it; friends opens home);
    - its history starts with that one entry.
  - The front tab's `text` updates when `navigationProvider` changes to a text-like channel (`ChannelKind.isTextLike`), a conversation, or friends. A voice channel leaves it as it was.
  - Closed-tab records hold the tab, its index and its call (server, channel, flags, `hear`), for this session only.

- [ ] **Step 1: Write the failing tests:**

```dart
test('activating a tab restores its place and history', ...);   // back target is the tab's own
test('a new tab opens on the text place of the tab it came from', ...);
test('opening a voice channel keeps the text place', ...);
test('a seventh tab is refused', ...);
test('closing the front tab brings its right neighbour, or its left when last', ...);
test('closing a tab leaves its call', ...);                      // mock recorded leaveCall
test('next and previous wrap; activateIndex(8) is the last tab', ...);
test('reopening brings the tab back at its place and rejoins its call', ...);
test('reopening skips the call when another tab has one on that server', ...);
```

  Mutations: `activate` skips the history restore; `restore` pushes an entry; `reopenClosed` always rejoins.
- [ ] **Step 2: Run, see them fail.** **Step 3: Implement.** **Step 4: Run, pass.**
- [ ] **Step 5: Commit** `feat(app): tabs keep their own place and history`

### Task 8 (Sonnet, 3): The live call as the voice session

**Files:**
- Modify: `app/lib/core/providers/providers.dart` (`VoiceSession`, `VoiceSessionNotifier`, `voiceSessionProvider`, `VoiceConnectionNotifier`, the stats notifiers), and the consumers listed below
- Create: `app/lib/core/providers/voice_focus_sync.dart` (`voiceFocusSyncProvider`, kept alive by the shell like `voiceCuesProvider`)
- Test: `app/test/unit/voice/voice_session_live_test.dart`

**Interfaces:**
- Consumes: Tasks 6 and 7.
- Produces:
  - `voiceSessionProvider` keeps type `VoiceSession` and its fields, all from `voiceCallsProvider.live` (`serverKey`, `channelId`, `muted`, `deafened`, `camera`, `screensharing`), or the outside flags when there is no live call.
  - `VoiceSessionNotifier` methods act on the live call, through `voiceCallsProvider`:
    - `join(serverKey, channelId)` → `voiceCalls.join(front tab, …)`
    - `leave()` → leave the live call
    - `toggleMute`, `toggleDeafen`, `restoreSelf`
    - `toggleCamera` as today, on the live call
  - `cameraChanged({required bool on})` and `screenShareChanged({required bool on})` are replaced by the server-keyed versions on `VoiceCallsNotifier`, fed from the events' `serverKey` (`rg -n "cameraChanged\(|screenShareChanged\(" app/lib` lists the callers to move).
  - `voiceFocusSyncProvider` listens to `voiceCallsProvider` and calls `repository.setVoiceFocus(focusOf(state))` whenever the focus changes (compare with `==`, send only on change).
- Consumers to change, each to read `voiceCallsProvider.inChannel(server, channel) != null` because they ask "am I in this channel" (a call in another tab counts):
  - `voice_channel_row.dart:280` (`_watch`): call `goToCall` (Task 10) first; join only when no tab holds the call.
  - `voice_view.dart:45` (`connected`): show the call view, not the join prompt.
  - `chat_header.dart:303` (`inCall`).
  - `music_access.dart:78` (`musicAccessProvider`'s check that you're in the music's channel).

  Everything else keeps `voiceSessionProvider`, because it means the call you talk in:
  - the user panel, tray, macOS menu bar, soundboard, voice controls, dock, mic test, composer, desktop shell intents and the reconnect bar;
  - `music_access.dart:111` (the music shown when no voice channel is open: the live call's);
  - `activity_sessions.dart:71`, `stream_state.dart:53` (both reset when the live call changes);
  - `user_audio.dart:31` (the volume menu for the live call's members; the core already keeps volumes per server);
  - `activity_picker.dart:70`.

  If reading one of these shows the classification is wrong, follow the question it answers and note it in the ledger as a deviation.
- `VoiceConnectionNotifier` and the stats notifiers follow the live call. `VoiceConnectionChanged` for other calls goes to `voiceCalls.connectionChanged` (reconnecting while the phase isn't connected).

- [ ] **Step 1: Write the failing tests:**

```dart
test('the voice session is the live call', ...);
test('mute in a tab without a call mutes the live call', ...);   // Review Focus 5, through VoiceSessionNotifier.toggleMute
test('the session shows the live call\'s camera; a background call keeps its own', ...);
test('the focus is sent once per change', ...);                  // mock records setVoiceFocus
test('a background call reconnecting doesn\'t show the reconnect bar', ...);
```

  Mutations: the session reads the front tab's call instead of `live`; the sync sends on every rebuild.
- [ ] **Step 2: Run, see them fail. Step 3: Implement. Step 4: Run** the new tests and `flutter test test/unit test/widget` (everything else still passes; update a test only where the behaviour changed on purpose, and list it in the ledger).
- [ ] **Step 5: Grep:** `rg -n "voiceSessionProvider" app/lib/features/voice/voice_view.dart app/lib/features/chat/chat_header.dart` must come back empty; in `voice_channel_row.dart` and `music_access.dart` only the kept uses remain (paste the hits).
- [ ] **Step 6: Commit** `feat(app): the voice session follows the live call`

### Task 9 (Sonnet, 2): Sounds for hearing changes

**Files:**
- Modify: `app/lib/core/providers/voice_cues.dart`
- Test: `app/test/unit/voice/voice_cues_test.dart` (add to it if it exists, else create)

**Interfaces:**
- Consumes: Task 6 (`VoiceCallsState`, `hears`).
- Produces:
  - `@immutable class EarScene { final Set<String> heard; final String talkTo; }`. `heard` holds `'$server|$channel'` keys. `talkTo` is the live call's key when it is neither muted nor deafened, else `''`.
  - `EarScene earOf(VoiceCallsState s)`
  - `VoiceCue? focusCue(EarScene before, EarScene after)`, implementing spec §3.7's three rules in order.
- Behaviour:
  - `cueSceneProvider` keeps following the live call through `voiceSessionProvider` (others joining and leaving, streams: the live call only).
  - `voiceCuesProvider` also listens to `earOf(voiceCallsProvider)`. When `cuesBetween` yields a join or leave for the same change, `focusCue` is skipped. That's spec §3.7: a join or leave plays only its own sound, and a change that only moves the live call makes no join or leave.
  - Muted groups (`cuePrefsProvider`) are respected for both.
  - The cue plays at once; the voices crossfade in the engine (Task 3), nothing in Dart.

- [ ] **Step 1: Write the failing tests:**

```dart
test('starting to hear a call plays undeafen', ...);
test('a call going quiet with nothing new plays deafen', ...);
test('only the mic reaching a call plays unmute', ...);
test('nothing changing plays nothing', ...);
test('joining on a server with a call elsewhere plays only join', ...);   // drive VoiceCallsNotifier.join, collect playCue
test('a muted group stays silent', ...);
```

  Mutations: swap rules 1 and 2; drop the join guard.
- [ ] **Step 2: Run, fail. Step 3: Implement. Step 4: Run, pass. Step 5: Commit** `feat(app): sounds when what you hear changes`

### Task 10 (Sonnet, 2): Voice card, voice rows, toasts

**Files:**
- Modify: `app/lib/features/channels/voice_panel.dart`, `voice_channel_row.dart`, and the `joinVoice(context, ref, …)` helper they call
- Test: `app/test/widget/channels/voice_tabs_card_test.dart`

**Interfaces:**
- Consumes: Tasks 6–8.
- Produces:
  - `Future<bool> goToCall(WidgetRef ref, String serverKey, int channelId)`: if a tab holds that call, `activate` it and `openChannel(serverKey, channelId)` there. Returns whether it did.
- Behaviour:
  - Voice row tap and the card's channel line call `goToCall` first, and join only when it returns false.
  - The card shows the live call in every tab. Under the channel line, `In another tab` when the live call's tab isn't in front; the card's title is `textMuted` when the live call isn't heard. It never lists heard calls.
  - When `voiceCalls.join` returns that a call moved between tabs, a toast with the exact copy, using the app's existing toast/snack helper.
  - On `TalkKeyNeedsRelease`, a toast with the exact copy and the live call's channel name.

- [ ] **Step 1: Write the failing widget tests:**

```dart
testWidgets('tapping a call held by another tab switches to that tab', ...);
testWidgets('the card says In another tab when the live call is elsewhere', ...);
testWidgets('moving a call shows the move toast', ...);
testWidgets('TalkKeyNeedsRelease shows the release toast', ...);   // emitted through the mock's test hook
```

  Mutation: the row joins without asking `goToCall`.
- [ ] **Step 2–4: fail, implement, pass. Step 5: Commit** `feat(app): the voice card and rows know about tabs`

### Task 11 (Sonnet, 2): Paused camera and screen share

**Files:**
- Modify: `app/lib/features/voice/voice_tile.dart` (the video tile and the `LIVE` badge near line 456), and wherever the channel list draws a member's `LIVE` badge (`rg -n "'LIVE'" app/lib`)
- Test: `app/test/widget/voice/paused_video_test.dart`

**Interfaces:**
- Consumes: Task 2 (`VoiceParticipant.cameraPaused`, `.screenPaused`).
- Produces: in `voice_tile.dart`, `class PausedVideoOverlay extends StatelessWidget { const PausedVideoOverlay({super.key, required this.label}); }`, drawn over a paused camera or screen tile (spec §3.9):
  - the last frame stays, dimmed to 40 % (the tile's existing texture under a 60 % `scrim`-coloured layer, or `Opacity(0.4)` on the texture);
  - a centred pill: `label` in `OcText.meta`, `elevated` background, radius 8, padding 6 × 10;
  - the label is `Camera paused` on a camera tile and `Screen share paused` on a stream tile;
  - the same overlay on the user's own tile.
- The `LIVE` badge reads `PAUSED` for a paused stream, in `textMuted` on `selected`, in the tile and in the channel list.

- [ ] **Step 1: Write the failing widget tests:**

```dart
testWidgets('a paused camera tile shows Camera paused over a dimmed frame', ...);
testWidgets('a paused stream tile shows Screen share paused', ...);
testWidgets('a paused stream\'s badge reads PAUSED in the tile and the list', ...);
testWidgets('resuming removes the overlay', ...);   // flip the participant back through the mock
```

  Mutation: the overlay keyed on `camera` instead of `cameraPaused`.
- [ ] **Step 2–4: fail, implement, pass. Step 5: Commit** `feat(app): paused cameras and screen shares say so`

**CP2.** As CP1 (`.github/check.sh client`). Also paste in the ledger showcase screenshots (on the mock) of the card in a tab without a call and of a paused screen share tile.

---

## M3 The title row

### Task 12 (Sonnet, 3): `+`, divider, strip bounds, layout math, keys

**Files:**
- Modify:
  - `app/lib/features/window/app_title_bar.dart`
  - `app/lib/features/shell/shortcuts.dart`
  - `desktop_shell.dart` (title bar construction near line 512)
  - `mac_menu_bar.dart` (the Window menu, line ~291)
- Create: `app/lib/features/tabs/tab_layout.dart`, `app/lib/features/tabs/new_tab_button.dart`
- Test: `app/test/unit/shell/tab_layout_test.dart`, `app/test/widget/shell/title_bar_tabs_test.dart`

**Interfaces:**
- Consumes: Task 7.
- Produces:
  - `@immutable class StripBounds { final double start; final double end; final double plusX; }`, in title-row pixels:
    - `start` = arrows' left + 58 + 8 (arrows: two 28 px buttons and 2 px);
    - `end` = `plusX − 8`.
  - `AppTitleBar` gains `Widget Function(StripBounds bounds)? strip` and `Widget? plus`. It places `plus` at `plusX`, y 6, and the divider, per spec §3.1:
    - Windows: divider at window width − 138 − 8, 1 × 16 at y 12, `border` colour; `plusX` = divider − 8 − 28.
    - Linux, buttons right: divider at the buttons' left edge − 7, same `plusX` rule.
    - Linux, buttons left, and macOS (fullscreen too): `plusX` = width − 8 − 28, no divider.
  - `class NewTabButton extends ConsumerWidget` in `new_tab_button.dart`:
    - an `OcIconButton` of `OcIconButtonSize.compact` (28 px hit area) with `OcIcons.add` (`onPressed: null` disables it);
    - tooltip `New tab`;
    - disabled with the tooltip `Six tabs is the most` when there are `maxTabs` tabs;
    - pressed, it calls `voiceTabsProvider.notifier.add()`.
  - `List<TabSlot> layoutTabs({required List<double> naturalNameWidths, required StripBounds bounds})`, where `@immutable class TabSlot { final double x; final double width; final double nameWidth; }`:
    - width = 79 + nameWidth;
    - gap 4, starting at `bounds.start`;
    - every name is capped at 140; if the total exceeds `end − start`, the cap drops by 2 down to 32;
    - the cap applies to all names alike.
  - `const tabFixedWidth = 79.0, tabGap = 4.0, tabNameMax = 140.0, tabNameMin = 32.0;`
- Keys (spec §3.10):
  - Intents in `shortcuts.dart`: `NewTabIntent`, `CloseTabIntent`, `ReopenTabIntent`, `NextTabIntent`, `PreviousTabIntent`, `TabAtIntent(int index)` (0–7, 8 = last).
  - Activators per the table in §3.10. Use the file's `primary(...)` helper for the `Ctrl`/`⌘` ones. Add the platform-specific ones (`Ctrl+Tab`, `Ctrl+PageDown`, `⌃Tab`, `⇧⌘]`, `⌥⌘→`, and their reverses) only on their platforms.
  - Handled in `desktop_shell.dart`'s actions like `ToggleMuteIntent`, calling Task 7's methods.
  - The keys must reach the shell while a text field has focus: test it from the composer. They must not swallow other keys: an `Intent` with no match returns nothing.
  - macOS: the menu bar's Window menu owns `⌘T`, `⇧⌘T`, `⌘W`, `⇧⌘[`, `⇧⌘]`, with items `New Tab`, `Reopen Closed Tab`, `Close Tab` (with one tab it reads `Close Window` and closes the window as today), `Show Previous Tab`, `Show Next Tab`. Don't bind the same keys again in `shortcuts.dart` on macOS; one owner per key.
  - `Ctrl+W` with one tab does nothing on Windows and Linux.

- [ ] **Step 1: Write the failing tests:**

```dart
test('tabs start after the arrows with a gap of 4', ...);        // x0 == start; x1 == x0 + 79 + n0 + 4
test('names cap at 140', ...);
test('six_tabs_fit_at_the_minimum_width', ...);                  // Review Focus 6: 940 px, every platform; last.x + last.width <= end
testWidgets('plus sits left of the Windows buttons with a divider', ...);  // plusX == width - 138 - 8 - 8 - 28
testWidgets('plus sits at the right edge on macOS', ...);
testWidgets('Ctrl+T adds a tab, Ctrl+W closes it, Ctrl+Shift+T reopens it', ...);
testWidgets('Ctrl+Tab and Ctrl+PageUp move between tabs, wrapping', ...);
testWidgets('Ctrl+9 goes to the last tab, Ctrl+5 with three tabs does nothing', ...);
testWidgets('the tab keys work while the composer has focus', ...);
testWidgets('Ctrl+W with one tab does nothing', ...);
test('the macOS Window menu closes the tab with two tabs and the window with one', ...);
```

  Mutations: the cap shrinks only the longest name; `plusX` ignores the divider; next doesn't wrap.
- [ ] **Step 2–4: fail, implement, pass. Step 5: Commit** `feat(app): the title row gets a new-tab button and browser tab keys`

### Task 13 (Sonnet, 3): The tab strip

**Files:**
- Create: `app/lib/features/tabs/tab_strip.dart`, `tab_badge.dart`
- Modify:
  - `app/lib/features/shell/title_crumb.dart` (extract the crumb's face so the strip draws it)
  - `desktop_shell.dart` (passes `strip:` and `plus:` instead of `center: TitleCrumb()`)
  - `app/lib/ui/theme/oc_theme.dart` (`OcShadows.tab`)
- Test: `app/test/widget/shell/tab_strip_test.dart`

**Interfaces:**
- Consumes: Tasks 6, 7, 12.
- Produces:
  - `class VoiceTabStrip extends ConsumerStatefulWidget { const VoiceTabStrip({super.key, required this.bounds}); }`
  - `tabBadgeOf(VoiceCallsState, OwnCall, {required bool pushToTalk, required bool talking})` returns `(IconData, Color role, String tooltipLine)` per the badge table in spec §3.1, plus `sync` / `Reconnecting` when `reconnecting`. The tooltip's third line comes from the user's own `VoiceParticipant` in that call (`cameraPaused`, `screenPaused`), with the copy in Global Constraints.
- Motion and layout: everything in spec §3.1 is binding. Read the prototype's `draw()` and `layout()` for the exact interpolation. Each tab has its own spring values (x, morph `m`, opacity, scale, name width), driven by `OcSpring.simulation`; changing a target mid-flight keeps the velocity.
  - **A tab's face** (two or more tabs), from its call or its `TextPlace` (spec §3.3):
    - a call: the server avatar, `volumeUp`, the voice channel's name;
    - a `ChannelPlace`: the server avatar, `tag`, the channel's name;
    - a `ConversationPlace`: `ContactAvatar` (18 px, no presence dot) in the avatar's place, no glyph, the contact's name (`contactNameProvider`);
    - `FriendsPlace`: the crumb's home square in the avatar's place, `group`, `Friends`.
  - **One tab:** the face is the crumb (`TitleCrumb`'s server avatar 20 px radius 6, server name 13 px w500 `textSecondary`, `/` `textMuted`, glyph 16, channel 13 px w600 `text`, gaps 7), centred on the window.
  - **Morph** with `m` (0 crumb → 1 tab), as in the prototype:
    - avatar at x `6m`, y `4+m`, scale `1 − 0.1m`;
    - server name and slash opacity `max(0, 1 − 2.5m)`;
    - glyph x `lerp(34 + serverPartWidth, 30, m)`, y 6;
    - name x `glyphX + 16 + lerp(7, 5, m)`;
    - badge slot at `lerp(57 + serverPartWidth, 51, m) + nameWidth + 6`, opacity `clamp((m − 0.5)·2)`;
    - width `lerp(57 + serverPartWidth + nameWidth, 79 + nameWidth, m)`.
  - **Birth** (spec §3.1): from the `+` centre, scale 0.55 → 1 on `OcSpring.pop`, opacity on a 0.16 s bounce-0 spring, x on `OcSpring.move`. The pill starts at `plusX`, 28 wide.
  - **Close:** opacity → 0, scale → 0.85 on `OcSpring.paneOut`; the others and the morph back on `paneOut`.
  - **A label change** (the call's channel, a new text place) cross-fades old and new faces over a 0.16 s bounce-0 spring; the width springs on `move`. Name width limits from `layoutTabs` are applied at once.
  - **Pill:** `selected` (dark) / `surface` (light), radius 8, behind the front tab. Its shadows come from a new token `OcShadows.tab(OcColors colors)` in `oc_theme.dart`: none in dark; in light one shadow of `0x1A111114`, offset (0, 1), blur 2, written like `_menuLight`. Its x and width spring on `move`.
  - **Hover** on other tabs: `hover`, 80 ms, no spring. **`×`** (20 × 20, radius 5, `close` 15 px) replaces the badge on hover and focus.
  - **Colours:** spec §3.1 (name, glyph, avatar).
  - **Push-to-talk pulse:** opacity 1 → 0.45 alternating every 0.9 s while talking. Reduced motion (`MediaQuery.disableAnimations`): springs jump, no pulse.
  - **The crumb** isn't clickable (`IgnorePointer`) and the title row still drags through empty strip space (`WindowDragArea` stays underneath).

- [ ] **Step 1: Write the failing widget tests**, pumping to settle unless stated:

```dart
testWidgets('one tab draws the crumb at the centre', ...);
testWidgets('pressing plus makes two tabs at their slots, the new one in front', ...);  // positions == layoutTabs
testWidgets('halfway through the morph the server name is faded and text keeps its width', ...); // pump 150 ms; nameWidth unchanged
testWidgets('closing back to one tab returns the crumb', ...);
testWidgets('badges follow the call state', ...);   // one case per row of the table, incl. reconnecting
testWidgets('a paused call\'s tooltip has the pause line', ...);
testWidgets('the crumb ignores the pointer and the row still drags', ...);
```

  Mutations: x on `pop` instead of `move` (the overshoot test: x never exceeds its target); the name limit animated.
- [ ] **Step 2–4: fail, implement, pass.**
- [ ] **Step 5: Film check:** frames at 0, 50, 100, 150 and 300 ms after `+`, from both sides; put them side by side in the ledger.
  - The app: a widget test that pumps those durations and writes each frame with the review test's output (Task 17's gating).
  - The prototype: headless Chromium runs no animation frames. Load a copy with `<script>window.requestAnimationFrame=cb=>setTimeout(()=>cb(performance.now()),16)</script>` before the page, plus a script that clicks `#plus` after 3 s. Take `chromium --headless=new --virtual-time-budget=<3000 + ms> --screenshot` once per moment.
- [ ] **Step 6: Commit** `feat(app): the tab strip`

### Task 14 (Sonnet, 2): The tab menu

**Files:**
- Create: `app/lib/features/tabs/tab_menu.dart`
- Test: `app/test/widget/shell/tab_menu_test.dart`

**Interfaces:**
- Consumes: Tasks 6, 7, 13.
- Produces: `Future<void> showTabMenu(BuildContext context, WidgetRef ref, int tabId, {Offset? at})`, called from the strip on secondary tap and on `Shift+F10` / the context-menu key while a tab has focus. From the keyboard, it anchors under the tab.
- Entries:
  - `OcMenuItem(label: 'Hear in background', icon: OcIcons.headphones, checked: call.hear, onSelected: () => setHear(...))`, on call tabs only;
  - `OcMenuDivider()` (only when Hear is there);
  - `OcMenuItem(label: 'Close tab', icon: OcIcons.close, shortcut: CloseTabIntent's activator, onSelected: close)`.
- The check flips in place and the menu stays open: use the menu's check-row behaviour (`oc_menu.dart` "A menu row with a check mark that flips in place"). Only with two or more tabs.

- [ ] **Step 1: Write the failing widget tests:**

```dart
testWidgets('right-click on a call tab shows Hear and Close', ...);
testWidgets('a tab without a call shows only Close', ...);
testWidgets('Hear flips in place and keeps the menu open', ...);
testWidgets('Shift+F10 opens the menu under the focused tab', ...);
```

- [ ] **Step 2–4: fail, implement, pass. Step 5: Commit** `feat(app): the tab menu`

**CP3.** As CP1 (`.github/check.sh client`), plus the review scenes of Task 17's list for the strip if they're ready; otherwise showcase screenshots of one tab, two tabs and the menu, dark and light.

---

## M4 Together

### Task 15 (Sonnet, 2): Merge the core track; `RustRepository` on the new core

**Files:**
- Modify: `app/lib/core/rust/rust_repository.dart`
- Test: `app/test/unit/rust/` (add to the repository mapping tests that exist there)

**Interfaces:**
- Consumes: the core track (Tasks 3–5), as named in their ledger entries; Task 2's interface.

- [ ] **Step 1: Check the ledger** says `Core track done at <commit>`; if not, stop (Working Rule 2).
- [ ] **Step 2: Merge** — `git merge --no-ff feat/voice-tabs-core`. Conflicts can only be in files both tracks touched. Resolve them keeping both sides' intent, list each in the ledger, and stop and ask (Working Rule 7) if one isn't clear. Then `touch crates/opencord-core/src/lib.rs crates/opencord-media/src/lib.rs` and run `cargo check --workspace --all-targets` and `cd app && flutter analyze`.
- [ ] **Step 3: Write the failing tests** for the mapping, using the file's existing way of testing conversions:

```dart
test('a core voice state maps its pause flags', ...);
test('TalkKeyNeedsRelease maps with its server key and channel', ...);
test('own camera and screen events keep their server key', ...);
```

- [ ] **Step 4: Replace every interim body.**
  - `joinCall` → `voiceJoinCall`
  - `leaveCall` → `voiceLeaveCall`
  - `setVoiceFocus` → `voiceSetFocus`, mapping `VoiceFocus` to `core.VoiceFocus`
  - map the pause fields, the new event and the server keys

  Grep: `rg -n "Until the core holds several calls" app/lib` must come back empty.
- [ ] **Step 5: Run** the tests, `flutter test test/unit test/widget`, and start the real app against a local server. Join two servers in two tabs and switch: paste the core's log lines for the focus changes in the ledger.
- [ ] **Step 6: Commit** `feat(app): the real repository holds several calls`

### Task 16 (Sonnet, 3): Update restart with tabs and calls

**Files:**
- Modify: `app/lib/features/updates/restart_note.dart`, `restart_handoff.dart`, `voice_rejoin.dart`
- Test: `app/test/unit/updates/` (add to the existing restart and rejoin tests)

**Interfaces:**
- Consumes: Tasks 6, 7.
- Produces: the restart note's voice part becomes `List<TabNote>`, each `{text place, call: {serverKey, channelId, muted, deafened, hear}?}`, plus `front` (index). An old note with one `VoiceNote` still reads, as one tab.
- Behaviour:
  - `_voice()` writes every tab; `_leaveVoice()` leaves all calls (`leaveVoice`).
  - On the start after an update, tabs are restored in order, then each call is rejoined per server: the same `rejoinWait` (30 s) and the same log lines. "Already in a call the user chose" is checked per tab and per server.
  - Hear and the front tab are restored last. Camera and screen share stay off, as every rejoin leaves them.
  - A normal start: one tab, no call.

- [ ] **Step 1: Write the failing tests:**

```dart
test('the note keeps every tab and call', ...);
test('an old single-call note restores as one tab', ...);
test('each call rejoins on its own server', ...);
test('a server that never connects skips only its call', ...);
```

- [ ] **Step 2–4: fail, implement, pass. Step 5: Commit** `feat(app): update restarts keep tabs and calls`

### Task 17 (Sonnet, 2): Review scenes and D101

**Files:**
- Create: `app/test/showcase/voice_tabs_review_test.dart` (same gating and output as `floating_review_test.dart`: `OPENCORD_REVIEW`, `OPENCORD_REVIEW_SCENES`, `OPENCORD_REVIEW_WIDTHS`; skipped without them, so CI writes nothing)
- Modify: `docs/decisions.md` (D101)

**Interfaces:** Consumes Tasks 1–16.

- Scenes, each at wide-1280 and the minimum 940, dark and light, on Windows, Linux-right, Linux-left and macOS chrome:
  1. one tab with `+`;
  2. two tabs, live call and deafened call;
  3. a heard background call;
  4. push to talk idle and talking;
  5. the menu open with Hear ticked;
  6. six tabs;
  7. the card in a tab without a call;
  8. a background call reconnecting;
  9. a paused camera and a paused screen share, as others see them;
  10. the macOS Window menu with two tabs.

- [ ] **Step 1: Write the scenes; render them** with the command at the top of `floating_review_test.dart`. List the files in the ledger.
- [ ] **Step 2: Write D101** from `git diff origin/beta...HEAD`, not from this plan: what changed, the protocol fields, the approach and the rejected ones (spec §4), the known limits (spec §6), the owner's decisions, and my calls. Every name in it must exist: `rg` each one and paste the hits.
- [ ] **Step 3: Commit** `docs: voice tabs (D101)` and `test(app): voice tabs review scenes`

### Task 18 (Opus, 5): Live check and final review

- Run two servers with voicebots and mixed latency. Use `crates/opencord-voicebot/latency-lab.sh` once per server, with members at 10–25 ms and 60–75 ms, jitter and loss as its default call. Give the two runs separate ports; add an option to the script if it lacks one. Then join both from the desktop app.
- Check by hand and by the bots' reports:
  - only the live call gets the voice;
  - switching moves it within a round trip and crossfades without a click;
  - Hear plays the background call, and the bots there see the user muted;
  - deafen silences both;
  - push to talk held across a switch sends nothing;
  - camera and screen share pause with their call, others see the pause, and both resume (a viewer's first frame after resume is at once);
  - closing the live tab, and reopening it with `Ctrl+Shift+T`;
  - a background call's link cut and restored (the `--spike` option);
  - an update restart with two calls.
- Score every review scene; review the whole diff (`gh pr diff`); fix what's needed; update the findings log in memory with what Sonnet got wrong. Mark the PR ready only when the owner says so.

**CP4.** As CP1 (`.github/check.sh` with no argument). The PR stays draft until the owner says otherwise.
