# Voice tabs: design

Date: 2026-12-03. Branch: `feat/voice-tabs` (from `origin/beta`). Prototype:
`docs/superpowers/specs/2026-12-02-voice-tabs-prototype.html` (also published
privately as an artifact, version 8). The prototype is the authority for motion
and layout; this document is the authority for behaviour.

## 1. What and why

Tabs in the desktop title row. Each tab is its own place in the app (what it
shows, its back and forward history) and can hold its own voice call, so one
person can be in several voice calls at once, on different servers. Only one
call is live at a time: it hears and gets the microphone. Calls in the other
tabs stay connected, deafened, unless the user asks to hear one.

The owner hasn't said what they'll use it for. The design keeps to what they
asked for and leaves out the extras that would depend on it (§11).

### Goals

- A `+` button in the title row turns the title into a tab and opens a new one.
- Each tab remembers its place, history, and call with its own mute and deafen.
- The microphone always goes to exactly one call. Never two.
- Switching tabs changes what you hear, with the app's own sounds telling you.
- Feels like part of the floating UI: the same springs, sizes and menus.

### Non-goals

- Tabs on the phone apps. They keep one call; the core keeps their path as it is.
- Two calls on the same server. The server holds one voice state per person per
  server (`VoiceStates.by_user`); joining a second channel there moves the call.
- Talking into a background call, in any way (owner, 2026-12-03).
- Tabs that come back after a normal restart (only after an update restart, §6.6).

### Anti-goals (a failure even if it works)

- Your voice reaching a call you didn't mean to talk in: two calls getting frames,
  a held talk key carrying over to the next call, or a heard background call
  leaking into the live one through the microphone.
- A background call that shows you speaking, or unmuted, when you aren't.
- A rearranged title row that breaks the floating UI's rules: layout overshooting,
  text rewrapping while it moves, closing slower than opening.

## 2. Decided by the owner

In the order they came (2026-12-02 and 2026-12-03):

1. A `+` button: on Windows and Linux to the left of the window buttons, with a
   divider between them; on macOS at the right edge.
2. Pressing it turns the title into a tab, animated, and opens a new tab.
3. A tab with a call shows the server icon and the voice channel's name. A tab
   without one shows the last text channel opened in it.
4. Switching tabs: the call in the tab you come to gets back the mute and deafen
   it had; calls in other tabs go deaf.
5. The tab list sits on the left, after the back and forward arrows.
6. Right-clicking a tab opens a menu with Close tab and Hear (in background).
7. The user talks in one tab only. Push to talk and voice activity send the
   microphone to that one call and never to another.
8. The voice card under the channel list shows in every tab.
9. The card doesn't list the calls you hear; the tab bar shows them.
10. Clicking a call you're already in, from another tab, switches to the tab that
    holds it. (A "Bring the call to this tab" row was tried and removed.)
11. While the front tab has no call, the last call you were in stays live: you
    hear it and talk in it, until a tab with a call comes to the front.
12. Switching plays the app's deafen and undeafen sounds by whether you start or
    stop hearing a call.
13. Sonnet 5.5 implements the plan (it replaces Gemini).
14. Camera and screen share **pause** when their call stops being live, show as
    paused (to the user and to others), and **resume** by themselves when the
    call is live again (§3.9).
15. Tab keys are Chrome's and Safari's (§3.10).
16. Switching tabs fades the audio between calls (§3.5).
17. My other choices in §3.8 are accepted (2026-12-03).

## 3. Behaviour

### 3.1 The title row

- **One tab** (the start, and after closing down to one): the title row is as
  today. `TitleCrumb` sits at the window's centre. The `+` button is added.
- **`+`** is a 28 px icon button (`OcIcons.add`, 20 px glyph) at y 6.
  - Windows: 8 px left of a 1 × 16 px divider (y 12, colour `border`), which sits
    8 px left of the caption buttons (138 px).
  - Linux, buttons on the right: the same, with the divider 7 px left of the
    buttons' area.
  - Linux, buttons on the left, and macOS: 8 px from the right edge, no divider.
  - In macOS fullscreen (no traffic lights) it stays at the right edge.
- **Pressing `+`** (or the New Tab key, §3.10):
  - The crumb morphs into the first tab: the server name and slash fade out
    (opacity `1 − 2.5·m`), the icon goes from 20 to 18 px, the channel part slides
    left, and the whole moves from the centre to the first slot. One spring value
    `m` from 0 to 1 drives it (`OcSpring.move`).
  - The new tab grows out of the `+` button: it starts centred on it at scale
    0.55 and opacity 0, then scales to 1 on `OcSpring.pop` and fades in on a 0.16 s
    no-bounce spring, while it slides to its slot on `OcSpring.move`.
  - The active-tab pill starts as the `+` button's pressed background (x of `+`,
    28 px wide) and travels with the new tab.
  - The new tab is in front and opens on the place the first tab last had for
    text (§3.3).
- **Tabs** (two or more): from x = arrows' left + 58 + 8, left to right, gap 4.
  - A tab is 28 px tall at y 6, radius 8, laid out as
    `[6][icon 18][6][glyph 16][5][name][6][badge or × 16][6]`, so it is 79 px plus
    the name.
  - The name is 13 px, weight 600, at most 140 px, cut with an ellipsis. If the
    tabs don't fit before the `+`, every name's limit shrinks by 2 px steps down to
    32 px. The limit is set at once, never animated; only positions spring.
  - The front tab sits on a pill: `selected` in dark, `surface` with a 1 px shadow
    in light (`rail` and `selected` are too close in light). Others show `hover`
    when hovered, no spring.
  - The name is `text` on the front tab and `textSecondary` on the others; a
    deafened call tab uses `textMuted`. A tab's server icon uses `avatarShades`'
    darker shade (prototype `iconA`) so it shows on the pill.
  - A tab moves to a new slot on `OcSpring.move`. A width change (a new name) uses
    the same spring; the old and new labels cross-fade over 0.16 s.
- **Six tabs at most** (my call). At six, `+` is disabled with the tooltip "Six
  tabs is the most".
- **Closing** (`×` on hover in the badge slot, the menu, or the Close Tab key,
  §3.10): the tab fades to 0 and scales to 0.85
  on `OcSpring.paneOut`, the others close up on `paneOut`. Closing the front tab
  brings its right neighbour, or its left one if it was last. Closing a tab with a
  call leaves the call. With one tab left, it morphs back into the crumb
  (`paneOut`, so closing is faster than opening).
- **Badge slot** (16 px, right of the name), for a call tab:

  | State | Glyph | Colour |
  |---|---|---|
  | Live, others hear you (voice activity) | `graphic_eq` | `voice` |
  | Live, push to talk, key not held | `mic` | `textSecondary` |
  | Live, push to talk, talking | `graphic_eq`, pulsing 1 → 0.45 opacity, 0.9 s | `voice` |
  | Live, you muted it | `mic_off` | `recording` |
  | Live, you deafened it | `headset_off` | `recording` |
  | Background, set to Hear | `headphones` | `voice` |
  | Background, deafened | `headset_off` | `textMuted` |

  The glyph before the name (`volume_up`) is `voice` on the live tab, `voice` on a
  heard tab, `textMuted` on a deafened one. On hover the badge gives way to `×`.
- **Tooltips** name the place and the state, for example "Lounge · Opencord Dev"
  and "Deafened while another tab is in front. Right-click to hear it".

### 3.2 The tab menu

Right-click on a tab (two or more tabs), or `Shift+F10` / the menu key on a
focused tab, opens an `OcMenu` at the pointer (below the tab from the keyboard):

- **Hear in background** (`headphones`), on call tabs only: a check row that flips
  in place and leaves the menu open. It belongs to the call, so it moves with it.
- a divider (only when Hear is there)
- **Close tab** (`close`), with the `Ctrl+W` / `⌘W` hint.

The menu is the app's own: `showOcMenu` with `OcMenuItem(checked:)` and
`OcMenuDivider`, so it has their look (radius 10, 4 px padding, 32 px rows) and
their motion (grows from the corner nearest the pointer, closes at once).

### 3.3 What a tab remembers

- Its place: the `Selection` (server, last channel per server, home, peer), the
  friends tab, and its back and forward history (each tab its own, as in a
  browser).
- Its **text place**: the last text-like channel or conversation opened in it.
  The label of a tab without a call shows it: server icon and `#name` for a
  channel, the contact's avatar and name for a conversation, the group icon and
  "Friends" for the friends page (my call for the last two).
- Its call, if any: server, channel, mute, deafen, mute-before-deafen, Hear.

### 3.4 Calls and tabs

- A tab holds at most one call. Joining from a tab that has a call on another
  server leaves that call first.
- **Clicking a voice channel you're already in, from another tab** (its row in the
  channel list, or the voice card's channel line) switches to the tab that holds
  the call and opens the call there.
- **Joining another channel on a server where another tab has a call** moves the
  call into this tab (the server moves you). The call keeps its mute, deafen and
  Hear. A toast says "Your Opencord Dev call moved to this tab. A server holds one
  call per person." The other tab falls back to its text place.
- A new call starts with the mute and deafen you have outside voice (they hold
  outside voice today, §17.1 of the UI brief).
- When the server moves or disconnects a call (`OwnVoiceChanged`), the tab that
  holds it follows: a new channel, or no call.

### 3.5 Which call is live

- **The live call** is the front tab's call. If the front tab has none, it is the
  call that was live most recently and still exists. If that one is left, the one
  before it (my call, unconfirmed by the owner).
- The live call is heard and gets the microphone, with the mute and deafen the
  user chose for it.
- Every other call is deafened, unless set to Hear: then it is heard, and its
  members see you muted.
- **Deafen means you hear nothing:** deafening the live call (or, with no live
  call, deafening outside voice) also silences heard background calls.
- **Push to talk never carries over:** if the live call changes while the talk key
  is held, the new live call gets nothing until the key is let go and pressed
  again. The app shows a toast "Let go and press again to talk in Late Night."
- The mute and deafen buttons, tray items, menu bar items and hotkeys act on the
  live call (outside voice, on the flags for the next join), as today.

- **The audio fades between calls** (owner, 2026-12-03). Whenever a call starts
  or stops being heard (a tab switch, Hear on or off, deafening the live call),
  its gain moves over **200 ms** on an equal-power curve: in on `sin(π/2 · t)`,
  out on `cos(π/2 · t)`, `t` from 0 to 1. A switch fades one call out while the
  other fades in. A fade that reverses midway goes back from where it is, never
  jumping. The master deafen of the whole engine stays instant, as today. A
  newly heard call's voices only start once its server holds you undeafened, so
  its fade-in usually ends before its first sound (§6).

What each call's server is told (its self flags):

| Call | self mute | self deaf |
|---|---|---|
| Live | your mute for it | your deafen for it |
| Background, set to Hear, you not deafened | true | false |
| Background, otherwise | true | true |

### 3.6 The voice card

The card under the channel list (`VoicePanel`) shows the live call in every tab.
In a tab that doesn't hold it, a line under the channel name says "In another
tab", and its title turns `textMuted` if the call isn't heard. Clicking the
channel line goes to the call (§3.4). Leave leaves the live call. The card never
lists heard calls.

### 3.7 Sounds

The existing rules stay: join, leave, mute, unmute, deafen, undeafen, others
joining and leaving, streams starting and stopping, each in its `CueGroup`.

A change with no sound of its own (a tab switch, Hear on or off, going to a call's
tab, closing a tab without a call) plays at most one sound, from what reaches the
user before and after:

1. A call you didn't hear is heard now → **undeafen**.
2. Otherwise, a call you heard isn't any more → **deafen**.
3. Otherwise, the microphone now reaches a call unmuted and didn't before →
   **unmute**; the reverse → **mute**.

A change that is a join or a leave plays only its own sound. Others joining and
leaving are heard for the live call only (my call). Groups turned off in Settings
stay silent.

### 3.8 Elsewhere in the app

My calls, for the owner to check:

- **Camera and screen share** belong to the live call and pause when it stops
  being live (§3.9, the owner's change to my first proposal).
- **Others' video** comes only for the front tab's view, which is how video wants
  work already (tiles in view).
- **The reconnect bar** is for the live call. A background call reconnects
  quietly; its tab badge shows `sync` in `textMuted` while it does.
- **Music** in a call follows hearing: heard, you hear its music; deafened, not.
- **The AFK mover** is the server's and stays as it is: an idle device can be moved
  in a background call too.
- **The window title** names the front tab's place, as it does today.
- **Connection info and stats** (signal bars, ping) are for the live call.

### 3.9 Paused camera and screen share

When a call with your camera or screen share on stops being live, they pause.
When it is live again, they resume and carry on, with nothing to press.
**Each call keeps its own** (the owner, 2026-12-04): turning the camera on or
sharing a screen in one tab leaves the others' as they are. Only the live call's
camera captures and only its share sends; there is one choice of camera for
the device, the last one picked.

- **Camera paused:** capture stops, so the camera light goes off. The voice
  state keeps `self_video` and sets a new `self_video_paused`. Resuming starts the
  same camera again. If it can't start (unplugged, taken), the camera goes off
  with today's error and both flags clear.
- **Screen share paused:** the capture session stays open (no picker on resume,
  no portal prompt on Linux), but nothing is encoded or sent. The stream stays
  live with its viewers. The voice state sets a new `self_stream_paused`. Resuming
  starts with a keyframe, so viewers see a picture at once. If the shared window
  or screen went away meanwhile, the share ends as it does today.
- **What others see** (my calls on the look, the owner's on the behaviour):
  - the paused person's tile keeps its last frame, dimmed to 40 %, with a centred
    pill `Camera paused` or `Screen share paused` (`OcText.meta`, `elevated`
    background, radius 8);
  - in the channel list, the person's `LIVE` badge reads `PAUSED`, in
    `textMuted` on `selected`;
  - watching a paused stream keeps the viewer watching; frames come back on
    resume.
- **What you see:** your own tile in that call shows the same pill. The voice
  card in a tab where the live call is elsewhere still says `In another tab`; the
  paused call's tab tooltip gets a third line, `Camera paused`,
  `Screen share paused` or `Camera and screen share paused`.
- The pause flags travel with the self flags (§5.1), in the same voice state
  update, so pausing costs no extra request against the server's limit.
- Ending a stream or turning the camera off clears its pause flag. Leaving the
  call ends both as today.
- The phone apps and the plugin API ignore the new flags: phones show a frozen
  last frame for a paused person, plugins see `self_video`/`self_stream` as
  before.

### 3.10 Keys

Chrome's on Windows and Linux; Safari's and Chrome's on macOS (owner,
2026-12-03). With the focus in a text field they work the same.

| Action | Windows, Linux | macOS |
|---|---|---|
| New tab | `Ctrl+T` | `⌘T` |
| Close tab | `Ctrl+W` | `⌘W` |
| Reopen closed tab | `Ctrl+Shift+T` | `⇧⌘T` |
| Next tab | `Ctrl+Tab`, `Ctrl+PageDown` | `⌃Tab`, `⇧⌘]`, `⌥⌘→` |
| Previous tab | `Ctrl+Shift+Tab`, `Ctrl+PageUp` | `⌃⇧Tab`, `⇧⌘[`, `⌥⌘←` |
| Tab 1 to 8 | `Ctrl+1` … `Ctrl+8` | `⌘1` … `⌘8` |
| Last tab | `Ctrl+9` | `⌘9` |

- Next and previous wrap around; a number past the last tab does nothing.
- **Close with one tab:** `⌘W` closes the window on macOS, as browsers and the
  app today do. `Ctrl+W` does nothing on Windows and Linux (my call: the app
  doesn't close its window from the keyboard there today).
- **Reopen closed tab** brings back the last closed tab, up to 10 back, in this
  session. It comes back at its old position with its place and history. Its call
  is rejoined with its mute, deafen and Hear, unless another tab has a call on
  that server; then it comes back without the call (my calls).
- **On macOS** the menu bar's Window menu shows `New Tab`, `Reopen Closed Tab`,
  `Close Tab` (it reads `Close Window` with one tab), `Show Previous Tab` and
  `Show Next Tab`, with their keys; the other keys work without menu items.
- Existing keys don't clash: history is `Alt+←/→` and `⌘[`/`⌘]` without Shift.

## 4. Approaches

Three ways to carry several calls in the core:

1. **One audio engine shared by every call (chosen).** One microphone capture,
   one output and one echo canceller. Each call's voices are a group in the mix,
   switched on or off. The microphone's encoded frames go to the live call's
   connection only.
   - The echo canceller's reference is everything played
     (`Processor::play` → `processing.render`). So a heard background call is
     cancelled from the microphone and doesn't leak into the live call.
   - Switching is a 200 ms crossfade in the mix plus self flags to the servers,
     not a new device.
2. **One engine per call.** Each opens the microphone and the speakers. Rejected:
   - each engine's echo canceller hears only its own call, so a heard background
     call would go out through the microphone;
   - the microphone is open several times;
   - noise processing runs once per call.
3. **Keep only the live call's media connected.** Background calls keep the server
   state but drop the node connection. Rejected:
   - each switch reconnects (hundreds of ms to seconds);
   - Hear would need a connection anyway;
   - speaking rings and badges wouldn't have their data.

   Keeping deafened calls connected costs little: the node sends no audio to a
   deafened member (`sfu/audio.rs`).

Tab state lives in the app only. The core knows calls by server key and is told,
in one call, which one gets the microphone and which are heard (§5.1).

## 5. Architecture

### 5.1 Core (`opencord-core`, `opencord-media`)

- **Calls by server key.** `Voice.target: Option<(String, i64)>` becomes a map
  from server key to the call's channel and server-side flags. The global
  `mute`/`deaf` stay as the flags outside voice and for the next join.
- **Joining.**
  - `voice_join` keeps its meaning (leave every other call, then join), so
    `opencord-mobile` and the phone app don't change.
  - New `voice_join_call(server_key, channel_id, muted, deafened)` joins without
    leaving calls on other servers.
  - New `voice_leave_call(server_key)` leaves one.
  - `voice_leave` leaves all.
- **One setter for the whole picture.** New
  `voice_set_focus(focus: VoiceFocus)`, where `VoiceFocus` lists every call by
  server key with `self_mute`, `self_deaf`, `audible`, and names at most one `mic`
  call. Applying it is atomic: no moment where two calls get frames.
- **Without a focus, nothing changes.**
  - Until `voice_set_focus` is first called, media derives the focus from the one
    call, exactly as today: that call has the mic, is audible, and follows
    `set_voice_self`.
  - `voice_join` (leave all, then join) returns to that default.
  - So the phone app, which never sets a focus, keeps working.
- **A desktop join in flight** (`voice_join_call` returned, no focus naming the new
  call yet): the new call is inaudible and gets no frames. The mic stays with the
  old live call until a focus names the new one; the app sends that focus as soon
  as its state changes.
- **Self flags per server.** `send_self_flags`/`sync_self_flags` (D98) work per
  server key, each keeping its coalescing and retry, so fast switching stays
  under the server's 10 updates in 10 s.
- **Shared engine.**
  - `Media` keeps one `AudioEngine` while any call exists, and a session (node
    connection, task) per call.
  - The engine keys its sources by call as well as user: user ids from two servers
    can be equal.
  - A per-call audible switch fades a call's voices, streams and music in or out
    of the mix over 200 ms (§3.5).
  - Encoded frames go to the `mic` call's session only. When the `mic` call
    changes, the old connection's speaking flag is cleared.
- **Push to talk** needs a fresh press after the `mic` call changes. This lives in
  `Media` (`set_push_to_talk`, `on_hotkey`), so the global hotkey and the in-app key
  behave the same.
- **Everything that used "the call's engine"** uses the shared engine and means
  the `mic` call:
  - the soundboard;
  - the voice message recorder's capture tap;
  - local media;
  - video's audio engine;
  - the mic test.
- **Camera and screen share** publish on their call's connection. They pause
  when that call stops being the `mic` call and resume when it is again (§3.9).
  Each call's self flags carry `self_video_paused` and `self_stream_paused`.

### 5.1a Server and protocol

The only server change:
- **`models.proto`:** `VoiceState` gains `bool self_video_paused = 11;` and
  `bool self_stream_paused = 12;`.
- **`requests.proto`:** `UpdateVoiceState` gains `bool self_video_paused = 6;`
  and `bool self_stream_paused = 7;`.
- **The server** stores them in its voice states and relays them like
  `self_video`.
  - `self_video_paused` is cleared whenever `self_video` is false.
  - `self_stream_paused` is cleared when the stream ends (`streams.rs`), whoever
    ends it.
- **Older clients** send neither flag (both false) and see a paused stream as a
  frozen one.
- **The idle reporter** reports to every server with a call.

### 5.2 App (Flutter)

- **`voiceCallsProvider`:** every call, by server key, with its tab, channel, mute,
  deafen, mute-before-deafen and Hear.
- **`voiceTabsProvider`:** the tabs, the front tab, and the most-recent-first list
  of live calls.
  - The front tab's place lives in the existing `navigationProvider`,
    `friendsTabProvider` and `navigationHistoryProvider`.
  - Switching tabs saves them into the outgoing tab and restores the incoming
    tab's.
  - So everything that reads navigation keeps working.
- **`voiceSessionProvider`** keeps its type and becomes the live call's view:
  serverKey, channelId, muted, deafened, camera, screensharing. Its methods
  (`toggleMute`, `toggleDeafen`, `leave`, `toggleCamera`, …) act on the live call.
  Most of its 25 users mean "the call I talk in" and stay as they are; the plan
  lists the ones that mean "am I in this channel" and move to
  `voiceCallsProvider`.
- **A focus sync** listens to both providers and calls
  `repository.setVoiceFocus` whenever the picture changes.
- **The title row:** `AppTitleBar` gets a `trailing` slot for `+` and a tab strip
  that replaces the crumb when there are two or more tabs.
- **The voice card, voice rows and sounds** follow §3.4, §3.6 and §3.7. The sound
  choice is a pure function, tested on its own.
- **The mock repository** holds several calls, so tests and showcase scenes can
  drive tabs.

### 5.3 Update restart (D99)

The restart note keeps a list of tabs (place, text place, call with its flags and
Hear) and which one is in front. After an update restart the tabs come back and
each call is rejoined, with the same 30 s wait per server and the same "not if the
user already joined one" rule per tab. A normal start opens one tab with no call,
as today.

## 6. Known limits

- **A first syllable can be lost after a switch.** The node forwards a voice only
  once the server holds the member unmuted, and stops sending to a deafened one.
  So when a call becomes live it takes one round trip to the server before audio
  flows both ways.
- **Switching back and forth quickly** sends each server its latest flags; the
  coalescing keeps it under the limit. Intermediate states are skipped.
- **Others see you deafened** in background calls, and muted in heard ones.

## 7. Testing

- Rust unit tests for the core and engine, each driving the real entry point,
  each with a named mutation that fails it:
  - frames reach only the `mic` session;
  - a held talk key across a `mic` change sends nothing until a fresh press;
  - the old connection's speaking flag clears;
  - an inaudible call's voices aren't in the mix;
  - a switch crossfades over 200 ms, and a reversed fade never jumps;
  - self flags coalesce per server, with the pause flags in the same update;
  - a camera pauses and resumes with its call, a screen share resumes with a
    keyframe, and a camera that can't resume goes off.
- Server tests: the pause flags reach others, and turning the camera off or
  ending a stream clears them.
- Dart unit tests: the live call rule, the sound choice, tab snapshots and
  restore, the restart note.
- Widget tests for the strip, menu, card and rows, and showcase scenes for review
  at each breakpoint, dark and light.
- A live check on two real servers with members at 15–25 ms and others up to
  150 ms: switching, Hear, push to talk across a switch, a background call
  dropping, an update restart with two calls.

## 8. Out of scope

- Unread and mention badges on tabs.
- The hover card on call tabs.
- Ctrl+click, middle-click and drag to open a tab.
- Reordering tabs by drag.
- An Undo toast after closing a call tab (Reopen Closed Tab covers it).
- "Paused" on the phone apps and in the plugin API.
- Icon-only overflow.
- Restoring tabs after a normal restart.
- A speaking ring on background tabs.
- Tabs on the phone apps.
- Two calls on one server.

These are all proposed but not confirmed by the owner.

## 9. Left to the builder

- Exact Rust types and field names inside `Media` and the engine, within §5.1.
- How the strip's springs are held (one controller per tab, or a simulation per
  value), as long as the numbers in §3.1 come out.
- Test file layout, following what's there.
