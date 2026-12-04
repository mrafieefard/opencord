# Decision log

Decisions not covered by [the Phase 1 plan](plans/phase-1.md) or [the desktop UI plan](plans/desktop-ui.md), and the reasons for them. Newest last.

## D1: Licensing (2026-10-06)

- **Server** (`crates/opencord-server`, `deploy/`, and anything not listed below): AGPL-3.0-or-later, in the root `LICENSE`.
- **Client and shared code** (`app/`, `crates/opencord-core`, `crates/opencord-common`, `crates/opencord-proto`, `proto/`): MPL-2.0, with a `LICENSE` file in each directory.

Why:
- AGPL keeps modifications to hosted servers open.
- The shared crates are compiled into both server and client, so they cannot be stricter than the client license.
- MPL-2.0 is file-level copyleft. Changes to Opencord's own files stay open, but client forks and app-store builds remain possible.
- MPL-2.0 is compatible with the AGPL, so the server can depend on the shared crates.
- "or later" lets the project move to a future AGPL version without asking every contributor.

## D2: flutter_rust_bridge 2.13.0 with cargokit (2026-10-06)

- `flutter_rust_bridge` is pinned to exactly 2.13.0 in `Cargo.toml` (`=2.13.0`), `app/pubspec.yaml` and the codegen install command, and the three must always match. 2.13.0 was the latest stable release; 2.14 was still in beta.
- The integration backend is cargokit (frb's default), which produces the `app/rust_builder/` layout from the plan. frb also offers a Dart native-assets backend, which could be worth revisiting later.
- Consequence: cargokit builds the core with `rustup run stable cargo build`, so building the app requires rustup.

## D3: The `opencord-core` package is named `opencord_core` (2026-10-06)

cargokit derives the native library filename from the Cargo package name, so the package uses an underscore. The directory stays `crates/opencord-core`, and Rust code refers to the crate as `opencord_core` either way.

## D4: App identifiers (2026-10-06)

The Dart package is `opencord` and the org is `dev.opencord`, which makes the application/bundle id `dev.opencord.opencord`.

**Provisional:** before any store release, replace it with a reverse-DNS name under a domain the project controls.

## D5: Rust edition 2024; generated bindings excluded from rustfmt (2026-10-06)

- The workspace uses edition 2024 with resolver 3.
- `frb_generated.rs` is marked `#[rustfmt::skip]`. The codegen formats it in 2021 style, and reformatting it would put a diff on every regeneration.

## D6: Generated bindings are committed (2026-10-06)

`app/lib/src/rust/` and `crates/opencord-core/src/frb_generated.rs` are committed, so the app builds without the codegen installed.

Nothing catches stale bindings automatically. frb's startup content-hash check only compares the Dart and Rust halves of the generated code with each other, and both are written in the same codegen run. After changing `crates/opencord-core/src/api/`, run `flutter_rust_bridge_codegen generate`:

- A changed signature that wasn't regenerated usually breaks the Rust build.
- A new function that wasn't regenerated stays missing on the Dart side until Dart code calls it.

A CI check (regenerate, then `git diff --exit-code`) can be added later.

## D7: `.proto` files are compiled with protox, not protoc (2026-10-06)

`crates/opencord-proto/build.rs` uses [protox](https://crates.io/crates/protox), a protobuf compiler written in Rust, so building no longer needs a system `protoc`. Once the client core depends on the proto crate, it gets built inside Xcode (iOS/macOS) and on Windows, where `protoc` is rarely on PATH.

The generated `Envelope` boxes its `Ready` payload, which is many times larger than every other variant.

## D8: Protocol details beyond the plan (2026-10-06)

[protocol.md](protocol.md) is the full specification. These details were not in the plan:

- `Identify` carries the client's `protocol_version`; a mismatch is rejected.
- `Heartbeat` carries `last_seq`.
- After a failed `Resume`, the server keeps the connection open so the client can `Identify` right away, without reconnecting.
- `SendMessage` carries a client `nonce`. It is echoed on the response and on `MessageCreate`, so optimistic sends can be matched whichever arrives first.
- Added an `UpdatePresence` request, since the plan's presence statuses (idle, dnd) need a way to be set. `OFFLINE` makes a user appear offline.
- `ReorderRoles` takes the listed roles in their new order and rearranges them among the positions they already hold, so a member can never move a role above their own.
- Role color 0 means "no color".
- Per-request permission requirements, event audiences, and WebSocket close codes are defined in protocol.md.
- Limits the plan doesn't give: topic 1 024 characters, server description 1 000, kick/ban reason 512. `FetchMessages` limit 0 means 50, and larger values are capped at 100.

## D9: Owner claim tokens and the startup invite (2026-10-07)

- Only the SHA-256 of the claim token is stored, so it can't be printed again. Instead, every start of a server that has no owner issues a new token, invalidating the previous one.
- Using the token makes that user the owner and clears the token.
- `reset-claim-token` issues a token even when the server already has an owner. Whoever uses it takes over ownership. This lets an operator with shell access recover a server whose owner lost their identity.
- Once the server has an owner, it keeps one permanent, unlimited invite and logs its link at startup. It is created the first time it is needed and reused for as long as it remains valid.

## D10: Server internals (2026-10-07)

- **Guild cache:** roles, channels with overwrites, and members are cached in memory. Permission checks and event fan-out never touch the database. Changes go to the database first, then to the cache, then out as events, all under one write lock so the three stay in step.
- **Messages** do not take that lock; they never change the cache.
- **Ready first:** a new session is registered only after its `Ready` is queued, under the write lock, so no event can arrive before `Ready`.
- **Snowflake worker id** is always 0, since a server runs as a single process.

## D11: Client core API (2026-10-07)

- **Dart-facing types:** Dart sees only the types in `crates/opencord-core/src/api/types.rs`, never protobuf. The Rust `Client` (`src/client.rs`) uses the same types, so the integration tests exercise exactly what the app gets.
- **Permission bits are `i64`:** they reach Dart as a plain `int` instead of the `BigInt` frb uses for `u64`. The bits are unchanged, so `ADMINISTRATOR` (bit 63) makes the value negative; test bits with `&`.
- **Data-carrying enums use freezed:** enums like `CoreEventPayload`, `ConnectionState`, `AddServerOutcome` and `CoreError` become Dart sealed classes through `freezed`, which is frb's standard approach. `flutter_rust_bridge_codegen generate` runs `build_runner` itself, and the generated `*.freezed.dart` files are committed with the other bindings.
- **Own runtime:** the core runs a dedicated tokio runtime for connection tasks. Async API calls are handed to it, so they don't depend on frb's executor.
- **Event buffering:** events arriving before Dart opens `event_stream` are buffered, up to 10 000.
- **`identity_load` also takes the display name,** since `Identify` needs it.
- **Owner claims stop at the TOFU prompt:** adding a server by plain `host:port` with a self-signed certificate returns `NeedsTrust` with the fingerprint. The app asks the user, calls `server_trust_fingerprint`, and adds again. An invite link's `#fp=` pins silently when it matches.
- **Certificates from a public CA** are accepted without a pin, as the plan allows.
- **Reconnects** use backoff from 1 s up to 30 s with ±25 % jitter, and try `Resume` first. Kicks, bans, rejected identities and changed certificates stop reconnecting, with a `Failed` state giving the reason.
- **Licensing:** the MPL-2.0 core dev-depends on the AGPL server, to run its integration tests against a real server. Dev-dependencies are not part of anything built or shipped.

## D12: Identify signatures cover the server's certificate (2026-10-07)

The plan's §5.2 payload (`"opencord-auth-v1" || server_id || nonce || timestamp_ms`) lets one server log in as its users elsewhere. Anyone can run a server, so a malicious one can open a connection to a victim server, pass that server's `Hello` through to a connecting user, and replay the user's signed `Identify` there.

The signed payload now also includes the SHA-256 fingerprint of the TLS certificate the client verified, and the server checks it against its own certificate. A relaying server presents its own certificate, so the user's signature never verifies on the victim.

Costs:
- TLS has to end at the Opencord server; a reverse proxy may pass TLS through but not terminate it.
- Renewing the certificate takes effect on restart, as it already did.

The protocol was not released before this change, so the version stays at 1.

## D13: Desktop UI scope (2026-10-07)

- The [desktop UI plan](plans/desktop-ui.md) is the spec for M5 and M6 on desktop. It replaces Phase 1 plan §9.1–9.3 wherever the two differ. For example, voice channels open a voice view on mock data instead of showing "Coming soon".
- The plan was pasted cut off inside §17.1. Everything up to that point is built; the rest of §17 waits for the user.
- Screens are built against a mock repository first (plan §11) and then switched to the Rust core (plan §12, step 15).
- Some UI features have no protocol support in Phase 1: reactions, pins, read state, system messages, announcement channels and voice. They work on mock data. With the real core they are hidden until the protocol supports them, and step 15 records each case.

## D14: Bundled fonts and the icon subset (2026-10-07)

- Inter 4.1 ships as static TTFs for 400, 500, 600 and 700, plus italic at 400 and 600. Flutter does not map `fontWeight` onto a variable font's `wght` axis, so static files keep every `TextStyle` simple.
- JetBrains Mono 2.304 ships at Regular only, because the plan uses mono at a single weight.
- Material Symbols Rounded comes from a pinned upstream commit and is cut down to the icons the app uses by `app/tool/build_icons.dart`. The script uses the `font-subset` tool from the Flutter SDK and keeps all four variation axes. The result is about 260 KiB instead of 15 MB. To add an icon, add it to the list in the script and run it again.
- `uses-material-design` is off, so no widget can fall back to the Material Icons family.
- The fonts' licenses are bundled and appear on the app's license page.

## D15: What "no hue" means (2026-10-07)

The §2.1 greys have a slight cool tint: the red, green and blue channels differ by up to 8 out of 255 (for example `#6E6E76`). §13 asks that every painted color have saturation 0, which the tokens themselves don't meet. The checks therefore treat a color as monochrome when its channels differ by at most 8. That admits the tokens and rejects anything with real color.

## D16: Muted text contrast is below the plan's own minimum (2026-10-07)

§2.1 asks for muted text at 4.5:1 or more. The `textMuted` tokens give 2.7–3.9:1 on the surfaces they sit on: dark `#6E6E76` gets 3.8:1 on `chat`, and light `#8A8A92` gets 3.4:1 on white. §0 asks for the tokens exactly, so they are kept and the contrast test is skipped with a pointer here. Raising muted text to 4.5:1 would bring it within about 1:1 of `textSecondary` and flatten the hierarchy. Changing it means editing two values in `oc_colors.dart`.

## D17: Theme and settings defaults (2026-10-07)

- The theme defaults to System. The Phase 1 plan said dark, but the UI plan lists System first and has a light theme.
- Switching themes takes effect on the next frame with no cross-fade, because §13 asks for an instant switch.
- The font-size slider sets the body size from 12 to 18 px. Every style scales by `size / 14` through `MediaQuery.textScaler`, multiplied by the platform's own scale.
- UI settings are stored as one JSON value, `ui.settings`, in the Rust core's settings file, so the app has a single local data store. A damaged value falls back to the defaults instead of failing.
- `path_provider` locates the app data directory. It is a platform utility, not a UI kit.

## D18: The UI's data layer (2026-10-07)

- Screens see plain Dart view models (`app/lib/core/model/`), never Rust types. Both the mock and the Rust core implement one `OpencordRepository` interface and emit the same `RepoEvent`s (plan §10).
- State is built only from events, by pure reducer functions that can be unit-tested. Riverpod notifiers hold the results at a fine grain: per server, presence, unread activity, typing, voice, speaking, and per channel for messages. A presence or speaking update therefore rebuilds only what shows it.
- An event pump routes each event to the notifiers it concerns. Message events go only to channels whose history is loaded; other channels update their unread counts and previews.
- A fresh session (Ready) increments the server's `epoch`, and loaded histories reload, because messages may have been missed while disconnected.
- Mentions and channel links are written `<@id>` and `<#id>` in message content, a client convention recorded in the protocol doc. Matching by id keeps mentions correct when names collide or change.
- Messages sent by the user appear at once as pending. They are confirmed by the response or by the `MessageCreate` event, whichever arrives first (matched by nonce). A failed send keeps its text and offers Retry (plan §6).
- The mock's channel ids are fixed per server, so remembered channels survive a restart. The reconnecting server shows its last state, then keeps retrying with backoff (plan §11, §4.13).

## D19: Window chrome (2026-10-07)

- **Linux decides at window creation.** GTK settles client-side decorations when the window is realized, which happens before the app's Dart code runs. The app therefore saves the user's choice (auto, custom or system) in `window-chrome` in its data directory, and the runner reads that file when it creates the window. Auto, or no file on the first start, is settled by the runner for the desktop it finds at that start, so switching between, say, Hyprland and GNOME gets the right frame on each. A changed Window frame setting takes effect after a restart (§8.1 allows this), and `configure` reports what the window really has.
- **Linux custom frame.** On a compositing desktop, the visible window sits inside a 14 px transparent margin that carries a soft shadow, with 12 px rounded corners and a 1 px border. The 6 px of margin next to the window resize it, with 12 px corners. The outer margin passes clicks through (through an input shape), and the shadow width tells the compositor where the window really is. Without compositing, the corners are square and the resize strips sit just inside the edges. Maximized, tiled and fullscreen windows have no frame.
- **Native drag, resize and window menu** use the last real button press. Wayland compositors require one.
- **GNOME buttons** are 24 px circles in 36 px hit squares; the plan's "18 px hit-padding" is read as the space around each circle. When the member list's header carries the window buttons, the list's own close button is hidden, so two × marks never sit side by side. The list still toggles from the chat header or with Ctrl+Shift+U.
- **Windows** handles `WM_NCCALCSIZE` and `WM_NCHITTEST` in the runner. The side and bottom borders stay for resizing and the DWM shadow; the top resize strip and the maximize button (so Windows 11 snap layouts appear) are answered by the top-level window, with the Flutter view passing those points through. Over the maximize button the runner reports hover and press to the app. Like everywhere else, a changed frame applies at the next start.
- **macOS** keeps the native traffic lights, centred in a 52 × 76 pt band above the rail and inset 20 pt. The native title bar area is confined to that band, so buttons elsewhere in the header row keep their clicks; the header row moves the window through `performDrag`. A double click on the title bar follows the system's "double-click a window's title bar" setting.
- **Restoring the window** brings back its size and maximized state everywhere. Position comes back too where the platform allows; Wayland does not let windows read or set their position. A saved position on a monitor that is gone falls back to the primary monitor, at the saved size. Windows keeps the position in physical pixels and the size in logical ones, so a window on a monitor with a different scale from the primary comes back there.
- The Windows and macOS runner code could not be built on the development machine. CI builds both.


## D20: Chat conventions (2026-10-07)

- The message list is two slivers around an anchor: older messages grow upwards from it and newer ones downwards. This is the only layout where both loading history and receiving messages leave the view still. The list follows new messages only while the reader is at the end.
- Channel links are `opencord://host:port/c/<channel id>`; message links add `/<message id>`. The UI plan names "Copy link" but gives no format.
- Scroll positions (the newest 200 channels) and drafts are kept across restarts. Reply and edit targets last only for the run, because the message replied to may not be loaded after a restart.
- Emoji data is generated by `app/tool/build_emoji.dart` from iamcal/emoji-data v16.0.0 (MIT, pinned commit, license on the license page). It stops at Unicode 15.0 because Windows' emoji font lacks 15.1 and later. No emoji package fits the UI plan's "no UI kits" rule.

## D21: Desktop integration (2026-10-07)

- **One instance per user session.** On Linux the GtkApplication is unique, and later launches hand their `opencord://` link to the running one over D-Bus and quit. Windows uses a session mutex and `WM_COPYDATA`; macOS apps are single-instance already.
- **The `opencord://` scheme** is registered for the current user on every start on Windows and declared in `Info.plist` on macOS. On Linux, `app/linux/packaging/dev.opencord.opencord.desktop` is for packagers, and the README says how to register a local build.
- **The Linux tray** is a StatusNotifierItem with a com.canonical.dbusmenu menu, written over `package:dbus` in Dart, so there is no libappindicator dependency. Opencord has no logo yet, so the tray draws a provisional monochrome mark in code, and the launcher icons are still Flutter's defaults.
- **Closing** hides the window to the tray only when "close button minimizes to tray" is on and a tray is showing the icon. Otherwise it quits, so the app is never left running with no way to reach it.
- **Linux notifications** go through `org.freedesktop.Notifications`. A call that gets no answer in 5 seconds stops further tries until a notification daemon appears on the bus.
- **Launch at login** is an XDG autostart entry on Linux, the HKCU Run key on Windows and SMAppService on macOS 13+. It is reapplied at every start, so it follows a moved app.
- **Not yet built:** the Windows and macOS trays, notifications and badges. There is no Windows or macOS toolchain on the development machine. `TrayService` and `NotificationService` are where they plug in.
- `dbus` is held at ^0.7.15 because `desktop_drop` 0.8.4 needs 0.7.x.

## D22: The app on the Rust core (2026-10-07)

- **The core is the default.** `OPENCORD_MOCK=1` (or `--mock`) runs the mock repository for UI work. `OPENCORD_PROFILE=<name>` runs a separate copy with its own data folder, keychain entries and single-instance name, so two users can be tried on one machine.
- **The seam.** `RustRepository` calls the generated bindings through a `CoreApi` interface, so it is tested against a fake without the native library.
- **Read state is kept on the device.** Phase 1 servers keep no read state, so read positions are stored per server in the local settings. After each Ready, the last message and the unread and mention counts are rebuilt from the newest 50 messages of each readable text channel, four channels at a time. A channel never read before starts out read. Events that arrive meanwhile are held until that Ready has gone out.
- **The identity** (secret and display name) is kept in the system keychain through `flutter_secure_storage`, under keys namespaced by profile. On Linux the plugin keeps all of an app's keys in one keychain item, so the app deletes only its own keys and never everything.
- **What Phase 1 servers lack is not offered** (D13). There is no Reply (a new `replies` capability), no reactions, no pins and no announcement channel type. Voice channels read "Soon" in Phase 1; since Phase 2 V0 they join (D24), and the camera and screen share controls stay hidden until there is media (`camera` and `screenShare` capabilities).
- **Private channels.** A private channel is made by allowing its maker, then denying @everyone. The Private switch therefore shows only to members with Manage roles.
- **The core gained `server_retry_now`**, which skips the reconnect wait or starts over after a failure. It also reports both certificate fingerprints when a server's identity changes. The app's Retry now button and its "Server identity changed" dialog use these.

## D23: Phase 1 acceptance checks (2026-10-07)

- `app/tool/check_m5.sh` and `app/tool/check_m6.sh` drive the real app (integration tests) against a real server. Each starts its own server on a free port in a temporary folder, with temporary XDG folders and its own profile, so it leaves the developer's server and data alone. The keychain is the exception on Linux: `flutter_secure_storage` keeps every key of the app, whatever the profile, in one Secret Service item named at build time. The checks only add and delete keys under their own profile's prefix, but the plugin rewrites that item whole, so a check racing the developer's own app writing its identity at the same moment could lose that write.
- M5 runs the app twice. The first run creates an identity and claims the server (TOFU). The second is the restart, which must come back connected.
- M6 asks for two app instances. `integration_test` drives only one app process, so the app plays the member, driven through the UI. The owner is a peer program on the same Rust core (`crates/opencord-core/examples/m6_peer.rs`). "Without reconnecting" is checked as exactly one handshake for the whole run. The owner answers the member's first message, so the answer can only arrive live. The owner's settings pages are covered by widget tests; the README describes the two-window run by hand.

## D24: Voice on the main gateway (Phase 2 V0, 2026-10-07)

- **Packages.** `voice.proto` and `internal.proto` sit in `proto/opencord/v1/`, where the plan puts them, but use the packages `opencord.voice.v1` and `opencord.internal.v1`. The plan's voice gateway names (Hello, Identify, Ready, Resume) would otherwise collide with the main gateway's. The protocol version stays 1: every change adds fields or messages.
- **Names.** Screen share requests are verb-first (`CreateStream`, `UpdateStream`, `DeleteStream`, `WatchStream`, `UnwatchStream`), as `CreateChannel` is; the plan's `StreamCreate`, `StreamUpdate` and `StreamDelete` are the events. Ids stay `int64` like every other id. Bitrates travel as bits per second, Discord's unit; the app shows kbps.
- **One settings message.** `VoiceSettings` carries both the voice and video settings (plan §5.2) and the soundboard settings (§11.7); `UpdateVoiceSettings` changes either. They are stored in `server_meta` under `voice.*`.
- **Upgrades.** Migration `0002_voice` gives existing servers' @everyone `USE_VOICE_ACTIVITY`, `USE_SOUNDBOARD` and `USE_EXTERNAL_SOUNDS`, so an upgraded server behaves like a new one instead of forcing everyone to push-to-talk.
- **Moderation** (server mute, deafen, move, disconnect) needs the permission in the target's channel and outranking the target, as kicks and nicknames do, except on yourself. Server mute and deafen are remembered per user while the server runs, across leaving and rejoining, as Discord's member flag is. They are not saved, so a restart lifts them, because the plan keeps voice in memory. A move needs `MOVE_MEMBERS` in both channels, and the target must be able to view and connect to the destination. Moves skip the user limit but not the configured per-channel cap, which binds everyone.
- **Permission changes.** Losing View channel ends a voice state, losing Connect does not, and losing Speak suppresses, as on Discord. This runs after every role, overwrite and membership change.
- **Tokens.** One Ed25519 key in the data folder signs voice tokens and media tokens, under separate domain labels. Voice nodes get only its public half. Media tokens are base64url bearer tokens, valid for 24 hours.
- **The client core** marks each voice state `this_device` rather than handing session ids to Dart. It holds this device's channel across all servers (one at a time) and, after a fresh session such as a server restart, joins it again. When the server refuses, the app is told this device left. When the connection fails, it tries again at the next Ready. `VoiceServerUpdate` and the media token stay in Rust, for the media engine and the soundboard.
- **Server settings** gain a Voice & video page for Manage server. The channel editor gains bitrate, user limit, voice chat and "Push-to-talk required", which sets or clears the @everyone deny of Use voice activity (plan §5.3). The desktop UI plan's §17.4, which describes this, has not arrived, so these follow the existing settings pages. Permissions the app cannot use yet keep the roles editor's "later" note.


## D25: Voice nodes and audio forwarding (Phase 2 V1, 2026-10-08)

- **str0m** 0.24.1 with default features off and the aws-lc-rs backend. The pure-Rust backend was the first choice, but in 0.24.1 it turns on dimpl's `rcgen` feature, which builds aws-lc-rs anyway. It runs in RTP mode with the direct API, without SDP. The node is ICE-lite and the DTLS server; clients control ICE and are the DTLS client. Each client sends on one media and receives each other person on a media named after their SSRC. SSRCs are unique per channel and kept end to end, and sequence numbers stay continuous across packets the node chooses not to forward.
- **Addresses.** The node binds `0.0.0.0` and `::` and tells str0m a fixed documentation address as each packet's destination, one per address family; the kernel does the routing. A candidate with an empty address means "the host you reached the voice gateway with". That is what `public_address = "auto"` sends, for the embedded node and for external ones, so no STUN server is involved.
- **Crates.** `opencord-voice` (AGPL) is a library: the node runtime, the voice gateway, the SFU and the control channel messages. `opencord-media` (MPL) is the client side, so far its voice transport. `opencord-voicebot` (MPL) is the headless test client, with libopus through the `opus` 0.4 crate (bundled and built statically). The `opencord-voice-node` binary belongs to `opencord-server`, to reuse its TLS and config code. The control channel's proof uses `hmac` 0.13.
- **External nodes** connect to the main server at `/internal/voice` on its own port, which exists only when nodes are configured. They prove a shared secret with HMAC-SHA256 over a random challenge. The secret is a file of at least 16 bytes; `opencord-voice-node generate-secret` writes 32 random bytes as hex. A node is known by its configured endpoint. It trusts the main server by the pinned fingerprint, or by the public certificate authorities when none is given. Registrations are limited to 10 per minute per IP address.
- **Choosing a node.** A channel's first participant gets the node with the fewest people, then the fewest channels, and ties go to the embedded node. In embedded mode, configured external nodes take part too. A channel keeps its node until it is empty.
- **Failover.** When a node's control channel closes, or is silent for 15 seconds, the main server gives its channels to other nodes, with fresh tokens. With no node left, voice states stay and wait; they get a node when one registers. Discord signals this with a null endpoint; here nothing is sent until a node exists. The node itself ends every call (close 4015) and lets nobody in until it registers again, so no connection outlives the main server's control over moderation. It reports only voice sessions that expired: endings the main server caused, replaced connections and shutdowns are not reported, since during a failover such a report would end the voice state the main server is moving.
- **Moves** close the old voice connection and send a `VoiceServerUpdate` for the new channel; a node never switches someone's channel in place.
- **Load reports** carry channels, participants, packets per second and bitrates. CPU is reported as 0 until the V10 load tests measure it. `SettingsUpdate` is not sent, since limits travel per channel in `ChannelUpdate`; `SpeakingActivity` waits for AFK moves (V9).
- **Not covered by automated tests:** the 15-second silence limit on either side of the control channel. A test would take 15 seconds, and the code is one timer in each loop.

## D26: The client audio engine (Phase 2 V2, 2026-10-08)

- **Crates.** cpal 0.18 for devices: its own PipeWire host on Linux (ALSA as the fallback), WASAPI and Core Audio elsewhere. rubato 5 resamples devices not at 48 kHz, rtrb 0.4 carries samples between the device callbacks and processing, and audio_thread_priority 0.38 raises the processing thread (RTKit over D-Bus on Linux, MMCSS on Windows; a refusal is logged and audio runs anyway). libopus through the `opus` crate, as for the voicebot.
- **Threads.** Device callbacks only move samples through lock-free rings. One engine thread wakes every 5 ms, keeps 30 ms queued for the speaker and runs the processing tick: microphone ticks through the gate into 20 ms Opus frames, and packets through each person's jitter buffer and decoder into the mixer. The network side is the transport's tokio task. Devices prefer 48 kHz and 10 ms buffers where offered. Measured without devices, the software path from microphone tick to speaker tick takes about 40 ms.
- **Jitter buffer.** Its own, per person, as the plan says: the delay is the 95th percentile of recent arrival jitter plus 10 ms, from 20 to 200 ms, set again at the start of each talk spurt. A lost frame comes back from the next packet's in-band FEC or is concealed; a backlog more than 100 ms over the delay is cut. RTP timestamps follow the sender's capture clock and a talk spurt's first packet is marked, so pauses and new spurts are visible.
- **Sending.** A level gate until V3's sensitivity settings (-45 dBFS, 250 ms hangover, 20 ms of pre-roll), or push-to-talk with a 200 ms release delay. Opus DTX frames are not sent, and nothing is sent while muted, server-muted or suppressed; a silent participant costs about 620 bit/s of keep-alives. Deafen also mutes.
- **Devices.** Settings keep device ids, with the name for while a device is unplugged. A chosen device that goes away falls back to the system default with a toast; the core lists devices every 2 s while in voice and switches back when the chosen one returns. The engine never lists devices itself, since that can take tens of milliseconds.
- **Connection states and recovery** (plan §7.14). The core reports awaiting endpoint, authenticating, RTC connecting, connected, reconnecting, no route and disconnected. A dropped gateway resumes while media flows. A connection that cannot be saved asks the server for a fresh token with the new `RefreshVoiceServer` request. On a network change the client moves media to a new socket as a new ICE candidate. The node follows a client's nomination from a new address only when it is signed with that client's ICE password, so a forged packet moves nothing. Media was back in about 100 ms in the tests.
- **Not in V2.** Per-person volume and local mute, and the push-to-talk key, exist in the engine, core and app API, but have no UI until the desktop UI plan's §17.3 and §17.5 arrive. The impairment shim (plan §15) waits for V4's bandwidth tests; loss and jitter were tested on the audio pipeline over a simulated network.

## D27: Voice processing (Phase 2 V3, 2026-10-08)

- **Echo cancellation and gain control** come from the `aec3` crate 0.4, a pure-Rust port of WebRTC's AudioProcessing (AEC3, AGC2), driven directly through its processing modules rather than its graph runtime. The graph cost about 15 % more per tick, which put Standard just over the 2 % budget in `docs/performance.md`. We chose aec3 rather than `webrtc-audio-processing` 2.1, which builds the C++ original. Both were run on the same synthetic recordings: a speech-like far end through a room (50 ms delay, 120 ms tail, a soft-clipping speaker), with near-end talk added later for double talk. At echo levels of -6.8, -20.7 and -32.8 dBFS, aec3 removed 39.7, 30.7 and 24.6 dB of echo, against 45.0, 32.7 and 22.0 dB for the C++ build. During double talk it kept more of the near-end voice at the loudest echo (-12.1 dB against -24.4 dB) and the same at the others (-6.4 against -6.0, -1.4 against -1.4). It costs about 130 µs per 10 ms against 80 µs, about 1.3 % of a core. The quality is comparable, and aec3 builds wherever Rust does. The C++ build needs meson, ninja and clang, and its Windows (MSVC) build could not be checked here. `webrtc-audio-processing` stays the fallback if aec3 falls short on real devices.
- **Steady tones.** Neither build cancels the echo of a steady pure tone for long: both let a 400 Hz tone's echo through after about half a second. AEC3 leaves stationary echo to noise suppression. Speech is what it is for, and the tests use a voice.
- **The high-pass filter** is our own second-order Butterworth at 100 Hz, which is what WebRTC's filter does. aec3 0.4's filter applies its 48 kHz coefficients to the 16 kHz low band, which moves its cutoff to about 33 Hz: it took only 1.6 dB off 50 Hz hum. Ours takes 12 dB off it and leaves 300 Hz and up alone.
- **The chain** follows plan §7.2: the high-pass filter, AEC3, noise suppression, AGC2, then the input volume and the gate. AEC3's own high-pass filter, noise suppressor, gain control and post filter are off in its pipeline. AGC2 runs as a second aec3 graph after noise suppression, so noise is not amplified, and it never touches the operating system's microphone volume. Everything Opencord plays is the echo canceller's reference, taken just before it goes to the speaker.
- **The echo's remains.** After AEC3, a microphone tick 25 dB or more under the loudest tick played in the last 300 ms (when that was above -60 dBFS) is taken for what is left of the echo. Voice activity never opens on it, and gain control skips it. Without this, Bob's default chain (echo cancellation, Standard, gain control, automatic sensitivity) sent 43 frames of echo back to Alice in the test, up to -34 dBFS, with his speaker 10 dB down at his microphone. AEC3 left about 30 dB less than the echo; AGC2 starts at +15 dB, and RNNoise rightly calls the residue speech. With the guard nothing goes back, with Standard or High. Bob talking over Alice still got 84 of 100 frames through (91 without the guard). The cost is that a quiet voice over a loud far end is gated, the trade-off of half-duplex.
- **Standard noise suppression** is RNNoise through `nnnoiseless` 0.5.2 (BSD-3-Clause), fed samples scaled to the 16-bit range. The tests use recordings (`crates/opencord-media/tests/fixtures/README.md`): a LibriVox reader, and public-domain keyboard, fan and street recordings and a CC BY-SA barking dog from Wikimedia Commons. With the noise at -35 dBFS under the voice at -22 dBFS, Standard took 12 dB off the fan, 55 dB off the street and 56 dB off the keyboard, and the voice came out within 0.1 dB. It took under 1 dB off the barking, and RNNoise rates some barks as voice. So the plan's "clearly reduced in both modes" holds for High only where barking is concerned; that is what High is for (plan §7.3).
- **High noise suppression** is DeepFilterNet 3, the network behind DeepFilterNet's real-time PipeWire plugin. DeepFilterNet's Rust library is published only as an old 0.2.5. Its latest commit (0.5.7-pre, October 2024) builds only against tract 0.21.4, from April 2024, because it mixes in ndarray 0.15 types and a field tract renamed in 0.21.6. So its streaming path for one channel is ported into `opencord-media` (`audio/deep_filter`, about 500 lines) on current tract (0.23). On the same audio, the port's output matches upstream libDF's within 1.8e-7 per sample, and its local SNR estimates within 3.8e-5 dB. The model (three ONNX files, 8.6 MB) and DeepFilterNet's MIT and Apache-2.0 licences sit in `crates/opencord-media/models/deepfilternet3`. The repository dual-licenses all its code, and the model files carry no other terms. On the same recordings, High took 85 dB off the fan, 85 dB off the street, 47 dB off the keyboard and 48 dB off the barking. It leaves a clean voice untouched, but trims a voice with noise under it by 3 to 5 dB; gain control, after it, makes the level up. High delays the microphone by 30 ms and needs about 0.3–0.5 ms per 10 ms tick here (3–5 % of a core, i7-13620H), against about 0.09 ms for Standard. Debug builds optimize tract and the FFT crates, so High keeps up while developing.
- **Falling back.** High gives way to Standard when it needs more than 60 % of each tick over the last two seconds (plan §7.3), or when it fails. The engine reports it, and it stays on Standard until High is picked again. With High, RNNoise still finds the voice probability for automatic sensitivity, from DeepFilterNet's output, so it lines up with what is sent.
- **The first-run benchmark** (plan §7.3) runs High for two seconds of audio with every stage on, whatever the local SNR, so it measures the worst case: about 4.6 % of each tick here. High is the default under 20 %.
- **Automatic sensitivity** opens the gate when RNNoise's voice probability for a 10 ms tick is at least 0.5, with the 250 ms hangover and 20 ms pre-roll. RNNoise still runs for the probability when noise suppression is off. Manual sensitivity is a level threshold, -45 dBFS by default. If no probability is available, automatic falls back to that level.
- **Threads.** aec3's graphs cannot move between threads, so the audio processor is now built on the engine thread itself. The engine reports whether it started.
- **Global hotkeys** (plan §7.13) live in `opencord-media` (`hotkeys`). Push-to-talk and the priority speaker key act on the audio engine straight from the core; the mute and deafen toggles reach the app as events. Bindings are written as the XDG shortcuts specification writes them, such as `CTRL+SHIFT+m`, `F12` or `grave`, with the key an xkb keysym name from a fixed set: letters, digits, F1–F24, numpad digits and a few others. On Wayland they are bound through the GlobalShortcuts portal, with `ashpd` 0.13. The portal wants the app's id, so Opencord registers as `dev.opencord.opencord` through the host app registry. That works only once the app's desktop file is installed (the Linux packaging ships it), so a development build answers "focused only". On X11 they come from XInput 2 raw key events, with `x11rb` 0.14, which see every key without taking it from other apps. This was tested against Xvfb, with keys typed through XTEST. On Windows and macOS, hotkeys work only while Opencord is focused for now. Their code could be neither built nor tried here, and CI builds those apps. Wherever hotkeys are not system-wide, the app handles the same bindings while focused, without swallowing keys. Nothing is bound by default; choosing hotkeys belongs to the desktop UI plan's §17.5, which has not arrived.

## D28: Video transport (Phase 2 V4, 2026-10-08)

- **Wire format.** H.264 on payload type 102 with RTX on 103 (packetization mode 1, profile 42e01f advertised; nothing on the path decodes). Opencord packetizes RFC 6184 itself, single NAL units and FU-A with payloads up to 1080 bytes, over lists of NAL units. str0m's packetizer sits behind its `unversioned` feature and scans for Annex B start codes, which a frame transform could create. Layers and keyframes are marked in an Opencord frame-marking header extension (id 9, one-byte form): a keyframe bit, a first-packet bit and the layer index, plus width and height on a keyframe's first packet. The RTP marker bit ends a frame. The node assigns every SSRC: each layer's, its RTX, and the one receivers get the track on, so a receiver sees one continuous stream across layer switches.
- **Frame transform.** Every encoded frame passes through a `FrameTransform` in the client transport, both ways: whole Opus frames, and each NAL unit after its one-byte header, so codec framing stays intact (the shape DAVE uses). It is the identity for now. An XOR transform and the impairment shim (str0m-netem, by str0m's authors) sit behind `opencord-media`'s `testing` feature. With every payload XORed end to end, audio and video still flowed through the node, layer switches included, since it reads only RTP headers and extensions.
- **Tracks.** A track id is unique within its channel, because `MediaSinkWants` names tracks only by id. Clients pick random ids, and the node refuses one already in use. `PublishTrack` is checked. Ids are 1 to 64 visible ASCII characters. Each participant may have one camera and one screen. A camera is at most 1280×720 at 30 fps, and a screen stays within the server's preset. A track has one to three layers named l, m and h, each taller than the one below and within its ceiling. A missing permission, or cameras turned off, gets FORBIDDEN; going over the limits gets QUALITY_LIMIT; a full channel gets CAMERA_LIMIT. A permission or limit change that no longer allows a track stops it at once. `MediaSinkWants` has its own allowance of 20 a second (plan §14). The client sends at most 10 a second, and the latest wins.
- **Layers for receivers.** Every 200 ms the node gives each receiver a budget: 90 % of its TWCC estimate, less the audio it gets. Everyone gets their lowest layer first. Upgrades then go by priority, screen shares before cameras and taller tiles first. A layer costs its declared maximum, and never less than the layer below. Measuring what each layer actually sent went wrong whenever a sender could not send a layer at its full rate. Going up needs 15 % headroom, and the layer being sent rides out a dip to 85 % of its cost. Switches wait for a keyframe. Keyframe requests are paced at one a second per layer; the plan says per track, which would hold up a second receiver's switch.
- **What senders encode.** The node asks each sender for the layers its receivers would get if every layer were on, plus those being switched to or forwarded. A layer nobody has needed for a second is let go. Asking only for what receivers get now deadlocked: a layer that had been stopped could never fit, so it was never asked for again. When a layer that was asked for has not arrived after a second, the node also asks for the layer below, and keeps asking for both. Within that, the client transport decides what its uplink can carry (plan §7.10) and tells the app with `VoiceEvent::Encode`. The camera's top layer goes first, then its middle layer, then the screen's low layer; then the screen slows down to 5 fps, then shrinks to a quarter of its pixels. A camera's low layer and a screen's main layer are never cut: their encoders get less, because a sender that sends nothing never learns that its uplink came back. Room for voice is kept while the participant has talked in the last 10 s. A plan rides out a dip to 85 % of its cost, and recovers one step a second with 15 % headroom.
- **Congestion control.** str0m's TWCC estimator runs at both ends. The real-time tests showed four things it needed:
  - Forwarded video leaves the node unpaced. str0m's per-stream queue is unbounded and drains at 1.1× the estimate, so after a drop, the new layer's keyframe waited seconds behind the old layer's backlog.
  - A connection's clock is brought to the present before a packet is written for it, and datagrams are stamped as they are read.
  - A receiver whose reports show 20 % loss or more (smoothed) is capped at what got through, without waiting for the estimator. Loss comes from the reports' running totals, because str0m's loss fraction wraps when a retransmission lowers the total.
  - Both ends ask for a probe themselves when they want more than their estimate allows and have been calm for 2 s, at most every 5 s. str0m caps its estimate at 1.5× what is being sent and seldom probes on its own.
- **Limits.** A track sending more than 1.25 times the sum of its layers' maxima for over 5 s is stopped with QUALITY_LIMIT. Each participant's inbound media passes a token bucket at 1.2 × (its tracks' ceilings + 300 kbps for voice) with a second's burst. What exceeds it is dropped.
- **Test pattern.** Until V5 brings an encoder, video is a synthetic pattern of H.264-shaped access units: SPS, PPS and an IDR slice on keyframes, one slice otherwise. Each is sized to its layer's bitrate and carries a frame number and a checksum, which receivers check; nothing decodes them. The voicebot publishes it (`--camera`), publishes it again when its call moves to another node, and watches others (`--watch HEIGHT`).
- **Timing.** With a receiver's downlink capped at 500 kbps, the node moved it to a lower layer within 1.0 to 1.9 s in release builds, and back up once the cap was lifted. That real-time test runs only in release builds, because a debug build's processing delays distort the estimator. The SFU's own tests check the same behaviour on a virtual clock in every build. Tests that depend on estimates run one at a time. On localhost, video takes 4 to 11 s from start to reach the top layer, because the receiver's downlink is probed first and the sender's uplink after it. V10 will try kernel receive timestamps and probing as soon as a layer is asked for.
- **The app** gets the new transport events and ignores the video ones until V5 shows video.

## D29: The camera (Phase 2 V5, 2026-10-09)

- **Linux first.** Encoding, decoding, capture and textures are Linux-only for now. Windows and macOS backends can't be built or run on this machine, and making FFmpeg a dependency there would break their CI builds. On those systems the camera reports "not supported on this platform yet", as V3 did for global hotkeys. The plan's Windows and macOS acceptance waits for those machines.
- **Codecs.** FFmpeg through ffmpeg-next 9.0, the most used binding. It is in maintenance-only mode but builds against FFmpeg 3.4 to 9.0. Encoders are tried in order: VA-API, then NVENC, then OpenH264 (Cisco's library, loaded at run time; plan §7.9). libx264 is never used, because it is GPL. The VA-API driver is chosen per render node from its kernel driver (i915 or xe gives iHD, amdgpu gives radeonsi) rather than read from `LIBVA_DRIVER_NAME`. Hybrid laptops often set that to NVIDIA's decode-only driver, as this one does. Video is Constrained High (High without B-frames, profile-level-id 640c1f). Keyframes come only on request: the GOP is an hour long. Decoding uses FFmpeg's H.264 decoder in low-delay mode on one thread. Layers taller than 360 lines decode on VA-API, smaller ones in software.
- **Capture.** Cameras come through the Camera portal and PipeWire (pipewire 0.10.1, the version cpal already brings; ashpd 0.13 for the portal). V4L2 is the fallback, but never after the user refused access. Opencord lists a camera's modes itself and asks for exactly one: at least 30 fps, then the smallest size reaching 1280×720, then raw formats over MJPEG. Leaving it to PipeWire's negotiation would make the result depend on the camera's format order. Ids are `pipewire:<node.name>` or `v4l2:<by-id path>`, both stable across restarts.
- **Sending.** Layers are 180, 360 and 720 lines at 15, 30 and 30 fps, with 150 k, 500 k and 1.5 Mbit/s scaled by pixel count. Each layer keeps the camera's shape. Each track has one thread, and when encoding falls behind, the newest frame wins. Encoders open on first use and reopen, starting with a keyframe, on an error or a bitrate change over 20 %. `Encode` carries a bitrate per layer. When even the lowest layers don't fit, all of them are turned down together in 10 % steps, never below 30 %.
- **The CPU path.** Camera frames become NV12 on the CPU, and the encoders upload them. YUYV and MJPEG's full-range 4:2:2 or 4:2:0 planes convert directly in Rust. A layer exactly half or a quarter of a larger one is the 2×2 mean of that one's picture. Everything else goes through swscale (bilinear, BT.601). Uploading once and scaling on the GPU is V10's zero-copy work. See docs/performance.md for the measurements. Two notes on them:
  - At 30 fps the governor keeps clocks low, so every step costs 5–7× its back-to-back time.
  - VA-API's fixed per-frame overhead makes the small layers cost almost as much to encode as the large one.
- **Receiving and drawing.** Each visible tile gets a receiver thread, and hidden tiles drop their decoders. Pictures become RGBA fitted into the tile's size in physical pixels. Video reaches Flutter through irondash pixel-buffer textures (irondash_texture 0.5.0, irondash_engine_context 0.5.5). They are created and released on Flutter's main thread, and each holds only the newest picture. Textures count pictures presented and drawn, so tests can prove that Flutter drew a camera.
- **In the app.** The preview is mirrored, the sent video is not, and tiles crop to their shape. A camera that can't start turns the toggle back off and says why; "Camera limit reached in this channel" is the plan's own wording. A camera that stops by itself, or that the node stops, turns the toggle off. Leaving voice turns the camera off.
- **Tests and checks.** A virtual PipeWire camera (YUYV or MJPEG at 720p30) stands in for a webcam in tests, in the measurement examples (`camera_load`, `codec_costs`) and in the load check. Two scripts run the real app against a real server: `app/tool/check_v5.sh` (one voicebot camera) and `app/tool/check_v5_load.sh`, which is the acceptance check: nine cameras, run as a profile build. The real webcam and the V4L2 path aren't covered by tests.
- **What the load check found.** Three fixes came out of it:
  - The node forwarded each receiver its copy of a stream starting at the publisher's extended sequence number, rollovers included, for video and audio alike. SRTP takes a new stream's first packet to have no rollovers, so someone who joined after a publisher's sequence numbers had wrapped got nothing from that stream: no video, and from about 20 minutes into a call, no voice either. Copies now keep the low 16 bits and start their rollover count at 0.
  - A receiver waiting for a keyframe now asks for one (a PLI on its track, at most once a second). Before, it waited for the transport to notice a loss, which never happens when frames arrive before a tile's decoder exists.
  - The voicebot retries for up to 2 minutes when it can't connect or is rate-limited, because bots started together from one address hit the server's per-address limits.
- **The Camera portal asks unsandboxed apps too.** xdg-desktop-portal 1.22 shows its access dialog to the app, and turning the camera on waits for the answer. `OPENCORD_CAMERA_PORTAL=0` makes the app read cameras straight from the PipeWire session, which an unsandboxed app is allowed to do. Unattended checks use it, because nobody is there to answer.
- **Not done in V5.** Three pieces wait for the desktop UI brief's camera section (§17.5): the camera picker, a device list that follows hot-plugging, and a preview before turning the camera on. `chooseCamera` in the repository is the seam the picker will use.

## D30: Screen share (Phase 2 V6, 2026-10-09)

- **Server.** Streams live with voice states, one per user in their channel. `CreateStream` needs SCREENSHARE, a quality within the server cap and, rate-limited 5/min, a source. Going live again replaces the stream and keeps its viewers. `self_stream` is the server's: true while the user has a stream in that channel. Streams end when the streamer leaves, moves, loses SCREENSHARE or sight of the channel, or the cap drops below the stream. Watching needs a voice state in the stream's channel and room under `max_stream_viewers`; a full stream answers STREAM_VIEWER_LIMIT. Ready lists visible streams.
- **Node.** The SFU forwards a screen track only to the stream's viewers (tracked per channel and streamer). Nobody receives until they watch; viewers who leave the channel stop watching.
- **Capture.** Linux screen share comes through the ScreenCast portal (ashpd 0.13). The portal's session lives as long as the share. Restore tokens are kept for "Share the same screen again". The PipeWire consumer reads BGRx/BGRA/RGBx/RGBA, any size (2..8192), up to the share's frame rate, without modifiers (shared memory; DMA-BUF import is V10's zero-copy work). Empty buffers and errors end the capture.
- **Virtual screen.** A virtual PipeWire screen for tests and checks (`examples/virtual_camera -- screen WIDTH HEIGHT FPS`), in the same form as the camera but without the Camera role and with changing colour per frame. It can resize like a window.
- **Sending.** A screen's layers are "h" (the preset size, at the share's frame rate) and, when above 480p, "l" (at most 640×360 at 15 fps). Content mode is "motion" above 30 fps: frame rate first; otherwise "detail": resolution first. The planner cuts by fps, then by size. The sender keeps a last picture and sends it at 1 fps while the source is still.
- **Layer costs.** Both the node's receiver allocation and the sender's planner hold a layer on what it actually sent ×1.25 when under its maximum. This was wrong: declared maximum bitrates left layers under-sent, and the estimator settled at about 1.5× what was sent. Going up still costs the maxima. Probing starts from half the target, at the node and in the sender.
- **App.** The share dialog offers 480p·720p·1080p·1440p·Source and 15·30·60 fps as chips, with options above the server's cap disabled. The sound switch is disabled ("Sharing sound comes in a later update.") until V7. While live, the controls menu offers Change source, Change quality and Stop sharing. Stream tiles show "is live" and a Watch button. A watched tile opens in focus mode. The sidebar's LIVE pill joins the channel and watches. This device's own tile shows a 5 fps preview and an eye-count popover of viewers. Stream audio is V7.
- **Tests.** `app/tool/check_v6.sh` runs two checks: the app watches a voicebot's screen share, and the app shares a screen while a voicebot watches it. A virtual screen serves the app's share.
- **What was found.** Two bugs:
  - The video transport looked layers up by their `rid` index (1-based), but the frame carried the layer's position in the track (0-based for screens, which have [l, h]). Every screen main-layer frame was dropped, and every keyframe request for it was wrong. Fixed in `send_video` and `on_keyframe_request`.
  - The echo guard called any microphone tick 25 dB under what was just played "only echo". With headphones, someone else heard at a normal level, and this person's mic at −30 to −45 dBFS, 48–94 % of their speech was marked, so voice activity would not open and gain control skipped it. The guard now checks that the canceller also took at least 10 dB out of the microphone over the same 300 ms window: that many dB means the canceller had something to work on, and what is left is echo, not speech.

## D31: The soundboard (Phase 2 V8, 2026-10-13)

- **Sound files.** Sounds are Ogg Opus, 48 kHz, at most 256 KB and 5 seconds (plan §11.2). The Ogg reader and writer are our own, in `opencord-common` (about 300 lines, shared by the server and the client). They are strict: every page's CRC, one logical stream, consecutive page numbers. The server measures a file by its packets as well as its header, so a file whose header claims one second but whose packets play for six is refused. Uploads are mono, since every sound plays mono.
- **Crates.** Files to make sounds from are decoded by **Symphonia 0.6.1** (MPL-2.0, pure Rust, covering MP3, AAC/M4A, FLAC, Vorbis and WAV). Its features are limited to those formats. Symphonia has no Opus decoder, so Ogg Opus goes through our reader and libopus. Loudness normalization to −18 LUFS uses **ebur128 0.1.10** (MIT, Sebastian Dröge's port of libebur128): it applies a gain only, lowered so the true peak stays ≤ −1 dBTP. The app picks files with **file_selector 1.1.0** (Flutter's own plugin; macOS gets the user-selected read-only entitlement).
- **Default sounds.** The eight default sounds are synthesized by `examples/default_sounds.rs` from oscillators and seeded noise, so their licence is ours. They are built into the client and never uploaded.
- **Server.** Uploads are `POST /media/sounds?name=&emoji=&volume=` with the raw file as the body (no multipart). They answer with the gateway's protobuf `Response` envelope, so errors keep their codes. Every play is checked again on the server (plan §11.5): soundboard on, in that voice channel, not deafened, server-muted or suppressed, `USE_SOUNDBOARD`, the sound itself, and for external and default sounds their setting and permission. Then a per-user cooldown and at most three sounds at once per channel. `VoiceChannelEffect` goes only to the sessions connected to that channel, the player included, and carries the sound's length for the ring. External sounds are kept by hash, 50 MB at most, the least recently played going first.
- **Client.** The core speaks HTTPS to the media endpoints with a small HTTP/1.1 client over the server's pinned certificate, instead of adding reqwest or hyper for a few requests of at most 256 KB. Media tokens stay in Rust and are renewed once on a 401. One cache serves every server: `<app data>/sounds/<sha256>.opus`, 200 MB, least recently played first, checked against its hash when written and read. Every sound is fetched in the background on Ready and when it is added, two at a time per server, so a sound plays at once when someone plays it. Sounds play through the engine's playback mix like voices, so the echo canceller hears them and the master volume and limiter apply. They are not played when this device is deafened or has muted the player, the player's soundboard, or all soundboards. Previews play only here: in the call's engine, else the mic test's, else a speaker-only engine closed 500 ms after the last preview.
- **App.** The picker opens from the voice view's control bar, the voice panel and Ctrl/⌘+Shift+B. Its sections are search, Favorites, This server, each other connected server (their sounds play here as external) and Default. Sounds that can't be played here are dimmed, with the reason as a tooltip, and a bar shows the cooldown. Whoever plays a sound gets a dashed ring outside their avatar or tile for the sound's length. It sits outside the solid speaking ring, so both show together, and it stands still with Reduce motion. Server settings → Soundboard holds the settings (Manage server) and the sounds (Manage soundboard). The trim editor takes up to 5 seconds of a file, with preview, name, emoji, volume and normalization (on by default). User settings → Sounds has the soundboard volume and "Mute all soundboards".
- **Not done.** "Mute their soundboard" works in the core and the repositories, but has no menu item: the per-user voice menu (UI plan §17.3) does not exist yet. The join and leave sounds of UI plan §17.5 come with V9.
- **Tests.** `app/tool/check_v8.sh` runs the real app against a real server. The owner bot uploads a sound made from a WAV file, and another bot plays a default sound every few seconds. The app shows that bot's ring and plays the uploaded sound from the picker, and the bot receives it. The voicebot test `tests/soundboard.rs` has three listeners take a played sound through the cache-and-decode path; they were ready 16–19 ms after the play, within 3 ms of each other (target: 150 ms). A mix test checks that someone speaking during a sound is heard together with it.

## D32: The Linux bundle carries its FFmpeg (2026-10-13)

- **Why.** CI built the Linux bundle against Ubuntu's FFmpeg and shipped it without FFmpeg, so it started only where the system had that exact major (libavutil.so.58 for a 24.04 build). Ubuntu 25.04 and up, Arch and Fedora have other majors, and the app failed before showing a window.
- **What ships.** `app/tool/build_ffmpeg.sh` builds FFmpeg 9.0.2 (checksum-pinned, LGPL) as shared libraries with only what D29 uses: the H.264 and MJPEG decoders, VA-API H.264 decoding and encoding, NVENC, the MJPEG encoder and swscale. NVENC's headers come from nv-codec-headers 13.0.19.0; NVIDIA's libraries still load at run time. The libraries link only to libva, libva-drm, libm and libc. libva stays the system's: its drivers come with the system and must match it, and libva.so.2 is the same on every current distribution.
- **How it is found.** CI copies the libraries into `bundle/lib` and sets libopencord_core.so's RUNPATH to `$ORIGIN`, so the bundle's FFmpeg is used even when the system has another of the same major. A check starts nothing but `ldd` on the executable without the build's paths and fails the job if anything is missing or FFmpeg would come from the system. Both CI jobs build and test against this FFmpeg (cached by the script's hash), not the runner's.
- **glibc.** The Flutter job is pinned to ubuntu-24.04 rather than ubuntu-latest, so the bundle keeps running on glibc 2.39 and newer until the pin is moved on purpose.
- **Development builds** still use the system's FFmpeg. To try the shipped one, run the script and build with `PKG_CONFIG_PATH=<prefix>/lib/pkgconfig`.

## D33: A screen share keeps its main layer (2026-10-14)

- **Why.** In the M8 call across machines (docs/plans/macos.md §7), a screen share watched after it started showed nothing, and once it did show, viewers got the low layer: text could not be read. The empty tile was the core's: a share never answered the node's keyframe requests, because the core passed them only to the camera's sender. The Mac session fixed that (86666ae) and logged the rest for the node.
- **Still screens.** A sender sends an unchanged screen again only once a second (`video/sender.rs`, `KEEPALIVE`), and the node called a layer stopped after 1 s without a packet. A still screen's layers kept stopping and starting: each time, its viewers lost their layer, the node asked the sender for the low layer again, and the viewer climbed back from the bottom. In the node's test of a still screen sent every 1.1 s, a 1080 px viewer got **no picture at all in 10 s**. A screen's layers are now produced until **2.5 s** without a packet (a camera's stay at 1 s); the same viewer gets every picture on the main layer, and the sender is told nothing new.
- **Tile size.** A layer was the tallest no taller than its tile, so a 676 px tile of a 758 px share got the 378 px layer, scaled up. A screen is now never scaled up: it gets the smallest layer at least as tall as its tile, or the tallest when none is. Cameras keep the old rule.
- **Encode.** With the node's requests steady, the core passes them to the screen share's sender as it does to the camera's, so a share encodes only the layers someone watches, within its uplink.
- **Checked on Linux.** The proof is the node's test of a still screen (`a_still_screen_keeps_its_main_layer_and_its_sender_is_left_alone`), which fails without the change. A live run does not show the cycling here: with a release server, a voicebot sharing 720p30 (a moving scene) and one watching at 1080 px, the node's requests settled on the main layer within about 8 s and stayed there, before the change (1617 of 1696 pictures on the main layer) and after it (1506 of 1624). `check_v6.sh` passes. The M8 report of the camera's 720p layer never arriving does not happen here either (1614 of 1800 pictures on it), so it points to the senders' uplinks on the Mac and Windows, not the node.
- **A share starts sharp (same day, after a call between the Mac and Linux).** The share was still blurry at first and sharpened only as the screen moved. The node's log showed why: a viewer got a screen's main layer only once its downlink estimate had room for the layer's declared maximum plus 15 % (2.3 Mbit/s at 720p30, 4.6 at 1080p30), and an estimate grows only with what is sent, which for a still screen is almost nothing. A 1080p share's viewer stayed on the 360p layer for all of its 75 s. Four changes, each found by the node's tests or the voicebot run:
  - A screen's layer is **counted at what it is likely to send**: what it sends ×1.25, at least half its maximum, at most its maximum. Cameras keep their maximum. The downlink is still probed for the maximum, so the estimate grows with a screen that starts moving; probing only for the likely cost left a moving share's viewer switching layers every second or two.
  - A viewer that gets less than it asked for, with no congestion for 30 s, is **trusted to have room**: its estimate starts again at 1.5 times what it needs. str0m smooths its estimate over 3 s, so it grows about a quarter a second; a viewer of a still 1080p share otherwise waited over 6 s. If the room is not there, the loss and the falling estimate move it down. After congestion it probes from where it is, without the jump, which would itself take it up and down again every probe.
  - **A switch already chosen counts as the layer being sent**, at what that layer sends. It waits for the layer's next keyframe, a second away on a still screen, and the estimate settling toward what is sent meanwhile called it off.
  - **The sender trusts its uplink the same way while it shares a screen** (`transport/media.rs`), so a share starts at its full frame rate instead of a third of it.
- **Measured.** In the node's tests, a still 720p and a still 1080p share watched late reach the main layer in 1.1 s (before: 6.3 s and 9.3 s); a viewer capped at 1 Mbit/s tries a 1080p share's main layer once and stays on the low layer. With a release server, a voicebot sharing 720p30 and one watching at 1080 px: **1798 of 1798 pictures on the main layer**, and the node changed what it asked the sender for 4 times, all at the start.

## D34: macOS (M0 to M8, 2026-10-13 to 2026-10-14)

The Mac session's log is `docs/plans/macos.md` §7; this is what it decided. The test Mac is an Intel MacBook Pro (i7-9750H, 2019) on macOS 15.8, so Apple silicon is unmeasured.

- **Bindings.** The objc2 0.3 framework crates (cpal's), delegates through `define_class!`, `objc2::available!` for OS versions. VideoToolbox, Core Media and Core Video are declared by hand (`video/codec/macos/ffi.rs`, about 30 functions): their generated free functions are deprecated aliases that `-D warnings` refuses.
- **Minimum versions.** The app needs 13.0. The camera works on 13 and lists Continuity Camera from 14. Screen sharing needs 14.0 (the system's picker; 13 says it needs 14). A share's sound needs 14.2 (process taps). Naming a shared window's app, so the app doesn't ask "Sound from", needs 15.2 (`includedWindows`).
- **Keybinds.** A listen-only `kCGSessionEventTap` on its own thread, re-enabled when macOS disables it. Printable keys come from the current layout, read on the main queue (HIToolbox aborts off it in an app) and rebuilt on a layout change. With no keybinds the app neither taps nor asks for Input Monitoring, so the prompt comes with the first keybind. Keys a Mac doesn't have (Print, Scroll Lock, Pause, Menu, F21–F24) stay unbound. While any app has Secure Event Input on (a password field), no keybind works.
- **H.264.** VideoToolbox directly, no FFmpeg: hardware first, then its software encoder, each with low-latency rate control first (without it the hardware encoder overshot by 40–46 %). A process's first hardware encoder takes 0.67 s to open, so one is opened and dropped at launch. VideoToolbox conceals a damaged picture, so an access unit that gives no picture counts as an error and asks for a keyframe. Scaling and conversion use pic-scale and yuv (1.3 ms for 1080p NV12 to 640×360 RGBA, against 9.9 ms hand-written).
- **Textures.** irondash 0.5 makes BGRA IOSurfaces and copies bytes unchanged, with rows Metal refuses (it needs 256-byte rows; the app crashed at the first tile). The core stretches each picture to a width that is a multiple of 64 pixels and swaps red and blue (`video/flutter.rs`, macOS only).
- **Camera.** AVFoundation, the shared mode rule over the device's formats, NV12 scaled to fit 1280×720. With no camera chosen, macOS's `systemPreferredCamera` (14+). Turning it on takes 1.1 s, over §8's 1 s: the FaceTime HD camera gives its first frame 0.65 s after starting, and opening it earlier would light it before anyone asked.
- **Screen share.** ScreenCaptureKit through the system's `SCContentSharingPicker`, captured at the content's pixels within the share's budget (capturing the full Retina size cost 82 % of a core at 1080p30; at the budget, 24 %). After a pick Opencord brings itself back in front, 400 ms later, with the deprecated `activateIgnoringOtherApps` (the polite call does nothing). SDR only.
- **Share sound.** A Core Audio process tap in a private aggregate device, everything but Opencord's processes or one app's. An app's processes are found by bundle ID and through the process macOS holds responsible (a private symbol, looked up with `dlsym`): Safari's sound plays from WebKit's processes. Taps work inside the sandbox.
- **Audio devices.** On macOS a device opens at its own rate and the engine resamples: asking for 48 kHz sets the whole system's rate, and once AirPods' microphone opened (16 kHz) their speaker could not be reopened, so calls went silent. A device whose rate changes is silent for about 1.1 s.
- **Entitlements.** The release build has `network.server` (without it the sandbox stopped voice's UDP socket, silently) and differs from Debug only by `cs.allow-jit`. `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` keeps `get-task-allow` out of the release. The release is signed ad hoc and not notarized, so macOS asks for every permission again after each update.
- **Shared fixes found on the Mac.** A share now answers keyframe requests (a share watched late was empty everywhere); leaving voice clears the camera flag; a voice update is sent only when mute or deafen changed (three per join had run into the server's limit, the "slow down" lockout); a camera menu (right-click on Camera, or Voice & audio → Devices) switches at once.
- **The Mac's findings, as the Linux session took them** (2026-10-15):
  - A sign-in refused for coming too often now waits the server's `retry_after_ms` before trying again (it used its own backoff, which can be shorter). A voice rejoin after a new session that is told to slow down tries again after the wait, up to five times; before, it gave up, and the app thought it was in a channel the server had not put it in. The lockout the Mac saw was the three voice updates per join, fixed by the Mac.
  - A device that would not open is tried again, quietly, after 1 s, the wait doubling up to 10 s; before, it stayed silent until the call was rejoined.
  - When a headset's microphone and speaker fall back within 2 s of each other, one notice tells of both; the second used to hide the first.
  - Switching cameras retries for up to 1 s while the camera switched from closes, so choosing the camera already on by its name (after Default) no longer fails as busy.
  - Debug builds optimize `aec3` and `nnnoiseless` like DeepFilterNet's crates: unoptimized, they took 79 % of a throttled Mac's audio thread and the call cut out.
- **Found by running it.** A run under Xvfb crashed with `kill -SEGV` showed three things, now fixed with tests:
  - The crash line was written, but the process didn't die: a sent signal faults nothing, so returning from the handler let the app carry on. A sent crash signal now goes to its default action.
  - SIGTERM read as a crash.
  - Dart names were taken for domains.
  Reading the code back also found two more: a corrupt `update.json` would have stopped the app starting, and a clean quit followed by a few lines would have read as a crash.
- **Checks.** `app/tool/macos/` holds the Mac's twins of the Linux checks (BlackHole, sox and `afplay` in place of PipeWire's sinks) and `serve_lan.sh` for calls across machines. Every acceptance passed, including AirPods during a call, sleep and wake, Continuity Camera, the "no double audio" test (Talker at −117.8 dBFS in the stream, the music at −12.0) and the call between the Mac, Linux and Windows. Not checked: two monitors with mixed DPI, HDR, macOS 13 and 14.0–14.1 (read only).

## D35: Windows (W0 to W8, 2026-10-13 to 2026-10-14)

The Windows session's log is `docs/plans/windows.md` §7. The test PC is an i7-13620H laptop with an RTX 4070 and Intel UHD, on Windows 10 22H2 (build 19045), so screen share sound was never captured.

- **Bindings.** The `windows` crate 0.62 (cpal's). COM is multithreaded, on Opencord's own threads, never on Flutter's UI thread.
- **Floors.** Windows 10 21H2 for voice, keybinds, camera, video and screen share; build 20348 for a share's sound, read with `RtlGetVersion` (`GetVersionExW` lies without a manifest). Below it the switch reads "Sharing sound needs Windows 11".
- **Keybinds.** One `WH_KEYBOARD_LL` hook on its own thread; `RegisterHotKey` is not used, so Opencord never takes a key away from another app. Keys the keyboard has twice match on the extended-key flag too, so keypad 4 with Num Lock off matches nothing, as on Linux. AltGr's phantom left Ctrl is dropped by its extended flag. Printable keys follow the foreground window's layout, rebuilt every 500 ms on the hook thread. Keys typed into a window run as administrator never reach the hook (UIPI).
- **Codec.** FFmpeg through the shared codec layer, encoders NVENC → AMF → Quick Sync → OpenH264, D3D11VA decoding on the default adapter, and the five LGPL DLLs bundled beside the exe (the build fails without `FFMPEG_DIR`). CI first pinned BtbN's asset by URL and SHA-256, but BtbN deletes dated builds after about two weeks; since 2026-10-31 CI builds FFmpeg itself with `app/tool/windows/build_ffmpeg.ps1`, Linux's set of codecs with Windows' hardware, cached by the scripts' hash. Media Foundation is openable but left out of the list: it holds 16 pictures before the first comes out (about 533 ms). `profile=high` is set per encoder (`h264_mf` has no `profile` and refused to open). The decoder sets `err_recognition = EXPLODE | BITSTREAM` on Windows only: FFmpeg there concealed damage and never asked for a keyframe. Linux already reports it, so Linux is left as it is.
- **Camera.** Media Foundation's source reader with converters off; the id is the device's symbolic link. Windows' Frame Server shares cameras between apps, so "another app has the camera" doesn't happen.
- **Screen share.** Opencord's own picker (Screens and Windows tabs; GDI thumbnails, so the picker doesn't put a capture border on every window), Windows.Graphics.Capture polled on its own thread, the CPU path for conversion (1080p30 at 14.8 % of a core in a debug build). The `Closed` event never fires without a message pump, so the window's handle is checked every 250 ms. A window's sound is its process (for UWP apps, the hosted CoreWindow's).
- **Share sound.** WASAPI process loopback, excluding Opencord's process tree, or including one process's; the app list leaves out any `opencord` and `audiodg`. Written and unit-tested, never run: process loopback needs build 20348 and the PC is 19045.
- **Tests.** `app/tool/windows/` holds the PowerShell twins of the checks (VB-CABLE, ffmpeg/ffplay, `SendInput`); they exit 0 passed, 1 failed, 2 proved nothing. `cargo test` runs with `--test-threads=1` there: a GeForce card caps NVENC sessions, and a test suite opening dozens falls through to Quick Sync and misses the sender's timings.
- **Shared code findings, and what the Linux session did with them** (2026-10-15): `v5_test.dart` waits for both counters it asserts; CI gains Rust jobs on Windows and macOS. Still open: Print Screen can't be recorded as a keybind on Windows, though it works once set. Windows sends a focused window only its key-up, and Flutter's Windows embedder drops an up whose down it never saw (`keyboard_key_embedder_handler.cc`), so no Dart change can see it; the runner's message loop (`app/windows/runner/main.cpp`) would have to send the view a key-down before Print Screen's up, checked on Windows. Also open: the 120 MB of FFmpeg DLLs (a minimal build like D32's should take the download under 100 MB; it has to be built and checked on Windows); no software H.264 encoder on Windows (fetch Cisco's OpenH264, accept Media Foundation's half second, or require a GPU encoder: the user's decision); the echo canceller not demonstrated (the laptop's speakers reach its microphone 38 dB down); the screen share sound capture on Windows 11; code signing and an installer.
- **The top layer on Windows.** On this PC a camera never reached its top layer and screen shares barely arrived, in the app and in the shared `tests/video.rs`, while Linux reaches both. The screen share half was the missing keyframe answer and D33's layer cycling, both fixed since. The camera half is not explained: the node and the senders are the same code as on Linux, so the likely difference is pacing or timers on Windows (its default timer resolution is 15.6 ms), which the bandwidth estimate reads as queueing. It needs a measurement on Windows.

## D36: Basic Discord features (Phase 2 V9, 2026-10-15)

The desktop UI plan's §17.5 never arrived, so where Phase 2 §12 says only what, the voice view follows Discord. Opt-in stream watching (V6), channel limits and bitrates (V0), the priority speaker, the "You're muted" reminder and the mic test (V3) and server moderation (V0, V1) were already in place.

- **Chat in voice channels.** The server takes messages and typing in voice channels with View channel and Send messages, unless the channel's "Text chat in this channel" (§5.3) is off. The voice header's Chat button, with the unread count while closed, opens the chat as a 380 px column beside the tiles, in the member list's place. When fewer than 600 px would be left for the tiles, the chat shows on its own. The voice row shows unread messages and mentions like a text row. History from before someone joined the server counts as read, as for text channels.
- **Video-only tiles.** "Hide non-video participants" in the header leaves camera and screen tiles; with none, the view says "No one has video on". Both choices are remembered.
- **Voice sounds.** Ten short cues, custom sound effects in `crates/opencord-media/sounds/cues/` (the synthesizer that first made them is gone), for joining or moving, leaving, someone else coming or going, mute, deafen, and a stream starting or ending in the channel. They play on this device only, through the soundboard's preview path, so the leave sound plays after the call's engine has gone. Deafened, they still play, others' comings and goings included: the mixer lets this device's own sounds (cues and previews) through while deafened, but not anyone's soundboard sound. User settings → Sounds has a switch for each of five groups, all on.
- **AFK.** Someone is moved to the AFK channel (and suppressed there) once they have neither spoken nor touched their keyboard or mouse for the server's timeout. Someone streaming is never moved. The node tells the main server when someone speaks, at most every 10 s per session (`SpeakingActivity`, which gained the channel). The app reports its device's idle time once it passes a minute, every minute while away, and when input returns (`UpdateVoiceActivity`); the server checks every 5 s. Idle time comes from ext-idle-notify-v1 on Wayland (KDE, Hyprland, Sway; `wayland-client` 0.31 and `wayland-protocols` 0.32 in the Linux section), GNOME's Mutter IdleMonitor, X11's screen saver extension, macOS's `CGEventSourceSecondsSinceLastEventType` and Windows' `GetLastInputInfo`. A system that cannot say is never reported idle, so its user is never moved. On this KDE Wayland session an untouched desktop read 65.3 s idle after 65 s.
- **Connection diagnostics.** Once a second the voice connection reports the round trip to the node (RTCP, else the ICE pair's), packet loss each way, bitrates, the voice node, and this device's camera and screen encoders. Jitter is the client's own RFC 3550 estimate over each voice it receives; str0m's ingress jitter read zero for these streams. The voice panel shows three, two or one bars (one at 300 ms or 8 % loss, two at 150 ms or 2 %), and the bars open the numbers. The node test puts 20 % loss, 50 ms each way and ±15 ms of jitter on a client: the reported loss is within 3 points of what arrived, the round trip 95–116 ms, the jitter 9–10 ms.
- **After sleep.** A 2 s timer is compared with the wall clock, which runs on while the computer sleeps: a jump of more than 5 s sends every server connection a heartbeat that must be answered within 5 s, or it reconnects and resumes, or rejoins its voice channel. A relay test that freezes the connection like a sleeping machine has the client back, still in its channel, in about a second; without the check, not within 10 s. Voice media then recovers on its own timeouts, as the Mac and Windows sleep checks saw.
- **Attenuation.** Voice & audio → Attenuation lowers other apps by 0–100 % (off by default) when others speak, when this device speaks, or both, and brings them back a second after the last voice and when the call ends. Linux scales other apps' PipeWire playback streams' channel volumes (not Opencord's own process tree), lowers streams that start meanwhile, and puts back exactly what was there: against this session's PipeWire a stream went 1.0 → 0.3 → 1.0, and back to 1.0 when the attenuator was dropped while lowered. Windows lowers other apps' audio sessions. macOS has no public way, so the setting is hidden there. Known risk: WirePlumber remembers a stream's volume, so an app whose stream ends while lowered starts lowered next time.
- **Not built or run here.** The macOS and Windows idle readers and the Windows attenuator are type-checked and clippy-clean for those targets in a scratch crate with the same dependencies, but have not run.
- **Tests.** `app/tool/check_v9.sh` runs the real app against a real server: a voicebot in General writes in its chat (`--say`, `--say-every`); the app sees the unread row, reads the message in the chat column, hides and shows the tiles, and gets real statistics (on localhost: 0 ms, 0.8 ms jitter, 72 kbit/s in).

## D37: Hardening, performance and packaging (Phase 2 V10, 2026-10-15)

- **Every §16.1 target is measured** (`docs/performance.md`, "Every target"). The new tools: `opencord-voice-load` fills a server with bots for the node's target; `app/tool/check_v10_load.sh` measures the app in a profile build (a call of ten with four cameras and a stream, or watching 1080p60); `check_screen_latency.sh` reads the time stamped into each frame of the virtual screen (`video/stamp.rs`) after a viewer decodes it; `check_voice_latency.sh` loops the app's speaker into its microphone through a PipeWire null sink while a bot times its beeps (`--ping`).
- **Memory.** The call of ten came down from 371–380 MB to a steady 344 on this hybrid laptop (298 with only the integrated GPU's EGL, which is what the reference laptop loads; NVIDIA's EGL libraries are 30 MB of it):
  - the core sets glibc's mmap threshold to a fixed 128 KB, so large allocations, decoded and converted pictures above all, go back to the system when freed instead of staying resident in heap arenas;
  - DeepFilterNet gives back what loading its networks leaves behind (`malloc_trim`, and `madvise` on the embedded model files, which are not read again): 37 MB to 23;
  - a layer nobody has wanted for 10 s closes its encoder; wanted again, a new one starts with the keyframe it needs anyway.
  Fewer malloc arenas and smaller VA-API surface pools changed nothing and were left out: VA surfaces live in GPU memory.
- **Zero-copy textures, Linux, opt-in** (`OPENCORD_ZERO_COPY=1`). A tile's texture becomes a GL texture. A hardware-decoded picture is exported from VA-API as DMA-BUF planes (`vaExportSurfaceHandle`; FFmpeg's own mapping needs libdrm, which the bundled FFmpeg leaves out), imported as two EGL images in a GL context of the core's own that shares textures with Flutter's (made on the raster thread the first time a tile is drawn, matching Flutter's API and config), and drawn through a BT.601 shader into one of the tile's three RGBA textures at the tile's size. Flutter's raster thread waits on the worker's fence; its own GL state is left alone but for one binding. Pictures in memory are uploaded the same way, so a GPU that cannot import the decoder's buffers (another vendor's EGL) falls back without a second texture kind. Decoders keep 4 extra surfaces for pictures still being drawn. Watching 1080p60 dropped from 87 % of a core to 38–52 %. It stays off by default until someone has looked at it on screen; macOS (IOSurface) and Windows (DXGI shared handles) are their machines' work.
- **Deployment.** `deploy/` has a two-stage Dockerfile (177 MB on `debian:trixie-slim`, the server and the voice node, data in `/data`), a compose file publishing 7710/tcp and 7711/udp with a data volume and `OPENCORD_PUBLIC_HOST` in `.env`, and a systemd unit with its state in `/var/lib/opencord`. Two voicebots on the host called through the container. The server logs without colours when not on a terminal.
- **`[gateway] identify_per_minute`** (`OPENCORD_IDENTIFY_PER_MINUTE`, default 5) makes the sign-ins allowed per address a setting: LAN parties share one address, and the checks' servers take 100.
- **Docs.** `docs/voice.md` (how voice fits together, ports, hosting behind a home router, troubleshooting) and `docs/packaging.md` (each desktop build: what it carries, needs, and what is still the owner's decision: signing, notarization, the hardened runtime, installers, a smaller Windows FFmpeg, a Windows software encoder; the Flatpak permissions a Flatpak will need).
- **Not done here.** `docker compose up` reached from another machine; a fresh macOS install's permission prompts; zero-copy looked at on screen, and on macOS and Windows.

## D38: Lavalink plays into Opencord through an audio bridge (Phase 3 L0, 2026-10-15)

- **The spike passed.** An unmodified Lavalink 4.2.2 (Koe 3.0.0-pre6 inside) played into a voice channel through the bridge on the main TLS port, and a voicebot there heard 60 s of it: 3002 packets, none lost, every one plain Opus, at most 26 ms between two, left and right channels apart by 75 dB. Halfway, the bridge dropped Lavalink's WebSocket as a missed heartbeat would; Lavalink resumed it (op 7, then 9) and not a frame was lost. The test is `crates/opencord-voicebot/tests/lavalink.rs`, ignored unless a Lavalink is given; `docs/music.md` shows how to run it.
- **What Lavalink does, read from Koe's source and seen in its log:**
  - It speaks voice gateway v8 to `wss://<endpoint>/?v=8`, port included, and checks the certificate and host name against Java's trust store. An imported self-signed certificate works; so would any trusted one. Let's Encrypt's test environment is no different from self-signed here: its roots are not in Java's store either.
  - It offers DAVE (`max_dave_protocol_version: 1`). The Session Description's `dave_protocol_version: 0` keeps its DAVE session in passthrough, and the Opus arrives plain inside the transport encryption.
  - It takes the first mode in Ready's list it knows: the bridge lists `aead_aes256_gcm_rtpsize` first and `aead_xchacha20_poly1305_rtpsize` second, and Lavalink picked AES-GCM. The nonce is a 4-byte counter after the tag, copied into the start of an otherwise zero nonce; the authenticated header is the 12-byte RTP header.
  - IP discovery wants exactly 74 bytes back, the address as a NUL-terminated string at offset 8 and the port big-endian at 72.
  - **Its audio does not come from the port it discovered from**: the native sender (udp-queue) has sockets of its own (discovery from 55886, audio from 53483). So the bridge checks only the address, as well as the SSRC and the key; plan §13.4's "only from the address that completed IP discovery" is the IP.
  - It heartbeats at the interval Hello gives (13.75 s) and sends `seq_ack`; on Resume it does not redo IP discovery or Select Protocol.
- **Rulings.**
  - DAVE's binary frames and opcodes 21–31 are ignored, not answered with a close: at version 0 Lavalink sends none, and closing would cost the music if one came.
  - Ready's `ip` is the address Lavalink can reach: loopback for a node on this machine, this machine's address on the route to a node on a private network, and the public address for the rest, so a node in the same house or Docker network never depends on hairpin NAT.
  - A channel's music is its own stream in the SFU, on an SSRC unique in the channel, announced on the voice gateway with `MusicStream` (sequenced, and in `Ready` for whoever joins mid-song) and muted per listener with `MediaSinkWants.music_muted`. Its numbering runs on across Lavalink connections, so a failover is a gap, not a new stream. Clients play it as a stereo stream, like a screen share's sound, under source key 0 (`MUSIC_SOURCE`), which no user id is.
  - Lavalink's Opus payload type (120) is rewritten to Opencord's (111).
  - The stream starts with a channel's first frame and stops when the main server says (`NodeCommand::StopMusic`, `CancelMusicBridge` for external nodes); a Lavalink connection ending does not end it, since a failover follows.
- **Not done here.** A public Lavalink node: it needs a domain with a trusted certificate and UDP 7712 reachable from it, which arrive with D2–D3 and are part of L3's acceptance.

## D39: Public address and ports (Phase 3 D1, 2026-10-15)

- **What the owner gets.** Server settings → Domains & network, the owner's alone: the public address (detected or set by hand), every port with its state and the router's mapping, UPnP, the main port, and the advanced settings (DNS resolvers for checks, Let's Encrypt's test environment, the local listener's port, trusted proxies). The page watches the network while it is open (`WatchNetwork`); the server sends `NetworkStatus` only to sessions watching, and the whole description each time, since it is small and seldom changes.
- **Seen on this network.** ipify answered 80.115.244.136, and the router answered UPnP (192.168.0.1) with the same public address. Its mapping table is full, so it refused the test mapping ("501: Port mapping table id full"): the page shows that reason against each port. UPnP's map-and-remove acceptance needs a router with room; the test is `network::upnp::tests::a_real_router_maps_and_unmaps`, ignored by default.
- **Rulings.**
  - Settings live in `server_meta` under `network.`; no new tables yet. The last detected address is kept, so a restart without the internet still knows it.
  - The address lookup is a setting in `opencord.toml` (`[network] ip_lookup_v4`, `ip_lookup_v6`), ipify by default: tests point it at a local stand-in, and an owner who never wants ipify contacted empties it before the first start.
  - The main port chosen in the app is taken at the next start; if it cannot be had, the server falls back to the configured port and logs why, so a bad choice never locks the owner out. Port 0 in the config (tests) keeps asking for a free port.
  - Port states come from trying to bind each port for a moment: Free, In use, or Not allowed (below 1024 without the capability).
  - Behind the local listener or a trusted proxy, the client's address is the last `X-Forwarded-For` entry that is not itself a trusted proxy, so an address a client wrote itself into the header is never believed. The voice gateway, the voice nodes' control channel and the music bridge all use it.
  - `NetworkStatus` and `NetworkInfo` are boxed in the protocol, as `Ready` is: they are far larger than the other events and responses.
  - Server notices (`ServerNotice`) show as the app's toast. The public address changing is the first one.
- **Not done here.** The page's Domains section and DNS providers arrive with D2–D4. Dynamic DNS for free subdomains and re-checking domains when the address changes hook into `Network::public_ips`, which already announces each change.

## D40: Domains (Phase 3 D2, 2026-10-15)

- **What the owner gets.** Domains on the Domains & network page: add one (own, or behind a reverse proxy; free subdomains and tunnels get their flows in D4), see the DNS records to create, check it, turn it on or off, make it the primary, read its last 10 checks, delete it. Invites go through the primary, or a chosen domain when more than one is active, with an `opencord://` link and a web page. Members' apps learn the domains and use them.
- **DNS checks are real DNS.** `domains/dns.rs` builds queries with hickory-proto and sends them over UDP (TCP after a truncated answer) to the domain's own name servers, recursion off, found through the owner's resolvers. Against the internet's DNS through 1.1.1.1 it resolved github.com, www.github.com (a CNAME into another zone), api.ipify.org and duckdns.org the same as the resolvers did (ignored test `real_names_resolve_at_their_name_servers`). A fake DNS server (`domains/dns/fake.rs`) covers matching, mismatching, CNAME chains and loops, truncation and TCP, missing names and silence.
- **Rulings.**
  - The zone of a name is found by asking a resolver for its SOA, walking up from the name: a CNAME owner is never a zone apex, and asking for its SOA makes resolvers follow the CNAME into the target's zone.
  - A check passes when the records include the server's address and nothing else: a second address (round robin to an old host) or a stale AAAA is "Partly correct", since some people would land elsewhere. No AAAA while the server has IPv6 passes, with a note.
  - Cloudflare's proxy is recognised by its published ranges (cloudflare.com/ips, kept in `check.rs`).
  - The first domain to pass becomes active and the primary by itself; the owner never has to find the switch for the common case.
  - The client keeps the server's key (the address it was added with) as its identity and saves the domains beside it, rather than re-keying servers: every part of the app keys by it. Connections try the domains first, then that address, then the IP address; only that address can raise the fingerprint prompt or a mismatch, others that fail are skipped, and an address answering with another `server_id` is skipped as "another server now".
  - **Host binding.** Behind a tunnel or proxy the client sees the proxy's certificate, which the server never holds, so the `Identify` signature over the certificate cannot match. A client that verified the server by an authority under a name also signs the challenge with `host_binding(name)` in place of the certificate; the server accepts it for names it answers to (its `public_host`, active domains, and domains turned off within 7 days). An authority vouches for the name, so the original goal holds: a server cannot replay a user's answer to another server.
  - Authorities on clients are the operating system's (rustls-platform-verifier), plus a PEM file in `OPENCORD_EXTRA_CA_CERTS` for private CAs; tests use a test CA (`opencord-server::testing::TestCa`).
  - Invite links through a domain without an authority's certificate still carry the fingerprint; the plan's fingerprint-free links apply once a domain has one (proxies now, Let's Encrypt in D3).
  - The local listener runs while a tunnel or reverse-proxy domain exists.
  - Turning a domain off keeps it bindable for 7 days; serving its certificate stops after that in D3.
- **Not done here.** Certificates (D3): until then own domains are checked by the pinned fingerprint, like the IP address. Free subdomains and tunnels (D4). The users-in-24-hours count lives in memory and starts over with the server.

## D41: Certificates (Phase 3 D3, 2026-10-15)

- **What the owner gets.** Let's Encrypt certificates for verified own domains, from the domain's menu, with the step shown on the row; uploading one's own certificate; DNS providers (Cloudflare, DuckDNS, deSEC) for the DNS challenge; renewal by itself, and notices before expiry. Apps then check those domains by the authority, with no fingerprint.
- **Libraries.** instant-acme 0.8 (ring, hyper-rustls) for ACME, with its ARI support for renewal timing; rcgen for the TLS-ALPN-01 certificate (`acmeIdentifier` extension); x509-parser for reading chains; chacha20poly1305 for sealing secrets. No ACME code of our own beyond the flow.
- **Tested against Pebble, Let's Encrypt's test CA.** `crates/opencord-server/tests/certificates.rs` gets a real certificate through each challenge (HTTP-01, TLS-ALPN-01, and DNS-01 through a fake Cloudflare API whose records land in Pebble's name server), checks that a TLS client trusting only Pebble's root accepts the served certificate for the name without a restart, and renews in place. Docker Desktop runs containers in a VM whose "host network" is not this machine's loopback, so the tests copy Pebble's and pebble-challtestsrv's binaries out of their images into `target/pebble` once and run them as local processes. They are `#[ignore]`d (they need Docker and the images) and run with `cargo test -p opencord-server --test certificates -- --ignored`; all pass.
- **Rulings.**
  - Challenge choice is automatic and in this order: DNS-01 when a connected provider holds the name (no ports needed), TLS-ALPN-01 when the main port is 443 (the TLS listener answers `acme-tls/1` with the challenge certificate, so nothing else has to listen), HTTP-01 on port 80 otherwise, with a listener that exists only while the CA checks and answers nothing but its token.
  - Serving is by SNI through one `ResolvesServerCert` (`certs/store.rs`) swapped in place; IP and unknown names get the self-signed certificate, so the fingerprint path never changes.
  - A domain's certificate is served while the domain is active or was turned off less than 7 days ago, matching host binding; test-environment certificates are kept for the owner to see but never served, and never count as trusted.
  - Secrets (private keys, the ACME account, provider tokens) are sealed with XChaCha20-Poly1305 under a 32-byte `secrets.key` (0600) in the data directory, with the purpose as associated data so a sealed value cannot be moved to another row. Lavalink passwords will use the same.
  - Renewal is looked at hourly rather than daily: the look is cheap, and an hour bounds how late an ARI window or a retry is noticed. Renewal runs at two thirds of the lifetime or when ARI's window opens.
  - Failure limits are ours (5 per hour per domain) on top of the CA's: a `rateLimited` problem waits an hour. Errors are rewritten in plain words per challenge, from the ACME problem type.
  - The ACME email is optional; the account is made once per directory, so turning the test environment on asks for agreement again.
- **Also fixed.** A D2 core test checked two domains at once and expected the first to become primary; under a loaded machine either could finish first. It now checks them one after the other.
- **Not done here.** Free subdomains, dynamic DNS and tunnels (D4).

## D42: Free subdomains, tunnels and reverse proxies (Phase 3 D4, 2026-10-15)

- **What the owner gets.** "Get a free domain" (DuckDNS or deSEC): paste the token and a name, and the server points it here, keeps it pointed here, checks it and certifies it by itself. "Use a tunnel": a quick tunnel (random trycloudflare.com address, limits shown), the owner's named tunnel by token and hostname, or cloudflared run elsewhere; the server runs and restarts cloudflared, shows its state, restarts and output, and can download it. Reverse-proxy domains show Caddy and Nginx configuration. Where a tunnel or proxy is involved, the page says that UDP (voice, video, music audio) still has to reach the server directly.
- **Verified for real.** `crates/opencord-core/tests/domains.rs` `a_quick_tunnel_is_a_domain_people_join_through` (ignored; needs cloudflared and the internet) runs a real quick tunnel from the server: the domain checks out through Cloudflare, an invite through it carries no fingerprint, and a second client joins through it, its certificate checked by the system's authorities. It passed in 13 to 27 seconds on each of four runs once checks retried long enough. Free subdomains are tested against a fake DuckDNS that writes into the fake name server and Pebble's, so the automatic certificate is issued by Pebble through DNS-01 (`tests/free_subdomains.rs`). Tunnel supervision is tested with a fake cloudflared script: quick address, named token kept out of arguments and output, a crash and its restart, Stop, and the tunnel starting again with the server. Downloading cloudflared is tested against a fake release with a right and a wrong checksum. DuckDNS, deSEC and named tunnels against the real services need accounts: owed as a manual check.
- **Rulings.**
  - A free subdomain's token is saved only after the provider accepted the update with it: DuckDNS has no way to check a token otherwise, and a wrong one should not stay connected.
  - New names are checked until they pass: every 5 seconds for a minute, then every 30 seconds, for 10 minutes at most (`domains::check_until_verified`). A quick tunnel's name took over a minute to reach this machine's resolver in one run; 60 seconds of checks was not enough.
  - The named tunnel's token goes to cloudflared in `TUNNEL_TOKEN`, not on its command line, so process lists do not show it; output lines have it replaced by `••••`. cloudflared runs with `HOME` in the data directory so the machine owner's `~/.cloudflared` configuration does not change the tunnel.
  - A quick tunnel's domain is the server's own: replaced when a new address comes, removed with the tunnel even when it is the primary (the primary moves to another active domain). A named tunnel's domain belongs to the owner and stays.
  - Download: the release's SHA-256 from Cloudflare's release notes must match the file, and GitHub's digest of it when given. Only on Linux, where the server runs.
  - The tunnel and the local listener: the listener runs while a tunnel is meant to run, as well as while a tunnel or proxy domain exists.
  - A tunnel whose local listener cannot start (its port taken) is `FAILED` with the reason, not left starting. Shutting the server down now closes the local listener and waits for its port to be free; before, it stayed open until the process ended, which a restart test found.
- **Not done here.** A TURN relay for servers without reachable UDP (after Phase 3). Detecting a cloudflared the owner runs by itself is the HTTP check of its domain.

## D43: Lavalink nodes (Phase 3 L1, 2026-10-15)

- **What admins get.** Server settings → Music (Manage server) lists the Lavalink nodes: up to 20, each with its address, TLS, password (sealed, never shown again), priority, player cap and strict address check. Each row shows its health in words (Connecting, Healthy, Degraded with the reason, Unavailable with the reason, Draining, Disabled), the Lavalink version, sources, channels, players, CPU and ping. Above them is the bridge checklist (where Lavalink connects and whether its certificate is trusted, where it sends audio, the router mapping), and below them the last 50 node events. Rows have Test, the Enabled switch, Edit, Drain or Undrain, and Delete. When every node is down there is a banner, and members who manage the server get one notice.
- **Verified for real.** `crates/opencord-server/tests/lavalink.rs` `a_real_lavalink_passes_the_connection_test` (ignored; needs a Lavalink, see `docs/music.md`) passed against Lavalink 4.2.2: the node is Healthy with its version and sources, all three test steps pass, and its temporary player signed in at the bridge and did IP discovery. A wrong password reads "Lavalink refused the password" (Lavalink answers 403). The same Lavalink run without the trust store failed the bridge step with "Lavalink couldn't verify Opencord's certificate…", seen from its TLS alert. Everything else runs against a fake Lavalink (`tests/common/fake_lavalink.rs`): REST, WebSocket sessions with resuming, stats, players, and Koe's sign-in and IP discovery at the bridge.
- **Rulings.**
  - Health is a pure function of what was observed (`lavalink/health.rs`), judged every second: a closed WebSocket counts after 3 s; two failed REST calls in a row are Unavailable, one is Degraded; CPU above 85 %, more than 2 % of frames missing or empty, REST over 1 s, or 3 track-loading failures in 5 minutes are Degraded. A node back from Unavailable gets no new channels for 30 s.
  - Best node: the penalty Lavalink clients use (players, CPU, deficit and nulled frames) plus 50 per recent loading failure and ping ÷ 10, within the best priority tier that has a candidate. Degraded nodes count only when no healthy one fits. Ties go to fewer Opencord channels.
  - The REST ping is the `GET /v4/stats` round trip every 15 s. The WebSocket is pinged every 5 s and dropped after 12 s without a pong. Reconnects back off from 1 s to 30 s, sooner when the address or password changes.
  - Each node's Lavalink session is resumable (60 s) and saved in `lavalink_nodes.resume_session`, so a dropped connection or an Opencord restart resumes it. The internal Lavalink user id is a snowflake in `server_meta`.
  - Failure texts come from the error chain: name not found, nothing listening, timeout, TLS against a plain port ("turn TLS off"), plain against TLS ("turn TLS on"), an untrusted node certificate, a non-Lavalink answer. They name the address, never the password; `Endpoint`'s Debug output leaves the password out.
  - The connection test's bridge step expects a single-use player at the bridge (with the node's addresses when strict), points a temporary Lavalink player at the bridge domain, and waits up to 10 s for the bridge's new `Discovered` event (or `Refused`: signed in from an address the strict check forbids), or for Lavalink's `WebSocketClosedEvent`. The main TLS listener records handshakes a peer aborted with a certificate alert (`handshakes.rs`), which is how an untrusted certificate is told apart from an unreachable address. The player is destroyed afterwards.
  - Node changes reach only sessions with the page open (`FetchLavalinkNodes { watch }`), like Domains & network; test steps go only to the session that asked.
- **Not done here.** Channels on nodes, failover and "Move players now" (L2), and the bridge address from `[music] bridge_domain` used for real players (L3; the test uses it already). Done in L2: see D44.

## D44: Music sessions and permissions (Phase 3 L2, 2026-10-15)

- **What members get.** Each voice channel's music runs on the server: a queue of up to 500 with history, repeat and shuffle, play next and play now, relative moves, previous, seek, pause, stop. Four permissions (Add music and Control playback on for `@everyone`, Manage the queue and Manage music off; migration 0006 turns the first two on for existing servers), the settings of plan §16.2, and blocking members from music from their member menu. Admins get "Move players now" on a node. The music panel itself is L5; the app shows the settings, blocked members and node actions now.
- **Verified for real.** `tests/music.rs` `two_real_lavalinks_fail_over` (ignored; needs two Lavalinks, see `docs/music.md`) passed against two Lavalink 4.2.2 nodes: a track played on the first, turning it off moved the channel to the second in about 0.1 s at 3.2 s into the track, and after an Opencord restart the music carried on there. The other seven tests run against the fake Lavalink, which now loads tracks, keeps players and sends their events.
- **Rulings.**
  - One actor per channel (`music/session.rs`) applies requests, Lavalink's events and timers in order. Requests reach it with the member's permissions in that channel; the handler checks music is set up, the member isn't blocked, is connected (or holds Manage music) and holds the action's permission, then the actor checks what depends on the queue (own track, others' items, limits).
  - Search results are kept per member for 15 minutes behind 22-character random ids (at most 20 000 at once); enqueueing takes only those ids, so a client can never send an encoded track. Tracks from Lavalink's `http` and `local` sources are dropped from results and refused unless `[music] allow_unsafe_sources`, which also lets a query that is a file path load through the `local` source (needed for the real-Lavalink tests).
  - Links: `https` only, no user name, to a known host of an enabled source; IP addresses, `localhost`, `.local`, `.internal`, `.lan` and single-label names are refused.
  - Lavalink's `playerUpdate` positions are ignored for 1.5 s after a track starts or seeks: a real Lavalink still reports the old position in the first updates after a seek (seen as 0 right after starting at 3.2 s). Subscribers hear of a position only when it drifts more than 1 s from what they can compute.
  - Three failures in a row (load failed, exception, stuck) pause the music with a notice instead of skipping through the whole queue. Lavalink voice-connection losses that aren't the bridge's own (4006, 4014) get a new voice state, at most 3 times a minute.
  - Failover: on Unavailable or Disabled, each channel on the node relocates from its estimated position to the best other node with the track's source, 5 at a time. "Move players now" and deleting a node use the same path. A node that is up again has every player no channel wants destroyed (`GET /v4/sessions/{id}/players`).
  - Restarts: sessions are saved at most every 2 s and on shutdown (before the bridge and database close), with the node they were on. On start, saved sessions are restored before the nodes connect; each waits up to 15 s for its old node, asks it whether its player still plays the same item, and if so only gives it a new voice state at the bridge. Members get 60 s to reconnect before the channel counts as empty.
  - The bridge domain moved into the music settings (seeded from `[music] bridge_domain`); only the owner, who sees the domains, can pick another.
  - Node events that arrive after the reply that already listed them are not added twice (`LavalinkNodes.withEvent`).
- **Not done here.** The music stream in the SFU, `MusicStream` and the audio watchdog (L3); artwork (L4); the music panel (L5); commands (L6); `MusicUpdate` deltas, vote skip voting and the server clock offset (L7). Vote skip's setting is kept for L7.

## D45: The bridge in production (Phase 3 L3, 2026-10-15)

- **What admins get.** Music works with external voice nodes: each node can run its own bridge (`[music]` in `opencord-voice-node.toml`), and a channel's music enters at the node serving it. The node list shows the bridge's counters (connections, packets, jitter, dropped, decrypt failures) and each node's bridge. A player that goes silent is restarted, and a node that is silent and doesn't answer loses its channels at once.
- **Already there from L0 and L2.** The music stream in the SFU, `MusicStream`, the forwarding rules, muting through `MediaSinkWants`, access control (single-use tokens, strict addresses, the discovery address, per-address rate limits) and the bridge domain from the music settings.
- **Verified.** `tests/music_bridge.rs`: a real external voice node with a bridge takes a fake Lavalink's sign-in for its channel and lets it go on Stop; the watchdog restarts a silent player once in 30 s, and moves a channel off a node whose `/v4/info` hangs. `opencord-voice` `tests/music.rs` `ten_listeners_hear_each_frame_together`: 10 listeners on one machine hear each of 80 frames within 150 ms of each other. Bridge unit tests cover `Audio`/`Silent` and jitter.
- **Rulings.**
  - The bridge reports `Audio` when packets start and `Silent` 2 s after they stop; jitter is RFC 3550's, from RTP timestamps (wrapping) against arrival, restarted after each silence so a pause is not jitter. The checklist shows the highest of the connections now.
  - The watchdog runs in the channel's session: audio is due 2 s after a track starts or resumes, and is checked once Lavalink has signed in at the bridge (a deadline that passes before the sign-in waits for it). A Lavalink that never reaches the bridge is a setup problem the connection test explains, not a reason to restart players. Verified against two real Lavalinks: after the failover and a restart, 302 packets arrived in 6 s and no player was restarted. The node gets 2 s for `/v4/info`; no answer marks it unavailable through its REST failures (`Lavalink::unresponsive`); the next successful stats poll judges it again.
  - A node's bridge is told about players over the control channel (`ExpectMusicBridge`), and reports what it sees (`MusicBridgeStatus`), which the main server takes only for channels that node serves. A channel whose voice node runs no bridge gets no voice state and waits, with a warning in the log.
  - When everyone leaves and the channel comes back on another voice node, the player gets a new voice state pointing at that node's bridge.
  - With voice only on external nodes, music is supported when `[music] enabled` is on, even though the main server runs no bridge itself.
- **Owed (manual).** A public Lavalink node through a domain with a Let's Encrypt certificate (plan L3 acceptance): it needs a public machine and a real domain. The 150 ms check on a real LAN with 10 devices.


## D46: Search, links and artwork (Phase 3 L4, 2026-10-15)

- **What admins get.** Search on every enabled source with its own prefix, links checked as in L2, and artwork through Opencord: `GET /media/music/artwork/{id}?size=128|512`, kept in `data/music-artwork` for 7 days and 200 MB. The app's core keeps what it fetched in its own 100 MB cache (`music_artwork` gives the file's path); `music_search` is in the core API.
- **Verified.** `tests/music_search.rs`: all 7 sources search with their prefixes; with only SoundCloud on, YouTube searches and links are refused and a typed `ytsearch:` stays words; 8 kinds of bad links never reach Lavalink; a track Lavalink would play through its `http` source isn't offered; an encoded track or made-up id can't be added, nor another member's results, and nothing the server sends has an encoded track; artwork is fetched once, resized to 512 and 128, matches the now-playing card, and needs a media token; artwork on a private address is refused (502, never fetched). Core `tests/music.rs`: search and artwork through the core, kept on the device. Against a real Lavalink 4.2.2 with youtube-source 1.18.2 (ignored test): YouTube Music and YouTube each found 15, a found link loaded again, and their artwork (from `yt3.googleusercontent.com` and `i.ytimg.com`) came through the proxy at 512×512 and 320×180.
- **Rulings.**
  - Artwork ids are a hash of the address (128 bits), so the same picture is kept once and an id says nothing about where it is. The server fetches only addresses it learned from Lavalink results or saved queues; it forgets the oldest of 100 000.
  - Each fetch looks the host up itself, refuses it unless every address is public, and connects to those addresses (no second lookup for the request to rebind). Redirects, at most 3, are checked the same way. `[music] allow_unsafe_sources` also allows private artwork addresses, as it does for tracks; tests use it.
  - Pictures are decoded with limits (8192 px a side, 256 MB), made no larger than 128 and 512 px, and encoded as JPEG at quality 85, which drops their metadata. Both sizes are made at once. A picture that fails isn't tried again for 10 minutes; 4 fetches at a time for the whole server.
  - The fake Lavalink moved into `opencord_server::testing`, so the core's tests use it too.
- **Findings.** Lavalink 4.2.2's built-in SoundCloud source fails every search ("Did not detect any supported formats"), and its Bandcamp source found nothing; both are inside Lavalink's player library. docs/music.md says so and points at the youtube-source plugin for YouTube.

## D47: Music UI (Phase 3 L5, 2026-10-16)

- **What members get.** The Music button in the voice panel and the call's control bar, People · Music in the right-side panel (340 px for music, one 120 ms resize; the overlay on narrow windows), the now-playing card at the top of People only, "In this voice channel" first in People, the music panel (cover, track, progress, controls, your volume, search with a source pill and skeleton rows, Up next virtualized and reorderable, row menus, Recently played with Add again), drop on the cover to play now, Expand into the voice view, read-only with Join, Set up music for who manages the server, and Music in User settings → Voice & audio.
- **Core.** `music_subscribe`, `music_unsubscribe`, `music_enqueue`, `music_playback`, `music_set_mode`, `music_queue_move`, `music_queue_remove`, `music_queue_clear`, `music_set_listening`; `MusicSession`, `MusicNowPlaying` and `MusicNotice` events. Anchors arrive on the device's clock: the server's offset comes from `Ready.server_time_ms` and `HeartbeatAck.server_time_ms` (the shortest round trip of the last 8 samples wins), plus 80 ms for the music's playout. Music volume, mute and ducking live in the media engine; muted, the voice node is asked not to send the music.
- **Server additions.** `MusicSettings.configured` (supported, on, a node added), broadcast when nodes are added or deleted, so the buttons appear and go live; `MusicEnqueue.history_item_ids`, so Add again needs no search and still never takes a track from a client; `MusicNowPlaying.source_display_name` for the card.
- **Verified.** Server `recently_played_tracks_can_be_added_again`; core `the_player_comes_with_its_changes_on_this_devices_clock`; core unit tests for the clock and ducking; 8 widget tests (button and panel width, search and add, card only in People and never a tile, shared controls, row menu moves sent as before-this-item, Add again, read-only with Join, Set up music, volume kept and sent) and 4 unit tests. `integration_test/music_ui_test.dart` in a profile build on this machine (load 4–6): the panel opens in one frame of 17–34 ms with 500 tracks queued; dragging through them, no frame over 16 ms; while paused, no frame at all for 3 s.
- **Rulings.**
  - Rows whose item, place and permissions did not change keep their widget, and the queue list reads the session when a menu or drop needs it, not when it was built.
  - Dragging between lists (a result into Up next at a position) is left out: results replace the queue while searching. Results and recently played tracks drop on the cover to play now, and their menus have Play next and Play now.
  - Music actions apply the server's answer at once; a move is applied here first and the answer follows. A stale action (`MUSIC_STALE`) says nothing: the new state is on its way.
- **Finding.** The frame where a dragged row is dropped rebuilds the visible rows (the reorderable list moves its keyed rows), 20–43 ms in 3 of 5 runs on this machine. Owed: the §0.1 targets on a mid-range laptop.

## D48: Chat commands and the Commands page (Phase 3 L6, 2026-10-16)

- **What members get.** Built-in `/` slash commands (Phase 3 §17) in the message composer. Autocomplete with command descriptions, option hints, choices, tab navigation between options, and escape to cancel. Music commands (`/play`, `/pause`, `/resume`, `/skip`, `/previous`, `/seek`, `/stop`, `/queue`, `/nowplaying` alias `/np`, `/remove`, `/move`, `/clear`, `/shuffle`, `/repeat`) targeting the member's voice channel (or any specified channel with `MUSIC_MANAGE`). Local commands (`/volume`, `/music`) stay on the client. Public results appear as compact messages by whoever ran the command (`kind = command_result`, with `interaction`); "only you" replies and errors are ephemeral with a Dismiss button.
- **Server side.** `commands.proto`, registry in `crates/opencord-server/src/commands/`, rate limits (5 autocompletes per second per user, shared music limits for executions), permissions enforcement, channel filtering. Server Settings → Commands page (`MANAGE_SERVER`) allows toggling commands, restricting to specific channels, and setting default public vs private results.
- **Verified.** Server integration tests in `crates/opencord-server/tests/commands.rs` (5 tests); Flutter widget tests in `app/test/widget/chat/commands_test.dart` (7 tests).

## D49: Sync, stale actions and vote skip (Phase 3 L7, 2026-10-16)

- **What members get.** Vote skip: when vote skip is enabled in Server settings → Music, listeners without `MUSIC_CONTROL` see the Next button become "Vote to skip (X/Y)" with a vote counter badge and voted indicator. Voting registers immediately; when enough listeners vote, the track skips and a notice is emitted. Skipping with `MUSIC_CONTROL` or on your own track skips immediately without counting votes. When listeners leave the voice channel, votes are pruned and the threshold recalculated; if remaining votes meet the new threshold, the track advances automatically.
- **Sync and stale-action handling.** `expected_item_id` in `MusicPlayback` and `MusicVoteSkip`: operations targeting a track that has already ended or advanced fail with `ErrorCode::MusicStale`, avoiding accidental skips or seeks on the subsequent song. Relative moves and server versioning prevent out-of-order state overwrites.
- **Accessibility and polish.** Focus order and semantic labels for screen readers across all music controls (Play/Pause, Next/Vote Skip, Shuffle, Repeat, Volume slider with `semanticFormatterCallback`), queue items, action menus, and command chips in the composer.
- **Verified.** Server integration tests in `crates/opencord-server/tests/music.rs` (`vote_skip_mechanism_advances_when_votes_reach_needed`) and `tests/commands.rs` (`skip_command_acts_as_vote_skip_when_missing_control_and_vote_skip_enabled`). Core integration and unit tests in `crates/opencord-core/tests/music.rs`. Flutter unit tests in `app/test/unit/music/music_session_test.dart` (4 tests) and widget tests in `app/test/widget/music/music_panel_test.dart` (8 tests).

## D50: Hardening and docs (Phase 3 L8, 2026-10-16)

- **What admins get.** Comprehensive documentation across all Phase 3 capabilities:
  - `docs/domains.md`: Full guide for domain kinds, DNS records, Let's Encrypt certificates (DNS-01, TLS-ALPN-01, HTTP-01), DuckDNS and deSEC free subdomains, Cloudflare quick and named tunnels, Caddy/Nginx reverse proxies, ports and low-port capabilities (`CAP_NET_BIND_SERVICE`), and a complete troubleshooting matrix for check results and certificate errors.
  - `docs/music.md`: Complete guide for running Lavalink next to Opencord with Docker Compose using the network alias trick, using public Lavalink nodes, IP-only self-signed certificate imports, sources and plugins (youtube-source, LavaSrc), vote skip rules, chat slash commands (`/play`, `/pause`, `/skip`, etc.), and a troubleshooting matrix covering node states, connection test failures, and voice gateway close codes (4001–4015).
  - Deploy updates: `deploy/docker-compose.yml` and `deploy/Dockerfile` updated with optional port 80/tcp mappings for Let's Encrypt HTTP-01 challenges alongside 7710/tcp, 7711/udp, and 7712/udp.
- **Load and resilience verification.** `twenty_channels_play_together_under_load` in `crates/opencord-server/tests/music.rs`: concurrently manages 20 active voice channels playing tracks under distributed user load; verifies all 20 players track state in Lavalink, `FetchLavalinkNodes` correctly reports 20 channels, empty channels pause without leaks (`paused_empty`), and listener arrival immediately resumes playback.
- **Phase 3 status.** Every milestone from D1–D4, L0–L8 is implemented and covered by automated tests, with the exceptions in D51 and the manual checks owed in D41–D47.

## D51: Review of L5–L8 and the voice fixes (Phase 3, 2026-10-18)

- **"RTC connecting", then "No route", after the app restarts.** Root cause: once an app has seen a server's domains, it connects to the primary first (plan §7.5). Through a Cloudflare tunnel or a reverse proxy, the embedded node's voice gateway still worked, since WebSockets pass, but its media candidate was empty ("the host you reached me with"), so the app sent UDP to the tunnel's host, which carries none (§4, §9.2–9.3). The first connection after adding a server used the address it was added with, which is why voice worked until a restart. Fix: a voice gateway reached through the local listener, from a trusted proxy with `X-Forwarded-For`, or with a tunnel or reverse-proxy domain as `Host` gets the server's public address as its candidate, unless the node has a public address of its own. Loopback alone does not count, so an app on the server's machine keeps `localhost`. Test: `voice_reached_through_a_tunnel_or_proxy_sends_media_to_the_public_address`. A server update fixes existing apps; nothing changes on the device.
- **Reverted from 0a7ada3.** A join with unchanged flags sent a new voice token, so clicking the channel you were in reconnected the call. That was the second reported glitch, not a fix for the first. And `RefreshVoiceServer` let any session of the user take the voice state over silently. Tests now say the opposite: `joining_the_channel_the_session_is_in_again_keeps_its_connection`, `another_session_of_the_same_user_gets_no_voice_token`, core `joining_the_channel_this_device_is_in_keeps_the_call`. The media task's retries after "No route" and a lost media path (also 0a7ada3) stay. The app no longer joins the channel it is already in, which also reset the camera and screen share (`VoiceSessionNotifier.join`).
- **Process death.** Core `after_the_app_dies_in_voice_the_next_launch_gets_voice_back` kills a client's whole runtime while in voice and joins again at once: it connects, also with the same local UDP port. The server's and node's grace periods were not the cause.
- **Right-side panel (89a95a9).** The now-playing card in a text channel opened nothing: Music needed the open channel to be a voice channel, though the card shows the call's music. With a voice channel's chat open, Members and Music did nothing; they now take the chat's place.
- **`MusicUpdate` (§14.3), owed since D44.** After the first snapshot, each change goes out as an update by item id: removals, then placements before another item (new items whole, others by id), from the longest run of items still in order, so moving one track sends one placement and no track. The small fields go in full each time. A client holding `base_version` applies it, one holding newer ignores it, and any other asks `FetchMusicSession`, which subscribes to nothing. Diff and apply live in `opencord_proto::music_sync`, shared by the server, the core and the tests; a 2 000-round random test checks that applying the diff of any two sessions gives the second. The core keeps each channel's session from snapshots, answers and updates, and still hands the app whole sessions, so the app is unchanged. Snapshots still go to everyone when someone joins the channel. Tests: `changes_reach_listeners_as_small_updates`, `the_session_can_be_fetched_without_subscribing`, core `changes_from_elsewhere_arrive_whole_from_the_servers_updates`, and `two_people_moving_tracks_at_once_end_with_the_same_order`.
- **User rulings.** The source logos (`font_awesome_flutter`, 89a95a9) stay, against §15.3: choosing a provider is easier with them. The music volume curve (8f41bcd: 100 % is −6 dB, quadratic) is intended, because Lavalink's music came too loud.
- **Also.** Unformatted Rust and Dart from L7 and 89a95a9 formatted; a clippy error (`manual_div_ceil` in vote skip) fixed; debug prints left in `commands_test.dart` removed.

## D52: Media uploads: protocol, rules, encryption format, schema (Phase 4 A0, 2026-10-18)

- **Why.** Phase 4 adds file attachments, S3 storage and voice messages (design `docs/superpowers/specs/2026-10-18-media-uploads-design.md`, plan `docs/superpowers/plans/2026-10-18-media-uploads.md`). A0 lays the shared ground the later milestones build on.
- **Protocol.**
  - `models.proto`: `Attachment`, `AttachmentKind`, `UploadSettings`, `UploadState`, `Upload`, `UploadStatus`, `StorageKind`, `S3Config`, `StorageBackend`, `StorageMove`, `Storage`, `StorageTestStep` and `StorageTest`; `Role.max_upload_bytes` (8), `Message.attachments` (9); error codes 41–47.
  - `requests.proto`: `SendMessage.attachment_ids`, `max_upload_bytes` on `CreateRole` (6) and `UpdateRole` (7), requests 160–170 (`CreateUpload` to `StopStorageMove`), responses 29–33.
  - `events.proto`: 110–113 (`UploadSettingsUpdate`, `UploadReady`, `UploadFailed`, `StorageUpdate`).
  - `gateway.proto`: `Ready.upload_settings` (20).
  - Until A1–A3 the server answers the new requests with "not implemented".
- **Permissions.** `ATTACH_FILES` (bit 10) now means something, and `SEND_VOICE_MESSAGES` is bit 14. Both are in `DEFAULT_EVERYONE`, and migration 0008 gives them to existing servers' @everyone along with a 50 MB limit.
- **Shared rules** (`opencord-common/src/upload.rs`):
  - the effective upload limit: the owner gets the ceiling; everyone else gets the highest of @everyone and their roles, capped at the ceiling;
  - filename sanitizing;
  - extension normalizing and blocking.

  One JSON fixture (`tests/upload_rules.json`) holds the cases, and the Dart mirror will be tested against it too.
- **Encryption** (`blob.rs`):
  - an `OCA1` header, then 64 KiB segments;
  - XChaCha20-Poly1305 with a random 24-byte nonce per segment;
  - AAD binding the kind, blob id, segment index and last flag;
  - `locate` and `open_span` serve byte ranges.
- **Sniffing and waveform** (`sniff.rs`, `waveform.rs`): 13 formats by magic bytes; 128 waveform values with −60…0 dBFS mapped to 0…255.
- **Schema** (migration 0008): `storage_backends` (the local storage is id 1 and active), `attachments`, `blob_deletions` filled by the `attachments_queue_blobs` trigger, and `roles.max_upload_bytes`.
- **Config and the secrets key.**
  - `[uploads] max_file_mb` (default 4096, 1–102,400) and `local_dir`; `[server] secrets_file` (`OPENCORD_SECRETS_FILE`).
  - When the key file is missing and the database already holds sealed data, the server refuses to start instead of making a new key.
- **Also.** The server's gateway frame reader boxes the envelope (clippy `large_enum_variant` after the proto grew).
- **Review.** A file named only `.exe` got past blocking; `is_blocked` now matches it, and the fixture has the case.

## D53: Media uploads: storage, uploads, processing and downloads (Phase 4 A1, 2026-10-18)

- **Why.** Milestone A1 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`) implements the complete server lifecycle for file and voice attachments: local storage, chunked upload receiving, thumbnail generation and voice verification, range downloads, and background garbage collection.
- **Local storage backend** (`crates/opencord-server/src/attachments/storage/local.rs`):
  - Objects are stored under `{root}/{prefix}/{shard}/{id}`, where prefix is `a` for full attachments and `t` for thumbnails, and `shard` is `{:02x}` of snowflake ID bits `(id >> 22) & 0xff`.
  - Atomic rename (`tokio::fs::rename`) with fallback to buffered copy and source deletion across filesystem boundaries (handling `EXDEV` / `ErrorKind::CrossesDevices`).
  - Read ranges via `get_range` and deletion via `delete`.
- **Upload pipeline** (`crates/opencord-server/src/attachments/http.rs`, `crates/opencord-server/src/handlers/uploads.rs`):
  - `CreateUpload` validates permissions (`ATTACH_FILES` / `SEND_VOICE_MESSAGES`), enforces rate limit (`UPLOAD_CREATE_RATE`), checks 512 MiB temp disk headroom (`TEMP_HEADROOM_BYTES`), creates an encrypted temporary `.part` file, and inserts an `uploading` row.
  - `PUT /media/uploads/{id}` requires media token authentication and `Upload-Offset` matching current received bytes. Rejects out-of-order chunks with 409 `UploadStatus` without corrupting files. Receives 8 MiB chunks (`PIECE_BYTES`), seals them into encrypted `OCA1` segments, and streams into the `.part` file.
  - `GET /media/uploads/{id}` returns `UploadStatus`.
  - `CancelUpload` deletes the database row and unlinks the `.part` file.
- **Processing and background workers** (`crates/opencord-server/src/attachments/process.rs`, `images.rs`, `voice.rs`):
  - `POST /media/uploads/{id}/finish` sets the upload state to `processing` and spawns a background job governed by a 2-permit concurrency semaphore (`jobs`).
  - Interruptions and restarts: `attachments::start` resumes any pending `processing` rows on boot, and cleans up orphaned `.part` files lacking active DB rows.
  - Image processing: type sniffing via `sniff::sniff`. Images are decoded with EXIF orientation applied and, when a side is over 800 px, scaled to fit 800×800 keeping the aspect ratio (`DynamicImage::resize`, `FilterType::Triangle`). Images with alpha save as PNG; others as JPEG at quality 82. Animated GIF and WebP files are flagged `animated` and still get a thumbnail of their first frame. An image that fails to decode stays a file.
  - Voice processing: validates Ogg Opus structure, enforces maximum voice duration (`voice_message_max_seconds`), decodes PCM audio, measures duration, and calculates 128 normalized waveform bars (`waveform::waveform`).
  - Storage: finishes by encrypting the thumbnail (if generated), moving the attachment file into the active storage backend, marking state `ready`, and broadcasting `UploadReady` (or `UploadFailed` on error).
- **Downloads** (`crates/opencord-server/src/attachments/range.rs`, `crates/opencord-server/src/attachments/http.rs`):
  - `GET /media/attachments/{id}` checks media token, requires the attachment row to be `sent`, checks message deletion, and verifies channel permissions (`VIEW_CHANNEL | READ_HISTORY`) at request time.
  - Range requests: parses `Range: bytes=...` headers (`bytes=a-b`, `bytes=a-`, `bytes=-n`). Errors or invalid ranges return 416 Range Not Satisfiable.
  - Range streaming: streams decrypted plaintext chunks segment-by-segment using `futures_util::stream::unfold`, reading at most 16 segments per storage batch.
  - Security headers: sets `Cache-Control: private, no-store`, `X-Content-Type-Options: nosniff`, `Accept-Ranges: bytes`, and `Content-Disposition: attachment; filename*=UTF-8''...` with percent-encoding.
  - `GET /media/attachments/{id}/thumbnail` returns the decrypted thumbnail with MIME detection.
- **Garbage collection and blob deletion** (`crates/opencord-server/src/attachments/gc.rs`):
  - `sweep`: runs every 10 minutes, pruning abandoned uploads (`uploading` and `ready` > 24 hours, `failed` > 1 hour) and removing their temp files.
  - `drain_blobs`: runs every 30 seconds, deleting pending storage objects queued in `blob_deletions` by database triggers (`attachments_queue_blobs`), applying exponential retry backoff on failures.
  - Test hooks on `ServerHandle`: `hold_processing`, `db`, `sweep_attachments` and `drain_blob_deletions`.
- **Review.**
  - `PUT` and `finish` checked the media token only after buffering the body (up to 8 MiB); the token now comes first.
  - A poster sent with a non-video upload stayed in memory for good; every job now takes its poster.
  - An upload cancelled while processing could leave its stored objects behind: `set_ready` only updates a `processing` row, and a job whose row is gone queues what it stored with `queue_blob`. Objects stored before a failure are queued the same way.
  - A zero-byte upload finished without an empty `PUT` failed; `finish` now writes its empty last segment.
  - `attachments::start` deleted every temp file when its database query failed; startup now stops instead.
  - Voice decoding moved to `spawn_blocking`; animation detection runs before the full image decode.
  - `upload_locks` kept an entry for every upload ever made; unused entries are now dropped.
  - Blob retry delays overflowed after weeks of failures (`retry_delay_ms` caps them at 6 hours), and storage error details reached members; they now stay in the log.

## D54: Media uploads: messages, upload settings and role limits (Phase 4 A2, 2026-10-18)

- **Why.** Milestone A2 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`) puts finished uploads on messages and lets the server's managers set the upload rules. Commits: 3b10a2c, 4f9f05a, d22e7ca.
- **Messages.**
  - `SendMessage.attachment_ids` takes up to 10 of the sender's own ready uploads from the same channel. The message keeps their order, and its text may then be empty (`validation::message_content_or_empty`).
  - Attach Files, or Send Voice Messages for a voice message, is checked again when the message is sent, not only when the upload starts.
  - A voice message stands alone: one attachment and no text, also after an edit.
  - `db::attachments::mark_sent` moves an upload only while it is still ready, the sender's and in that channel. Otherwise the whole send rolls back with "not found", so a cancel or a second send in between can't put a file on two messages.
  - `FetchMessages`, `EditMessage` and `MessageUpdate` carry the attachments.
  - Deleting a message deletes its attachment rows in the same transaction. The `attachments_queue_blobs` trigger then queues their objects, also when a channel's deletion cascades to them.
- **Upload settings.**
  - `UpdateUploadSettings` (Manage Server) normalizes the blocked list with `normalize_blocked_list` and takes a voice message limit of 30–1,800 seconds.
  - Everyone gets `UploadSettingsUpdate`, and `Ready.upload_settings` carries the settings at login.
  - A blocked upload's error names the list entry it matched ("tar.gz files can't be uploaded here").
- **Role limits.**
  - `CreateRole` and `UpdateRole` take `max_upload_bytes`. 0 clears a role's limit but is refused for @everyone.
  - Other values must be 1 MB up to the server's ceiling.
  - Only the owner may give a role a larger limit than their own.
- **Tests.** The A1 tests that put uploads on messages through `ServerHandle::db` now send real messages, and the hook is gone.
- **Review.** `DeleteMessage` read the message inside its transaction. In WAL mode a transaction that has read can't start writing once another connection has committed, and SQLite fails it at once with `SQLITE_BUSY_SNAPSHOT`, so a delete that raced any message send failed. The read and the permission check now come before `begin`, and the transaction holds only the two writes. The plan gained Working Rule 20 for this.
- **2026-10-21, CI on macOS and Windows.** `identify` hit the same failure: it reads the user, the invite and the claim token in its transaction, and the public address detection committed in between, so the owner's first sign-in failed with "internal server error" (code 517). Its reads have to stay inside, as the claim token is used up atomically even against `reset-claim-token` from another process, so transactions that read and then write start with `BEGIN IMMEDIATE` (`db::begin_read_write`): identify, the three CLI commands in `bootstrap.rs`, and the ban. They wait the busy timeout for the write lock instead of failing.

## D55: Media uploads: S3 storage, storage management and moving files (Phase 4 A3, 2026-10-19)

- **Why.** Milestone A3 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`) lets the owner keep files in S3-compatible buckets. Commits: 5ad3003..f64bdf1.
- **The S3 backend** (`attachments/storage/s3.rs`).
  - Requests are presigned with `rusty-s3` 0.10.2 for 15 minutes and sent with the server's own `reqwest` client, with 300 seconds each. Network errors drop the signed URL (`without_url`), so no URL reaches a log or a reply.
  - Files up to 64 MiB go up in one request. Larger ones go up as multipart uploads in 16 MiB parts, aborted on failure.
  - Reads are ranged GETs. A missing object is `NotFound`, and a delete treats 404 as done.
  - S3 errors become "Code: Message" from the error body, at most 200 characters.
  - The bucket test writes 1 KiB, reads bytes 100–199 back, uploads 5 MiB + 1 KiB in two parts and deletes both. It stops at the first failed step.
- **Loading.** `Attachments::load` builds every S3 storage at startup and restores the active one. A storage whose secret can't be opened stops the server, rather than leaving its files unreadable.
- **Managing storage.**
  - Only the owner may send the storage requests; an administrator gets FORBIDDEN.
  - AddStorage, UpdateStorage with new bucket settings, and ActivateStorage of an S3 storage run the bucket test first. A failed step is STORAGE_UNAVAILABLE "the bucket test failed at “step”: detail".
  - The secret key is sealed as `storage-secret:<id>` and never sent back. An empty secret in UpdateStorage keeps the stored one. Answers show `has_secret` and the access key masked to its last 4 characters.
  - A storage that holds files can't change its endpoint, bucket or key prefix.
  - The local storage can't be removed. Another storage can be removed only when it's inactive, holds no files and has no deletions waiting.
  - Every change goes to the owner as StorageUpdate.
- **Moving files** (`attachments/move_job.rs`).
  - StartStorageMove copies every ready or sent file, with its thumbnail, from the other storages to the active one: 50 rows per page, two files at a time, through a temp file in 8 MiB reads. The ciphertext is copied as is.
  - The row switches with `set_storage_if` in the same transaction that queues the old copies for deletion. A file deleted meanwhile gets its new copies queued instead.
  - Old copies are deleted an hour after the switch, so downloads already under way can finish.
  - Each file gets three retries, 2, 4 and 8 seconds apart. After that it counts as failed and stays where it was.
  - Progress goes to the owner at most every 2 seconds, and once at the end. StopStorageMove stops before the next file, and activating another storage is refused while a move runs.
  - Startup deletes the temp files a move or a bucket test left behind.
- **Tests.** The S3 tests in `tests/s3.rs` are ignored by default and run against RustFS 1.0.3 in Docker, because MinIO no longer publishes images.
- **Review.**
  - Processing now picks the active storage under the write lock and writes it on the row before storing anything. Before, a file still being stored (minutes for a large one on S3) showed the storage it was created under. So changing the bucket of the storage it was going to, or removing that storage, didn't count it, and the file was lost.
  - UpdateStorage checks for files again under the write lock, next to the write. It also refuses to change a storage's endpoint, bucket or key prefix while a move runs, since the move may be writing there.
  - ActivateStorage only tests the bucket now and keeps the backend that startup, AddStorage or UpdateStorage loaded. Installing the one it tested could undo an UpdateStorage that finished meanwhile.
  - Startup creates the uploads temp folder and stops if it can't. The bucket test and moves write there, and on a fresh server it didn't exist yet. The implementation had created it with the error ignored and didn't report it.
  - The plan gained Working Rule 21 for the first two.

## D56: Media uploads: the client core (Phase 4 A4, 2026-10-19)

- **Why.** Milestone A4 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`) gives the client core what the app needs to send, show and save files. Commits: 56089df..f00971f.
- **Types and requests.**
  - Messages carry their attachments, roles their upload limit, and Ready the upload settings. In RoleChanges, a limit of 0 removes a role's limit.
  - The core has the requests for upload settings and the owner's storage, and passes UploadSettingsUpdate and StorageUpdate to the app. CoreError gains Cancelled.
- **Transfers** (`attachments/transfer.rs`).
  - Uploads and downloads use one `reqwest` client per server, built with the gateway's own certificate check (`TlsTrust`), so a pinned certificate stays pinned. It is rebuilt when the server's route changes.
  - A changed certificate is FingerprintMismatch. A 401 renews the media token once, with the renewal now shared with `http.rs`.
  - Connecting may take 10 seconds, and 60 seconds without a byte ends a request. A piece may take 120 seconds, a status or finish 30, and a download has no overall limit.
- **Sending files** (`attachments/upload.rs`).
  - `send_message_with_files` takes 1 to 10 files, by path or by bytes. Two go up at a time, in the server's 8 MiB pieces, then SendMessage goes out with their ids in the files' order.
  - A network failure is tried again 1, 2, 4, 8 and 16 seconds later, six tries in all. A piece whose answer was lost goes again, and the server's 409 says where the upload really is.
  - Each file's verdict comes by its UploadReady or UploadFailed event, waited for from before the finish request. The status is also asked every 5 seconds, in case the event was lost.
  - UploadProgress follows each file: Preparing, Uploading (at most 10 a second), Processing, Sending, Done. On a failure the failing file is Failed and the others Cancelled.
  - `cancel_send` stops a send. After a cancel or a failure, every upload the send made is cancelled on the server.
- **Photo metadata** (`attachments/exif.rs`). A JPEG, PNG or WebP of at most 100 MiB loses its metadata before it leaves the device.
  - JPEG loses its Exif, XMP and IPTC segments. An orientation other than 1 comes back as a minimal Exif block, so the photo still shows the right way up.
  - PNG loses its eXIf, text and tIME chunks. WebP loses its EXIF and XMP chunks, their VP8X flags are cleared, and its RIFF size is rewritten.
  - A file that isn't well formed is sent as it is.
- **Downloads and the cache** (`attachments/{download,cache}.rs`).
  - `download_attachment` streams a file through `path.part` to `path`, with DownloadProgress; `cancel_download` stops it.
  - `attachment_bytes` reads a thumbnail, or an original of at most 64 MiB, for the image viewer and the voice and audio players. Thumbnails and originals up to 20 MiB are cached.
  - The cache is 1 GiB for every server, the least recently used going first. Each entry is sealed as a client-cache blob under a key the app keeps in the system keychain (`media_cache_key_store.dart`). The entry's name is a SHA-256 of server, attachment and variant, and its first 8 bytes are the blob id, so a file copied over another entry doesn't open. Without the keychain nothing is cached on disk.
- **Clipboard** (`attachments/clipboard.rs`).
  - `clipboard_image` pastes an image as PNG; with text on the clipboard it returns nothing. `clipboard_set_image` copies an image.
  - It uses `arboard` 3.7.0 on Linux, X11 and Wayland, with one clipboard kept for the app's life so a copied image stays.
  - macOS follows in P2. On Windows `arboard` needs BSL-1.0 crates, outside the allowed licences, so P1 settles Windows.
- **Tests.** `tests/attachments.rs` runs the core against a real server: sending, a lost piece answer, cancelling, a blocked file, an expired token, saving, the cache with the server stopped, and a photo's location. ServerHandle gains `uploads_in_state` for them.
- **Review.** The code matches the plan exactly, and every check passes, so nothing was changed. The working rules from the A1–A3 reviews moved from the plan to `GEMINI.md`, which now collects every review's lessons. From A5 on, the plan gives behavior and interfaces rather than code.

## D57: Media uploads: the app (Phase 4 A5, 2026-10-19)

- **Why.** Milestone A5 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`) brings attachment support to the Flutter app: models, upload rules, composer staging, sending, chat attachment views, the media viewer, and server and user settings. Commits: 382bcab..98d96d3.
- **Models and upload rules** (`core/model/attachment.dart`, `core/model/storage.dart`, `core/upload_rules.dart`, `core/format.dart`).
  - `Attachment` holds an uploaded file's metadata (`id`, `filename`, `contentType`, `sizeBytes`, `kind`, dimensions, `durationMs`, `waveform`, thumbnail presence and size, and `animated`).
  - `UploadSettings` stores server limits: `blockedExtensions`, `voiceMessageMaxSeconds`, `maxFileBytes`, and `maxAttachments` (fallback 10). `UploadPhase` tracks `preparing`, `uploading`, `processing`, `sending`, `done`, `failed` and `cancelled`.
  - `StorageBackend` describes local or S3 storage (`id`, `kind`, `name`, `active`, `s3`, `hasSecret`, `fileCount`, `bytes`, and `lastError`). `StorageMove` reports file move progress (`toStorageId`, `running`, `filesDone`, `filesTotal`, `bytesDone`, `bytesTotal`, `failed`).
  - `effectiveUploadLimit` calculates member upload limit: the owner gets `ceiling` (`maxFileBytes`); other members take the maximum of `@everyone` or their assigned roles' limits, capped at `ceiling`.
  - `sanitizeFilename` strips directories, control characters, leading spaces and trailing dots/spaces; prefixes DOS device stems with `_`; caps length to 200 preserving extension; and defaults empty names to `file`. `normalizeExtension` trims, strips a leading dot, and validates 1..20 lowercase alphanumeric or dot characters.
  - `stageProblem` detects `StageProblem.tooLarge` and `StageProblem.blocked`. `blockProgramsPreset` copies the server's 31 program extensions. `formatFileSize` formats sizes as B, KB, MB, or GB.
- **Repository and state** (`core/repository/repository.dart`, `core/rust/rust_repository.dart`, `core/mock/mock_repository.dart`, `core/providers/providers.dart`, `core/providers/server_state.dart`).
  - `OpencordRepository` gains `sendMessageWithFiles`, `cancelSend`, `attachmentBytes`, `downloadAttachment`, `cancelDownload`, `clipboardImage`, `copyImage`, `updateUploadSettings`, `storage`, `addStorage`, `updateStorage`, `testStorage`, `activateStorage`, `removeStorage`, `startStorageMove`, `stopStorageMove`, `mediaCacheSize`, and `clearMediaCache`.
  - `ServerData` exposes `uploadSettings` and calculates `myUploadLimit`. `ChannelMessagesNotifier` handles `sendWithFiles` with a unique nonce, tracking pending uploads with `UploadProgressEvent` updates and supporting `cancelSend` and `discard`.
- **Composer, staging and sending** (`features/chat/composer.dart`, `features/chat/composer_state.dart`, `features/chat/attachment_drop.dart`, `features/chat/attachments/staged_tiles.dart`, `features/chat/attachments/upload_progress.dart`).
  - An `OcIconButton` with `OcIcons.attachFile` opens the system file picker (`openFiles`) when permitted.
  - `AttachmentDropZone` detects files dragged over chat and stages them in the composer. Ctrl+V (or Cmd+V) with no text on the clipboard checks `clipboardImage` and stages the image as `pasted-image-YYYYMMDD-HHMMSS.png`. Dropping and pasting need Attach Files, like the button.
  - `StagedTiles` shows previews for image files up to 20 MiB, filenames, sizes, and remove buttons. Files exceeding the limit or blocked show error indicators and disable sending. Beyond 10 files, tiles receive `StageProblem.tooMany`.
  - Outgoing uploads display `UploadProgressList` with sent and total sizes, a bar, the reason when a file fails, and a cancel button.
- **Attachments in messages and downloads** (`features/chat/attachments/{attachment_view,image_grid,file_card,download,text_preview_dialog}.dart`, `features/chat/bubble.dart`).
  - `AttachmentsView` displays attachments in message bubbles.
  - Images render in `ImageGrid`: up to 4 images in a grid layout, with a `+N` badge on the 4th item when 5 or more images are present.
  - Non-image files render in `FileCard` with icons by type, filename, size, and download button calling `saveAttachment`. Text files up to 256 KiB (`maxPreviewBytes`) offer a "Preview" button opening `TextPreviewDialog`, which shows the text in `OcText.mono` and never renders it.
  - `messageSummary` summarizes messages for notifications and pinned banners as text, `Photo`, `count photos`, `Video`, `Voice message (m:ss)`, or `filename`.
- **In-app media viewer** (`features/chat/attachments/media_viewer.dart`).
  - `showMediaViewer` opens a transparent fullscreen route with scrim background.
  - `MediaViewer` displays images with `InteractiveViewer` supporting pan and scroll-wheel zoom between 1.0x and 8.0x.
  - Top bar shows filename (`middleEllipsis` at 36 characters), index counter (`i / N`), download button, and close button. Left/right buttons and ArrowLeft/ArrowRight keyboard shortcuts navigate; Escape closes.
- **Settings** (`features/settings/server/{uploads_page,storage_page,storage_dialogs,roles_page}.dart`, `features/settings/user/app_pages.dart`).
  - `ServerUploadsPage` configures blocked file extensions (with a "Block programs" button) and voice message maximum duration.
  - `ServerStoragePage` (owner only) lists backends, active status, file counts, and byte sizes. A new bucket, or a change to a bucket's settings, needs its access key and secret and a passing `testStorage` of exactly those values before Save; a rename needs neither. Existing files can be migrated with `startStorageMove` and monitored with progress and `stopStorageMove`.
  - `_RoleEditor` in `roles_page.dart` provides "Max upload size" with MB/GB units and a "Not set" toggle for non-@everyone roles, validated against server limits and user upload capacity.
  - `_MediaCacheSection` in `BehaviorPage` shows cached bytes and provides a "Clear" button calling `clearMediaCache`.
- **Tests.**
  - Unit tests: `app/test/unit/model/upload_rules_test.dart` (limits, sanitization, normalization, blocking), `app/test/unit/format_test.dart` (`formatFileSize`, `middleEllipsis`), `app/test/unit/mock/mock_repository_test.dart` (`sendMessageWithFiles`), `app/test/unit/rust/core_mapping_test.dart` (error mapping), `app/test/unit/theme/oc_colors_test.dart` (tokens), `app/test/unit/message_summary_test.dart` (summaries).
  - Widget tests: `app/test/widget/chat/composer_attach_test.dart` (staging, problem blocking, pasting, sending progress, cancel), `app/test/widget/chat/attachment_drop_test.dart` (drag overlay and drop), `app/test/widget/chat/attachments_view_test.dart` (aspect ratio box, grid counter, text preview), `app/test/widget/chat/media_viewer_test.dart` (navigation and close), `app/test/widget/settings/media_settings_test.dart` (uploads page, storage owner/test requirement, role limits, cache clear).

- **Review.** Fixed after A5:
  - **Editing a bucket.** The dialog filled the access key with the masked value answers carry, and sent it back with every edit, so the server's own bucket test refused even a rename. It also tested the saved bucket instead of the values typed. Now the keys start empty, a rename sends only the name, and changed settings need both keys and a passing test of exactly what Save sends. The mock now masks keys like the server.
  - **The Dart filename rules** counted UTF-16 units and kept U+0080–U+009F, where Rust counts characters and drops them. The shared fixture gained both cases.
  - **Sending:**
    - a retry now starts each file's progress afresh, and never sends a message's text without its files;
    - a failed file shows why;
    - staging is one pass that uses the server's `maxAttachments`;
    - a blocked file names the extension that matched;
    - paste and drop need Attach Files and report clipboard errors.
  - **The viewer:**
    - it is dark in either theme, since it sits on the dark scrim;
    - it no longer zooms twice per wheel step, because `InteractiveViewer` zooms on the wheel itself (the plan wrongly asked for a `Listener`).
  - **Conventions:**
    - one file-type icon mapping in `file_icon.dart`, instead of three;
    - `ChoiceChips` and `OcSwitch` instead of Material widgets;
    - `on RepoException` instead of bare `catch`;
    - `mounted` checks after awaits;
    - cancels go through `_now`;
    - the download progress provider no longer hides a missing repository (the test that relied on that now provides one);
    - the media cache section reports its errors and says what it holds.
  - **Leftovers from before attachments:** the role editor still showed Attach files as "coming later", and Dart's default @everyone lacked it, unlike `Permissions::DEFAULT_EVERYONE`. Both are fixed.
  - **D57 itself** described the plan rather than the code in five places: the preset size, the paste handler, the upload rows, the text preview and a button label.

## D58: Media uploads: voice messages (Phase 4 A6, 2026-10-19)

- **Why.** Milestone A6 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`) brings voice messages: audio engine capture tap and local media mixing, the core voice recorder and player, holding and locking to record in the app, and voice message bubbles with waveform playback. Commits: bb91e83..7b2c8eb.
- **Audio engine tap and local media** (`crates/opencord-media/src/audio/{processor.rs,engine.rs}`).
  - `Processor::set_capture_tap(tap: Option<rtrb::Producer<f32>>, silence_call: bool)` pushes 480-sample ticks to the tap after input volume scaling; with `silence_call`, the tick is zeroed before `capture.push` so the call receives silence while the input level meter continues measuring the real microphone level.
  - `Processor::set_local_media(source: Option<rtrb::Consumer<f32>>)` pops interleaved stereo 48 kHz samples and adds them directly into `self.stereo` during `play()` (or discards them during `play_unheard()`), automatically including them in the acoustic echo cancellation reference signal.
  - `AudioEngine::set_capture_tap` and `AudioEngine::set_local_media` forward the commands (`Command::CaptureTap` and `Command::LocalMedia`) to the audio engine thread.
- **The voice recorder** (`crates/opencord-core/src/voice_message/recorder.rs`, `media.rs`, `client.rs`, `api/{types.rs,attachments.rs}`).
  - `voice_record_start(max_seconds)` initiates an `opencord-voice-recorder` worker thread using an active call's capture tap via `TapEngine` (silencing call audio) or opening a direct `Microphone` with `FromDevice` and `VoiceProcessing`.
  - Samples are encoded via `opus::Encoder` at 48 kHz Mono Voip with 32,000 bps bitrate, VBR enabled, DTX disabled, and complexity 10.
  - Mean square sample powers (`Σx²/480`) are collected per 10 ms tick; at stop, they are split into 128 slices the way `waveform()` splits samples, and each slice's `rms = sqrt(mean of slice)` is mapped to a byte with `level_byte(rms)`.
  - Packets are written into an Ogg Opus stream with encoder pre-skip lookahead via `ogg::write(1, pre_skip, &packets, samples)`.
  - Emits `MediaEvent::VoiceRecordLevel { level }` at most every 33 ms and `MediaEvent::VoiceRecordStopped { reason }` on `VoiceStopReason::MaxLength` or `VoiceStopReason::DeviceLost`.
  - `voice_record_stop()` returns `VoiceDraft { draft_id, duration_ms, waveform }` and caches `(ogg_bytes, draft)` in memory; `voice_record_cancel()` aborts without a draft; `voice_draft_discard(draft_id)` frees the cached draft.
  - `send_voice_message(server_key, channel_id, nonce, draft_id)` sends the draft via `attachments::upload::send` using `proto::AttachmentKind::VoiceMessage` as `voice-message.ogg` with empty text, discarding the draft upon completion.
- **Voice message playback** (`crates/opencord-core/src/voice_message/player.rs`, `now_playing.rs`, `api/{types.rs,attachments.rs}`).
  - `voice_play(item, position_ms, speed)` accepts `PlaybackItem::Attachment` or `PlaybackItem::Draft` at speeds 1.0, 1.5, or 2.0.
  - Employs `wsola::TimeStretch` for pitch-preserving time compression/expansion on 48 kHz mono PCM, seeking by calculating packet sample offsets with `opus::packet::get_nb_samples`.
  - Routes audio to the active call engine via `set_local_media` as interleaved stereo, or plays through `Speaker::open` with `ToDevice` and output volume.
  - `NowPlaying` manages a stoppable handle, stopping any existing player when a new item starts or when `voice_stop()` is called.
  - Exposes `voice_pause()`, `voice_resume()`, `voice_seek(position_ms)`, `voice_set_speed(speed)`, and `voice_stop()`.
  - Emits `MediaEvent::PlaybackUpdate { item, position_ms, duration_ms, playing, buffering }` (at source time rate), `MediaEvent::PlaybackEnded`, and `MediaEvent::PlaybackFailed`.
- **Permissions and repository** (`app/lib/core/model/{permissions.dart,voice.dart}`, `app/lib/core/repository/{repository.dart,events.dart}`, `app/lib/core/rust/rust_repository.dart`, `app/lib/core/mock/mock_repository.dart`, `app/lib/features/settings/server/permission_info.dart`).
  - Added `Permissions.sendVoiceMessages = Permissions(1 << 14)` to `Permissions`, `defaultEveryone` and `Permissions.all`, with UI entry "Send voice messages" ("Record and send voice messages") in server permission settings.
  - Added repository methods for voice recording and playback, mapping FRB calls to Dart types. `MockRepository` implements timer-driven level updates, draft storage, and simulated playback with pause/resume support.
- **Recording UI and composer bar** (`app/lib/features/chat/voice/{mic_button.dart,recording_bar.dart,waveform_painter.dart,voice_recorder_state.dart}`, `features/chat/composer.dart`, `features/channels/voice_panel.dart`).
  - `MicButton` uses raw pointer listeners with an inner `OcIconButton` (tooltip "Voice message"). Pressing calls `voiceRecordStart`; dragging left (`dx < -120`) enters cancelling; dragging up (`dy < -60`) locks; releasing under 500 ms displays a toast "Hold to record". Keyboard Space down/up and Escape are handled when focused.
  - `VoiceRecorderNotifier` manages phases `RecordingPhase.idle`, `holding`, `cancelling`, `locked`, and `preview`. It accumulates live 100 ms max levels and elapsed duration. `isRecordingVoiceProvider` updates `VoiceConnectedPanel` to show "Recording a voice message" during a call.
  - `RecordingBar` renders inside the composer:
    - Normal/holding: pulsing 10 px dot in `recording` (0.4 to 1.0 opacity every 600 ms), `m:ss` timer, live waveform scrolling left (3 px bars, 2 px gaps in `voice`), and hint "Release to send · Esc to cancel".
    - Cancelling: `recording` background at 15% opacity, static dot, and hint "Release to cancel".
    - Locked: actions Delete (`OcIcons.delete`), Stop (`OcIcons.stop`), and Send (`OcIcons.send`, inverted). Enter sends; Escape deletes.
    - Preview: play/pause (`OcIcons.playArrow` / `OcIcons.pause`) plays the draft through the voice player (`DraftPlayback`), with the static draft waveform filling as it plays, the duration, Delete and Send.
- **Voice message bubbles** (`app/lib/features/chat/voice/voice_bubble.dart`, `app/lib/core/providers/playback_state.dart`, `features/chat/attachments/attachment_view.dart`).
  - `VoiceBubble` width scales smoothly from 200 to 320 px via `lerpDouble(200.0, 320.0, clamp((durationSec - 10.0) / 50.0, 0.0, 1.0))`.
  - Max-pools 128 waveform bytes to `floor(width / 5)` bars via `resampleWaveform`; unplayed bars use `textMuted` (keeping resting dark/light screens monochrome) while played bars use `voice`.
  - Displays play/pause icon button, time label (`m:ss` idle or `m:ss / m:ss` playing), speed chip cycling `1×` → `1.5×` → `2×` (remembered per bubble), and seeking on tap/drag.
  - Secondary tap (right-click) shows attachment menu with "Download" via `showAttachmentMenu`.
  - `AttachmentsView` routes `AttachmentKind.voiceMessage` to `VoiceBubble`.
- **Tests.**
  - Rust unit tests: `crates/opencord-media/src/audio/processor.rs` (`the_tap_gets_processed_ticks_and_silence_reaches_the_call`, `local_media_is_played_and_heard_by_the_echo_canceller`); `crates/opencord-core/src/voice_message/recorder.rs` (`a_recording_becomes_valid_ogg_opus`, `the_draft_waveform_matches_the_server_formula`, `recording_stops_at_the_maximum`, `in_call_recording_silences_the_call`); `crates/opencord-core/src/voice_message/player.rs` (`tempo_two_halves_the_output`, `seek_lands_within_a_frame`, `starting_another_item_stops_the_first`, `a_draft_plays_without_network`).
  - Dart unit and widget tests: `app/test/unit/chat/waveform_test.dart` (`waveform_resampling_uses_max`); `app/test/widget/chat/voice_recording_test.dart` (`hold_shows_the_bar_and_release_sends`, `a_short_press_shows_hold_to_record`, `dragging_left_cancels`, `dragging_up_locks_and_enter_sends`, `max_length_while_locked_opens_the_preview`, `no_permission_hides_the_mic`); `app/test/widget/chat/voice_bubble_test.dart` (`voice_bubble_plays_seeks_and_changes_speed`); `app/test/golden/voice_bar_golden_test.dart` (`recording bar states (dark)`, `recording bar states (light)`).

- **Review.** Fixed after A6:
  - **Playback wasn't paced.**
    - The player decoded the whole file at once and pushed into the call's or the speaker's ring buffer with `let _ =`, dropping what didn't fit. On a real device a message would have played about its first second while its position raced to the end.
    - After the end it kept pulling `wsola`, which replays the input it still holds after `flush`, so every message ended with up to 1.4 s played again.
    - A speed change mid-play applied to nothing, since everything had been stretched already.
    - Now the player decodes a packet at a time, writes a tick only while the output is under 60 ms ahead, never pulls after the flush, and detaches from the call when it stops. `playing_into_a_call_drops_nothing_and_keeps_time` and `a_new_speed_applies_to_what_follows` feed a call-like sink at real time.
  - **Recorder errors.**
    - A microphone that wouldn't open, or an encoder error, became `None`, and `stop` said only "recording produced no draft". Now the error reaches `stop`, and the app hears `DeviceLost` at once.
    - A lost microphone kept nothing; now it keeps what was heard (`a_lost_microphone_keeps_what_was_heard`).
    - The encoder's lookahead error no longer becomes a pre-skip of 0.
    - The capture tap takes whole ticks or none.
  - **The draft preview's play button was a stub** that only flipped a flag. It now plays the draft, and deleting or sending stops it.
  - **The app:**
    - the generated `PlaybackItem` and `VoiceDraft` no longer leak past `core/rust`: the app has its own models in `core/model/voice_message.dart`;
    - the playback state moved from `features/` into `core/providers/playback_state.dart` and no longer applied each event twice;
    - the recorder's level was converted to decibels twice;
    - start and stop failures, and a lost microphone, now reach the member as a toast;
    - dragging on a bubble started a new player per pointer move and now seeks once on release;
    - a playback failure is shown;
    - the speed chip is monochrome (`voice` is for the waveform only) and uses `Hoverable`;
    - a message still being sent can't be played.
  - **The mock now refuses what the core refuses:** a second start, a stop with nothing recorded, a missing draft.
  - **D58 itself:** "max-pooled" (the slices are averaged), `allPermissions` (it is `Permissions.all`), and a working preview that wasn't.

## D59: Media uploads: video and audio playback (Phase 4 A7, 2026-10-20)

- **Why.** Milestone A7 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`, Tasks 32–35) plays video and audio attachments inside the app, and gives uploaded videos a poster and their size and length. Commits: cd70ef1..6c1c29b, and the review fixes after them.
- **FFmpeg** (`app/tool/build_ffmpeg.sh`, `.github/workflows/ci.yml`, `docs/packaging.md`).
  - dav1d 1.5.4 is built first, static, with meson and ninja (pinned SHA-256 `686616b7…a5c5`), and linked into libavcodec.
  - The decoders: `h264, mjpeg, hevc, vp8, vp9, libdav1d, mpeg4, aac, mp3float, opus, vorbis, flac, pcm_s16le, pcm_s24le, pcm_s32le, pcm_f32le, pcm_u8`. The demuxers: `mov, matroska, ogg, mp3, flac, wav, aac`, with their parsers and the `h264_mp4toannexb`, `hevc_mp4toannexb` and `vp9_superframe_split` bitstream filters.
  - swresample is now built: FFmpeg's Opus decoder depends on it and is silently left out without it. The core doesn't link it, so CI gives every bundled FFmpeg library `RUNPATH=$ORIGIN` for libavcodec to find it.
  - There are still no protocols, not even `file`: the player and the upload probe read through `StreamIo`.
  - CI installs meson and ninja.
- **The player engine** (`crates/opencord-media/src/player/{mod.rs,ffmpeg.rs,decode.rs,sync.rs,unsupported.rs}`).
  - `MediaPlayer::open(source, video, audio, events)` runs one `opencord-media-player` thread that demuxes and decodes the best video and audio streams. Video decodes on frame threads.
  - Pictures are scaled to RGBA, at most 1920 on the long side, and turned upright from the stream's display matrix (`rotate`, by 90, 180 or 270). Up to 8 wait to be shown.
  - Sound is converted in Rust from any of `u8`, `i16`, `i32`, `f32` or `f64`, planar or packed, to stereo f32: mono is doubled, and of more channels the first two are kept. rubato resamples it to 48 kHz. Half a second of it is decoded ahead, and it is written to `AudioOut` no more than 60 ms (2,880 frames) ahead of the listener, at the volume set at that moment.
  - The clock (`MediaClock`) is the sound heard: the frames written since the last seek, less those still queued. With no sound, or once the sound has ended, it is the wall clock. A picture is shown once its time is ≤ the clock + 10 ms, and dropped when more than 80 ms late.
  - A seek flushes the decoders and the resampler, and skips what decodes before the target, pictures and sound alike, the sound to the sample. A seek while paused shows the target's picture. Play after the end starts again from 0.
  - Events: `Opened { duration_ms, width, height, has_video, has_audio }`, `Position` every 50 ms while playing and after each seek, `Ended`, and `Failed(String)`.
  - Packets are read with `Packet::read`, so a failed read is `Failed`, not the end. A corrupt packet is skipped. A video stream that can't be decoded fails the open; sound that can't be decoded leaves a video silent.
  - `probe_and_poster(path, max_side)` returns `Probe { width, height, duration_ms, has_video }` (width and height upright) and the first picture as a JPEG (quality 82) at most `max_side` on its long side.
  - `supported()` is true on Linux and Windows. macOS gets `unsupported.rs` until P2.
- **The core** (`crates/opencord-core/src/{media_player.rs,output_sink.rs,now_playing.rs}`, `attachments/{range_reader.rs,upload.rs}`, `api/{attachments.rs,types.rs}`, `video.rs`; `opencord-media/src/audio/engine.rs`).
  - `RangeReader` reads an attachment with `GET /media/attachments/{id}` ranges: its size comes from a `bytes=0-0` request's `Content-Range`. It reads in 1 MiB blocks, keeps the 8 used last, and fetches the next 2 in the background, on cache hits too. A read waits for a block being fetched ahead instead of fetching it again. Only a `206` of the right length is accepted. `on_wait` tells the core while a read waits for the network.
  - `media_open(server_key, attachment_id)` → `MediaHandle { texture_id, duration_ms, width, height, has_video }`: the pictures go to a new Flutter texture (`Video::create_texture`), the sound through `OutputSink`. Then `media_play`, `media_pause`, `media_seek(position_ms)`, `media_set_volume(volume, muted)` and `media_close`, and the sync `media_supported()`. Events reuse `MediaEvent::PlaybackUpdate`, `PlaybackEnded` and `PlaybackFailed` with `PlaybackItem::Attachment`. Play, pause and buffering send the last position heard.
  - `OutputSink` moved to `output_sink.rs` and serves both players. In a call it attaches to the engine's local media slot on its first write and holds the engine weakly. `AudioEngine::attach_local_media` returns an id, and `detach_local_media(id)` and `has_local_media(id)` act only on that source. So a player attaches again when another took the slot, and one stopping no longer cuts off the other. When the call ends, the sound moves to the speaker. The `CallMix` trait is that slot; the tests stand in for it.
  - `NowPlaying` knows which player (`Player::Voice` or `Player::Media`) holds it. Starting one stops (voice) or pauses (media) the other, and `clear` empties the slot only for the player that holds it.
  - On upload, a file that sniffs as video gets `probe_and_poster(path, 800)` (on Linux and Windows). The hints go into `CreateUpload`, and a poster of up to 2 MiB is the body of `POST /media/uploads/{id}/finish` (`content-type: image/jpeg`). If the probe fails the video still uploads, without either, and the failure is logged.
- **The app** (`app/lib/features/chat/attachments/{video_tile.dart,video_player_view.dart,audio_card.dart,attachment_view.dart,media_viewer.dart}`, `app/lib/core/providers/playback_state.dart`, `app/lib/core/model/media_handle.dart`, the repository, `core/format.dart`).
  - `VideoTile`:
    - the stored size, scaled to fit 400×300;
    - the poster, or a `surface` box with `OcIcons.movie`;
    - a 48 px round play button and an `m:ss` badge, light on dark in both themes.
    - A tap opens the viewer on the message's images and videos, in order, at this video.
  - `VideoPlayerView` replaces the viewer's "Video playback coming soon":
    - it opens the media and plays it, showing a `Texture` at the video's aspect ratio (or `OcIcons.musicNote` without pictures) and a spinner while buffering;
    - the control bar has play/pause, a seek slider that seeks on release, `m:ss / m:ss`, mute (`OcIcons.volumeOff`/`volumeUp`) and an 80 px volume slider;
    - Space toggles play, and ←/→ still move between items, closing the media.
    - Without `mediaSupported()` it shows "This video can't play on this computer yet" and Download. A failure shows its message and Retry.
  - `AudioCard` (audio attachments):
    - a 320 px card with play/pause, the filename, the time (or the size until the length is known, or the failure), Download, and a seek slider once the length is known;
    - scrolled away while paused or finished, it closes the media.
  - `PlaybackNotifier` keeps the open media apart from what plays now. Pause, resume and seek go to the media player for it and to the voice player otherwise. `mediaPlay` takes playback back from a voice message, and `mediaClose` closes the media even while a voice message plays.
  - `formatDuration` and `formatDurationMs` (`m:ss`) in `core/format.dart` replace the recording bar's and the voice bubble's copies.
  - `MockRepository` keeps the open media's place while a voice message plays, and starts it again after its end, as the core does.
- **Tests.**
  - `crates/opencord-media/tests/player.rs`: `opens_and_reports_duration_and_size`, `plays_to_the_end_in_real_time` (and plays again from the start), `seeks_accurately` (the sound after a seek to 1 s is 1 s long), `rotation_is_applied`, `probe_and_poster_makes_a_jpeg`, `a_webm_with_opus_opens`, `a_read_that_fails_is_a_failure_not_the_end`, and `the_planned_decoders_are_there`. CI runs them on the FFmpeg it builds.
  - Unit tests: `player::decode` (`a_quarter_turn_moves_the_top_left_to_the_top_right`, `a_second_at_44_1_khz_comes_out_as_a_second_at_48_khz`), `player::sync` (`the_audio_clock_counts_what_was_heard_from_the_seek`, `when_the_sound_ends_time_goes_on_from_its_last_moment`), and `now_playing::tests::a_player_that_stops_leaves_the_other_playing`.
  - `crates/opencord-core/tests/attachments.rs`: `range_reader_reads_any_span` (with the wait signal and read-ahead) and `video_uploads_get_hints_and_a_poster`.
  - `app/test/widget/chat/media_playback_test.dart`: `video_tile_opens_the_viewer_and_plays`, `audio_card_plays_and_seeks`, `unsupported_video_offers_download`, `the_viewer_steps_from_a_video_to_the_messages_image`, and `a_video_a_voice_message_interrupted_plays_again`.
- **Review.** Fixed after A7:
  - **The tests ran on the system's FFmpeg**, which has everything, rather than the build the app ships, which had no `file` protocol and no Opus decoder. On the shipped FFmpeg:
    - no video upload would have had a poster or a size;
    - a WebM or Ogg file with Opus sound would have played silent.
  - **Seeking desynchronized sound and picture.** Only pictures before the target were skipped. The sound played from the keyframe before it, up to a whole GOP early, for the rest of playback. The test passed only because the player reported the target the moment it was asked to seek.
  - **A failed read ended playback as if the file were done**, because ffmpeg-next's packet iterator ends on any error.
  - **The player:**
    - slept 5 ms after every packet, so a seek far from a keyframe took seconds;
    - applied the volume half a second late, as it decoded;
    - flushed the resampler after every frame at the end of the file;
    - set frame threading after opening the decoder, where it does nothing;
    - couldn't play again after the end.
  - **Playing in a call:**
    - The voice player and the media player shared the engine's one local media slot, and each cleared it when it stopped, even after the other had taken it. A video could go silent and freeze: its clock follows the sound, and nothing drained the sound any more.
    - The sink held the call's engine strongly, so leaving the call kept its microphone open until the player closed.
  - **`NowPlaying::clear` stopped whatever played,** so stopping a voice message paused a video.
  - **The core's play and pause events said position 0.**
  - **The range reader** only fetched ahead after a cache miss, so every third block stalled. It fetched a block being read ahead a second time, and it never said it was buffering.
  - **The app:**
    - after a voice message, the video's play button did nothing;
    - closing the viewer after a voice message played left the media open;
    - videos opened the viewer alone, without their message's images;
    - the tile's play button and badge were dark on dark in the light theme;
    - errors other than `RepoException` were caught, and the duration formatter was copied again.
  - **The fixture README lost the voice test recordings' attribution,** which their CC BY-SA licence requires.
  - **D59 itself** named a checksum other than the script's, swresample for the resampling (it is rubato), `render_frame` (it is `present`), `seek(Duration)`, `PlayerEvent::Progress`, a `rotation` field `Probe` doesn't have, `POST /attachments/{key}/finish` with `x-attachment-*` headers, and JPEG quality 85.

## D60: Media uploads: hardening and docs (Phase 4 A8, 2026-10-20)

- **Why.** Milestone A8 of media uploads (`docs/superpowers/plans/2026-10-18-media-uploads.md`, Task 36) closes the Linux milestones: a security pass over `git diff pre..phase4-media`, the transfer measurements, and the docs for people who run a server. Claude did this milestone instead of Gemini, at the user's request.
- **Security pass.** Each check, and what it found:
  - *Secrets and signed URLs in logs:* none. S3 errors drop the request URL (`without_url`) and keep only the `Code` and `Message` of an error body; `S3Settings` has no `Debug`, and `Credentials` hides the secret. The core logs no tokens.
  - *Every media endpoint authorizes:* `media::authorize` verifies the signed media token against this server, its expiry and membership. Uploads answer only to their uploader; files and thumbnails need a sent message that still exists and `VIEW_CHANNEL | READ_HISTORY` in its channel.
  - *Body limits:* every body read is capped: a piece at 8 MiB + 1, a poster at 2 MiB, the older media uploads at their sound limit.
  - *`Content-Disposition`:* RFC 8187 percent-encoding of every byte outside `A-Za-z0-9-._~`. There was no test; `filenames_cannot_break_out_of_the_header` now feeds it a quote, CR LF, a space and `ü`.
  - *The 8 storage requests:* each starts with `require_owner`, as `storage_requests_are_owner_only` checks.
  - *Image limits:* 16,384 pixels a side, 50 megapixels and 512 MiB of allocation, checked from the header before decoding, two jobs at a time; posters at 8,192 a side. **Found:** the animation check opened its GIF and WebP decoders without those limits. It now applies them (`animation_is_found_within_the_limits`).
  - *`local.rs` keys:* only `a/<id>` or `t/<id>` with a non-negative integer id become a path, so nothing escapes the root (`keys_cannot_escape_the_root`).
- **Measured** (`app/tool/check_transfer.sh`, new; `crates/opencord-core/examples/transfer_load.rs`, new). A 1 GiB file to a release server on loopback and back, three runs on a busy laptop (load average about 10): upload 77.8, 94.9 and 58.3 MB/s, download 353.5, 91.2 and 77.0 MB/s, the server's memory growing 60, 72 and 51 MiB. The memory target (< 100 MB) holds; the 80 MB/s speed target was met in one upload run and two download runs, so it needs a run on an idle machine (`docs/performance.md`, "Media uploads (A8)"). Uploads go one 8 MiB piece at a time, each encrypted, flushed to disk and recorded before the answer.
- **Docs.**
  - `docs/attachments.md` (new): where files go, with a recipe per provider in the app's list (Amazon S3, Cloudflare R2, Backblaze B2, Wasabi, MinIO / Custom) and the minimal IAM policy; encryption and `secrets.key`, what it protects and what it doesn't, backing it up, moving it and the error when it's missing; limits and blocked extensions; what "only in the app" does and doesn't; moving between storages; testing, with the S3 tests and the checks by hand from A5, A6 and A7.
  - `docs/protocol.md`: the upload, settings and storage requests, `attachment_ids` and role upload limits, the four events, the seven error codes and their HTTP statuses, `SEND_VOICE_MESSAGES` (bit 14) and the new @everyone default, the limits, and an Attachments section with the upload flow and every file endpoint's answers.
  - `docs/domains.md`: pieces are 8 MiB because Cloudflare refuses requests over 100 MB, so a proxy must pass bodies of at least 9 MB. The plan asked for `client_max_body_size 16m;`; the guide and the app's Add domain dialog already give `50m`, which passes the pieces, so it stays.
  - `README.md`: "Files and storage".
  - `deploy/`: the compose file and the systemd unit show, commented, how to give the server `secrets.key` from outside the data directory (a compose secret at `/run/secrets/opencord-secrets.key`; `LoadCredential` with `OPENCORD_SECRETS_FILE=%d/opencord-secrets.key`). The compose form was checked with `docker compose config`.
- **Also.** `app/tool/e2e_server.sh` starts its servers with `OPENCORD_MUSIC_UDP_PORT=0`, so a check runs while another server holds UDP 7712.
- **Not done here:** the checks by hand from A5, A6 and A7 (listed in `docs/attachments.md`) and scrolling 200 image messages at 60 fps need a display; the transfer speed on an idle machine; the Windows and macOS work (P1, P2).


## D61: Private messages: protocol, shared rules, config and schema (Phase 5 E0, 2026-10-22)

- **Why.** Milestone E0 of private messages (`docs/superpowers/plans/2026-10-22-private-messages.md`, Tasks 1–3, commits `f424002..5911218`) adds the protocol messages, shared cryptographic signing rules and constants, server config section, schema migration, and Ready capability flag that the private messages and friend delivery architecture builds on.
- **Protocol messages.**
  - `proto/opencord/v1/private.proto` defines `DeviceKeys`, `Prekey`, `UserDevices`, `DeviceRef`, `DeviceBundle`, `DeviceCiphertext`, device registration and key claim requests/responses (`RegisterDevice`, `UploadKeys`, `UnregisterDevice`, `DeviceRegistration`, `FetchDevices`, `DeviceLists`, `ClaimKeys`, `ClaimedKeys`), pending offline delivery messages (`FetchPendingEvents`, `PendingEvents`, `AckPendingEvents`), messaging and privacy requests (`SendPrivateMessage`, `PrivateMessageSent`, `StartPrivateTyping`, `UpdatePrivacy`), friend requests and answers (`SendFriendRequest`, `FriendRequestCreated`, `AnswerFriendRequest`, `CancelFriendRequest`, `RemoveFriend`), pending event envelopes (`PendingEvent`, `FriendRequestReceived`, `FriendRequestSent`, `FriendRequestAnswered`, `FriendRequestCancelled`, `FriendRemoved`, `PrivateMessage`, `PrivateTypingStart`), and end-to-end payload bodies (`PrivatePayload`, `PrivateText`, `PrivateEdit`, `PrivateDelete`, `RelayMoved`, `RequestAccepted`, `SessionReset`).
  - Wire formats are integrated into `requests.proto` (Request kinds 180–193, Response results 34–39), `events.proto` (Event kinds 120–121), `gateway.proto` (`Ready.private_messages` = 21), and `models.proto` (ErrorCodes 48–52: `ERROR_CODE_FRIEND_REQUESTS_CLOSED`, `ERROR_CODE_MESSAGE_REQUESTS_CLOSED`, `ERROR_CODE_UNDELIVERABLE`, `ERROR_CODE_DEVICE_LIST_CHANGED`, `ERROR_CODE_PRIVATE_MESSAGES_UNAVAILABLE`).
  - Bridge error codes are mapped across Rust `opencord_core::api::types::ErrorCode` and Dart `RepoErrorKind` (`friendRequestsClosed`, `messageRequestsClosed`, `undeliverable`, `privateMessagesUnavailable`).
- **Signing payloads and shared limits.**
  - `opencord_common::private` defines fixed binary signing layouts using strict Ed25519 verification (`verify_strict`):
    - `device_payload` (`b"opencord-device-v1"` || 16-byte device ID || 32-byte Curve25519 key || 32-byte Ed25519 key = 98 bytes), signed by the owner's identity key via `sign_device` and verified via `verify_device`;
    - `prekey_payload` (`b"opencord-prekey-v1"` || 16-byte device ID || 32-byte key || 1-byte fallback flag = 67 bytes), signed by the device's Ed25519 key via `sign_prekey` and verified via `verify_prekey`;
    - `slip_payload` (`b"opencord-dm-allow-v1"` || 32-byte granter || 32-byte grantee = 84 bytes), signed by the granter via `sign_slip` and verified via `verify_slip`.
  - Slice length checks ensure non-matching lengths return `false` without panicking.
  - Rate limits in `opencord_common::limits`: `FRIEND_REQUEST_RATE` (burst 10, period 600 s), `PRIVATE_MESSAGE_RATE` (burst 5, period 5 s), and `KEY_CLAIM_RATE` (burst 30, period 60 s).
- **Server configuration, migration, and Ready flag.**
  - `[private_messages]` section in `Config` and `DEFAULT_CONFIG_TOML`: `enabled` (default `true`), `undelivered_days` (default `30`, range 1–365), `max_pending_per_device` (default `5000`, range 100–100,000), `device_expiry_days` (default `60`, range 7–365). Overrides via `OPENCORD_PRIVATE_ENABLED`, `OPENCORD_PRIVATE_UNDELIVERED_DAYS`, `OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE`, and `OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS`.
  - Migration `0010_private_messages.sql` creates tables `private_privacy`, `private_blocks`, `private_devices`, `private_one_time_keys`, `private_friend_requests`, `private_pending`, and `private_recent_sends`, with indexes for pair uniqueness, pending device queues, and request-based removal.
  - `Ready.private_messages` is populated from `state.config.private_messages.enabled`.
- **Tests.**
  - `crates/opencord-proto/tests/private.rs`: `field_numbers_are_the_planned_ones` pins encoded tags for Request 180, Event 120, Response 34, Ready 21, and error codes 48–52; `pending_events_and_payloads_round_trip` tests encoding/decoding of each `PendingEvent` kind and `PrivatePayload` body variant.
  - `crates/opencord-common/src/private.rs`: `payload_layouts_are_fixed`, `device_signatures_bind_every_field`, `prekey_signatures_bind_the_fallback_flag`, `slips_name_both_people_in_order`, `wrong_lengths_never_verify`.
  - `crates/opencord-server/src/config.rs`: `environment_overrides_the_file`, `private_message_limits_out_of_range_are_refused`, `default_file_matches_default_config`.
  - `crates/opencord-server/tests/private.rs`: `ready_says_whether_private_messages_are_on`.


## D62: Private messages: the server's devices, keys, waiting events, relay and friends (Phase 5 E1, 2026-10-22)

- **Why.** Milestone E1 of private messages (`docs/superpowers/plans/2026-10-22-private-messages.md`, Tasks 4–7, commits `65af9b1..de85f04`). The server registers each person's devices and their keys, keeps events for devices that are offline, relays encrypted messages it can't read, and carries friend requests. Tasks 4–6 were done by Claude through claude-bridge, Task 7 by Gemini.
- **Devices, keys and privacy (Task 4, `65af9b1`).** In `handlers/private.rs`, `private/mod.rs` and `db/private.rs`.
  - `RegisterDevice` takes a `DeviceKeys` (16-byte id, Curve25519 and Ed25519 keys, the identity's signature over them, checked with `verify_device` against the member's own key), one-time keys and a fallback key, each signed by the device (`verify_prekey`). The session then holds that device. Re-registering with new keys drops the old one-time keys in one conditional `DELETE`. An 11th device pushes out the one seen longest ago (ties by `rowid`), and any session holding it lets it go.
  - `UploadKeys` adds one-time keys and may replace the fallback key; the 100-key limit is checked inside the transaction after inserting, and the transaction rolls back if it's over. `UnregisterDevice` deletes the device; its keys and waiting events go with it (`ON DELETE CASCADE`).
  - `FetchDevices` (2 users at most) lists devices. `ClaimKeys` (20 devices at most, `KEY_CLAIM_RATE`) hands out one one-time key per device, oldest first, removed with `DELETE … RETURNING`. When none is left, it hands out the fallback key, marked `fallback`.
  - `UpdatePrivacy` replaces both switches and the block list (10,000 ids at most, repeats dropped) under `state.write_lock()`. `PrivateMessages` keeps them in memory, loaded at startup. Kick and ban call `forget_member` in their transaction, then `PrivateMessages::forget`.
  - `Ctx` gained `session: &Arc<Session>`, so handlers reach the session's device slot.
- **Waiting events (Task 5, `4c0ba47`).** In `private/mod.rs`.
  - `insert_pending` stores each event under a Snowflake id for one device, inside the caller's transaction, and drops a device's oldest events past `max_pending_per_device`. `push_pending`, after the commit, sends each one live to the session holding that device. `deliver` does both in its own transaction.
  - `FetchPendingEvents` pages by `after_id`, 100 events or 786,432 bytes at most, with `more` set when there are more. `AckPendingEvents` (500 ids at most) deletes only the caller's own device's events.
  - An hourly sweep (`sweep_private_messages` in `server.rs`) deletes events older than `undelivered_days`, devices unseen for `device_expiry_days` (sessions holding them let them go), and send ids older than 24 hours.
  - `forget_member` deletes the member's friend requests and the events for them, devices, privacy and blocks.
- **Messages and typing (Task 6, `9d6b4f1`).**
  - `SendPrivateMessage` checks, in order:
    - a device is required, and the rate is limited per sender and recipient (`PRIVATE_MESSAGE_RATE`);
    - the recipient is a member and not the sender;
    - the recipient hasn't blocked the sender (`UNDELIVERABLE`);
    - if the recipient turned message requests off, the sender has the recipient's slip (`MESSAGE_REQUESTS_CLOSED`), since the server keeps no friend list;
    - the copies have their shape: 1 to 20 copies, 32,768 bytes each, no device twice.

    Then, in one transaction:
    - the same `send_id` from the same device within 24 hours stores nothing and answers with the first send's time;
    - the recipient must have devices;
    - the copies must name exactly the recipient's devices and the sender's other devices (`DEVICE_LIST_CHANGED`).

    Each copy goes to its device as a `PrivateMessage` waiting event, and the answer gives the server's time.
  - `StartPrivateTyping` passes the same checks but answers success either way, so typing never reveals a block. It sends a live `PrivateTypingStart` event to the recipient's sessions, never stored.
- **Friend requests (Task 7, `de85f04`).** In `handlers/friends.rs`.
  - `SendFriendRequest` checks, in order:
    - a device is required, and the rate is limited (`FRIEND_REQUEST_RATE`);
    - the target is a member and not the caller;
    - the target hasn't blocked the caller (`UNDELIVERABLE`) and takes friend requests (`FRIEND_REQUESTS_CLOSED`);
    - the target has devices;
    - the slip (the caller's permission for the target) verifies;
    - the caller has fewer than 100 requests waiting, and no request exists between the two in either direction (`CONFLICT`, worded for who sent it).

    In one transaction, it then stores the request, sends `FriendRequestReceived` to the target's devices (tagged with the request id) and `FriendRequestSent` to the caller's other devices.
  - `AnswerFriendRequest`: only the target can answer, else `NOT_FOUND`. An accept needs the answerer's slip for the requester. The request is deleted with `WHERE id = ? AND to_id = ?`; if no row was deleted, the answer is `NOT_FOUND` and nothing is sent. `FriendRequestAnswered` (the slip is empty on a decline) goes to the requester's devices and the answerer's other devices.
  - `CancelFriendRequest`: deleted with `WHERE id = ? AND from_id = ?`, together with its undelivered `FriendRequestReceived` events. `FriendRequestCancelled` goes to the target's devices and the caller's other devices.
  - `RemoveFriend` stores nothing, since the server keeps no friend list. It sends `FriendRemoved` to the target's devices and the caller's other devices.
- **Tests.** `crates/opencord-server/tests/private.rs`, 44 tests, all passing:
  - 13 on devices, keys and privacy;
  - 9 on waiting events;
  - 9 on messages and typing;
  - 13 on friend requests.

  Workspace clippy, `check_platforms.sh`, `flutter analyze` and `flutter test` (957 passed, 1 skipped) also pass.
- **Review.** E1 was checked against the plan on 2026-10-22. The code matched; this entry was rewritten because the first version described a different design for Task 7 (an `accepted_at_ms` column, `FORBIDDEN` errors, a stored friend list) and wrong details for Tasks 4 and 6.


## D63: Private messages: client storage, keys and contacts (Phase 5 E2, 2026-10-23)

- **Why.** Milestone E2 of private messages (`docs/superpowers/plans/2026-10-22-private-messages.md`, Tasks 8–10, commits `aa7eb69..7fde6c6`). The client core stores encrypted data at rest in a SQLite database sealed with keys derived from a master key (kept in the system keychain from Task 16 on, not the identity key), manages device keys and Olm sessions via vodozemac, and tracks contacts, privacy settings and friend states. Tasks 8 and 9 were done by Claude through claude-bridge, Task 10 by Gemini.
- **The private database and sealing (Task 8, `aa7eb69`).** In `crates/opencord-core/src/private/mod.rs`, `seal.rs` and `store.rs`.
  - Migration `0001_private.sql` creates tables `device`, `peer_devices`, `sessions`, `contacts`, `messages`, `received_events`, and `settings`, with indexes `messages_by_conversation`, `messages_sending`, and `received_events_by_age`.
  - `derive_keys` derives `DerivedKeys` (`pickle` and `seal` 32-byte keys) from a 32-byte master key using HMAC-SHA256 with labels `b"opencord-private-pickle-v1"` and `b"opencord-private-seal-v1"`.
  - `Sealer` wraps XChaCha20-Poly1305. `seal` encrypts plaintext with a random 24-byte nonce and authenticates `"opencord-private:" || label || ":" || row`, so a sealed value can't be moved to another column or row. The nonce goes in front. `open` decrypts and authenticates, returning `PrivateError::Crypto` on mismatch or damage.
  - `PrivateStore` opens or creates a SQLite database under `PRIVATE_DIR` (`"private"`) named `<hex public key>.db`. It verifies a sealed setting `key_check` with label `"settings.key_check"` and row `b""`. An unreadable, corrupt, or wrong-key database is moved aside to `<name>.unreadable-<now_ms>`, logged without the file path, and started fresh (`started_fresh` in `Opened`).
  - `PrivateError` (`Storage`, `Invalid`, `Crypto`) implements `From` for `sqlx::Error` and `std::io::Error`, and converts into `CoreError` (`Invalid` to `CoreError::InvalidInput`, `Storage` and `Crypto` to `CoreError::Storage`).
- **Keys, the account and sessions (Task 9, `dccd83b`).** In `crates/opencord-core/src/private/device.rs`, `sessions.rs`, `identity.rs`, using `vodozemac` 0.11.1.
  - `Device::load_or_create` loads the single row from `device` or generates a 16-byte random `device_id` and a `vodozemac::olm::Account` encrypted with the `pickle` key. `keys` returns `proto::DeviceKeys` signed by the owner via `Identity::sign_device`. `fallback_prekey` returns the signed fallback prekey. `new_one_time_keys` generates signed one-time keys without marking them published, preserving the fallback key in vodozemac 0.11.1. `rotate_fallback_if_due` rotates the fallback prekey after 30 days (`FALLBACK_ROTATION_MS`). `save` persists the account pickle conditionally (`rows_affected() == 1`). `Identity::slip_for` creates 64-byte permission slips.
  - `PeerSessions` loads up to 5 sessions per peer Curve25519 key. `encrypt` picks the most recently active session (latest `last_received_at`, else `created_at`) and encrypts via `vodozemac::olm::Session::encrypt`. `decrypt` decrypts incoming messages, handling duplicates (`Decrypted::Duplicate`), failures (`Decrypted::Failed`), or plaintext (`Decrypted::Plaintext`); for prekey messages (`olm_type` 0), it tries existing sessions first and falls back to creating an inbound session with `Account::create_inbound_session`. `add_outbound` creates outbound sessions with `Account::create_outbound_session`. `save` prunes sessions to the 5 with the latest `MAX(created_at, COALESCE(last_received_at, created_at))`.
- **Contacts and their rules (Task 10, `7fde6c6`).** In `crates/opencord-core/src/private/contacts.rs`.
  - `Contact` stores peer state (`public_key`, sealed `name` with label `CONTACT_NAME_LABEL`, `friend_state` as `FriendState`, `request` as `RequestRef`, `friend_server_id`, `blocked`, `declines`, `conversation` as `Conversation`, `relay_server_id`, `their_slip`, `last_activity_at`, `last_read_at`, `muted`, `hidden`).
  - Pure rules evaluate transitions: `is_accepted` checks for `FriendState::Friends` or `Conversation::Accepted`; `incoming_message` returns `IncomingMessage` (`Drop`, `Request`, `Conversation`); `incoming_request` returns `IncomingRequest` (`Drop`, `AutoAccept`, `CrossedAccept`, `Spam`, `Pending`), treating requests after `SPAM_AFTER_DECLINES` declines as spam; `after_my_request` sets `FriendState::Outgoing` and accepts conversation; `after_my_answer` sets `FriendState::Friends` on accept or increments `declines` on decline; `after_my_cancel` and `after_block` reset friend state.
  - Storage functions: `load` and `load_all` read contacts and unseal names; `save` upserts contact rows sealing `name`; `delete` removes a contact; `privacy` and `set_privacy` read and write `PrivacySettings` (`allow_friend_requests`, `allow_message_requests`) via settings keys `PRIVACY_FRIEND_REQUESTS` and `PRIVACY_MESSAGE_REQUESTS`.
  - `apply_friend_event` applies incoming `FriendEvent` variants (`Received`, `Sent`, `Answered`, `Cancelled`, `Removed`), verifies slips, updates contact records and names, and returns `FriendOutcome` with optional `FollowUp::Answer` and `FollowUp::Cancel` commands.
- **Tests.** 32 tests across `crates/opencord-core`:
  - 8 on database storage, sealing, key derivation and corrupted file recovery in `private::store` and `private::seal`;
  - 13 on device keys, one-time key generation, Olm sessions, duplication, rotation, and signatures in `private::device`, `private::sessions`, and `identity`;
  - 11 on contact states, incoming message/request rules, decline thresholds, slip retention, crossed requests, sealed names, and privacy defaults in `private::contacts`.

  Workspace clippy, `app/tool/check_platforms.sh`, `dart format`, `flutter analyze` and `flutter test` (957 passed, 1 skipped) also pass.
- **Review.** E2 was checked against the plan on 2026-10-23. Task 10 matches the plan's rules and its table of friend events, with all 11 tests. This entry was corrected in two places: the keys come from a master key, not the identity key, and what sealing authenticates.


## D64: Private messages: core private message service (Phase 5 E3, 2026-10-24)

- **Why.** Milestone E3 of private messages (`docs/superpowers/plans/2026-10-22-private-messages.md`, Tasks 11–15, commits `b0b0f7a..52b75b2`). The client core connects client storage to servers: member tracking, device registration and catch-up, end-to-end encryption with Olm outbound/inbound sessions, outbox delivery, inbox decryption, friend requests, message requests, blocking, conversation management, relay moves, dividers, unread tracking, and typing indicators. Tasks 11–13 were done by Claude through claude-bridge, Tasks 14–15 by Gemini, with review fix `52b75b2` by Claude.
- **The service: members, registration, catch-up, acknowledgements (Task 11, `b0b0f7a`).** In `crates/opencord-core/src/private/service.rs`, `members.rs`, `client.rs`, `connection.rs`.
  - `PrivateService` manages background registration, worker queues, acknowledgements, and client events. `PrivateService::opened` returns an `Arc<Open>` holding the database store and device lock.
  - `MemberIndex` (`members.rs`) tracks members per server: `user_id`, public key, and display names, updated on `Ready`, `MemberJoin`, `MemberUpdate`, `MemberLeave`, and pruned on `before_remove`. `shared_servers` finds mutual servers for a peer.
  - On `Ready` for servers with `private_messages`, background registration rotates fallback prekeys if older than 30 days, sends `RegisterDevice` (device keys and fallback prekey), uploads one-time keys if fewer than 20 remain, syncs `UpdatePrivacy` (settings and blocked IDs on that server), and runs catch-up via `FetchPendingEvents` from `after_id` 0.
  - Worker task processes events sequentially: duplicate events are skipped via `received_events`; friend events are processed in `BEGIN IMMEDIATE` transactions; `PrivateEvent::ContactChanged` and `FriendRequestReceived` are emitted; acknowledgements are batched per server (sent on 100 pending or 200 ms interval via `AckPendingEvents`).
  - Follow-up actions: `Answer` sends `AnswerFriendRequest` with permission slip; `Cancel` sends `CancelFriendRequest` (checked against current request to avoid cancelling accepted friendships).
  - Client methods: `private_open` opens encrypted store and starts worker; `private_events` provides event channel; `private_contacts` lists contacts; `private_messages` queries messages newest-first with `before` and `limit`.
- **Sending (Task 12, `e63a3b0`).** In `crates/opencord-core/src/private/outbox.rs`, `payload.rs`, `client.rs`, and test hook in `opencord-server`.
  - `payload::build` packs message ID (16 bytes), recipient (32 bytes), optional slip (64 bytes), timestamp, and body into Protobuf `PrivatePayload`. `payload::parse` validates lengths and contents.
  - `outbox::send` routes payloads: selects connected relay with private messages where peer is member (or `options.relay`); checks content for text; inserts `sending` text message with sealed body; fetches and caches verified recipient and self devices; claims one-time prekeys; encrypts payload under device lock for each device; saves outbound sessions and outbox payload; sends `SendPrivateMessage` request with recipient's slip.
  - On success (`Outcome::Sent`), text message marks `sent` with server timestamp, conversation becomes `Accepted`, outbox is cleared, and `MessageChanged` and `ContactChanged` are emitted. On `DeviceListChanged`, drops device cache and retries once.
  - `outbox::retry` and `resend_unsent` resend pending outbox payloads on reconnection or catch-up; payloads over 24 hours old are marked failed.
  - `outbox::edit` and `outbox::delete` send `Edit` and `Delete` payloads, updating or deleting local rows on server confirmation. Client methods: `private_send`, `private_edit`, `private_delete`, `private_retry`.
- **Receiving (Task 13, `2336ba6`).** In `crates/opencord-core/src/private/inbox.rs`, `service.rs`.
  - Worker processes `PrivateMessage` pending events: verifies sender public key and device signature; decrypts ciphertext under device lock via `PeerSessions::decrypt`.
  - Duplicates are acknowledged without showing; failed decryptions record an undecryptable line (`Undecryptable`) and schedule rate-limited `SessionReset` payloads (at most once per peer device per hour); successful decryptions parse payload and store sender's slip.
  - In one transaction (`BEGIN IMMEDIATE`), saves updated sessions, device account, contact state, and event record in `received_events`.
  - Incoming text creates or updates contact as `Request` if none existed (unless blocked or dropped by privacy), sets `last_activity_at`, unhides conversation, stores message as `Received`, and emits `MessageAdded`. Copies from own devices store message as `Sent` and accept conversation.
  - Peer edits and deletes apply only if authored by same peer.
- **Friends, message requests, blocks and privacy (Task 14, `4fdc447`).** In `crates/opencord-core/src/private/actions.rs`, `client.rs`.
  - `friend_request_send` looks up peer from `MemberIndex`, generates 64-byte permission slip with `Identity::slip_for`, sends `SendFriendRequest`, updates contact via `contacts::after_my_request` on success, and emits `ContactChanged`.
  - `friend_request_answer` requires incoming request on connected server, sends `AnswerFriendRequest` (with slip if accepted), updates contact via `contacts::after_my_answer`, and emits `ContactChanged`.
  - `friend_request_cancel` requires outgoing request on connected server, sends `CancelFriendRequest`, updates contact via `contacts::after_my_cancel`, and emits `ContactChanged`.
  - `friend_remove` sends `RemoveFriend` to all connected shared servers with private messages; if any succeed, resets friendship to `FriendState::None` and emits `ContactChanged`.
  - `message_request_accept` sends `RequestAccepted` payload via `outbox::send`, sets conversation to `Accepted`, and emits `ContactChanged`.
  - `message_request_ignore` deletes conversation messages; if contact has no other friend/request/block state, deletes contact and emits `ContactRemoved`; otherwise sets conversation to `None` and emits `ContactChanged`.
  - `private_block` immediately applies `contacts::after_block` locally without waiting for server, best-effort declines/cancels pending requests, removes friends, emits `ContactChanged`, and broadcasts `UpdatePrivacy` with blocked IDs to connected servers. `private_unblock` unblocks contact and updates server privacy.
  - `privacy_settings` and `set_privacy_settings` read/write `PrivacySettings` and broadcast `UpdatePrivacy` across connected servers.
- **Conversations, relay moves and typing (Task 15, `b3b5de1`, review fix `52b75b2`).** In `crates/opencord-core/src/private/actions.rs`, `outbox.rs`, `inbox.rs`, `client.rs`.
  - `private_open_conversation` looks up peer in `MemberIndex`, creates contact with member name if new, selects usable relay (existing relay, else friendship server, else server key), sets `hidden = false`, saves, and emits `ContactChanged`.
  - `private_shared_servers` returns mutual servers from `MemberIndex::shared_servers` in client server order.
  - `private_move` validates target server is connected with private messages and peer is member, sends `RelayMoved` payload via `outbox::send_timed` (for the server's time), updates contact relay, inserts outgoing `Divider` at server time, and emits `MessageAdded` and `ContactChanged`.
  - `private_move_too` verifies message is `MOVED` card from peer and target server is connected on this device with peer as member (else errors "This device isn't on <server name>."), updates contact relay, inserts outgoing `Divider`, and emits.
  - `private_typing` sends `StartPrivateTyping` through contact's relay with peer's slip.
  - `private_mark_read` sets `last_read_at` to newest message timestamp, clearing unread count.
  - `private_set_muted` toggles muted flag. `private_hide` sets `hidden = true`.
  - Dividers: inserted before sending the first text message in a conversation (`outbox::send`), and upon receiving the first text message (`inbox::receive` for peer text and own copies).
  - Review fix `52b75b2`: `fresh` helper re-reads contact after awaiting server response in `friend_request_answer`, `friend_request_cancel`, `message_request_accept`, and `private_move`, preventing overwriting concurrent receive worker writes.
- **Tests.** 39 integration tests in `crates/opencord-core/tests/private.rs`, all passing:
  - 6 on service registration, ready events, catch-up, acknowledgements, and server removal;
  - 6 on message sending, device signing verification, multi-device fan-out, reconnection, and session ratchet saving;
  - 8 on receiving, decryption, duplicates, redelivery after crash, author-verified edits/deletes, message requests, session resets, and forged device detection;
  - 11 on friend requests, mutual requests, third decline spam, closed requests, accepted message requests, ignoring, blocking, unblocking, and friend removal;
  - 8 on profile server conversation start with first divider, relay moves, move refusal, move too validation, typing through blocks, shared server listing, unhiding on new message, and mark read unread counts.

  Core unit tests (132 passed), the workspace's tests, workspace clippy (0 warnings), `app/tool/check_platforms.sh`, `flutter analyze` (no issues), and `flutter test` (957 passed, 1 skipped) all pass.
- **Review.** E3 was checked against the plan on 2026-10-24. Four actions in `actions.rs` that read contact before server requests and saved stale state were fixed in `52b75b2` by re-reading with `fresh`.


## D65: Private messages: client app, views and notifications (Phase 5 E4, 2026-10-24)

- **Why.** Milestone E4 of private messages (`docs/superpowers/plans/2026-10-22-private-messages.md`, Tasks 16–22, commits `34521f8..fb552d7`). The Flutter desktop app connects to the private messaging core: generated Dart bindings, secure private key store, app models, state providers and event routing, the Friends page with tabs and error dialogs, the conversation view with dividers, relay chips and move cards, the home view, rail button and direct messages sidebar, member profiles and menus, privacy settings, desktop notifications, urgent attention, unread window title badges, and deep links. Tasks 16–22 were implemented by Gemini, with reviewer fix `7abe6e0`.
- **Core API bindings and key store (Task 16, `34521f8`).** In `crates/opencord-core/src/api/private.rs`, `client.rs`, `frb_generated.rs`, and `app/lib/core/rust/private_key_store.dart`.
  - Exposed 26 core API functions through `flutter_rust_bridge` in `crates/opencord-core/src/api/private.rs`: `private_open` (validating 32-byte key), `private_event_stream`, `private_contacts`, `private_messages`, `private_send`, `private_edit`, `private_delete`, `private_retry`, `friend_request_send`, `friend_request_answer`, `friend_request_cancel`, `friend_remove`, `message_request_accept`, `message_request_ignore`, `private_block`, `private_unblock`, `privacy_settings`, `set_privacy_settings`, `private_open_conversation`, `private_shared_servers`, `private_move`, `private_move_too`, `private_typing`, `private_mark_read`, `private_set_muted`, and `private_hide`.
  - `PrivateKeyStore` (`private_key_store.dart`): retrieves or creates the 32-byte master key from `FlutterSecureStorage` under `opencord.private.key` (or `opencord.$profile.private.key`), generating 32 random bytes with `Random.secure()` if missing or invalid, saved as base64. Loaded during `startApp` in `app_start.dart` and passed to `RustRepository`.
- **State management, repository, and providers (Task 17, `11e5a29`, reviewer fix `7abe6e0`).** In `app/lib/core/model/private.dart`, `app/lib/core/rust/private_mapping.dart`, `app/lib/core/repository/`, `app/lib/core/providers/private_state.dart`, `app/lib/core/mock/mock_private.dart`, `app/lib/features/shell/navigation.dart`.
  - App models in `core/model/private.dart`: `PrivateContact`, `PrivateMessage`, `PrivacySettings`, and enums `FriendStatus`, `ConversationStatus`, `PrivateMessageKind`, `PrivateSendState`.
  - Repository events in `core/repository/events.dart`: `PrivateContactChanged`, `PrivateContactRemoved`, `PrivateMessageAdded`, `PrivateMessageChanged`, `PrivateMessageDeleted`, `PrivateTypingStarted`, `FriendRequestArrived`, and `PrivateStateChanged`.
  - `RustRepository` listens to `_core.privateEventStream`, forwards mapped repository events, calls core methods, initializes private messages with `privateOpen`, records `privateUnavailable` on missing key or open error, and tracks `privateStartedFresh`.
  - `privateContactsProvider` manages `PrivateContactsState`: the `byPeer` map and the getters `all`, `friends`, `incomingRequests`, `outgoingRequests`, `spamRequests`, `messageRequests` and `blocked`. The Online tab filters `friends` by presence in `friends_page.dart`; the unread total is `privateUnreadProvider`.
  - `privateConversationProvider` manages per-peer messages with pagination (`loadOlder`), message insertion, editing, and deletion.
  - Reviewer fix `7abe6e0`: `PrivateContactsNotifier` tracks `_touched` contacts and `PrivateConversationNotifier` tracks `_deletedDuringLoad` message IDs so asynchronous loads merge with concurrent events rather than overwriting them.
  - `contactNameProvider` implements 4-step display name resolution: relay server member name, first shared server member name in rail order, `contact.name`, and `contact.fingerprint` (falling back to peer key).
  - `contactAvatarProvider` resolves member avatar from relay server or first shared server.
  - `sharedServersProvider` returns `SharedServerView` list for mutual servers where private messages are supported.
  - `privateUnreadProvider` sums `unread` over accepted, unmuted, unblocked contacts; `privateTypingProvider` tracks typing indicators with an 8-second expiry (`privateTypingTimeout`).
  - `navigationProvider` adds `home` and `peer` to `Selection`, with `openHome`, `openFriends`, and `openConversation`; exposes `homeShownProvider` and `currentPeerProvider`.
  - `MockPrivateWorld` in `mock_private.dart` simulates private state with 9 mock contacts covering friends, pending requests, spam, message requests, blocked contacts, dividers, and relay moves.
- **The Friends page and error dialogs (Task 18, `98d94e9`).** In `app/lib/features/home/friends_page.dart`, `friend_rows.dart`, `private_errors.dart`.
  - `FriendsPage`: 60 px header with title "Friends" and 5 tabs via `ChoiceChips`: **Online**, **All**, **Pending**, **Message requests**, **Blocked** (persisting selection under `ui.friendsTab`). Shows dedicated empty states and section count headers.
  - In `friend_rows.dart`: list rows (`FriendRow`, `IncomingRequestRow`, `OutgoingRequestRow`, `MessageRequestRow`, `BlockedRow`) with `ContactAvatar`, name, subtitle, and contextual action buttons. Pending tab includes collapsible **Spam** section with chevron toggle.
  - `showPrivateFailure`: displays dialogs for `friendRequestsClosed`, `messageRequestsClosed`, `undeliverable`, `privateMessagesUnavailable`, `notConnected`, `invalidArgument`, and `conflict`, or toast for general errors; `confirmBlock` and `confirmRemoveFriend` provide confirmation dialogs.
- **The conversation view (Task 19, `4dd46e7`).** In `app/lib/features/home/private_chat.dart`, `private_header.dart`, `private_message_list.dart`, `private_composer.dart`, `relay_divider.dart`, `move_card.dart`, `request_bar.dart`, `private_message_adapter.dart`.
  - `PrivateHeader`: 60 px header with contact avatar, name, mutual server or typing indicator subtitle, lock button opening dialog with formatted key fingerprint, and relay server chip button showing current relay with dropdown menu from `sharedServersProvider` to call `moveConversation`.
  - `PrivateMessageList`: renders message history with `RelayDivider` (a wavy line each side of the server's icon and name; the name opens the server when this device has it, `777adaf`), date dividers, text messages via `CompactMessage` and `MessageLine` adapted with `asChatMessage`, move cards, and undecryptable messages. `PrivateChat` calls `markPrivateRead` when the chat opens, and again when the window regains focus (`f2ace09`).
  - `MoveCard`: displays peer relay move notifications with a "Move too" button.
  - `RequestBar`: displayed for message requests with **Accept**, **Ignore**, and **Block** buttons.
  - `PrivateComposer`: text entry supporting multiline, edit mode, retry for failed messages, typing indicators, and disabled states (blocked, requests closed, peer unavailable).
- **The rail button, home view, and sidebar (Task 20, `4bfb9c2`).** In `app/lib/features/servers/server_rail.dart`, `app/lib/features/shell/desktop_shell.dart`, `app/lib/features/home/home_sidebar.dart`, `app/lib/features/home/home_main.dart`.
  - `ServerRail`: top item displays Home button (`id: 'private-home'`, `glyph: OcIcons.chat`, tooltip "Private messages", badge from `privateUnreadProvider`), selected when `homeShownProvider` is true; deselects servers when home is active.
  - `DesktopShell`: displays `HomeSidebar` and `HomeMain` when `homeShownProvider` is true, hides member panel toggle, and suppresses Alt+↑/↓ channel navigation.
  - `HomeSidebar`: 60 px `HeaderBar` ("Private messages"), nav rows for **Friends** and **Message requests** with badges, `SectionLabel('DIRECT MESSAGES')`, conversation rows sorted newest-first with avatar, name, unread badge, hover close button calling `hideConversation`, right-click menu (Mute/Unmute, Close conversation, Block), and `UserPanel` at bottom.
  - `HomeMain`: renders error box when `privateUnavailable`, `NoServersView` when no servers and no contacts exist, `PrivateChat` when `currentPeerProvider` is set, or `FriendsPage`. Displays fresh-start dialog on `privateStartedFresh`.
- **Profiles, member menu and Privacy settings (Task 21, `42fd39d`).** In `app/lib/features/members/member_profile.dart`, `member_actions.dart`, `app/lib/features/settings/user/privacy_page.dart`, `user_settings.dart`.
  - `MemberProfileDialog`: includes "Message" button (opens conversation via `openConversation`), 4-state friend button ("Add friend", "Request sent", "Accept request", "Friends"), and top-right more menu button with Block/Unblock. Hidden on own profile.
  - `member_actions.dart`: adds "Message", friend actions, and Block/Unblock to member context menu.
  - `PrivacyPage`: added under "You" in User Settings (`id: 'privacy'`, `icon: OcIcons.lock`), mixes in `SaveBarChanges` to edit "Friend requests" and "Message requests" switch rows with Save and Discard bar.
- **Notifications, window title badges, and links (Task 22, `9bef5a5`, test fix `fb552d7`).** In `app/lib/features/desktop/notification_policy.dart`, `notification_binding.dart`, `app/lib/features/shell/window_title.dart`, `app/lib/features/links/app_links.dart`, `app/lib/core/mock/mock_repository.dart`.
  - `notification_policy.dart`: `notifyPrivate` and `wantsPrivateAttention` evaluate notification eligibility based on desktop notification settings, DND presence, and whether the chat is currently open in the focused window; `typedef PresenceStatus = SelfPresence`.
  - `notification_binding.dart`: listens to `PrivateMessageAdded` for incoming text messages in accepted, unmuted, unblocked conversations to display desktop notifications and request window urgency (`window.setUrgent(true)`); listens to `FriendRequestArrived` to notify on non-spam requests.
  - `app_links.dart`: adds `PrivateAppLink` (parsing `opencord://private/<64-hex>`) and `FriendsAppLink` (parsing `opencord://friends`), formatted by `privateLink` and `friendsLink`; `openAppLink` navigates to conversation or friends.
  - `window_title.dart`: displays `($unread) $name — Opencord` or `($unread) Friends — Opencord` when `homeShownProvider` is true, reflecting `unreadTotalProvider`.
  - Mock fix `fb552d7`: clears mock `contacts` and `messages` and emits `PrivateStateChanged` when resetting state.
- **Reviewer fixes after E4 (`f2ace09`, `777adaf`).** Found by rendering the screens in both themes and at 760 px wide:
  - the home view paints the chat surface; the rail's Home entry lines up with server icons;
  - the Friends tab is kept in `friendsTabProvider`, so the sidebar's Message requests row opens its tab, and the tabs scroll sideways in a narrow window;
  - the composer uses the channel composer's frame and hint; the hover bar sits beside the bubble; message avatars have no presence dot;
  - the move card hides Move too once both sides use the same server, and only offers it for servers this device has joined;
  - a chat opened while the window was away is marked read on focus;
  - the profile's Mention button is an icon button.
- **Tests.**
  - 39 integration tests in `crates/opencord-core/tests/private.rs` and 132 core unit tests pass.
  - 1019 Flutter tests pass (1 skipped), including 62 new tests added in E4:
    - 21 unit tests on mock private world, mapping, and state providers in `app/test/unit/private/` (4 in `mock_private_test.dart`, 7 in `private_mapping_test.dart`, 10 in `private_state_test.dart`);
    - 8 widget tests on friends tabs, spam section, unblocking, and error dialogs in `app/test/widget/home/friends_page_test.dart`;
    - 11 widget tests on conversation ordering, dividers, edit/delete, retries, relay move, typing, and read tracking in `app/test/widget/home/private_chat_test.dart`;
    - 8 widget tests on rail home button, sidebar navigation, unread badges, closing conversations, and fresh start dialog in `app/test/widget/home/home_shell_test.dart`;
    - 6 widget tests on profile buttons, member menus, and privacy settings in `app/test/widget/members/profile_private_test.dart` (4 tests) and `app/test/widget/settings/privacy_page_test.dart` (2 tests);
    - 8 tests on private notification policy, binding events, window title unread prefixes, and deep links in `app/test/unit/desktop/private_notifications_test.dart` (4 tests) and `app/test/unit/links/private_link_test.dart` (4 tests).
  - E4 added no golden tests.
  - Workspace clippy (`opencord_core`, `opencord-server`), `app/tool/check_platforms.sh`, `dart format`, and `flutter analyze` pass with 0 errors and 0 warnings.


## D66: Private messages: security pass, documentation and manual verification (Phase 5 E5, 2026-10-24)

- **Why.** Milestone E5 of private messages (`docs/superpowers/plans/2026-10-22-private-messages.md`, Tasks 23–24, commits `304920f..7e62e23`). Hardens the private messaging implementation across all nine security items, documents the protocol and user/admin architecture, and specifies manual verification scenarios. Task 23 was done by Claude through claude-bridge, Task 24 by Gemini.
- **Security pass (Task 23, `304920f`).** In `crates/opencord-core/src/client.rs`, `src/private/actions.rs`, `tests/private.rs`.
  - Logs: `client::unexpected` (in `crates/opencord-core/src/client.rs`) put the server's whole response into the error text. Private code logs those errors in `actions.rs`. A server sending the wrong kind of response, such as pending events or claimed keys, would have had keys, ciphertext and names printed. It now names only the response's kind. `friend_request_send` in `actions.rs` had its own copy of this and now calls `unexpected`.
    - New test: `an_unexpected_response_names_only_its_kind`. Before the fix it failed with the name "Zebulon Quartz", the key and the body all in the message.
    - Every other log call in the server and core private code, and the app, logs only ids, counts, error kinds or messages with no keys, text or names.
  - Server limits: Every handler checks that private messages are enabled, device registration, membership, shape and rate checks in the specified order. Typing counts against the general request rate. Sizes stay under 1 MiB: a pending page stops at 786,432 bytes plus about 4 bytes per event; 10 devices and 20 bundles are a few KB; the largest send (20 × 32,768 bytes) is about 655 KB, under the gateway's 1 MiB limit.
  - Client checks: Every `FetchDevices` answer is verified, both when sending and before decrypting. Every claimed prekey is checked against the verified device's key. Slips are checked before they are stored.
  - Duplicates and replays: Replayed events and duplicate Olm messages are covered by existing tests, as are redelivery after crash, repeated send IDs, and lost answers.
  - At rest: test added and passing. `the_database_file_holds_no_plaintext` scans the database and its WAL for both people, while open and after closing. To show it reads real rows, it also requires a value the database keeps unsealed (the relay's server id) to be found. A contact created by a message alone has no name until the next Ready, which matches the plan. So the test names the contact "Zebulon Quartz" through a friend request. Claude added helper `owner_and_member_named`, which `owner_and_member_at` now calls.
  - Maps: Device cache, reset map, member index, server privacy cache, app typing map, and batched acknowledgements all clear entries according to their retention rules.
  - Blocks: Blocked senders and requesters receive undeliverable responses, and typing indicators never reveal a block.
  - vodozemac: Both session creations use `SessionConfig::version_1()`. Sealing at rest uses XChaCha20-Poly1305 with HMAC-SHA256 key derivation.
  - Licences: The check printed nothing outside the allowed list for vodozemac, chacha20poly1305 or hmac.
  - Formatting: `cargo fmt` and `dart format` formatted files in core and app.
- **Protocol and user documentation (Task 24, `7e62e23`).** In `docs/private-messages.md`, `docs/protocol.md`, `README.md`, `docs/plans/desktop-ui.md`.
  - `docs/private-messages.md`: Created user, architecture and administration guide covering Double Ratchet encryption via `vodozemac`, server visibility boundaries, relay server moves (`RelayMoved`, `RelayDivider`, `MoveCard`), offline retention (`undelivered_days`, `max_pending_per_device`, `device_expiry_days`, `MAX_DEVICES_PER_USER`, `private_pending`), 4-state friendships, message requests, spam threshold (`SPAM_AFTER_DECLINES`), blocks (`MAX_BLOCKED_IDS`, `UpdatePrivacy`, `UNDELIVERABLE`), privacy settings (`allow_friend_requests`, `allow_message_requests`), local database sealing at rest (`FlutterSecureStorage`, HMAC-SHA256, XChaCha20-Poly1305), server configuration `[private_messages]`, and step-by-step instructions for 7 manual test scenarios using isolated client profiles.
  - `docs/protocol.md`: Added 14 private messaging requests to the Requests table (`RegisterDevice`, `UploadKeys`, `UnregisterDevice`, `FetchDevices`, `ClaimKeys`, `FetchPendingEvents`, `AckPendingEvents`, `SendPrivateMessage`, `StartPrivateTyping`, `UpdatePrivacy`, `SendFriendRequest`, `AnswerFriendRequest`, `CancelFriendRequest`, `RemoveFriend`) with responses and permissions; added private rate limits (`FRIEND_REQUEST_RATE`, `PRIVATE_MESSAGE_RATE`); added `PendingEvent` and `PrivateTypingStart` to the Events table; added the 5 private error codes (`FRIEND_REQUESTS_CLOSED`, `MESSAGE_REQUESTS_CLOSED`, `UNDELIVERABLE`, `DEVICE_LIST_CHANGED`, `PRIVATE_MESSAGES_UNAVAILABLE`) to the Errors table; added the "Private messages" section detailing registration, pending queues, paging (`PENDING_PAGE_EVENTS`, `PENDING_PAGE_BYTES`), order of checks, permission slips (`slip_payload`), signing payload byte structures (`device_payload`, `prekey_payload`), and decrypted payload format (`PrivatePayload`, `PrivateText`, `PrivateEdit`, `PrivateDelete`, `RelayMoved`, `RequestAccepted`, `SessionReset`).
  - `README.md`: Added `### Private messages` under feature sections linking to `docs/private-messages.md`.
  - `docs/plans/desktop-ui.md`: Updated §4.1 top rail description to reflect that the Private messages button opens the home view while settings open from the user panel cog.
- **Tests.**
  - 2 tests added in E5:
    - 1 unit test: `an_unexpected_response_names_only_its_kind` in `crates/opencord-core/src/client.rs`;
    - 1 integration test: `the_database_file_holds_no_plaintext` in `crates/opencord-core/tests/private.rs`.
  - All existing test suites pass:
    - 40 integration tests in `crates/opencord-core/tests/private.rs`;
    - 44 server private tests;
    - 1025 Flutter tests in `app/test` (1 skipped).
  - Workspace clippy (`opencord_core`, `opencord-server`), `app/tool/check_platforms.sh`, `dart format`, and `flutter analyze` pass with 0 errors and 0 warnings.




## D67: Uploaded songs the server plays itself (2026-10-24)

- **Why.** The owner wanted members to play songs from their own computers, on every server, including one without Lavalink: drop files on the music player, upload them once per server (known files by their hash play at once), with progress and cancel. Design: `docs/superpowers/specs/2026-10-24-music-uploads-design.md`. Built by Claude in this session, not through a Gemini plan, at the owner's request. Commits `ed03c4b` (server, protocol, voice), `db761b0` (core), `1b737f2` (app).
- **The server plays them, not Lavalink.** The owner chose this so music works without Lavalink. A built-in player (`crates/opencord-server/src/music/local/`) decodes with symphonia on a thread of its own, resamples to 48 kHz stereo with rubato, encodes 20 ms Opus at 128 kbps and paces the frames into the voice node's music input; an external node gets them as `MusicFrame` over its control channel. The node's music stream doesn't care where frames come from.
- **A song is a track.** Uploaded songs are `Track`s with the source `upload` and the song id as identifier, so the queue, history, saved sessions, "Add again" and search results carry them unchanged; only `start_current` picks the engine. Lavalink's own `local` source name was left alone: it means files on Lavalink's machine and stays an unsafe source.
- **One copy, many owners.** Songs are kept by SHA-256 (`music_local_songs`), owned by everyone who uploaded or dropped the same file (`music_local_song_owners`). The client hashes before uploading and asks `MusicFindLocal`; the server hashes again at finish, so the client's hash is never trusted for storage, and a unique index settles two uploads of the same file finishing at once. Knowing a hash is enough to own a song; that only reveals a song the claimant has, or could have found with Access all uploaded songs.
- **The file is the upload's attachment row**, kept in a new state `music` with kind `music`: it stays encrypted, counts towards storage, moves between backends, and the clean-up of unsent uploads never sees it. The migration rebuilds `attachments` for the new checks and turns the channel cascade into a trigger that spares songs, so a song outlives the voice channel it was dropped in.
- **Music without a node.** `configured` no longer needs a Lavalink node; `has_nodes` tells clients whether Lavalink search exists. With no node, search finds uploaded songs and links answer `MUSIC_NODE_UNAVAILABLE`.
- **Permissions.** Access all uploaded songs (bit 32, per channel like the other music bits, off by default) widens search to every song. Removing: owners their own (dropping their ownership; the file goes with the last owner), administrators anyone's. The owner asked that Access all uploaded songs never allow removing others' songs.
- **Left out, the reviewer's calls.** Covers inside files aren't kept (artwork comes from the proxy, which fetches URLs; a picture store for songs is follow-up work). Ogg files with Opus inside are refused: symphonia has no Opus decoder. Owners remove songs from search results only; queue items offer it to administrators only, since snapshots are the same for everyone and can't say who owns what. No "choose file" button.
- **`/play` (added after, at the owner's request).** Its suggestions come from the same search as the panel: Lavalink's first, then up to 5 uploaded songs marked "· Local". Typed words play the first result, Lavalink's when there are any, except that an uploaded song titled exactly as typed (ignoring case) wins, so `/play My Song` plays the member's own upload. Command replies (`/play`, `/queue`, `/nowplaying`) mark uploaded songs "(Local)". Tests: `play_finds_uploaded_songs_without_lavalink_and_says_they_are_local`, `play_takes_an_uploaded_song_titled_as_asked_over_lavalink`.
- **Checks.** Server: `tests/music_uploads.rs` (6, real decoding and playback with no node), decoder unit tests, `a_song_outlives_the_channel_it_was_uploaded_in`; voice: `frames_the_main_server_sends_as_commands_are_heard_too` and the control round trip; core: `a_song_dropped_twice_is_uploaded_once`, `a_file_that_is_not_a_song_fails_with_the_servers_reason`; app: `music_uploads_test.dart` (7). One existing test changed on purpose: `music_needs_a_node_the_channel_and_the_permissions` became `music_needs_the_channel_and_the_permissions_and_links_need_a_node`. Owed by hand: an MP3 and a FLAC heard by two listeners on a server without Lavalink, and a song on an external voice node.

## D68: Debug builds play audio at normal priority (2026-10-24)

- **What happened.** The owner's debug app vanished seconds after joining voice: after dropping a song while the debug server decoded it, and later on a plain join. No core dump, exit status 137. `/proc` showed the process's `RLIMIT_RTTIME` at 200 ms soft and 200 ms hard. The engine asks for 100 ms soft, but PipeWire's client library raises the soft limit to RTKit's 200 ms maximum once a device opens. So a real-time thread that runs 200 ms without sleeping gets SIGKILL, with no SIGXCPU first. Sampled on the owner's laptop, the debug engine used about 80 % of a core at real-time priority, about 14 ms a pass against the 5 ms it has, so one slow pass under load reached the limit.
- **Decision.** In a debug build, `Engine::run` doesn't ask for real-time priority (`real_time_priority` in `crates/opencord-media/src/audio/engine.rs`). A debug build can't keep real-time pace anyway; at normal priority it falls behind instead of being killed. Release builds keep real-time priority.
- **Not changed.** A release build that stalls for 200 ms is still killed the same way. A safety net would put the soft limit back below the hard one after devices open and demote the thread on SIGXCPU. That is follow-up work, not needed while release passes stay far under budget.
- **Checks.** By hand on the owner's machine: before the change, three of four voice joins killed the debug app within about 10 s. After it, the app stayed up past 60 s in voice with the audio thread at `SCHED_OTHER`. No automated test: the kill depends on the host's RTKit and PipeWire.

## D69: Tunnels and reverse proxies use the main port (2026-10-25)

- **Why.** The owner asked for one TCP port instead of two. Since Phase 3 (§9.2–9.3), tunnels and reverse proxies forwarded plain HTTP to a separate local listener, port 7719 bound to loopback, because the main port spoke only TLS.
- **How.** The main port's acceptor (`crates/opencord-server/src/network/main_port.rs`) peeks at the first byte of each connection. `0x16`, a TLS handshake, goes to TLS as before, still noting certificate refusals. Anything else is plain HTTP, taken from loopback, the trusted proxies and the new `plain_http_from` ranges in `opencord.toml` (`OPENCORD_PLAIN_HTTP_FROM`). Those connections are marked `Via::Proxy`, which the voice gateway reads as the local listener's marker before it. Plain HTTP from anyone else gets a 400 saying the port speaks HTTPS, then the connection closes. A connection that sends nothing for 10 s is dropped.
- **The guard moved.** The operating system used to keep plain HTTP on this machine by binding 7719 to loopback. Now the address check in the acceptor does. Taking plain HTTP from an address only spares that connection TLS on its last hop; `X-Forwarded-For` is still believed only from trusted proxies.
- **Docker.** The image sets `OPENCORD_PLAIN_HTTP_FROM` to the private ranges in place of `OPENCORD_LOCAL_LISTENER_BIND=0.0.0.0`, so a proxy in another container works without setup, as 7719 did. Through Docker's published ports, people from the internet may arrive from the bridge's private address too; they can then send plain HTTP, which exposes only their own connection.
- **Removed.** The local listener, its port setting (the app's Advanced row, `NetworkSettings.local_listener_port` in the core) and its row in the ports list. The protocol fields stay, marked deprecated: the server sends 0 and ignores changes. `local_listener_bind` in an older `opencord.toml` is read and ignored, with a warning, so the file still loads. Tunnels Opencord runs now point cloudflared at the main port.
- **Breaks.** A reverse proxy or a Cloudflare tunnel the owner set up by hand against 7719 must be pointed at 7710 (docs/domains.md says so).
- **Checks.** Server: `the_main_port_takes_plain_http_from_this_machine_only` (plain from loopback works, TLS on the same port works, plain from the machine's LAN address gets the 400, no second port listed), `plain_http_comes_from_the_ranges_the_config_names`, `a_proxy_domain_is_served_plain_on_the_main_port`, the unit tests in `main_port.rs` and two config tests; the tunnel and voice-through-a-proxy tests now go through the main port. Core: the domain tests' TLS proxy forwards to the main port.

## D70: Lavalink through a proxy sends audio to the public address (2026-10-25)

- **What happened.** The owner's server behind Traefik on Dokploy (`opencord2.mamad.xyz`) could not get audio from Lavalink, while the same setup through a Cloudflare tunnel worked. Lavalink's WebSocket reached the bridge fine, but the bridge's Ready named the wrong audio address. Through a tunnel, cloudflared sits on the server's machine and its `X-Forwarded-For` is believed, so the bridge saw Lavalink's real, public address and named the server's public IP. Through Traefik in another container, it saw only Traefik's private address, decided Lavalink was on the local network, and named Opencord's own Docker address, which a Lavalink outside that network cannot reach.
- **Decision.** The bridge gets the rule apps' voice already follows: a Lavalink that came through a tunnel or a reverse proxy is told the server's public address, when known. `reached_through_proxy` (`network/proxy.rs`) now decides it for both: plain HTTP on the main port (D69), a trusted peer that forwards for someone, or a name a proxy answers for. The music route calls `MusicBridge::serve_proxied` for those.
- **Trade-off.** As with voice, a Lavalink on the server's own network that connects through a proxy now needs UDP 7712 reachable on the public address, which a router without hairpin NAT may not allow. Connecting it directly instead (the Docker network alias in docs/music.md) keeps its audio local.
- **Checks.** `lavalink_through_a_proxy_is_told_the_public_address` (server: plain HTTP on the main port gets the public address, TLS from the same machine still gets loopback; it failed with `127.0.0.1` before the change) and the bridge's `lavalink_through_a_proxy_sends_audio_to_the_public_address`.

## D71: A launcher installs and updates the desktop app (2026-10-25)

- **Why.** The owner asked for an updater like Discord's: the user picks a track in settings, and before the app starts it fetches the newest GitHub release of that track. The owner also asked for a real installer instead of running an extracted executable, which tells Opencord the track it was downloaded from. They left the design to the implementer.
- **Decision.** A separate Rust launcher (`crates/opencord-launcher`, docs/updater.md) is what users start. It shows an "Opencord" splash, updates, then starts the app. Versions sit side by side in a per-user folder (`app-<version>/`), unpacked whole and renamed, so a failed or interrupted update never breaks the installed app; the newest two are kept. It follows Discord's Squirrel setup and the update rules docs/releasing.md already set out, reading the `release.json` CI already publishes.
- **Why not elsewhere.**
  - **In the Flutter app:** it would have to replace itself while running, which Windows forbids, and every update would need a restart helper anyway.
  - **Inno Setup, MSIX, .deb or AppImage:** each is a different updater per system, and a package manager owns its files, so a self-updating app fights it.
  - **One launcher in Rust:** the same code and the same splash on all three systems, which is what the owner asked for.
- **Installers.**
  - **Windows and Linux:** the launcher binary is itself the installer. Run from outside the install folder, it installs itself for the current user (shortcuts, links, an uninstall entry) and carries on as the launcher.
  - **macOS:** gets a disk image with the launcher as `Opencord.app`.
  - **The track:** built into each release's launcher from its branch (`OPENCORD_TRACK`). Installing sets it in `update.json`; on macOS, a disk image from another track sets its own on first start.
- **Calls made without the owner.**
  - **Track switches (the owner's call, added the next morning):** choosing a track asks to restart, and the launcher then installs that track's newest build even when it's older. Plain updates never go backwards. So the private-message store now opens a database a newer build migrated (`set_ignore_missing`), where it used to move it aside and lose the history (`a_database_a_newer_build_migrated_still_opens`).
  - **Links skip the check** when a version is installed.
  - **Offline:** after 10 s, the installed version starts.
  - **Track setting:** lives in Settings → About.
  - **Signing:** `release.json` is signed with Ed25519 once the owner adds the key (until then, HTTPS only).
  - **Self-update:** the launcher updates itself on Windows and Linux, not on macOS.
- **macOS sandbox.** The app gained two temporary-exception entitlements so it can write the track and a LaunchAgent. Restart goes through `open`, so the launcher doesn't inherit the sandbox.
- **Checks.**
  - **Launcher:** 42 tests: tracks, `release.json` checks, picking releases, signatures, unpacking, the update itself with bad hashes, long downloads, missing apps and offline, the layout, self-replacement, the splash drawing and arguments. It type-checks and lints for Windows and macOS from Linux.
  - **App:** `installation_test.dart` (6) and two About page tests.
  - **By hand on Linux,** against the real GitHub releases under Xvfb:
    - The installer installed itself, set canary, downloaded and checked `v0.0.1-canary.2` (52 MB), and started it; the splash drew as designed.
    - A second launch was up to date in 0.2 s.
    - Stable with no stable release yet started the installed canary.
    - A link started the app at once.
    - Uninstalling removed the folder and the desktop file.
  - **Owed by hand:** the Windows installer and uninstaller, taskbar pinning, and the macOS disk image, sandbox exceptions and LaunchAgent. None of these could run here.

## D72: Sharing a screen's sound on Windows no longer crashes the app (2026-10-26)

Users reported that sharing a screen with its sound on Windows closed the app at once; the reports came from people with VoiceMeeter installed.

- **Cause.** Process loopback is activated with its parameters in a `PROPVARIANT` blob pointing at a struct on the stack. In the `windows` crate (0.62) `PROPVARIANT` implements `Drop` as `PropVariantClear`, which frees a blob's data with `CoTaskMemFree`. Every activation therefore freed a stack address when `Client::open` returned, corrupting the heap and ending the process. It happened on any machine that could share sound; VoiceMeeter was not the cause. It went unseen because the live path had never run (D35: the Windows PC was build 19045, below the old floor).
- **Fix.** The blob is `ManuallyDrop`. A unit test opens a client twice, then uses the heap; it runs on CI's Windows runner, which has process loopback.
- **Floor.** Sound sharing is offered from Windows 10 2004 (build 19041), not 20348. Microsoft documents 20348, but process loopback works from 19041, where OBS and GStreamer turn it on. Below it the switch reads "Sharing sound needs Windows 10 version 2004 or newer". Since the app needs 21H2, every supported Windows can now share sound.
- **Owed by hand:** sharing a screen's sound on Windows 10 22H2 and on Windows 11 with VoiceMeeter (`share_audio_windows.rs`).

## D73: Screen sharing falls back to GDI on Windows (2026-10-26)

Some Windows 10 machines could not share their screen at all. Opencord captured only through Windows.Graphics.Capture, which needs 1903 and which some installs refuse even when it is there: N editions, stripped-down builds, and machines whose session opens but sends no frame.

- **What LiveKit does.** LiveKit's Flutter SDK uses libwebrtc's capturers, which use the capture API only where it is reliable (screens from Windows 10 20H1, windows from Windows 11). Elsewhere they use GDI, or DXGI duplication for screens, which works on every Windows.
- **Now.** The capture API is still tried first. When it isn't there, refuses to open, or a screen's session sends no frame within 3 s, the share carries on with GDI (`windows_gdi_capture.rs`).
  - **A screen** is copied from the desktop with `BitBlt` (`SRCCOPY | CAPTUREBLT`, as WebRTC does), with the cursor drawn on.
  - **A window** draws itself with `PrintWindow(PW_RENDERFULLCONTENT)`, falling back to `BitBlt` from its DC. Nothing is sent while it is minimised; the sender keeps the last picture going.
  - `support()` is now true on every Windows.
- **Not done.** DXGI duplication, which costs less than GDI for screens, is left until a measurement shows GDI is too slow where it is used.
- **Checks.** Unit tests cover a screen copied at its own size in packed rows, a missing window having no size, and a screen shared end to end through `start` with the capture API turned off. They run on CI's Windows runner. Sharing on a Windows 10 install without the capture API is owed by hand.

## D74: No yellow border around a Windows share where Windows allows it (2026-10-26)

Windows.Graphics.Capture draws a yellow border around whatever is being captured, and the owner asked for it to go.

- **Windows 11** (and Server 2022): the session is told `IsBorderRequired = false`. First the app asks `GraphicsCaptureAccess::RequestAccessAsync(Borderless)` once per run. The wait is capped at 2 s, so a share never hangs on it. Microsoft documents the request as prompting a packaged app; an unpackaged app like Opencord is expected to be answered without one. Either way, the share goes ahead.
- **Windows 10** has neither the request nor the switch, so the border stays there for captures through the API. Removing it there would mean capturing screens another way (DXGI duplication), which is left open.
- **Owed by hand:** a screen and a window shared on Windows 11 show no border, and Windows doesn't prompt.

## D75: The phone apps' foundations (2026-10-26)

The owner asked for Android and iOS apps in React Native, with native components, on the Rust client core with only slight changes, laid out like WhatsApp and Telegram. Design: `docs/superpowers/specs/2026-10-26-mobile-client-design.md`; plan: `docs/superpowers/plans/2026-10-26-mobile-client.md`. This is its milestone R0, Tasks 1–5, by Claude.

- **A facade crate.** `crates/opencord-mobile` wraps `opencord_core::client::Client`, the client the Flutter API wraps, with UniFFI 0.31.2 for uniffi-bindgen-react-native 0.31.0-6. `opencord-core` itself is unchanged.
  - Ids cross as decimal strings (an `i64` would be a `bigint`), times and sizes as `f64`, permissions as `ChannelAccess` flags (`ADMINISTRATOR` sets them all).
  - Errors are `MobileError`, one variant per `CoreError` variant; a server's `ErrorCode` crosses as its snake-case name.
  - Event and error conversions have no catch-all arm, so a new core event fails to compile until it is mapped or listed as dropped.
- **Events are pulled.** A callback from a Rust thread would block it until JavaScript returns, so the app loops on `nextEvents(generation, 256)`. `eventsAttach` starts a new generation and wakes any call waiting under an older one with `[]`, so a JavaScript reload takes the stream over instead of waiting behind a call from a context that is gone. The wake-up is registered before the generation is read, so none is lost.
- **Attachments as files.** `attachment_file` caches each one at `<cache>/attachments/<16 hex of the server key's SHA-256>/<id>.<o|t>`, fetched into a unique `.part` file and renamed into place. The files are plain; the phone's app sandbox and disk encryption guard them.
- **The build.**
  - `mobile/` is Expo SDK 58 (React Native 0.88, React 19.3, Expo Router, Gesture Handler 3.3, Reanimated 4.7) on Yarn 1 workspaces.
  - `@opencord/core-native` is the turbo-module ubrn generates. The bindings and its glue are committed; the glue names the ABIs, so `scripts/build-core.sh` always makes it from `ubrn.config.yaml`'s targets (`arm64-v8a`, `x86_64`).
  - **Android 8.0 (API 26) and up:** cpal's AAudio back end needs API 26, and linking at 24 fails on `-laaudio`.
  - **A shared library on Android:** the Rust static library couldn't carry `libandroid` and AAudio to the turbo-module's CMake link, so ubrn's `useSharedLibrary` builds the facade's `cdylib`, which links them itself.
  - **Autolinking** only sees packages the app lists, so the app depends on `@opencord/core-native`.
  - CI gains Phone (Android), a release APK, with the bindings, types, lint, tests and licences checked, and Phone (iOS), a simulator build. Neither releases anything yet.
- **The app's core layer.** `CoreApi` mirrors the facade; `NativeCore` is the bindings as they are; `FakeCore` is a fixed world (Night Owls connected, Rust Club reconnecting, Weekend Raid refused) that answers as the core does. Jest maps `@opencord/core-native` to the generated bindings without their native installer, so their classes and enums work in tests. Boot opens the core, then loads the identity from the keychain (`opencord.identity`) and the name from the core's settings.
- **The store** (Zustand) applies events purely. A Ready seeds unread counts as the desktop's `_recentActivity` does: the 50 newest messages of each readable channel, 4 fetches at once, 10 s each. The server's other events wait until it ends, then apply in order; a newer Ready discards the older result. A message the seeding already had isn't counted again. Read positions (`mobile.read.<server>`) only move forward and are written at most every 2 s.
- **Calls made on the way.** Display names are 1–32 characters, as the core checks them (the design first said 2–32). Expo's own dependency tree brings a few permissive licences outside the plan's list (BlueOak, Unlicense, Python-2.0, CC-BY data, MPL-2.0 lightningcss); `scripts/licenses.js` allows those packages by name.
- **Tests.**
  - The facade: ids, conversions, errors, the event pump (batches, dropped kinds, takeover, stale generations, media and server events) and the cache. Against a real server: Ready and messages with string ids, the trust step, and send, fetch, edit, delete, cached files and music through the exported calls.
  - The app: 78 Jest tests over the event loop, boot, error sentences, FakeCore, the reducer, unread seeding, the selectors, preview text, the name catch-up and the prefs.
  - By hand: the app starts on the `Pixel_7` emulator and shows the core's version from Rust.

## D76: The phone app's shell and servers (2026-10-27)

Milestone R1 of `docs/superpowers/plans/2026-10-26-mobile-client.md` gives the phone app its design system, navigation, onboarding, the Servers tab, adding a server, and the You tab. Commits: `e8bc9b7` (design system) and `1347aee` (navigation, boot and onboarding), both written by Claude; `921b2c1` (server list), `7108a0a` (adding a server and invite links) and `3936d24` (the You tab), written by Gemini.

- **The design system** (`mobile/src/ui/`).
  - The tokens equal the desktop's `OcColors` in both themes; `tokens.test.ts` compares them value for value, and `noColorLiterals.test.ts` rejects a color literal anywhere else. Only `voice` and `recording` carry a hue.
  - The primitives (`Text`, `Icon`, `Avatar`, `ServerIcon`, `Badge`, `Row`, `Button`, `IconButton`, `PaneHeader`, `EmptyState`, `Banner`, `ToastHost`, `ProgressBar`, `SearchField`, `Divider`) are React Native views drawn with the tokens. A badge zooms in over 120 ms.
  - The controls are the platforms' own through `@expo/ui`: SwiftUI `Slider`, `Toggle` and a segmented `Picker` on iOS; Compose `Slider`, `Switch` and `SingleChoiceSegmentedButtonRow` on Android. The Android slider draws its stops only up to 10 and rounds finer steps itself. Menus are `@react-native-menu/menu`'s `MenuView`.
- **Boot and navigation.** `BootGate` starts the core and loads the identity from SecureStore (`opencord.identity`). A failed start shows its sentence and **Try again**. `_layout.tsx` guards the routes with `Stack.Protected`: without an identity only `/welcome` is reachable (**Create an identity**, **Import a backup**), with one the native tabs (`NativeTabs`: Servers and You), the server screen and the Add server sheet. `startApp()` starts the event loop, follows `AppState`, and retries every server that isn't connected when the app comes back.
- **The Servers tab.**
  - A `FlashList` of rows, latest activity first, with hairlines after the icon.
  - Each row shows the server's icon, its name, the time of its last message (`formatTime`: the time today, "Yesterday", a weekday within six days, else the date), and a second line: the last message as `#channel · Name: text`, else "No messages yet", or the connection's state (`connectionText`: "Connecting…", "Reconnecting…", or the failure's sentence in red). The unread or "@" mentions badge and the voice glyph sit at the end of that line.
  - Swiping right marks the server read, and swiping left offers Leave, which asks "Leave <name>? You can come back with an invite." first. A long press opens Mark as read, Retry now (only while not connected), Copy address and Leave server. Pulling down retries the servers that aren't connected. With no servers, the screen offers **Add a server**. The header has the search bar and the **+** button.
- **Add a server** (`/add-server`, a form sheet at 0.6 of the height).
  - The field takes an invite link or `host:port`, with **Paste**. **I own this server** opens the claim token field, and the token is sent only when it is filled in. Errors show under the field.
  - An unknown certificate replaces the form with the trust step: "Trust this server?", its SHA-256 fingerprint in groups of four, **Trust and add** and **Cancel**. Nothing is trusted until **Trust and add**.
  - `opencord://` and `opencords://` are registered as the app's schemes too, and `+native-intent.tsx` turns such a link into `/add-server?link=…` (`inviteRoute`).
- **The You tab.** An inset grouped list: the avatar, name and fingerprint (a tap copies it); the display name on its own screen (`/you/name`, 1–32 characters, sent to every connected server); **Back up your identity**, which writes `opencord-identity.txt` to the cache and opens the share sheet; the theme (System, Light, Dark); the music volume (0–200 % in 5 % steps), **Mute music** and **Lower music while people talk** (`MusicListeningRows`, which the music player reuses); and the app's and the core's versions.
- **Review** (`8a84df2`). The screens showed what the tests didn't:
  - every row's swipe actions showed through it;
  - on Android a long press opened the server instead of the menu (`Menu` now has an `open()` handle the row's long press calls);
  - the You tab's cards vanished in light mode;
  - the fingerprint wasn't monospaced;
  - the name screen's **Save** sat under the keyboard.

  The code had more:
  - invite links never reached the app: their schemes weren't registered;
  - an error from **Trust and add** was never shown;
  - errors were dropped in leave, retry, copy, the clipboard read, the backup and the core version;
  - React Native's `Pressable` was used inside Gesture Handler rows;
  - a `query` prop existed only for a test;
  - times froze at mount, and a time slightly ahead of the phone's clock showed as a date;
  - volume moved in 1 % steps;
  - the name field took 64 characters.
- **Tests.** 132 Jest tests in 20 suites: tokens and color literals, components, boot and onboarding, `formatTime`, `connectionText`, the server list, invite links, adding a server and the trust step, and the You tab.

## D77: Channels and chat on the phone (2026-10-28)

Milestone R2 of `docs/superpowers/plans/2026-10-26-mobile-client.md` gives the phone app the inside of a server: the panes, the channel list, the chat, attachments and the image viewer, the composer and message actions. Commits: `1db7d28` (the server screen and its panes), written by Claude; `2c32bb9` (the channel list), `b2d8823` (messages and markdown), `28b9014` (attachments and the viewer) and `bf6cfe8` (the composer and message actions), written by Gemini; the review's fixes in `6a3b3e9`.

- **The server screen** (`features/server/`). `ServerScreen` picks `PhonePanes` below 768 pt and `TabletPanes` from there.
  - **On a phone:** the channel list starts at the full width. Choosing a channel slides the list out and the chat in. After that the list is a sidebar `min(86 % of the width, 360 pt)` wide, opened by a swipe from the left half or the header's sidebar button, over the content under `scrim` at 40 %. A custom pan gesture drives it rather than `ReanimatedDrawerLayout`, which can't start open at the full width and widen again.
  - **Back** closes the sidebar, then returns from a channel to the list, then leaves the server.
  - **On a tablet:** the list is a fixed 320 pt sidebar beside the content.
- **The channel list.**
  - Categories are uppercase captions. Unread channels have a 4 × 8 pt pill and a semibold name, mentions a count badge, and the open channel the `selected` background.
  - Voice channels show their count (with "/limit"), their people (22 pt avatars with the speaking ring, mute and deafen glyphs) and what plays (`NowPlayingRow`).
  - The header's menu has Mark all as read, Copy address and Leave server.
- **The chat** (`features/chat/`).
  - **Bubbles:** a `FlashList` of bubbles, grouped by author within five minutes. Others' are on the left in `bubbleIn`, with the avatar beside the group's last bubble and the name on its first; the user's own are on the right in `bubbleOut`. Corners are 18 pt, 6 pt on the author's side where a bubble joins its group.
  - **Width:** a bubble is at most 78 % of the pane, which the list measures, and at most 480 pt on a tablet.
  - **The time** sits at the end of the last line: the text keeps room for it in the bubble's colour, and the time is drawn over that room. It takes a line of its own only when the last line is full, after code, or under attachments. Pending sends show a clock, and failed ones a red outline with "Not sent. Tap to retry".
  - **Day pills, the divider and the jump button:** day pills read "Today", "Yesterday" or the date, and a hairline divider reads "New messages". The jump-to-latest button appears when the list is scrolled up more than a screen, with the count of new messages.
  - **Markdown:** `MarkdownText` renders the desktop's subset (`markdown.ts`, a port of `markdown.dart`): paragraphs, quotes, fenced code in JetBrains Mono on `mentionBg`, bold (semibold, as on desktop), italic, strike, inline code, links, `<@user>` mentions and `<#channel>` links. Bubble text isn't selectable: a long press opens the message's menu, whose Copy text copies.
  - **Keyboard:** the list scrolls in keyboard-controller's `KeyboardChatScrollView` and the composer rides a `KeyboardStickyView`. Both move by the keyboard's height less the bottom inset, so the newest message stays above the composer. The list opens on its newest message and keeps to its end until the user drags.
- **Attachments and the viewer.**
  - **Pictures:** pictures fit within 260 × 320 pt and the bubble's room, sized before they load on a `surface` placeholder.
  - **Other files:** a row with the kind's icon in a circle, the name, the size and the kind; a tap downloads the file and opens the share sheet.
  - **The viewer** (`/viewer`) is black, with pinch and double-tap zoom, pan, swipe down to close, and share and close buttons that fade with a tap.
- **The composer.**
  - **The bar:** a `sidebar` bar with a hairline, the + menu (Photo library, Files) and a 40 pt `hover` field in Inter that grows to six lines. The send button appears only when there is text or a file; above 4,000 characters it is off, and from 3,900 a counter shows what's left.
  - **Files and typing:** picked files are chips with remove buttons. Typing is sent at most every 8 s.
  - **Message actions:** a long press opens Copy text, Edit and Delete ("Delete message?" "This cannot be undone."). Editing shows the "Editing message" bar, and its keyboard comes up on the text.
  - **Tests and the fake core:** `FakeCore` refuses a message whose text is exactly "fail", so the failed state can be seen on a device.
- **Review** (`6a3b3e9`). The screens, measured on the Pixel 7, showed:
  - **Wrapping:** bubbles broke mid-word and cropped pictures, because the markdown block was 100 % wide inside a bubble sized by its content.
  - **The time:** it took a line of its own under every message.
  - **The keyboard:** it covered the newest messages, and the composer had no bar, touched the navigation bar and used the system font.
  - **Long press:** pressing on text started a selection instead of opening the menu.
  - **Small parts:** day pills and the typing line were in capitals, the divider was a red "NEW", the jump button had a shadow, code blocks were nearly invisible, and the voice member's ring was drawn twice and square.
  - **Code:** `fontWeight` was set on Inter, React Native's `Pressable` was used in Gesture Handler panes, errors were dropped (attach, send, share), and a failed load left the chat silently empty.
- **Tests.** 198 Jest tests in 33 suites. Among them:
  - the panes, the channel list and the chat's items;
  - the markdown port against the desktop's cases;
  - the message list, attachments and `fitSize`, and the viewer;
  - the composer, including the send button showing only with something to send;
  - sending, retrying and editing;
  - the bubble corners and the time's room at the end of the text.

## D78: Sheets, menus and questions drawn in the app's style (2026-10-29)

The owner tried the phone app on its first real server and found the overlays the worst of it: the Add server sheet opened with half of it blank, and in dark mode the menus and questions came up in Android's own colours. Each was measured on the Pixel 7 in both themes, against the real server, and redrawn.

- **The Add server sheet** (`features/servers/AddServerForm.tsx`).
  - **Size:** it was fixed at 60 % of the screen, with the form at its top. It now fits its content (`sheetAllowedDetents: 'fitToContents'`), so each step is as tall as what it shows and the sheet rides above the keyboard.
  - **Colour:** it was `chat`, the colour of the screen behind it, so nothing marked where it started. It is now `elevated` (design §9.1: sheets and toasts), with 20 pt corners.
  - **`SheetHeader`:** the title, a line under it and a close button, plus a grabber on Android, which has none of its own (iOS shows its native one).
  - **Fields:** 52 pt wells in `chat`, outlined in `border`, `textMuted` while they have focus and `recording` with an error. Paste is a pill in the field while it's empty, and a clear button replaces it once there's text. The error shows under the field with a warning glyph, and editing the address clears it.
  - **"I own this server":** a disclosure row in a lightly tinted panel. The claim token field opens inside it.
- **The trust step** (`TrustStep.tsx`): a lock badge, "Trust this server?" with the address under it, and the SHA-256 fingerprint as four lines of four groups in JetBrains Mono, to read out and compare. Cancel is a plain text button under Trust and add.
- **Menus on Android** (`ui/Menu.android.tsx`). `@react-native-menu/menu`'s PopupMenu can't take the app's colours, font or icons: it was a square grey box in the system font, without icons, with a pure red Delete. Android now draws the app's own menu, a deliberate change to the spec's "native menu" there. iOS keeps `UIMenu`, which already looks as iOS should (`Menu.ios.tsx`).
  - **The card:** 232 pt wide, `elevated`, 14 pt corners, 48 pt rows with a 20 pt icon and Inter text, destructive rows in `recording`, over `scrim` at half strength. It grows in from the corner nearest what was pressed in 160 ms.
  - **Placement** (`menuPlacement.ts`): below what was pressed, or above it when there's no room, on its side. The user's own bubble's menu lines up with its right edge and others' with their left; a full-width row's starts at the rows' 16 pt inset. It stays 8 pt inside the screen and the system bars.
  - **Opening:** a long press (with the long-press haptic) or a tap opens it. A picture or file card in a bubble passes its long press on through `useMenuOpener`, and Gesture Handler rows and buttons call the ref's `open()`, since they take the touch first.
- **Questions** (`ui/confirm*.ts`, `ui/DialogHost.android.tsx`). `Alert.alert` on Android is the old dialog: a square grey box with teal capital buttons. `confirm()` asks instead: on iOS it is still `Alert.alert`, and on Android `DialogHost` draws a card in `elevated` with 20 pt corners in the middle of the scrim: the title, the message, and Cancel beside the confirming button (`danger` when destructive). Back and a tap outside cancel. Leaving a server and deleting a message ask through it.
- **Smaller fixes.**
  - **Disabled buttons:** a disabled `Button` is `selected` with `textMuted` text, instead of its own colour at 45 %, which made a disabled primary a muddy grey.
  - **`plain` buttons:** the new `plain` variant is text alone.
  - **The tab bar:** its selected pill was Material's blue-grey (#374955). It is now `selected`, and the ripple `hover`.
  - **Leave server's icon:** it was the voice hang-up handset; it is now `leaveServer` (`logout`, `rectangle.portrait.and.arrow.right`).
- **Not changed.**
  - **The navigation bar:** Android draws a contrast scrim behind the three-button navigation bar (#1A1D21 under a `#1F1F23` sheet). Expo 58's config doesn't expose `enforceNavigationBarContrast`; turning it off needs a config plugin and a rebuild.
  - **A trusted certificate that changed:** after a server's certificate changes, the app says so and refuses, with no way to trust the new one from the sheet. Trust is kept per address.
- **Tests.** 205 Jest tests in 35 suites, among them:
  - the menu's placement (a header button, own and others' bubbles, a full-width row, a bubble taller than the screen's room);
  - the Android dialog (Cancel doesn't act, confirming acts once and closes);
  - the fingerprint's four lines;
  - editing the address clearing its error.

## D79: Voice on the phone (2026-10-29)

Milestone R3 of `docs/superpowers/plans/2026-10-26-mobile-client.md` (spec §8.6, §11). Commits:
- `d7dca91` and `bdf5ea3`: the foreground service, permissions, the audio session and two Android core fixes, by Claude;
- `530bec7`: the voice pane, a person's sheet and the connected bar, by Gemini;
- the review below.

- **Voice that keeps going** (`modules/voice-service`, `state/actions/voice.ts`).
  - **The service:** an Android foreground service of type `microphone|mediaPlayback`, declared in the module's own `AndroidManifest.xml`. Its notification reads "In voice: Lounge · Night Owls" and opens the app. It starts before the core joins, while the app is in the foreground, as Android 14 requires. It stops whenever this device's voice ends, however it ended. iOS's module does nothing: background audio there is the audio session's.
  - **Permissions:** the first Join asks for the microphone through `expo-audio`, and asks again whenever it isn't granted, since Expo's `canAskAgain` stays stale after a revoke. Refused, it says "Opencord needs the microphone for voice. You can allow it in Settings." with Open Settings. `expo-image-picker`'s `microphonePermission: false` had removed `RECORD_AUDIO` from the whole app; it now names the microphone.
  - **The audio session and focus:** media mode, not `MODE_IN_COMMUNICATION`, since cpal's streams are media streams. The service holds audio focus, after LiveKit's Android client.
  - **Android core fixes** (`crates/opencord-mobile`): aws-lc's weak `sdallocx` bound to React Native's data symbol of that name and crashed on join (`android_alloc.rs` and `-Bsymbolic-functions`). cpal needs `ndk_context`, handed over by the module (`android_context.rs`).
- **The voice pane** (`features/voice/VoicePane.tsx`).
  - **Tiles:** `surface` squares at most 200 pt wide, so two columns on a phone and more on a tablet. Each has a 64 pt avatar whose `voice` ring fades in while speaking, the name, and a mute or deafen glyph. The user's own tile is first.
  - **Not connected:** Join voice, a `voice` button with white words in both themes. It is off with "You can't join this channel" without `connect`, or "This channel is full".
  - **Connected:** the link banner ("Connecting…", "Reconnecting…", "Can't reach the voice server. Your network may block it.", "Disconnected from voice." with Rejoin). The control bar's four 56 pt buttons are Mute, Deafen, Music and Leave; a toggle's glyph shows its state, and Leave is `recording` with a white glyph. Joining and leaving give a medium haptic.
- **A person's sheet** (`/server/[serverKey]/member/[userId]`, `ParticipantSheet.tsx`): a `formSheet` that fits its content. The header is the avatar and the name, then Volume (0–200 %, marked at 0, 100 and 200 %) and Mute for me. The values are kept in the store (`userAudio`, by `serverKey/userId`) as they are handed to the core, so the sheet opens on what was set; like the core, they last until the app closes. The user's own sheet says "This is you."
- **The connected bar** (`ConnectedBar.tsx`): 56 pt, the `voice` speaker, the channel and the server, or "♪ Song — Artist" while music plays, with mute and leave.
  - **Where:** above the tab bar on Servers. On a phone's server screen, under the channel list and at the bottom of the open pane (above the composer in a chat). On a tablet, under the sidebar only. It hides beside the voice channel itself, and at the screen's bottom edge it stands on the inset.
  - **A tap** opens the channel in place on its own server's screen, and otherwise pushes that server's screen.
- **Review** (Claude, on the commit after `158d7c9`). The screenshots and the code showed:
  - **Colors:** Join voice and the Leave glyph used `onAccent`, which is near-black in the dark theme. `onHue` (the light set's `onAccent`, white) is now the foreground on `voice` and `recording`, in `Button` too.
  - **Deafen** always showed the headset-off glyph, so it looked deafened while it wasn't. The new `listen` icon is for off.
  - **The sheet** started at 100 % and unmuted every time it opened while the core kept the earlier choice, and the name appeared twice.
  - **The bar:** on a tablet chat there were two, one in the sidebar and one in the pane. A tap on the server's own screen pushed a second copy of that screen. Under the channel list it sat behind Android's navigation buttons.
  - **Tablet tiles** were three columns of about 300 pt squares.
  - **Code:** Leave's promise was dropped unreported, there were no haptics, and Join was hand-built instead of the shared `Button`.
- **Not done:** a person's volume isn't kept across launches (the desktop keeps it in its settings). In dev builds, expo-router warns about `REMOVE_ROUTES` for `welcome` when the boot guard flips; that is older than R3.
- **Tests.** 233 Jest tests in 39 suites. Among them:
  - the service's lifecycle, the permission flows and the haptics;
  - the pane's access checks and speaking rings, and the link banner's states;
  - the tile layout, and the sheet opening on what was set;
  - where the bar shows and what a tap opens;
  - `Button`'s white words on the hues.

## D80: Music on the phone (2026-10-29)

Milestone R4 of `docs/superpowers/plans/2026-10-26-mobile-client.md` (spec §8.7). Tasks 18, 19 and 20 by Gemini: `eff95ab` (the player), `65a763f` (the queue, search and history), `0ba1f9b` (uploading songs). Redesigned by Claude after the owner asked for a premium player rather than a copy of the desktop's ("remove unnecessary components … inspire by Apple design and Material").

- **The sheet** (`app/server/[serverKey]/music/[channelId].tsx`, `features/music/MusicPlayer.tsx`):
  - a `formSheet` with detents 0.55 and 1 (`features/music/sheet.ts`), opening at half height on a phone and full when it has two columns (the owner: "open in half, then pull it up to change the queue or search … not close when he wants to scroll down"). The lists scroll with the sheet (`nestedScrollEnabled`), so scrolling back up lowers it to half and only a drag from half closes it; checked on the emulator with two hard flings back up. Search raises it with the keyboard;
  - its own top bar (`PlayerTopBar`): a chevron that closes it, "Playing in" over the channel, and **Join** as a `voice` pill while the user isn't in that channel's voice;
  - **one page on a phone:** what plays, the transport, the volume, then adding music (`AddBar`), the uploads, Up next and Recently played. Search takes the page over with what plays shrunk to a row (`MiniPlayer`) above it;
  - **two columns wider than 720 pt** (measured on the sheet, not the window: an iPad's form sheet is narrower than its screen). The player column is as wide as its artwork, which shrinks to fit the height.
- **What plays** (`NowPlaying.tsx`):
  - on a phone the artwork (76 pt) sits beside the title so the half-height sheet holds the whole player; in two columns it is above it, up to 360 pt with 16 pt corners;
  - the artwork settling to 86 % while paused (a CSS transition; none with reduced motion), lifted by a shadow in the light theme;
  - title, artist, and "Added by Kai · YouTube", left-aligned, with ⋯ beside them: Copy link, Lower while people talk (ticked when on);
  - **the position** is the app's own `Scrubber` (`ui/Scrubber.tsx`), not the platform slider: a 4 pt bar that thickens to 8 pt under the finger, drag or tap anywhere, glides between the 500 ms ticks, and steps 10 s for a screen reader. After a seek the bar holds where the finger left it until the session catches up (2 s at most).
- **Transport** (`PlayerControls.tsx`): a 72 pt play circle; previous and next at 30 pt; shuffle and repeat at 22 pt with a dot under them when on. Repeat reads "Repeat" with its setting as the value. Without Control music, next votes to skip with the count ("1/3") on its corner. Each press gives a haptic and shrinks a little (`activeScale`).
- **Volume** (`VolumeRow.tsx`): the speaker mutes; a `Scrubber` sets 0–200 % in 1 % steps, settling on 100 % with a tick; dragging unmutes.
- **Lists** share `TrackRow` (64 pt; 48 pt artwork with the requester's avatar on its corner; the length, or the row's own button):
  - **Up next** (`UpNext.tsx`): "6 songs · 26 min", text **Clear** (asks "Clear the queue?"), swipe to remove, long-press menu (Play next, Move up, Move down, Copy link, Remove). Hidden while nothing plays and nothing is queued, where the player says it already.
  - **Search** (`MusicSearch.tsx`): the field opens with the keyboard up and Cancel; source chips (`SourceChips.tsx`); a hint before, a spinner during, "No results for “…”" or the server's reason after; a blank search asks nothing of the server. A tap adds at the end and the row's **+** becomes a tick once queued.
  - **Recently played** (`History.tsx`): five songs, Show all for up to 50, **+** to add again; hidden while empty.
- **Uploads** (`Uploads.tsx`, `UploadRow.tsx`): an upload button beside the search bar (`useUploadPicker`), dimmed with a toast saying what's missing when the user may not upload; rows under "Uploading" above Up next. A cancelled row can be dismissed.
- **Artwork** (`Artwork.tsx`): one cached `useArtwork`, at 128 or 512 px, as a `file://` URI; a note on an `avatarShades` shade without one or when loading fails.
- **Tests:** 282 Jest tests in 47 suites, among them the scrubber's tap, drag, detent, disabled tap and screen-reader steps; the player's empty state, search mode and Cancel, ⋯ ducking, nothing to add without Add to music queue; source chips re-searching; Show all; the upload button's missing-permission toast and Manage music outside the channel; the voice pane fetching the music settings.
- **Review** (Claude, on `710dfb4`). The code and the screenshots showed:
  - **Artwork never loaded on a real server:** the core makes only 128 and 512 px (`artwork::SIZES`), and the app asked for 40 and the drawn width, which it refuses; and the path it returns was used without `file://`. The fake world's artwork is a path to nothing, so the screenshots showed blank boxes and nobody noticed.
  - **The music settings were never fetched:** only `MusicSettingsChanged` set them, so the voice pane's Music button would not show on a real server until an admin changed a setting. The screenshots opened the player by deep link.
  - **The Material slider** drew stop dots and a gap for the position and volume; the four-way `Segmented` crowded the width; Upload and History were tabs holding a button and a list; a 220 pt blank square with no artwork; "Music" pressed against the sheet's edge (`SheetHeader` with no padding); rows without artwork out of line with those with it; subtitles bigger than titles; an "M" circle on every row.
  - **Android's media glyphs were hollow:** expo-symbols draws Material Symbols' outlined face. `Icon` now uses the filled face where the SF Symbol is `.fill`, which also fills the mic and leave glyphs of the voice controls.
  - **Toasts were invisible on sheets:** `elevated` on `elevated`. They are inverse now (`accent`, `onAccent`), with a `warning` for errors.
  - **Android's menu** truncated titles at 232 pt; it is 280 pt, Material's widest.
  - `eff95ab` added `LogBox.ignoreAllLogs(true)`, hiding every development warning (it hid the boot warning over its screenshots); removed.
  - A cancelled upload row had no way to go away; "Added to the queue" toasts were replaced by the row's tick.
- **Not done:** the player hasn't been seen on iOS, and real artwork only on the code path (the fake world has none); the scrubber's feel is checked on the emulator, not a phone.


## D81: The phone apps' first release (2026-10-31)

Milestone R5 of `docs/superpowers/plans/2026-10-26-mobile-client.md`: Task 22 (iOS, by Claude on the Mac), the Android checks after it, and Task 21 (release builds). Merged into beta through #15 (`1cd012b`) and #19.

- **Two platforms, one app.** Shared code holds the behaviour. A platform-only file (`*.ios.tsx`, `*.android.tsx`) holds a look the other platform draws differently, and `features/servers/chrome.{ios,android}.ts` holds where the voice bar and the search live. A fix that belongs to one platform goes in that platform's file; a shared file changes only for a reason both platforms share.
- **iOS 26, as Apple's own apps** (Task 22, `35a5fbf..22a25b0`):
  - Liquid Glass: `ui/GlassSurface.ios.tsx`, and `GlassIconButton.ios.tsx` for the round buttons;
  - native SwiftUI menus and swipe actions on the server list (`ServerList.ios.tsx`), large titles that follow the list as Settings' do, and the native headers in the app's theme;
  - search as the tab bar's own search tab;
  - sheets built as Apple's (`sheetLook.ios.ts`), with the screen's own corner radius;
  - **the voice pill:** the call's own glass floats above the tab bar, or above the composer in a chat. It rises in on joining, sinks away on leaving and follows the sidebar frame by frame. Pulled up or tapped, it grows into the call, as Apple Maps' card does (`voice/CallSheet.tsx`, `callPosition.ts`), and a pull down on the call takes it back. The open call floats inset with the screen's corners (`callInset.ios.ts`);
  - the call's sound output beside Music, with AirPods and the speaker (`modules/voice-service/ios/AudioRouteButtonView.swift`), and Deafen drawn as headphones;
  - voice keeps going when another app plays (`voiceMixing.ios.ts`).
- **On both platforms,** added in the same pass:
  - the composer floats over the messages, as Telegram's. The field grows up out of a one-line slot, so the messages never move while typing; sent messages rise into the chat; scrolling down closes the keyboard (`chat/Composer.tsx`, `dock.ts`, `SendRise.tsx`);
  - **voice messages:** hold the mic to record, slide up to lock and left to cancel; play back at 1×, 1.5× and 2× with seeking (`features/voiceMessages`, `state/actions/voiceMessages.ts`). Outside a call they take the audio session, ducking other apps, and give it back once nothing plays;
  - **the soundboard** in voice, with search and a preview (`features/soundboard`);
  - voice channels as a sheet, the tab bar inside a server, and voice tiles that fill the call as WhatsApp's and Discord's do (`voice/tileGrid.ts`);
  - the Rust facade's soundboard and voice-message calls (`crates/opencord-mobile/src/api/soundboard.rs`, `voice_messages.rs`), with round-trip tests.
- **Android, from the owner's checks** (`df19e5c`, `c327a4c`). Android's screens end above the system's navigation bar, though the window's inset still counts it:
  - the voice bar stands right on the tab bar, with no inset under it;
  - the composer sits 8 dp above the navigation bar and above the keyboard, whose height counts that bar (`dock.ts`: `useDockBottom`, `useDockLift`);
  - with the sidebar out over a chat, the voice bar spans the screen's width, sliding in and out with the list;
  - the chat keeps its height while the tab bar shows with the sidebar, its foot under the tab bar, so the messages don't move as the sidebar comes and goes (`server/PhonePanes.tsx`);
  - the voice bar is square and edge to edge, so the call grows from its square corners (`callOriginRound`). From the chat's round pill it grows from the pill's round ends. Open, the call stands on the screen's bottom edge with only its top corners round (`callInset.ts`: `OPEN_BOTTOM_ROUND`).
- **Release builds** (Task 21, #19):
  - the apps take the release version; Android's version code is `major*10000000 + minor*100000 + patch*1000 + rank*100 + pre`, rank 0/1/9 for beta/canary/stable (`mobile/plugins/versionCode.ts`);
  - the APK is signed with Opencord's key from four secrets (`plugins/withReleaseSigning.ts`, docs/releasing.md "Phone apps"); without them it's signed with the debug key and left out of the release;
  - the release waits for both phone jobs and leaves out the simulator app. Before this, the manifest stopped on the phone jobs' files, so the first beta release after #15 couldn't publish.
  - on the owner's word (2026-11-01), releases carry the iPhone app too: CI builds it for phones, unsigned, as `opencord-ios-unsigned.ipa`, for sideloading apps (AltStore, Sideloadly) to sign with the user's Apple ID. The simulator build is gone; a phone build checks the same code. Claude made the Android key on the owner's machine; the owner sets the secrets from it.
- **Hand checks** (Task 23, by Claude at the owner's word, on the emulator against a fresh local server and a voicebot):
  - passed: adding a server through the trust step with a claim token; sending, editing and deleting; a picture from the photo picker; voice both ways (the bot decoded every packet from the phone) and with the screen off; an upload from the phone playing on the server, with seek and pause; leaving a server drops its pin.
  - **found and fixed:**
    - On Android, a long-press menu (a Modal) moved the newest message under the composer. keyboard-controller's chat scroll view does this when its `offset` is exactly the navigation bar's height, so the messages take a point less (`useMessagesLift`).
    - The editing card and the picked files' card covered the newest message. The list now follows the dock up when it is at its end, and again once a keyboard opening at the same time has settled.
    - On Android, Music, the soundboard and a person's sheet opened from the call opened under it, unseen. The call is put away first (`SHEETS_ABOVE_CALL`).
- **Review** (Claude, of the Mac's work as Android runs it): the facade's ids and tests, the recorder's use of the call's microphone permission and audio session, and the platform split hold up. Two small leftovers:
  - `cancelRecording` and `discardDraft` let a core error through uncaught;
  - the live waveform copies its 600-level array on every level event (about 30 a second).
- **Not done:**
  - the iPhone app is released only unsigned: TestFlight and the App Store need an Apple Developer account;
  - the APK isn't released until the owner sets the signing secrets;
  - a certificate that changed can't be trusted again from the phone. A pin left by a server added before leaving existed also blocks a new server at that address;
  - checks owed with a desktop client and real phones: unread counts against the desktop's, pictures from the desktop, voice locked for 2 minutes on a phone, skip and the queue with several songs, the music volume with the desktop's music, and anything on an iPhone.

## D82: Session logs in the desktop app (2026-10-30)

(D75–D81 are the phone apps' decisions, on their own branch.)

The owner asked for a log a user can export after an error and send them, so Claude can tell from it exactly what happened in that session. Screen sharing, which still fails on some Windows 10 and 11 machines, came first. Until now the core's `tracing` events went nowhere, since no subscriber was installed, and Flutter's only reached a debugger.

- **Decision.** Every desktop launch writes one plain-text file in the support folder's `logs`, and the newest 10 are kept. **Settings → About → Logs** exports this session's file, exports the last one's when it ended unexpectedly, and opens the folder. docs/logs.md says how to read one. The design and plan are in docs/superpowers/specs/2026-10-30-session-logs-design.md and docs/superpowers/plans/2026-10-30-session-logs.md.
- **How.**
  - A `log` module in `opencord-core` installs a `tracing` subscriber.
  - Each event becomes one line where it happens, passes through a privacy filter, and goes over a bounded channel to one writer thread. No audio or video thread waits on the disk; a full queue drops lines and counts them.
  - Flutter starts the log before the core opens its data (`session_log_start`), writes through `appLog`, and sends uncaught errors and its key actions to it.
- **Privacy (the owner's rule).** No passwords, logins, keys, IPs or addresses.
  - **Aliases:** servers become `server-A`, addresses `public-ip-1` or `lan-ip-2` (the kind and port stay, which mattered in D70), users `user-1` or `you`, channels `channel-1`, other hosts `host-1`, the home folder `~`.
  - **The filter** runs on every line, other crates' included, and also catches URLs, e-mail addresses and anything shaped like a token. A leak corpus test checks it.
  - **The alias table** is only in memory.
- **What's in it.**
  - **A header:** app and core versions, track, the launcher's last run, displays, and the system with its exact build and edition.
  - **The machine, written after start:** graphics cards with driver versions, audio devices, and capture support.
  - **Connection and voice steps,** with times and the address reached.
  - **Each screen share's steps:** capture method and why one was dropped (with the HRESULT), WARP fallback, encoder chosen and those that failed, first frames, then counters every 5 s on both ends and the stop's cause.
  - **Failed core calls,** with the Dart frames that made them.
  - **Panics** with backtraces, and native crashes as one line written without allocating.
- **Calls made without the owner.**
  - 20 MB per session; past it, only warnings and errors.
  - `INFO`, with `DEBUG` for media and connection code; other crates at `WARN`.
  - Window titles are left out and the app's name kept; device names are kept.
  - Plain text, not JSON. Nothing uploads.
  - Ids are aliased only where the core logs them (the filter can't tell an id from any other number), and Flutter logs none.
  - The header holds only what's quick to read; the graphics cards and audio devices come as lines from a thread, so startup doesn't wait on DXGI or audio enumeration.
- **Limits.**
  - **Windows fail-fast crashes** (heap corruption `0xC0000374`, as in D72) end the process without running any handler in it. Such a session shows only as having ended unexpectedly, with no crash line. A crash dump through WER's LocalDumps would be the next step.
  - **A clean exit** is marked by `NativeWindow.quit` and by a C `atexit` hook. On Windows the hook runs after the library's other threads are gone, so the last second of lines may be missing, though `session ended` is still written. On macOS and Linux, SIGTERM, SIGINT and SIGHUP (logging out, `kill`) write `session ended (signal N)` and are then handed on, so they don't read as crashes.
  - **The filter's host names:** a dotted name counts as a host only when it's lowercase and ends in a country code or a common top-level domain. Otherwise Dart's `CoreError.notInitialized()` came out as `host-1()`, which the first real run showed. An uppercase or unusual host in another crate's message can still pass through.
- **Checks.**
  - **Rust:** 37 log tests in the core: rotation, the cap, folding, the header, a second start, an unwritable folder, a clean end followed by a few lines, the filter and its leak corpus, the panic hook, a real segfault in a child process, a normal exit in a child process, and the export.
  - **Media:** counters, the machine facts, and a PipeWire share whose source goes away logging `cause="source closed"`.
  - **Dart:** 4 unit and 7 widget tests.
  - **Windows-only code** (crash filter, clock, machine facts, capture checkpoints) type-checks and lints from Linux through scratch crates. That caught one moved-value error.
- **Owed by hand:**
  - a share on Windows 10 and on Windows 11, with the exported log read back;
  - a crash on Windows showing its line;
  - the macOS log folder inside the sandbox.

## D83: The app's own title bar everywhere (2026-11-01)

The owner asked for the custom title bar on every platform, with the system or custom choice gone and the system title bar never drawn.

- **Decision.** Every window gets the app's title bar (§3.1): GNOME-style buttons on every Linux desktop, the caption buttons on Windows, and on macOS the native traffic lights over the rail, as Discord has them. The owner made macOS the exception: its red, yellow and green buttons stay native, on the left.
- **Gone.** The **Appearance → Window frame** setting (Auto · Custom · System), the `window-chrome` file the Linux runner read at start (D19's first point), Linux's Auto rules (KDE kept its own frame, tiling compositors got none), and the `bare` mode. `configure` no longer takes a frame; each runner sets up its own and reports `custom`. `WindowChrome.system` is left only for when there is no native window (tests, the null window).
- **Tiling compositors** now show the header bar's buttons too. GTK reports a tiled window as tiled, so it has no margin, shadow or resize handles. A tiling X11 window manager that doesn't report tiling gets the frame only with a compositor running, since the margin needs transparency.
- **Left over.** An old `window-chrome` file in the data folder is no longer read and does no harm. A saved `windowFrame` in the settings is ignored.

## D84: Private message keys apart from the identity key (2026-11-01)

- **Why.** The identity key signed every device that could read a person's private messages, and the chat's lock showed that same key's fingerprint. Whoever stole it (it can be exported to a file) could sign a device and silently get every new message. The owner asked for private message keys kept apart from it, never on a server, checked by comparing a 4×4 grid of real words; the threats named are the server owner reading chats and a stolen identity key. Design: `docs/superpowers/specs/2026-11-01-private-message-keys-design.md`; plan: `docs/superpowers/plans/2026-11-01-private-message-keys.md`. Desktop only: the phone app has no private messages yet.
- **What changed.**
  - **A chat key per person** (Ed25519), made on the first device, sealed in the private database, never sent to a server. It signs each device's keys over `"opencord-device-v2"`; `DeviceKeys.chat_key` names it. Servers check only that the signature matches; the identity key signs no device any more.
  - **Your own devices** approve each other: both show 16 pairing words (`"opencord-own-words-v1"`), and They match sends the chat key in an Olm `ChatKeyShare` to the new device, which keeps it sealed until its own They match, then registers again. Servers now take a `SendPrivateMessage` addressed to oneself, delivered to one's other devices only. Copies of your messages go only to your devices with your chat key.
  - **Other people:** one pinned chat key per contact (the most used at first contact, ties the lowest). Other keys' devices are withheld (`SendPrivateMessage.withheld`, field 5; the server takes a send when copies and withheld devices are exactly its list), their messages show as from unaccepted keys, and a banner offers Compare words or Use new keys anyway. With no trusted device left a send is refused (`KeysNotAccepted`) before anything is stored. The key replaced is remembered so its devices are never offered again.
  - **Words:** SHA-512 of `"opencord-words-v1"` and the two chat keys in byte order; 176 bits as 16 BIP-39 English words in a 4×4 grid. They match records the two keys; the chat is verified while neither changes.
  - **Fresh start:** server migration 0013 drops devices, one-time keys, recent sends and waiting events; the app's migration 0002 drops its device, sessions, known devices and chats and says once that old chats were removed; friends, requests, blocks and settings stay. `Ready.private_messages` is now always false and `private_messages_v2` (field 23) says whether the server relays them, so apps from before don't half-work.
- **Calls made without the owner** (each in the plan's ledger):
  - one chat key per person rather than per-device approvals (the approved version's words would have differed whenever servers listed different devices; §13 of the design);
  - held devices in every chat (Q1, the recommendation, after "build it");
  - the shield and warning use the accent and recording colours, since the app allows no other hues;
  - "Keep new keys" lasts until the app restarts.
- **Verified.** Common: words in either order, a pinned vector, pairing words differ, v2 signatures bind every field and refuse a v1 one. Server: a send to oneself, withheld devices, a device both sent and withheld, an identity signature refused, the migration keeping friends. Core: a stolen identity gets nothing and its messages aren't shown; approving shares the key and copies flow both ways; a share from someone else or before They match is ignored and one survives a restart; old keys keep working until new ones are accepted; sending with only held devices stores nothing; verifying, mismatch and the words on both sides. App: the dialog's 4 rows of 16 words, the lock's states, both banners, the disabled composer, the device notices and the one-time notice.
- **Fixed after the whole-branch review.**
  - **Pairing words** now cover each device's Curve25519 and Ed25519 keys (§9.2 changed), and approving, accepting a share and They match all hand back the keys their words were made from; anything listed differently is refused. A share keeps the keys it came from and is dropped when its sender is listed with other keys; it's taken only if the key given is the one that device was listed with.
  - **No dead ends:** when none of their devices has the pinned key, the key replaced before is offered again; a peer with no devices listed gives "can't get private messages on this server" again, not "keys changed"; a message from a pinned device, or pinning a key, marks them reachable.
  - **Fresh lists:** a cached device list holding a device under a key not trusted here is fetched again, so an approved device gets messages at once; "signed in on a new device" also shows for a device first seen while it was held.
  - **The public chat key** is kept beside its lock, so contact views don't take it while holding a database connection.
- **Owed by hand:** the scenarios in `docs/private-messages.md` (3, 3b) on two machines; Windows and macOS. The test `closed_friend_requests_give_their_error` flaked once under load: registration's privacy sync can overwrite a newer setting sent at the same moment (older than this change).

## D85: The tray on every desktop, and running in the background (2026-11-01)

(D83 and D84 are taken by pull requests #22 and #23 in the same batch.)

- **Why.** The owner found the tray and running in the background broken everywhere:
  - Windows and macOS had no tray at all (D21 left them unbuilt);
  - on KDE, the tray's Mute check mark stayed checked after unmuting;
  - a click on the icon didn't bring the window forward;
  - closing quit the app wherever no tray showed the icon.
- **The check mark.** The menu sent only `LayoutUpdated`. KDE's dbusmenu importer (plasma-workspace `libdbusmenuqt`) defers that, drops one after a menu refresh it asked for, and refreshes only the menu's first level. It applies a property reliably only from `ItemsPropertiesUpdated`. The menu now sends `ItemsPropertiesUpdated` for changed items, and `LayoutUpdated` only when items come, go or move.
- **Focus.** KDE on Wayland sends an xdg-activation token through `ProvideXdgActivationToken` just before `Activate`. The tray passes it to `NativeWindow.show`, and the GTK runner hands it to `gtk_window_set_startup_id` before presenting. On Windows the runner brings the window forward itself on the click, while the click still gives the process the foreground; on macOS it activates the app.
- **Windows and macOS trays.** The `dev.opencord/tray` channel (`ChannelTray`): the app draws the icon and lays out the menu, and the runner shows them.
  - **Windows:** `Shell_NotifyIconW` with `NOTIFYICON_VERSION_4`, the size nearest `SM_CXSMICON` at the window's DPI, a popup menu with check and radio marks, and the icon added again when Explorer restarts.
  - **macOS:** an `NSStatusItem` with a template image; a click opens the window and a right click shows the menu.
  - The UI plan had the macOS menu bar icon off by default. It's on now, since the owner asked for the tray on every platform.
- **The icon in voice**, as Discord's (the owner's ask):
  - out of voice: the chat bubble (until there's a logo);
  - in a voice channel: a ring;
  - talking: a filled circle;
  - muted or deafened: the ring with a slash (my call).
  The unread dot stays. Each look is drawn once and reused, since talking flips it many times a second.
- **Why closing quit on Linux even with the tray up.** The Flutter Linux embedder connects its own `delete-event` handler to the window when the view is realized. That handler asks the framework through `System.requestAppExit`, which says yes, and it ends the signal there. The runner's handler was connected after it, so it never ran: no `closeRequested` ever reached the app, and the app exited cleanly (code 0, after leaving voice). The runner now connects its handler right after creating the window (`window_channel_watch_close`), before the view, and lets Flutter's run only when it isn't intercepting, as when quitting. Checked on this KDE session through KWin's scripting: closing left the process running with no window, a tray click brought the window back active, and Quit from the tray menu exited with code 0.
- **Closing** hides the window everywhere unless "Close button minimizes to the tray" is off; Windows now shows that switch too. With no tray it still keeps running: launching Opencord again brings the window back (D21's single instance), so it's never out of reach.
- **The binding is listened to, not read.** A Riverpod 3 provider nobody listens to is paused, so the tray didn't follow the app. All of the tray's state now comes from one `trayStateProvider`.
- **Checked:**
  - Dart tests for the menu's property updates (the unmute case), the activation token, the voice states, the icon's shapes, the channel protocol, and closing with and without a tray;
  - on this KDE Plasma 6 Wayland session, two Mute clicks sent `ItemsPropertiesUpdated` with toggle-state 1, then 0.
- **Owed by hand:**
  - KDE: the check mark following Mute in the real menu, and a click bringing the hidden window forward;
  - GNOME with AppIndicator, Waybar on Hyprland;
  - Windows 10 and 11: the icon, its menu, a click, close and come back, Explorer restarting;
  - macOS: the menu bar icon, a right click, and dark and light menu bars.

## D86: The media viewer in its own window (2026-11-02)

(D83 to D85 are taken by pull requests #22 to #24 in the same batch. This one is built on #22 and #24.)

- **Why.** The owner asked for the viewer in a window of its own, as Telegram Desktop's: a new, see-through window, full screen by default, with the system's own title buttons except on macOS, which keeps its real traffic lights. The overlay inside the main window wasn't that, and on Windows it showed GNOME-style buttons. Spec and plan: `docs/superpowers/specs/2026-11-02-media-viewer-window-design.md`, `docs/superpowers/plans/2026-11-02-media-viewer-window.md`.
- **Telegram's behaviour, copied, not its code** (it's GPL):
  - **Two modes.** Full screen covers the monitor: Windows' taskbar, or macOS's menu bar and Dock. The normal window is at least 480×360 and starts at 800×600. Maximize, green, a double click on the top 32 px, Alt+Enter and Ctrl+Enter switch between them. On Windows, Aero Snap and Win+Up turn into full screen. The mode and the normal size are kept under `ui.mediaViewer`.
  - **Background.** `#222222` at 92 %.
  - **Layout.** Previous and next along the sides. "Photo 3 of 7" and "sender · time" at the bottom left, and Download at the bottom right. The controls fade after 1.1 s without movement.
  - **Closing.** In full screen, a click beside the picture closes the viewer. In the normal window it doesn't: a drag there moves the window. Esc closes in both.
  - **Download.** It saves straight into the downloads folder, beside a file of the same name. It can't open a dialog: every save dialog attaches to the main window, which is under the viewer or hidden in the tray.
- **One engine, a second view.** The viewer shares the running app: its providers, the repository, and video textures. `main.dart` uses `runWidget` with `AppViews`: the implicit view, and the viewer's view while it's open. Flutter 3.44's multi-window API is `@internal` and master-only, so each runner adds the view itself:
  - **Linux:** `fl_view_new_for_engine`. Its close handler is connected before the view's, which would quit the app. The window announces it draws its own frame (`gdk_wayland_window_announce_csd`); without that, KWin added a title bar (frame 808×634 around an 800×600 client).
  - **Windows:** `FlutterDesktopEngineCreateViewController` with `FlutterDesktopEngineForId(PlatformDispatcher.engineId)`. Both are exported by `flutter_windows.dll` but declared only in the engine's internal header, so a Flutter upgrade may move them, and CI's Windows build would say so. The window is see-through through the accent policy flutter_acrylic uses.
  - **macOS:** `FlutterViewController(engine:)`. The engine allows a second view only in multi-view mode, and its own switch asserts once the main view exists. So the runner sets the `_multiViewEnabled` flag directly, after checking it's there. Without it, the viewer opens in the app.
- **Fallback.** Wherever the runner has no window, the viewer is today's overlay in the main window.
- **The close button on Windows** hovers inverted, as the main window's does. The spec said Windows' red, but the app has no hues (desktop UI plan §1).
- **Checked:**
  - Dart tests for the channel, the session (reused window, the system's close, the view removed before the window, the remembered mode and size), the layout, fading, the mode rules, keys, each platform's buttons and Download.
  - On KDE Plasma 6 Wayland, `integration_test/linux/media_window_test.dart` and KWin scripting:
    - a second window of the same process with its own taskbar entry;
    - 1920×1080 at 0,0 full screen, over the panel;
    - 800×600 normal, with no KWin frame;
    - KWin's close reaching the app, which kept running;
    - the second view gone on close.
- **Owed by hand:**
  - the see-through background on Linux (the screen was locked);
  - everything on Windows and macOS: `docs/plans/check-windows.md`, `docs/plans/check-macos.md`.
- **Later, on Windows (#39):** closing the viewer hides its window and keeps the view built, and the next open shows the same one. The embedder's only teardown, `FlutterDesktopViewControllerDestroy`, shuts down the engine the main window is still running on, so destroying the view crashed the app on every close. The view now lives as long as the process.

## D87: The media viewer's player, rotate and picture-in-picture (2026-11-02)

(Built on D86, pull request #25.)

- **Why.** The owner's list after their first look at the viewer's window:
  - a rotate button;
  - the video's controls as Telegram's player;
  - speed with the pitch kept;
  - a full screen for the video;
  - picture-in-picture.

  The model is their screenshots of Telegram Desktop. Spec and plan: `docs/superpowers/specs/2026-11-02-media-viewer-player-design.md`, `docs/superpowers/plans/2026-11-02-media-viewer-player.md`.
- **Rotate** is a general viewer button beside Download (owner: the same place for photos and videos), not in the player. It turns a quarter left, as Telegram's ↺, and the zoom and the click beside the picture follow the turned shape.
- **The bar**
  - **Box:** 480 × 70, 7 above the bottom, black at half.
  - **First row:** the volume and play, then full screen, picture-in-picture and the speed.
  - **Second row:** the time played, the seek bar and the time left.
  - **Space:** a video keeps 84 clear above and below, so it's never under the bar. The bottom-left text keeps to its left or goes.
  - **Fading:** the bar fades with the viewer's controls.
- **Speed**
  - 1x, 1.5x, 2x, 3x, where Telegram has its settings.
  - **The sound:** `opencord-media`'s FFmpeg player stretches its sound with `wsola` (as voice messages do), so the pitch stays.
  - **The clock:** it counts the media's own time at the speed, so the position and seeking stay true.
  - **A wsola trap:** a flushed `TimeStretch` keeps its input and plays it again on the next pull, so every flush is followed by a reset.
  - **Each video starts at 1x**, apart from voice messages' speed, which carries from message to message.
- **Full screen**
  - The video fills the window under the bar; Esc ends it before it closes.
  - From a normal window the window goes full screen too. The session's `setMode(…, remember: false)` keeps that out of `ui.mediaViewer`.
- **Picture-in-picture**
  - **The window:** a third mode of D86's window, 320 wide with the video's shape, at the bottom right of the main window's screen, 24 in. It plays on: the viewer keeps the same `VideoPlayerView` under a `GlobalKey` as the window changes.
  - **Remembered:** its frame is kept under `ui.mediaViewer` as `pip`, apart from the mode, which never becomes picture-in-picture.
  - **Its controls:** volume, back, close, play and the seek bar. They sit over a drag area that also takes a double click back, so their clicks don't wait for a second one. Other media brings the viewer back.
  - **Linux:**
    - GTK keep-above and its size hints. Wayland ignores keep-above and the position, so there it's an ordinary small window wherever KWin puts it (owner: acceptable).
    - KWin answers new size limits with the old size, which GTK takes, so the runner asks for the size again 100 ms later.
    - Leaving changes no window state, so the runner reports the mode itself.
  - **Windows:** a topmost popup, resized from its own edges with its shape kept (`WM_SIZING`).
  - **macOS:** the floating level on every Space. The traffic lights are hidden, and `contentAspectRatio` keeps the shape.
- **Checked:**
  - **Dart tests:** rotate, the bar, full screen, speed, and picture-in-picture: the same player, its controls, back, close, drag, a double click, photos without it, and the remembered frame.
  - **Rust tests:** the tempo stage (the pitch kept at 2x and 3x by zero crossings, nothing played twice across speed changes), the clock at a speed, and the 2 s fixture ending in about a second at 2x.
  - **On KDE Plasma 6 Wayland:** `integration_test/linux/media_window_test.dart` goes 320×180 and back on the real runner.
- **Owed by hand:**
  - **Linux:** a real video's bar, speed and picture-in-picture, looked at, not only measured.
  - **Windows and macOS:** everything, in `docs/plans/check-windows.md` §7 and `docs/plans/check-macos.md` §8.

## D88: The reconnect bar (2026-11-02)

**Decision:** a bar across the top of the desktop app, as Discord's, offers to get back into a call this device is out of without having left it. It says why and has a Reconnect button and a ×.

- **When it shows:**
  - **The app closed in a call.** The call is kept under `voice.lastCall` while this device is in it, and offered once at the next start.
  - **Another of the user's devices took the call over.** The repository marks its `OwnVoiceChanged` as `elsewhere`: the user's own voice state, from another session, in a channel.
  - **Getting back in was refused.** After a fresh session the core rejoins by itself; when the server says no, the core now sends `VoiceRejoinFailed` with the server's reason, before the state saying this device left.
- **When it doesn't:** leaving, a moderator's disconnect or move, and quitting on purpose (the tray's Quit, or closing the window with **Close button minimizes to the tray** off). Quitting forgets the call.
- **What goes:** joining any call, Reconnect succeeding, or the ×. A refused Reconnect keeps the bar and shows the server's reason in a toast.
- **A dropped voice connection that the core is still retrying** shows in the voice panel's status, as before, not in the bar: the core never gives up on it.
- **Reconnect** joins the call again through the voice session, so the saved per-user volumes go to the new call as with any join, and another device's call is taken back.
- **A channel the server no longer has** shows no bar.
- **Limits:**
  - ⌘Q on macOS quits without forgetting the call, so the next start offers it.
  - The stale session of an app that died may stay in the channel until the voice node drops it; Reconnect replaces it.
- **Checks:** a core test for the refused rejoin; Dart unit tests for the offer and the repository's mapping, and widget tests for the bar and quitting.

## D89: FFmpeg plays videos on macOS (2026-11-03)

(For the media uploads plan's P2, steps 1 to 3; built on D87, pull request #26.)

- **Why.** The media player (`opencord-media`'s `player`) is FFmpeg's, and D34 kept FFmpeg off macOS: the viewer said "This video can't play on this computer yet". Videos, voice messages' speed and picture-in-picture all need it.
- **For playback only.** Calls keep VideoToolbox through `video/codec/macos/` (D34); nothing in a call loads FFmpeg's codecs.
- **The build** (`app/tool/macos/build_ffmpeg.sh`):
  - FFmpeg 9.0.2 and dav1d 1.5.4, the versions and checksums of `app/tool/build_ffmpeg.sh`, with its decoders, demuxers, parsers and bitstream filters, and no encoders or protocols;
  - VideoToolbox decoding for H.264 and HEVC;
  - dav1d static, inside libavcodec;
  - universal: x86_64 and arm64 built apart (one is a cross build) and merged with `lipo`; macOS 13 and newer (D34);
  - LGPL only: no `--enable-gpl` or `--enable-nonfree`.
- **In the app.**
  - The five dylibs are named `@rpath/libavcodec.63.dylib` and so on.
  - The podspec links them from `FFMPEG_DIR`. A Runner build phase, "Bundle FFmpeg", copies them into `Contents/Frameworks`, signs each with the app's identity, and copies FFmpeg's licence to `Resources/FFMPEG-LICENSE.txt`.
  - Building the app needs `FFMPEG_DIR`. The tests find the dylibs through an rpath: `RUSTFLAGS="-C link-arg=-Wl,-rpath,$FFMPEG_DIR/lib"`. `DYLD_LIBRARY_PATH` doesn't do: macOS drops it whenever a system binary such as `/bin/bash` or `/usr/bin/env` starts, so a script or a CI step loses it.
- **CI.** The macOS client job builds FFmpeg with Homebrew's nasm, meson and ninja, and caches it by the script's hash, as the Linux and Windows jobs do.
- **Checked on the Intel Mac** (macOS 15.8.1):
  - the build takes about 6 minutes; the dylibs come to 18 MB;
  - `cargo test -p opencord-media --test player`: 10 passed, none skipped, `the_planned_decoders_are_there` included;
  - `otool -L` on the app's binary, the core and the dylibs shows only `@rpath` and system paths;
  - in the app: a 75 s H.264 and AAC video plays in the viewer, seeks, runs at 1.5x and 3x on the video's own clock, and plays on in picture-in-picture.
- **Owed:** the app on a Mac without MacPorts or Homebrew (or another user account), and on Apple silicon.

## D90: Windows' clipboard images on the Win32 API (2026-11-03)

**Decision:** on Windows, pasting and copying images (media uploads plan, Task 21) use the Win32 clipboard API directly, through the `windows` crate already in `opencord-core`. Linux and macOS use `arboard`.

- **Why.** On Windows `arboard` brings `clipboard-win` and `error-code`, both BSL-1.0, which the plan's licence list doesn't allow. The owner chose this over widening the list. It adds no crate and no licence.
- **Formats.** Reading prefers the registered `PNG` format, then `CF_DIBV5`, then `CF_DIB`. Writing offers both a `CF_DIBV5` and a `PNG`.

## D91: Each update track takes only its own builds (2026-11-04)

The owner's beta install kept downloading `0.0.1-canary.4` from October 26 after `0.0.1-beta.5` came out on November 4. The owner decided the launcher takes the track the user picked, not the highest version.

- **Cause.** The beta track also took canary and stable builds, and the highest version won. SemVer sorts pre-release names alphabetically, so `canary` beats `beta`, and every release so far is 0.0.1 because there's no stable tag to count from. So one canary hid every later beta. Worse, the launcher then replaced itself with the copy inside canary.4.
- **Now.** `release::newest` looks only at the track's own releases, and `Track::follows` is gone. A build of another track gives way to the track's newest even when it sorts higher, which moves anyone the old launcher left on canary. Within a track, updates still never go backwards.
- **What this gives up.** A beta user no longer moves to a stable release by themselves; the next beta reaches them instead. A track with no release yet stays on what's installed, or keeps retrying on a first install.
- **The list is now 100 releases (was 30).** A track has to find its own newest build there, so a quiet track could otherwise fall off the page behind a busy one. A track with no release in the last 100 finds nothing.
- **Reaching existing installs.** Installed launchers still pick the highest version, so they'd take canary.4 forever and never see this fix. This commit carries `Release-As: 0.0.2`, so the next beta is `0.0.2-beta.1`, which they do take. They install it, then replace themselves with its launcher. It also means the first stable release will be 0.0.2, not 0.0.1.
- **Checks.** Launcher unit tests cover each track picking only its own builds, a higher-sorting canary not winning for beta, a canary installed for a beta user giving way, and older builds of the same track staying. Owed by hand: an install stuck on canary.4 moving to `0.0.2-beta.1` and then staying on beta.

## D92: What followed the floating UI (2026-11-06)

(The plan `docs/superpowers/plans/2026-11-05-floating-ui-followups.md` and its spec; pull request #43, branch `feat/floating-ui-followups`.)

**Decision:** nine changes the owner asked for once the floating UI was built.

- **The right pane resizes.** A second `ShellSplitter` between main and the side slot, with everything the left one does. Each content keeps its own width, remembered under `ui.sideWidth.people`, `ui.sideWidth.music` and `ui.sideWidth.voiceChat`: defaults `264`, `340`, `380`, minimums `232`, `300`, `300`, maximum `480` or less to leave main its minimum. The pane gives way before the left column when the window shrinks. Inline layouts only.
- **Music volume** is a row of its own under the transport: the speaker toggles mute, the slider runs 0–200 and unmutes when dragged. `MusicVolumeButton` and its popover are gone.
- **Bubble mode is gone.** `MessageDensity` and every bubble path went; the saved `density` key is ignored. Messages are compact only, and both chats load with `ChatSkeleton`.
- **Invisible is gone.** `SelfPresence` keeps online, idle and do not disturb; a saved Invisible opens as Online. Others can still show offline.
- **Mouse keybinds:** the middle button, Mouse 4 and Mouse 5, with modifiers. X11 reads raw button presses; Windows installs `WH_MOUSE_LL` only while a binding uses a button (`uses_mouse`) and always passes the event on; macOS adds the other-mouse events to its tap only then. The Wayland portal can't bind buttons, so there they work only while Opencord is focused, and the Keybinds page says so. A side button bound to something no longer steps the app back or forward.
- **Code fences.** `findFences` (`app/lib/core/fences.dart`) is the one place that knows the rules, used by the message parser and both composers' Enter (a newline inside an open fence); the phone's parser follows the same rules. Blocks are highlighted in greys by `re_highlight` 0.0.3 (MIT); an unknown language, none, or more than 20000 characters stays plain.
- **The noise chip.** Left of Disconnect on the voice card, `Standard`, `High` or `Off`. Its popover has an on/off switch, the Standard/High switch, the line from Settings, and `MicTestPanel`.
- **The microphone test** plays back what Opencord would send, after noise suppression, input volume and the voice gate. In a call it deafens the person until it stops (the processor sends nothing while muted or deafened, and push to talk counts as held), then restores them. Out of a call it runs on an engine of its own. It ends when its popover or the Voice settings page closes, on leaving or joining a call, or on undeafening any other way, and is never remembered. Voice settings has it too, under `Microphone test`, hearing the page's unsaved audio settings while it runs.
- **Ping** shows in a tooltip on the voice card's signal bars, with no wait, and in the row's label for screen readers.
- **Checks:** Rust tests for the processor and the hotkey matchers; widget tests for every part, and the review scenes in `test/support/floating_scenes.dart` scored at each breakpoint at four checkpoints.
- **Owed by hand** (`docs/plans/check-windows-by-hand.md`, `docs/plans/check-macos.md`): mouse keybinds in another app on X11, Windows and macOS, the Wayland footer, and the test on headphones and speakers with a second person listening.

## D93: Plugins, milestone 1: the runtime, the resource manager and bots (2026-11-09)

(The plan `docs/superpowers/plans/2026-11-07-plugins-m1.md` and its spec `docs/superpowers/specs/2026-11-07-plugins-design.md`; branch `feat/plugins`, commits `0971a4b` to the Stage E review. For developers: `docs/plugins.md`.)

**Decision:** a server admin drops a plugin's zip into Server settings → Plugins, reviews what it asks for, and runs it. Its Luau scripts run on the server and act as a bot, through the same checks as a member. Custom channels, activities, client scripts and serving plugin files to apps are later milestones.

- **`opencord-plugins`** (MPL-2.0) is what the server and the developer tool share: the Luau sandbox (mlua), the package and manifest rules, signing, and the limits (`opencord_plugins::limits`).
- **A package** is a zip of at most 2,000 files, 200 MiB unpacked and 20 MiB a file. An entry over 1 MiB may not unpack to more than 100 times its size. Bad paths and symlinks are refused with the rule broken and nothing written. A file holding a private key is refused whatever its name.
- **Signing** is ed25519 over the package (`SIGNATURE`, with `KEY-ROTATION` to change keys). Unsigned plugins are allowed and labelled. A manifest's GitHub link is checked against `.opencord/plugin.pub` in that repository, which gives **Verified**, **GitHub publishes a different key** or **Couldn't check GitHub**.
- **A plugin is a user and a role.** Each has a `users` row nobody can sign in as and a managed role (`Role.plugin_id`), so every existing handler and permission check works for it. The role is locked on the Roles page and left out of member role menus. Apps send `Identify.features = ["plugin_users"]` and get `Ready.plugin_users`. MANAGE_PLUGINS is permission bit 15.
- **The runtime** gives each plugin one VM on its own thread, with memory and per-handler time limits from the config. Five failures in 10 minutes restart it, with backoff from 1 s to 60 s. The fifth break in an hour turns it off, with the reason on its page.
- **Installing** is `POST /plugins/packages`, then a review that lasts an hour and is confirmed or discarded. An update that fails to start brings the old version back with its data.
- **Events** reach a plugin filtered by its permissions and what its role can see. Private messages, network and storage events never do.
- **The API:** messages, channels, roles, members, voice, the soundboard, music, `/commands`, timers, the plugin bus and config, each behind a plugin permission and counted against a member's rate limits on the plugin user. Each plugin has its own SQLite database and files. The internet is limited to the manifest's domains, private addresses are refused on every connection and redirect, and web hooks arrive at `/plugins/{id}/hooks`. Ids in Lua are decimal strings and errors are `"<CODE>: <message>"` strings. `opencord.d.luau` holds the types.
- **Dev mode:** a dev token lasts 1 to 30 days. `PUT /plugins/dev/{id}` installs a change at once, unless the plugin isn't installed yet or the change asks for more than the installed manifest did; those wait for a review. `GET /plugins/dev/{id}/log` long-polls the log.
- **`opencord-plugin`** (MPL-2.0) has `init`, `keygen`, `pack`, `rotate-key` and `dev`. `dev` polls the folder every 300 ms, retries every 2 s while the server is away, and accepts the server by `--fingerprint` or a certificate from the bundled root list (`webpki-roots`), not the system's store.
- **Desktop:** the Plugins tab with its drop zone and list, the review dialog, a plugin's page (Overview, Permissions, Settings, Log, Actions) and dev tokens. Config fields are typed: switch, chips, number, password, and pickers for channels, roles and users. `ServerData.authorOf` is the one resolver for names and avatars, so a plugin's messages, typing and invites show its name and a **Plugin** label.
- **Phone:** plugin authors only. Managing plugins stays on desktop.
- **The example** is `examples/plugins/welcome-bot`.
- **Tests:** the Review Focus cases are pinned (`an_endless_loop_does_not_delay_chat`, `a_plugin_that_keeps_failing_is_turned_off`, `stops_a_zip_bomb_while_reading`, `refuses_each_bad_path`, `a_refused_zip_leaves_no_files`, `a_name_resolving_to_a_private_address_is_refused`, `ipv4_mapped_loopback_is_refused`, `a_redirect_to_a_private_address_is_refused`, `each_connection_checks_the_address_again`, `a_hidden_channel_sends_the_plugin_nothing`, `off_limits_events_never_reach_a_plugin`, `an_update_that_fails_to_start_rolls_back`). `the_welcome_bot_works_end_to_end` installs the example. `definitions_match_the_api` compares names only, so shapes in `opencord.d.luau` were checked by hand.
- **Review:** three rounds each for stages D and E. The last round broke the code under each test: the first-push retry test and the review dialog's two in-flight tests couldn't fail, and were rewritten until they did.
- **Not run in CI when this was written:** `.github/check.sh` and `cicd.yml` listed neither `opencord-plugins` nor `opencord-plugin-cli`.
- **Owed by hand:** installing and running a plugin on Windows and macOS, `opencord-plugin dev` there, and a plugin's message on a real phone (checked on the emulator's fake world only).

## D94: Plugins, milestone 1.5: commands (2026-11-09)

(The plan `docs/superpowers/plans/2026-11-09-plugins-m1-5-commands.md`, the design's §26, and the approved prototype `docs/superpowers/specs/2026-11-09-command-popup-prototype.html`; branch `feat/plugins-commands`.)

**Decision:** a plugin's slash command is a function that can take its time, no command failure is silent, plugins can share names, and the `/` popup belongs to the floating UI on desktop and exists at all on the phone.

- **A function per command:** `commands.register(spec, fn)`, and an option's `autocomplete = fn`. The shared `command` and `command_autocomplete` events are gone, and `opencord.on` refuses a name that isn't an event, so a typo isn't silent. A function that raises answers "{plugin} ran into an error" at once.
- **`cmd:defer`:** the message says "{plugin} is thinking…" and the plugin has 15 minutes (`plugins.thinking_secs`). A reply edits that message with no edited mark, or replaces the private note by nonce. A reply, the time running out and the plugin stopping all start by removing the entry, so one of them wins. What was thinking when the server stopped becomes "didn't answer" at the next start.
- **Late replies** raise `TIMEOUT: too late to reply` and log how late. The wait ends with `close` then `try_recv`, so an answer is either used or the plugin is told it wasn't.
- **Names per source:** `Commands.plugins` is keyed by (plugin, name). With no source, Opencord's runs if it's set up here, then the only plugin; two plugins ask to pick. Settings are `plugin:<id>/<name>`; built-ins keep their plain keys.
- **`interaction_user_id`** keeps who ran a command, which a plugin's reply can't say through its author.
- **A share of the CPU:** 25 % of one core over 10 seconds, measured on the time Lua ran, then events wait. Plugin threads have a lower priority: `nice` 10 on Linux, utility QoS on macOS, below normal on Windows.
- **Desktop:** one `ComposerPopup` for commands (with the rail and sticky groups), mentions, channels, emoji and an option's choices, 14 radius, 36 rows, 340 cap. The command being written has no box of its own. A name typed and sent without picking runs through the server. Messages are rows, so a thinking command is a state of the one-line result.
- **Phone:** the attach menu has Commands. The list floats above the dock at no more than 75 % of the room (40 % left less than one row with the keyboard up), inside the dock so it rides the keyboard and adds nothing to its height. Backspace on an empty field is seen through a zero-width mark, because not every Android keyboard reports it. Phones keep their bubbles and list only the server's commands.
- **Tests:** each of the plan's Review Focus cases is pinned (`a_restart_turns_thinking_into_no_answer`, `a_reply_after_the_message_was_deleted_logs_and_does_not_raise`, `commands_changing_while_open_keep_a_real_selection`, `no_source_prefers_a_plugin_when_the_builtin_feature_is_not_set_up`, `a_thinking_note_goes_when_the_connection_returns`, `reconnecting_clears_thinking_notes`).
- **Not tested here:** the popup on Windows and macOS; the keyboard, back gesture and haptics on real phones; Backspace out of a command on iOS, Gboard and Samsung Keyboard; the lower thread priority on Windows and macOS.

## D95: Plugins, milestone 2: custom channels on desktop (2026-11-12)

(The plan `docs/superpowers/plans/2026-11-09-plugins-m2-channels.md` and the design `docs/superpowers/specs/2026-11-07-plugins-design.md`; branch `feat/plugins-channels`, pull request #50, commits `434acca` to the Stage E review. For developers: `docs/plugins.md` → "Client Scripts and Custom Channels".)

**Decision:** a plugin can register channel types, and an admin creates channels of them. Opening one runs the plugin's client script in a sandbox in the app, which draws the plugin's own blocks in the main area and talks to the plugin's server script. Activities are milestone 3 and phones milestone 4.

- **The channel:** `CHANNEL_KIND_PLUGIN` with `plugin_id`, `type_key` and `plugin_state` (`AVAILABLE`, `PLUGIN_STOPPED`, `TYPE_GONE`). Migration 0016 rebuilds the channels table to allow the kind. Only sessions with `Identify.features` `"plugin_channels"` are sent plugin channels. A running plugin with `create_channel_types` calls `ui.register_channel_type` (at most 20 types per plugin), and apps hear `PluginChannelTypesUpdate`.
- **Views:** `OpenView` needs VIEW_CHANNEL in an available plugin channel, at most 4 per session, and answers `ViewOpened` with the manifest's `api`, the client entry and its files with SHA-256 hashes. `show_errors` is MANAGE_PLUGINS (a dev token needs it too). A view sends 30 events and 128 KiB a second, 64 KiB at most each; the server sends a view 60 events and 512 KiB a second. `ViewClosed` gives the reason: plugin stopped, lost access, channel deleted or unavailable. Losing access closes the view at once. Views outlive a server VM restart and the new VM hears `view_open` for each; stopping the plugin closes them. `ReportViewError` writes a client error to the plugin's log, one per view every 10 seconds.
- **The client VM** lives in `opencord-core` (`views/`): Luau with 32 MiB, 50 ms a handler and 8 ms a frame. `init`, `render(state)` and `migrate` are the script's; `app` holds state, `app.set`, server messages (`app.on`), surroundings (`app.listen`), named modals, quick dialogs, timers, frames and device storage (1 MB). Each render is checked (20,000 blocks, 64 deep, no `NaN`, no duplicate keys) and diffed into JSON patches. Handlers are addressed by node id and event name, so a tap racing a redraw reaches the current function. An `api` above the app's shows "Update Opencord to open this".
- **Hot reload:** `ViewScriptsUpdate` (an update or a dev push) reloads open views, carrying the state across as JSON, so functions in it are dropped.
- **Files over HTTP:** `/plugins/{id}/assets/{*path}` (public, hashed), `/plugins/{id}/files/t/{token}` and `/plugins/{id}/files/{*path}` (plugin storage; private files need a token that lasts an hour, at most 10,000 a plugin), and `/plugins/{id}/images` for images from the manifest's domains (10 MiB and 40 megapixels at most, a 100 MiB cache, 20 fetches per member per 10 s; private addresses refused). Server scripts are never served. Apps never reach the internet themselves.
- **Uploads from a view** are attachment rows with channel 0. A plugin with `accept_uploads` hears `file_uploaded` while the view is open, and `files.put` keeps the file. One that isn't kept is deleted after an hour.
- **The renderer** is `app/packages/opencord_blocks`: the 35 blocks, layout, controls, lazy lists, animation, a canvas, and overlays that stay inside the plugin area.
- **Desktop:** plugin channel rows show the type's icon and no unread marks. Unavailable ones are greyed, say why on hover and in a toast, and can't be opened from the row, the keyboard, the quick switcher, a link, a plugin's `open_channel` or back and forward. The create dialog lists the plugin types. `PluginArea` shows loading, running, error (with **Reload**, and details only to those allowed), unavailable, too old and closed. The area gets keys only after the app's own shortcuts, and leaving the channel closes the view.
- **The example** is `examples/plugins/tickets`.
- **Tests:** the Review Focus cases are pinned (`losing_access_closes_the_view`, `views_survive_a_restart_and_the_new_vm_hears_them`, `stopping_closes_views`, `a_dev_push_reloads_open_views_keeping_state`, `a_nan_size_is_refused_with_its_path`, `too_many_blocks_is_refused`, `an_endless_render_shows_the_error_and_the_app_goes_on`, `a_memory_bomb_stops_the_view_only`, `a_new_session_reopens_open_views_keeping_state`, `server_scripts_are_never_served`, `a_private_file_needs_its_own_token`, `a_domain_off_the_list_is_refused`, `a_name_resolving_to_a_private_address_is_refused`, `the_rebuild_keeps_channels_overwrites_and_messages`). `the_ticket_system_works_end_to_end` installs the example over the gateway, and `ticket_client_script_opens_modal_and_submits_ticket` runs its client script in the core.
- **Review:** three rounds each for stages C, D and E. At each round the reviewer broke the code under the tests. Tests that couldn't fail were rewritten until they did, the last of them the tickets test's delivery to the support role.
- **Not tested here:** plugin channels on Windows and macOS by hand, and a real plugin's area at the narrowest window size outside the goldens.

## D96: Plugins, milestone 3: activities in voice calls (2026-11-13)

(The plan `docs/superpowers/plans/2026-11-12-plugins-m3-activities.md` and the design `docs/superpowers/specs/2026-11-07-plugins-design.md` §15; branch `feat/plugins-activities`, pull request #51, commits `ae945b2` to the Stage E review. For developers: `docs/plugins.md` → "Activities".)

**Decision:** a plugin registers activities; a member in a voice call starts one from the call bar, everyone who can see the channel sees its tile on the call's stage, and members in the call open the plugin's own screen in that tile. A view's place is now a plugin channel or an activity session; everything else milestone 2 built for views is reused. Phones are milestone 4: they don't send the `"activities"` feature, so they hear of no activity and no session.

- **The permission:** `START_ACTIVITIES` is bit 33, part of @everyone's defaults, checked in the voice channel so an overwrite can turn it off for one call. Migration 0017 adds it to existing @everyone roles and changes nothing else.
- **Registered activities:** `ui.register_activity(key, { name, description?, icon? })` needs `register_activities`, at most 20 per plugin, with the channel types' checks. The list lives in memory beside the channel types, with the same start, restart and stop moments, and reaches sessions with `"activities"` in `Ready.plugin_activities` and `PluginActivitiesUpdate`.
- **Sessions:** `StartActivity` needs `"activities"` (else `NOT_FOUND`), the caller in the call ("join the call to start an activity"), `START_ACTIVITIES` there, and the plugin running with a client entry and the key ("this activity is unavailable"). An activity already running in the call answers with its session; a fifth is `PLUGIN_LIMIT` ("this call already has 4 activities"). `EndActivity` is the starter's, or needs MANAGE_CHANNELS in the channel. One function, `activities::end`, ends a session for every reason: a member (`ENDED`), `activity.finish` (`PLUGIN`), the call emptying (`CALL_EMPTY`, from `voice::announce`, so leaving, moves, lost access, a deleted channel and a dropped connection after its grace all count), the plugin stopping (`PLUGIN_STOPPED`) and a restart that no longer registers the activity (`UNAVAILABLE`). A restart that registers it again keeps the session. Sessions with `"activities"` that can see the channel hear `ActivitySessionCreate`, `…Update` (when `viewer_ids`, the people with it open, changes) and `…Delete`; gaining or losing sight of the channel sends a create or a delete.
- **The plugin** hears `activity_start` (`{ session, starter, call }`) once per VM and `activity_end` (`{ session, reason }`) only after its start, with reasons `ended`, `plugin`, `call_empty`, `plugin_stopping` and `unavailable`. The start event carries its payload, so a session ended before the VM takes the start still starts, then ends. `activity` is a new read-only global; `activity.finish(session)` (not `end`, a Luau keyword) ends only the plugin's own session and returns whether it ran.
- **Views:** `OpenView` with `activity_session_id` needs `"activities"`, the session, and the caller in its call ("join the call to open this activity"), and counts toward the 4 views per session. A session's end closes its views (`ACTIVITY_ENDED`, plugin reason `activity_ended`) before `activity_end` runs; leaving the call closes one's own (`LEFT_CALL`, `left_call`). A view's `place` is `{ kind = "activity", session_id, channel_id, activity }`, and `ui.views` / `ui.send_place` take `{ session_id = … }`; `{ channel_id = … }` never matches an activity's view.
- **The client VM:** `views::Place::Activity`; the renderer sends the `call` input (`members`, `speaking`, decimal ids, at most 1,000 each, else ignored with a warning), which fills the read-only `app.call` and runs `call_members_change` (`members`, `joined`, `left`) and `speaking_change` only when its list changed. A channel's view has no `app.call`. The core opens views by place, reopens an activity's view on a new connection, and closes it with `activity_ended` when its session is gone.
- **Desktop:** `ViewPlaceRef` (`ChannelPlace`, `ActivityPlace`, the latter equal by session id) keys `pluginViewProvider`; `PluginArea` takes a place. The dock's Activities button shows when the server has an activity and the member holds `START_ACTIVITIES` in the call's channel, and opens a picker of every registered activity (`Running` beside a running one; rows disabled at 4). Activity tiles come after every person and screen; not opened they show the starter and how many have it open, dropping the icon, then who has it open, then the starter as the tile gets shorter (the name and Open never shrink); opened, a 28 px bar (Make large / Back to grid, Close, as icon buttons below 200 px wide) over the plugin's area; and in focus mode's strip only the icon and name. The menu's End activity, for the starter or a channel manager, asks first. `openActivitiesProvider` keeps an opened view while its page is elsewhere, tells it `pause` and `resume` once per change, sends it the `call` input at most every 100 ms, and empties when the call changes.
- **The example** is `examples/plugins/paint`: one board per session in the server script's memory (300 strokes at most), 1600 × 1000 board units at any tile size, strokes thinned to 100 points, checked by the server against a five-colour palette and sent to the session's views, the board in events of 30 for someone opening later, and Clear for anyone in the call.
- **Tests:** the Review Focus cases are pinned (`the_call_emptying_ends_its_sessions`, `a_dropped_last_member_ends_the_session_after_the_grace`, `ending_a_session_closes_its_views_once`, `only_someone_in_the_call_opens_it`, `leaving_the_call_closes_ones_view`, `sessions_survive_a_restart_and_the_new_vm_hears_them`, `stopping_ends_sessions`, `a_restart_without_the_activity_ends_its_sessions`, `starting_twice_gives_the_running_session`, `a_fifth_activity_is_refused`, `the_upgrade_gives_everyone_start_activities_and_nothing_else`, and the widget test `an open activity survives leaving the voice page`). `crates/opencord-core/tests/views.rs` opens, reopens and closes activities against a real server. The paint example runs in `tests/plugins/paint.rs` over the gateway and its client script in `views/tests/paint.rs`.
- **Not tested here:** two real desktops drawing in one call, and the app by hand on any OS (CI runs the tests on Linux, Windows and macOS).

## D97: Plugins, milestone 4: plugin channels and activities on the phone (2026-11-14)

(The plan `docs/superpowers/plans/2026-11-13-plugins-m4-phone.md` and the design `docs/superpowers/specs/2026-11-07-plugins-design.md` §11.4, §12.5, §14, §15 and §18; branch `feat/plugins-phone`, pull request #52. For developers: `docs/mobile.md` → "Plugins on the phone"; for plugin authors, `docs/plugins.md` → "On the phone".)

**Decision:** the phone draws a plugin's screen with the desktop's own renderer, `opencord_blocks`, in Flutter engines embedded in the React Native app: one engine per area, at most two alive (a plugin channel and an activity). The core runs the client script as on the desktop. JavaScript carries its batches and inputs, as JSON strings it never parses, between the core and a native module that owns the engines. React Native draws everything around the area.

- **The facade** (`crates/opencord-mobile`) gains view calls:
  - `view_open` / `view_open_activity`, `view_input`, `view_close` and `view_upload`;
  - the plugin asset and image files;
  - `next_view_outputs`, pulled by generation like events, so a JavaScript reload takes the stream over and `view_outputs_attach` closes the views the old start left open;
  - plugin channels, activities and activity sessions in the snapshot and its events, plus `activity_start` / `activity_end`.
  
  The phone sends the plugin features only when the renderer is in the build, and opens views as `platform: phone`. Until this milestone the core told every view `app.platform = "desktop"`; it now keeps the platform per client.
- **The Flutter module** (`mobile/flutter_module`) runs `BlocksView` at a 44-point touch size (`BlocksTheme.minTouchSize`, 0 on the desktop) with the setup's theme, scale and insets, and answers the renderer's host calls through React Native. The shared Dart package `app/packages/opencord_plugin_host` holds the markdown, the icon glyphs and the fonts both apps use.
- **Back (§11.4, §12.5):**
  - the system back closes the top overlay: a quick dialog, then a named or in-tree modal or sheet;
  - an open overlay that isn't dismissible keeps back;
  - with none open, the plugin's `app.on_back` is asked: the core sends `back_handler` when one is set and answers a `back` input with exactly one `back` op;
  - the phone waits at most 500 ms, so a plugin can never trap the viewer;
  - iOS's swipe-back is off while the plugin could take back: a shown area holds it and the server screen turns its stack gesture off. Android's back reaches an area only while its screen is in front.
  - On a phone, the sidebar's swipe steps aside while a plugin's screen is in front, so its horizontal drags stay the plugin's.
- **The native module** (`mobile/modules/plugin-area`, Kotlin and Swift) has:
  - a `FlutterEngineGroup`, with a spare engine kept warm while a server with plugins is open or the device is in a call, and dropped 60 s after;
  - one `MethodChannel` per area that holds batches until Dart says `ready`;
  - a transparent texture view.

  An area lives from `createArea` to `destroyArea`, whatever view shows it. Its engine runs while shown, or before it was ever shown, since it must lay out to open its view; it pauses once it lost its view, or while the app is in the background, counted from the app's activities starting and stopping.
- **JavaScript** (`mobile/src/features/plugins`):
  - `ViewSession` and the view pump;
  - `PluginArea`: the native view from the start, covered by React Native's own states until the plugin runs; `pause`/`resume` once per change; Android's back asked of the area first; the area padded by how much the keyboard covers it, measured on screen;
  - the host calls with the phone's pickers, link question, clipboard, navigation and sounds;
  - plugin channels in the list (the type's icon, never an unread dot; an unavailable one dimmed and saying why) and their pane;
  - the call's Activities button and picker;
  - activity tiles after the people;
  - the opened activity over the call's stage, at most one, kept paused while no stage draws it, closed on leaving the call, its view closing or a moment after its session ends;
  - the `call` input at most every 100 ms.
- **The gates** (Stage A, Android emulator, `.superpowers/sdd/plugins-m4/gates.md`):
  - G1 draws and answers;
  - G2, the road from a press to the next frame: median 3.9 ms, 95th 6.1 ms idle; 11.7 / 34.1 ms with JavaScript kept busy;
  - G3, a canvas at 13–24 fps, **accepted** as the emulator's software rasteriser (35–59 ms a frame); to be measured again on a phone;
  - G4, a cold start of 75–567 ms;
  - G5, the APK's growth: 8.9 MB on arm64 and 9.0 MB on x86_64 once native libraries are compressed (`useLegacyPackaging`; 18–19.5 MB stored);
  - G6, two areas, +2.6 MB of memory;
  - G7, the keyboard and back, passed on the emulator in Task 16;
  - G8, both phones build in CI.
- **Rulings** worth knowing (the full list, each with its cost, is in the pull request):
  - `app.on_back` was built here because the design's milestone list names it, though the plan had missed it;
  - the APK holds only arm64 and x86_64, the core's processor types;
  - CI builds the iOS frameworks unsigned;
  - a font-scale change restarts the app on Android (its `configChanges`), losing a plugin screen's state with everything else.
- **Found only on the emulator, against a real server** (Task 16), each fixed with a test:
  - engines left paused drew nothing;
  - a second plugin channel never left its spinner;
  - the keyboard covered a sheet's buttons;
  - plugins were told they ran on a desktop;
  - **the call's glass, a raised surface on Android, took every touch from an activity in the call.**
- **Tests:** the Review Focus cases are pinned:
  - `attach_closes_views_left_by_an_older_generation`;
  - `batches before ready are held in order`;
  - `early batches wait for the view's id`;
  - `starting the pump destroys leftover areas before attaching`;
  - `features follow the renderer`;
  - `back closes the top overlay first`;
  - `an area outlives its native view and is destroyed with its session`;
  - `an open activity survives leaving the call's pane`;
  - `an ended activity closes its screen and its tile goes`;
  - `leaving the call closes the opened activity`;
  - and, from the live checks, `the glass behind the call takes no touches` and `a_phone_view_says_phone`.
  
  The core's `views::back` tests pin `app.on_back`. The module's tickets goldens are drawn from batches recorded from the real core.
- **Not tested here:**
  - **iOS beyond compiling in CI:** no engine, back, swipe-back, keyboard, picker or activity has run on an iPhone or a simulator;
  - real Android phones;
  - two phones in one call;
  - a plugin turned off and on while open;
  - the tablet layout live;
  - a call from another app during an activity;
  - the app killed and reopened on a plugin channel;
  - G3 on real hardware.

## D98: Far-away members: unheard after a lost update, music that waits, and a wrong certificate that is retried (2026-11-28)

(Branch `fix/voice-high-latency`. For developers: `docs/voice.md` → "Testing with far-away members".)

**Decision:** this device's self mute, deafen and camera are sent until the server holds them; the channel's music plays at least 400 ms after it arrives, and its lost packets are sent again; a certificate other than the expected one is never accepted, but no longer ends the connection.

- **Unheard until rejoining.** Someone sometimes wasn't heard by anyone after joining, raising their volume did nothing, and joining again fixed it. The node forwards a voice only when the server has it unmuted (`PeerState::speaks`), and the app sent each mute change once, in the background, ignoring a failure: an update refused for coming too often (10 in 10 s, which the media's token refreshes count against too) or lost with a connection that dropped, which a far, lossy link makes likelier, left the server muted while the app showed unmuted. Nothing compared them again; a join sends the flags afresh, which is why rejoining fixed it. A change during the join itself was lost the same way.
  - Now the client sends its flags until the server's answer holds them: changes while one is on its way go together in the next; refused, it waits as long as the server asks; not connected, it tries again, from 1 s up to 15 s; refused for good (not in voice), it stops. A join whose answer has older flags sends the new ones. Sending the flags for the same channel doesn't reconnect voice.
  - `the_server_ends_up_with_this_devices_mute_after_a_refused_update` and `an_unmute_lost_with_the_connection_reaches_the_server_once_it_is_back` failed every time before, and pass.

- **Music.** Measured with the latency lab (members at 20 ms and at 150 ms with jitter, loss and delay spikes), music from a far server glitched: about 180 broken frames and 14 dropouts a minute at 2–3 % loss. Two causes:
  - **No repair.** Music, from Lavalink or an uploaded song, has no in-band FEC, and nothing was sent again, so every lost packet was a click. The node now gives each channel's music a retransmission SSRC (`MusicStream.rtx_ssrc`), and Opus a retransmission payload type, 112, in the shared `rtc_config`; music packets are nackable. Clients and nodes that don't know about it drop what they don't understand, so old and new mix. A far listener asks up to five times for one packet before the first copy can arrive, so 3 % loss is about 15 % resent, which is str0m's own default cap: the music stream's cap is 50 %.
  - **Too little waiting.** The jitter buffer sets its delay at the start of a talk spurt, from what it has measured so far; music is one long spurt, so it played 20 ms behind, and every later or resent packet was too late. Music now has its own profile (`jitter::MUSIC`): at least 400 ms, up to 1.5 s, at the 99th percentile. 400 ms leaves time for two resends at a 150 ms round trip; 600 ms measured no better. The music progress bar counts the delay.
  - With both, the lab heard no broken frame of music at 3 % loss with 400 ms spikes every 5 s.
- **Voice** keeps its profile: speech has pauses, where the delay follows the jitter. A voice with no pause, like the lab's tone, still loses its late packets between two far members; not changed here.
- **Certificates.** A certificate other than the pinned one, or, for a server an authority vouched for, one no authority vouches for, usually means something else answered: a Wi-Fi sign-in page, a filter's block page, a proxy whose server is down. The app called it "Server identity changed", stopped, and offered only to forget the server.
  - **Unpinned:** a certificate no authority vouches for is a connection failure, retried as any other, and logged with its fingerprint.
  - **Pinned:** the app is told once (`FingerprintChanged`, both fingerprints), then the connection keeps trying, quietly, and connects by itself when the pinned certificate answers again. Nothing is sent before the certificate is checked, so trying again is safe.
  - The address the server was added with failing this way no longer stops the other addresses from being tried.
  - Desktop: the dialog says what happened, with Keep trying and Trust new certificate (for an owner who replaced it), closes when the server is back, and the chat's banner says "Can't reach server safely" with Details. The phone's connection line says it keeps trying.
- **Logs.** Voice now logs who joins and leaves the call, the voice connection's close code, a connection attempt replaced by a newer one, and audio that keeps coming from someone the node never named (nobody hears them).
- **Tests:** `crates/opencord-voicebot/latency-lab.sh` (the bots' `--playout` report runs every packet through the app's jitter buffer); `a_certificate_nobody_vouches_for_in_an_authority_servers_place_is_retried`, `after_a_certificate_change_the_right_certificate_connects_again_by_itself`; the dialog's widget test.
- **The lab and the unheard bug:** the lab's joins, simultaneous joins, a member leaving and joining again, and 4 s and 12 s outages at 20 and 150 ms all worked, because the bots never change their mute; the core tests above reproduce it. The log lines stay, for anything else of the kind.

## D99: Phone P0: roles, presence, the members list and the server button (2026-11-15)

(The plan `docs/superpowers/plans/2026-11-15-phone-p0-foundation.md` and the design `docs/superpowers/specs/2026-11-15-phone-parity-design.md` §3, §6.1 and §6.2; branch `feat/mobile-features`, draft pull request #55, commits `1904c3a` to the Stage C review. For users and developers: `docs/mobile.md` → "Inside a server".)

**Decision:** the phone now knows a server's roles, the user's server-wide permissions and everyone's presence, shows the members list and a member's profile, and opens a server's sheet from one server button. Later phone plans build their settings pages on the kit and the sheet this plan adds, and add their rows by registering a page.

- **The facade** (`crates/opencord-mobile`) carries what the core already had: `ServerSnapshot` gains `roles`, `presences` and `server_access`; `MobileEvent` gains `RoleUpserted`, `RoleDeleted` and `PresenceChanged`, and `AccessChanged` gains `server_access`; `presence_update` calls `Client::update_presence`; `MemberRecord` gains `joined_at_ms`. Permission bits cross as the named flags of `ServerAccess`, built by `convert::server_access`, where `ADMINISTRATOR` grants every flag, as `convert::access` does for channels. The phone adds no owner rule: the server already sends the owner every bit. Ids stay decimal strings, times `f64`.
- **The store** keeps them per server, holds role and presence events with the others while a server seeds, and takes a deleted role off every member. `useServerAccess`, `useRoles` (highest first), `usePresence` (`Offline` when unknown) and `useMemberColor` (the highest role with a colour) answer the screens. `serverSettingsRows(access, voiceEnabled, isOwner)` gives the design's rows with the desktop's gates from `canOpenServerSettings`; the owner is `snapshot.ownerId === snapshot.selfUser.id`. `setPresence` exists, but no screen calls it yet: the status picker is P1's.
- **The server button's slot:** on iOS, while a server's screen has focus (`setServerInFront` from `useFocusEffect` in `ServerScreen.tsx`), the tab bar's Search trigger becomes the server button: `disabled`, the `serverMenu` icon (`ellipsis`), the label `Server`, and a `tabPress` that calls `openServerSheet`. Off the server's screen, the You tab included, it's Search again; no search of servers is offered inside a server (the owner). Android has no such slot (`chrome.tabBarSearch` is false), so `ChannelListHeader` draws a `more_vert` button instead. On both systems a tap on the server's name opens the sheet, the only way in while a chat hides the tab bar, and the servers list's long-press menu gains `Settings`. The channel header's old `⋯` menu is gone; `Copy address` stays in the long-press menu. Whether `disabled` holds on an iOS search-role tab is unchecked: if not, the plan's fallback is a `GlassIconButton` floated beside the tab bar.
- **The sheet** (`ServerSheet`, a form sheet with its own stack under `server/[serverKey]/settings/`): the server's icon, name and `N members · M online` (`1 member` for one; Idle and Do not disturb count as online), `Mark as read`, the admin rows, and `Leave server`, which asks first with the desktop's words. An admin row shows only when `serverSettingsRows` gives its key **and** a page is registered for it with `registerServerPage`. P0 registers only `hosting`, a row that opens nothing and reads `Open on a computer`, so today the sheet's admin part is that one row, for the owner, or, with voice on, a member with `manage_server` or `music_manage`; P2, P4 and P6 register theirs. `useOpenPageGuard`, in the stack's layout, closes an open page whose row goes, with the toast `You no longer have access to this.`; a pushed page grows the sheet from half to full height. The sheet closes when its server leaves the store.
- **Settings save on touch** (design §6.2): the kit (`mobile/src/ui/settings`: `SettingsList`, `SettingsSection`, `SettingsRow` with `.ios`/`.android` builds) has the kinds `link`, `switch`, `slider`, `choice`, `text`, `destructive`, plus `action` and `value` for the sheet. A switch or a choice takes effect when it's touched; text saves with `useSaveButton`'s `Save` in the native header, enabled only when something changed and nothing is saving. This replaces the desktop's save bar. The kit draws `surface` cards on `chat`, as the You tab does, and the sheet is opaque `chat` to match, not the `elevated` sheet colour.
- **Member grouping:** `groupMembers` ports the desktop's `memberSections`: `In this voice channel` first while you're in voice, then one section per hoisted role, highest first, with the online members whose highest hoisted role it is, then `Online`, then `Offline`, collapsed past `OFFLINE_COLLAPSE_AT` = 30. Headers read like `MODERATORS — 2`; empty sections are left out, and the search keeps names containing it. It runs once per change (`useMemo`) under a `FlashList`. Rows show the avatar with a `PresenceDot` (a shape per status, not a colour, as the floating UI's design asks), the name in the role colour, offline rows at half opacity. A tap opens `MemberProfile` in the participant sheet (`server/[serverKey]/member/[userId]`): the avatar at 72, the role colour, `In voice · <channel>`, role chips, `MEMBER SINCE` with the join date, the identity key with `Copy fingerprint`, and the call's volume and mute below it. On a tablet 1,000 pt or wider, the list is a 280 pt third column.
- **The photo picker:** `pickPhoto` offers `Choose a photo`, `Take a photo` and, when allowed, `Remove photo`, in the system's action sheet on iOS and the app's bottom dialog on Android rather than the app's `Menu`, then crops square. A refused camera shows `Opencord can't use the camera. Allow it in Settings.` Nothing calls it yet: P1's avatar and P4's server icon will.
- **Tests:** the Review Focus cases are pinned: `administrator_grants_every_server_flag`, `role and presence events wait for seeding`, `deleting a role takes it off every member`, `a row goes when its permission goes`, `the tab slot is search outside a server`, `the tab slot opens the server sheet inside a server`, `the server's name opens the sheet while a chat is in front` and `grouping 2000 members is one pass`; `serverSettingsRows matches the desktop` tables the desktop's gates.
- **Not tested here:**
  - anything on an iPhone: the search slot, its label, `disabled` on a search-role tab, the sheet's detents (CI compiles iOS only);
  - against a real server: the recorded screenshots are of the fake world on the Android emulator; no run against a local server, with the desktop changing roles beside it, is recorded;
  - a pushed page growing the sheet, since P0 has no page yet;
  - real Android phones.

## D100: Phone P1: your picture and status, voice and audio, voice sounds, storage and logs (2026-11-18)

(The plan `docs/superpowers/plans/2026-11-15-phone-p1-you.md` and the design `docs/superpowers/specs/2026-11-15-phone-parity-design.md` §3 (P1), §6.2 and §6.3; branch `feat/mobile-features`, pull request #55, commits `c84dd91` to the Stage C review. For users and developers: `docs/mobile.md` → "The You tab" and "iPhone hand checks".)

**Decision:** the You tab gains `Profile`, `Voice & audio`, `Sounds` and `Storage` pages, built with P0's settings kit. The phone applies the user's audio settings and plays voice sounds for the first time, and writes a session log as the desktop does (D82).

- **The phone's fixed audio values.** Until P1 the phone never called `apply_audio_settings`, so every phone call ran on `AudioSettings::default()` (`crates/opencord-core/src/api/types.rs:1170`). The phone offers three of its fields: `PhoneAudioSettings { noise_suppression, input_volume, output_volume }`. `convert::core_audio_settings` lays them on `..AudioSettings::default()`, so the rest stays as every phone call had it: echo cancellation and automatic gain on, voice activity with automatic sensitivity (`-45` dBFS when off), no push to talk (release 200 ms), the system's input and output devices (`None`), and no lowering of others (`attenuation_percent` 0). Volumes are held to 0–2, and a value that isn't a number becomes 1.0. `untouched_settings_equal_the_core_default` pins it: the phone's defaults (`Standard`, 1.0, 1.0; `DEFAULT_AUDIO` in `mobile/src/state/store.ts`) give back `AudioSettings::default()` exactly, so a user who never opens the page hears no change. The settings are stored under `mobile.audio` and applied at boot (`loadPrefs`) and on every change. The sliders apply on `onDone`, not on every move. Push to talk, lowering others, device choice and the desktop's font size and reduce motion stay off the phone (the plan's "Not in P1").
- **High noise suppression falling back.** The facade now maps `MediaEvent::InputLevel { dbfs }` and `NoiseSuppressionFellBack`, which it used to drop. A fallback stores `Standard`, so the page shows it, and shows the toast `High noise suppression is too heavy for this phone. Using Standard.`
- **The microphone test** (`state/actions/audio.ts`) calls `levelMeterSet(true)` and `micTestSet(true)`. `mic_test_set` runs off JavaScript's thread because opening the devices blocks. Outside a call the core opens the microphone with an engine of its own, so the phone first takes the voice-message audio session (`enterVoiceNoteAudio`, not the call's activation) and gives it back when the test ends. Leaving the page, the app going to the background, or joining a call (`stopMicTestForCall`, before the call's session) ends the test. In a call the button is disabled and the footer reads `Leave the call to test your microphone.`. `LevelMeter` fills a 6 pt bar from −60 to 0 dBFS at the core's rate (about 20 a second).
- **The voice sounds port.** `cuesBetween` in `mobile/src/features/voice/voiceCues.ts` ports the desktop's pure function (`app/lib/core/providers/voice_cues.dart`): `Leave` when you leave, `Join` when you join or switch channels, else deafen before mute, then `UserJoin`, `UserLeave`, `StreamStart` and `StreamStop`, in the desktop's order. Its tests port the desktop's table. `useVoiceCues`, mounted once in `app/_layout.tsx`, builds the scene from the store and plays each cue outside `cuesOff` with `cuePlay(cue, 1)`, at full volume as the desktop does. Three things are the phone's own:
  - Deafening and undeafening are two calls from the phone (`setDeafened` sends `voiceSetMute` and `voiceSetDeaf`; unmuting while deafened sends both too), so the store sees two voice states, one per call. The hook waits 50 ms before playing `Mute` or `Unmute`. A `Deafen` cancels a waiting `Mute`, and an `Unmute` within 100 ms of an `Undeafen` is dropped, so each change plays one sound, as on the desktop. Every mute sound is therefore 50 ms late. A server slower than 100 ms between the two updates gives two sounds (a hand check).
  - `leaveVoice` plays `Leave` itself before `voiceLeave`, then waits 500 ms before deactivating the audio session so the sound isn't cut off. `markLeaveCueHandled` tells the hook not to play it a second time, and a failed leave clears the flag.
  - `live` is always empty, and the `Streams starting and ending` group is hidden on the Sounds page, until P7: the facade drops stream events, so that group could never play.
- **Profile.** `avatarSet(path)` makes the picture (`Client::set_own_avatar`, returning the hash), then `avatarUpload` runs on every server at once. `NotConnected` is ignored, because `catchUpAvatar` uploads after the next Ready when `selfUser.avatarHash` differs from `ownAvatar().hash`, as the desktop's `_catchUpAvatar` does. The first other refusal shows the toast `<server name> kept your old picture: <error>`. The status (`online`, `idle` or `dnd`, stored as `mobile.status`) goes to every connected server on a tap, and again after every Ready (`catchUpPresence`), as the desktop's `_sendPresence` does. A choice made offline is kept.
- **Storage and logs.** `cache_size` and `cache_clear` walk `<cache dir>/attachments`. Clearing leaves every `.part` file (a download in progress) alone. `core_init` starts the core's session log in `<cache dir>/logs` with the header `app version` (the crate's version, `CARGO_PKG_VERSION`, not the store build's), `system` (`std::env::consts` OS and architecture) and `model`. `logs_export` flushes, then gives the current file to the system share sheet. `logs_crashed` gives the previous session's file when that session ended unexpectedly. The core keeps the newest 10.
- **A core change against the plan's scope ("No core change"):** `opencord_core::log`'s filter gains `opencord_mobile=info`, so the facade's own lines reach the phone's log. Without it the log held only core lines. `events_and_app_lines_reach_the_file` checks for a facade line. The owner accepts this deviation or not.
- **Tests:** the Review Focus cases are pinned: `a server that missed the picture gets it after Ready`, `one refusal names its server`, `status is sent again after Ready`, `joining a call stops the test`, `leaving the page turns the meter off`, `a fallback moves the choice to Standard`, and the `cuesBetween` parity table. In Rust: `untouched_settings_equal_the_core_default`, `volumes_clamp`, `input_level_reaches_javascript`, `a_fallback_reaches_javascript`, `every_cue_maps_to_the_core`, `the_cache_size_counts_every_server_folder`, `clearing_the_cache_keeps_a_part_file`, `an_avatar_set_returns_its_hash`, `a_session_log_starts_at_init` and `export_flushes_first`.
- **Known gap:** the log header's `model` is `unknown` on iOS, where nothing sets `DEVICE_MODEL`. It is also `unknown` in the Android emulator's log (Stage A–B round 1, finding 7), where the model is read from `/system/build.prop`, which newer Android may not let apps read. To fix it, JavaScript passes the model to `core_init`, which changes that call's signature. That is left for the owner to decide.
- **Not tested here:**
  - against a real server: the plan's live check (change the picture and set Idle on the phone and watch the desktop, hear the join sound on the phone when the desktop joins, run the microphone test) was not run. Only the fake world on the Android emulator was used;
  - any voice sound heard on a device, and one sound per mute or deafen change against a real server;
  - anything on an iPhone: the photo picker and its crop, the microphone test through the speaker and with AirPods, High noise suppression on an older iPhone, the audio session for the test (CI compiles iOS only);
  - real Android phones.

## D101: Phone P2: mentions, emoji, media, code, a changed identity, invites and search (2026-11-19)

(The plan `docs/superpowers/plans/2026-11-15-phone-p2-chat.md` and the design `docs/superpowers/specs/2026-11-15-phone-parity-design.md` §3 (P2), §6.3 and §7.4; branch `feat/mobile-features`, pull request #55, commits `b5a7107` to the Stage C review. For users and developers: `docs/mobile.md` → "Chat" and "iPhone hand checks".)

**Decision:** chat on the phone gets what the desktop's chat has, apart from the gaps listed below. The desktop's pure chat rules are ported to TypeScript with their tests. Media plays through the system's players, not the core's.

- **Invites in the facade:** `invite_create`, `invites_fetch` and `invite_revoke` (`crates/opencord-mobile/src/api/invites.rs`) and `InviteRecord`, where times are `f64` ms and `max_uses`/`uses` are `u32`. This is the plan's only facade change. No core change.
- **Mentions are tokens**, as on the desktop: sending turns `@Name` and `#name` into `<@id>` and `<#id>`, and editing turns them back. Text inside code is left alone, and a name that no longer matches a member at send time goes as plain text. The `@` list offers **every member of the server**, because the phone's snapshot has no per-channel member access. That's the plan's allowed fallback, and the ledger records it as a ruling. `:` suggests emoji. There are at most 8 suggestions, and commands win while the text starts with `/`.
- **One emoji list for both apps:** `app/tool/build_emoji.dart` now also writes `mobile/src/features/emoji/emojiData.json` in the same run; the desktop's generated file is unchanged. The picker is a half-height sheet with search, the desktop's categories and up to 24 recent emoji first. It has Unicode emoji only: the phone has no custom server emoji.
- **System players, no inline video.** A video is a poster tile. A tap downloads the whole file through `attachmentFile` (never a `.part`), then opens one full-screen `VideoView` (`expo-video` ~58) in a modal with native controls and `allowsPictureInPicture`. Only that modal has a player, so a channel with many videos holds one decoder at most. Inline playback in the list was Claude's call in the plan: no. Audio files (mp3, ogg, m4a, wav, flac) play in the row through `expo-audio`, after the whole file is downloaded. Text files from the desktop's preview list, up to 256 KB, get `Preview`: a selectable monospace view with share. It has no line numbers.
- **highlight.js 11 for code**, registering only the desktop's languages (`codeHighlight.ts`), with colours from the phone's theme tokens. Blocks over 400 lines or 20 KB stay plain, and results are cached (64 entries). It is the grammar family the desktop's `re_highlight` ports, so the colours match.
- **A changed identity is never trusted from the phone.** `Failed` with `FingerprintChanged` greys the chat (60 % opacity, composer off) under a banner. The full-screen `Server identity changed` page has the desktop's words and both fingerprints. It opens once per presented fingerprint (`shownFingerprint`) and offers only `Forget server` and `Disconnect`. To trust the server again, forget it and add it again: there is still no one-tap re-trust. While a server is reconnecting, or has failed for another reason, the same banner shows. It offers `Retry now` only while reconnecting or for `Incompatible`, as the desktop's `connection_banner.dart` does. A rejection, kick or ban gets no retry.
- **Invites and search:** `Invite people` (a server-sheet row and a header button, with `create_invite` or `manage_server`) uses the desktop's words and choices (7 days, no limit by default). `Share` goes to the system share sheet and `Copy` beside it. Changing a choice makes a new link, and only the latest request's link is shown. Search ports `switcher_results.dart`: channels on every server, the servers, and the last opened server's members, ranked by prefix, then word prefix, then substring. Voice channels with `textInVoice` open the same `ChatPane` from a `Chat` button.
- **New dependencies** for the owner to check: `expo-video` ~58.0.14 and `highlight.js` ^11.12.0.
- **Known gaps:**
  - `expo-video`'s config plugin isn't in `app.config.ts`, so Android's manifest doesn't declare picture in picture. iOS has the `audio` background mode already.
  - There are no spoilers and no copy button on code blocks: the phone's markdown is P0's (bold, italic, strike, quotes, code).
- **Not tested here:**
  - against a real server with the desktop beside it: the plan's live check (a mention counted on the desktop, editing it, a desktop video played on the phone, an invite made on the phone and joined from the desktop, a new certificate showing the identity page) was not run. Only the fake world on the Android emulator was used;
  - anything on an iPhone: the video player and picture in picture, the share sheet with an invite, the emoji sheet with the keyboard (CI compiles iOS only);
  - real Android phones.

## D102: Phone P3: private messages and friends (2026-11-28)

(The plan `docs/superpowers/plans/2026-11-15-phone-p3-private.md` and the design `docs/superpowers/specs/2026-11-15-phone-parity-design.md` §3 (P3) and §6.3; `docs/private-messages.md` and D84 for the encryption; branch `feat/mobile-features`, pull request #55, commits `f16cb7a` to `cbaab01` (the live checks). Numbered D98 to D101 for P0 to P3 on this branch until `beta` took D98 for far-away members (#57); renumbered D99 to D102 before the merge. For users and developers: `docs/mobile.md` → "Private messages", and `docs/private-messages.md` → "With the phone as one side".)

**Decision:** the phone gets the desktop's private messages and friends with the same end-to-end encryption, through the core's existing private API. The phone is a device of its own: one that imported a desktop's identity has no chat key until another of your devices approves it by comparing words, as a second desktop does (D84). The Anchor (account sync) comes after the phone plans and isn't used.

- **The facade** (`crates/opencord-mobile/src/api/private.rs`, `src/private_types.rs`) crosses every `Client` private call under the core's name, with one record or enum per core type and the same field names. A `peer` is the core's public-key string as it is; user ids are decimal strings, times `f64` ms; a `limit` over 100 is clamped. `private_open` refuses any key but 32 bytes with `InvalidInput`. No server or protocol change; one core fix, found by the live checks (below).
- **The core fix** (`5c99d87`, `inbox::known_device`). A device's row in `peer_devices` was used as stored, so a device seen before it was approved kept its old chat key there: the desktop dropped the newly approved phone's copies of its own sends (`a copy from a device of this person's with another chat key was ignored`) and kept the `A device signed in as you with different keys.` notice. Now a stored device whose chat key isn't the one expected (this device's own for one's own devices, the pinned one for anyone else's) is fetched again from the server it came through before it's used. A device that really has another key (an unapproved copy of the identity) costs one device-list request per message it sends; it is still refused, as before. The plan said to stop at any core change; Claude decided it during Task 10 (the owner wasn't asked), because the bug is the desktop's as much as the phone's: a second desktop approved the same way loses the same copies. Tests: `a_copy_from_a_newly_approved_device_is_kept_when_old_key_was_cached` (one's own device) and `an_unapproved_device_with_cached_old_key_stays_unaccepted`; the branch for someone else's newly approved device has no test of its own and was seen working live (Scenario 3, Bob receiving the phone's reply after caching its old key).
- **Opening before loading.** After onboarding the phone loaded the private lists before the database was open (`NotInitialized` and `Opencord couldn't start.`). Now `createIdentity` opens private messages before `startApp`, as `bootCore` does at start, and the lists load only when the database opened (`3dcd80d`, `privateOrder.test.tsx`).
- **The private events** reach JavaScript through the same queue and generation rule as the others: `private_open` takes `Client::private_events()` once and feeds it in as `Incoming::Private`, so `MobileEvent::Private` arrives through `nextEvents`. A second `private_open` in one process (a JavaScript reload) keeps the first receiver and doesn't call `private_events()` again, since a new receiver would leave the one feeding the queue silent; an old generation gets no private events.
- **The master key in the keystore.** 32 bytes under `opencord.private.key`, the desktop's name, through expo-secure-store: the Android keystore's encrypted storage, the iOS keychain with `AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY`. The bytes come from a new facade call, `private_key_generate()` (`getrandom::fill`), because `expo-crypto` isn't a dependency and React Native 0.88's JavaScript has no `getRandomValues`; `getrandom` was already in the build through the core, so it is a new line in the facade's `Cargo.toml` and one in `Cargo.lock`, with no new third-party crate. The key is saved before it's first used. A keystore that fails to read stops the opening instead of writing a new key over the old one, which would make the core set the chats aside for good; an entry that isn't a 32-byte key is replaced, as on the desktop. The database opens at start after the identity (`openPrivateMessages` in `core/boot.ts`) and after onboarding; a failure to open doesn't stop the app, which shows `Private messages couldn't be opened.` and the reason. When the core starts fresh (`PrivateOpened.started_fresh`), the phone shows the desktop's sentence once.
- **The Messages tab,** between Servers and You, with the badge `usePrivateUnreadTotal()` (accepted, unblocked, unmuted chats only; requests make no badge, as they make no sound on the desktop). The list has the requests row and the own-device notices on top, then the chats newest first, with the servers list's swipes (`Read`, `Close` = `private_hide`) and a long-press menu; a tablet shows the list and the chat side by side. Friends and Message requests are pages in the tab's stack; Privacy is a page under You. The words are the desktop's (`app/lib/features/home/*.dart`).
- **The shared chat list.** A private chat draws with the server chat's `MessageList`, `MessageBubble` and `Composer`, through `privateAdapter.ts` (as the desktop's `private_message_adapter.dart`), rather than a copy of them. They take a data source, a send function and an optional `BubbleChat` (retry, delete, the long-press menu) as props where they read a server channel before; the keyboard frame moved into `ChatBody`, shared by `ChatPane` and `PrivateChat`, and typing is throttled by the shared `useThrottledTyping`. The server chat's tests pass with one change: their user fixtures gained `publicKeyHex` (below). A sending message shows the core's `MessageAdded` (never a guess), a clock while `Sending`, and `Not sent. Tap to retry` (`private_retry`) when failed. Relay dividers, the `Move too` card and the core's key notes (`Alice's keys changed.`, `signed in on a new device`, `A message from keys you haven't accepted.`) are rows of the same list.
- **The store** (`state/private.ts`) applies events that arrive before or during the first load on top of the loaded list (`touchedPeers`), and a contact's preview and unread come only from the core's `ContactChanged`, never from the reducer.
- **Keys** (`EncryptionSheet`, `WordGrid`, `KeyBanner`, `OwnDeviceNotice`): the sheet fetches the 16 words once per opening and answers with that same `KeyWords.keys`, so the core refuses an answer for keys that changed meanwhile; words and keys never go into the route, the store or a log. New keys replace the composer with **Compare words** / **Use new keys anyway** until one is chosen.
- **Where the phone differs from the plan:**
  - **`Keep new keys` calls nothing in the core.** The plan said `private_accept_keys_from(device, false, keys)`; the core takes that call only from a device that offered its keys, and the desktop's button sets a flag until restart. The phone does the same (`keepingNewKeys` in the store), so after a restart the notice is back.
  - **A device that offered its keys** gets its own notice and sheet (`Your device ABCD wants to give this device its keys.`, `Take its keys`), the core's `Offering` state, which the plan didn't name. Sending is blocked while this device has no chats and another of yours is `Other` or `Offering` (`usePrivateSendingBlockedByDevices`), until it's approved or **Keep new keys** is tapped. The notice itself follows the desktop's rule (`Other` only).
  - **On the device without chats, `Compare words`** opens a sheet with the words and the buttons off (`They match works here once Your device ABCD sends its keys.`): approval happens on the device that has the chats.
  - **`UserRecord.public_key_hex`**: a member's profile needs the member's key to find their contact and shared servers, so the facade's user record gained it.
  - **The words sheet** is a route (`app/private/keys.tsx`, `?peer=` or `?device=`), opened from the chat's lock and banners and from the tab's notices; only ids go into it.
- **Known gaps:**
  - The phone can't start moving a chat to another server (no relay chip); it answers a move with **Move too**.
  - The field doesn't keep unsent text across a restart; a sent, waiting message is kept by the core. With no connected server the chat shows `You don't share a connected server with <name> right now.` in the field's place (it follows servers connecting and dropping while the chat is open, `3dcd80d`), so a waiting message can't be made by going offline first. The live run caught one by pausing the server process: the clock, then sent once the server went on.
  - A refused private send says `The server refused that.` on the phone (`core/errors.ts` has no sentence for `message_requests_closed`, `undeliverable`, `friends_only` or a key refusal), where the desktop says `<name> only accepts messages from friends.` or `Your message couldn't be delivered.` (`private_errors.dart`). And the refused text is put back in the field while the core also keeps it as a failed bubble with `Not sent. Tap to retry`, so it can go twice. Found at the final review from Scenario 5's screenshot; owed to Gemini.
  - Unblocking someone whose chat was accepted before brings the chat back as it was; their next message isn't a request (Scenario 6 step 7 expects a request). The chat's state is the core's, so the desktop probably does the same; not checked.
  - On the desktop, **Friends → Message** on a friend added while the chat had no server showed a `relay_server_id = None` toast; **Members → Message** worked (Scenario 1, live). A desktop bug, not fixed here.
  - `EncryptionSheet`'s device sheet calls `loadPrivate()` each time it opens, which could overwrite an own-devices event that arrives during that load; loading only when `!state.private.loaded` would avoid it (Stage C round 3, note 2).
  - On the Privacy page, each save sends both switches; if an earlier save fails after a later one succeeded, the page rolls back only the earlier switch while the core holds the later save's copy of both (Stage C round 3, note 3).
  - The "offering keys, no chats" chat state is pinned by a test but has no screenshot (Stage C round 3, note 1).
- **Tests:** the Review Focus cases are pinned: `an unapproved device shows the notice and sends nothing`, `events before the first load apply after it`, `a waiting message sends after restart` (fake), `new keys block sending until chosen`, `a missing master key starts fresh and says so once`, with `they match sends the keys the words came from`, `not mine rejects` and `an unapproved device with an offering device keeps the composer blocked`. In Rust: `every_private_enum_round_trips`, `a_short_master_key_is_refused`, `a_shared_server_user_id_is_a_string`, `private_events_reach_javascript`, `a_reload_keeps_the_private_stream` and `an_old_generation_gets_no_private_events`.
- **Tested live** (Task 10, 2026-11-29; a local server, the Linux desktop and the real core on the Android emulator, a Pixel 7 image): `docs/private-messages.md` Scenarios 1, 2, 3 both ways (phone first, rerun from fresh profiles after the core fix; desktop first), 3b, 4 (the phone as Bob), 5, 6 and 7, each with the phone on both sides where the scenario has two, and the master key after `pm clear` and after an uninstall. The 16 words matched between phone and desktop in Scenario 3 both ways and 3b. Android wipes the keystore entry with the app's data, so neither case showed the fresh-start sentence: the identity imported again with an empty Messages tab. Screenshots and results: `.superpowers/sdd/phone-p3/progress.md`, Task 10. Scenario 6 step 6 (no typing line while blocked) isn't shown by its screenshot, which is the Messages list.
- **Not tested here:**
  - the fresh-start sentence on a real keystore loss (the database kept, the key gone): only the test `a missing master key starts fresh and says so once`;
  - anything on an iPhone: the keychain entry after a reinstall, Scenario 3 with an iPhone (CI compiles iOS only);
  - real Android phones.

## D103: Phone P4: running a server (2026-11-30)

(The plan `docs/superpowers/plans/2026-11-15-phone-p4-admin.md` and the design `docs/superpowers/specs/2026-11-15-phone-parity-design.md` §3 (P4), §6.1 and §6.2; branch `feat/mobile-features`, pull request #55, commits `39bb693` to `e1eae81`. Gemini built P0 to P3; P4 was built by Claude Sonnet, with Claude Opus taking the plan's four-and-five scored tasks (1, 8 and 9) as separate agents.)

**Decision:** someone with the right permissions runs their server from the phone: its overview, voice settings, commands, soundboard, private messages, channels and their permissions, roles, members, upload settings, invites and bans, each a page in the server sheet with the desktop's words and rules. The server still decides every change; the phone hides what its user may not do, and shows the server's refusal as a toast and puts the control back.

- **Permission sets cross as decimal strings** (`PermissionSet { bits }`, `types.rs`, `convert.rs::permission_set_of` and `permission_bits`). `ADMINISTRATOR` is bit 63, the core's `i64` minimum, which JavaScript can't hold as a number. `permission_names` and `permission_set` use the `bitflags` names; `permission_set_with(base, add, remove)` computes `(base | add) & !remove` on the raw bits, so a role or overwrite saved from the phone keeps bits it has no name for (`api/permissions.rs`). JavaScript never does bit arithmetic: the Roles and Permissions pages change a set only through it.
- **The facade** (`crates/opencord-mobile/src/api/admin.rs`) has one export per `Client` admin call, with `*ChangesRecord`s whose fields left out stay unchanged. `parent_id` and `afk_channel_id` `"0"` clear (the protocol's rule); a size or a draft id from JavaScript must be a whole number. The snapshot now carries `open_join`, `everyone_role_id`, the voice, upload and private settings, and each of their changes arrives as an event. `ServerInfoChanged` also carries `description`, which a page needed.
- **The pages** are in `mobile/src/features/admin/`, one route per page under `app/server/[serverKey]/settings/`, registered with `registerServerPage` in `serverRows.ts` so a row shows only with its permission and its page. Every touch is worked out when it is sent from the store as it is then (`inTurn` per server, channel, role, member or sound), sends only the fields that differ, and writes its result into the store as the event after it will say. `usePending` shows a touched control's value until its call settles.
- **Reordering is a drag** (`ui/DragList.tsx`: a handle, one drop when the finger lifts). The Channels list is one flat list in the channel list's order; `channelOrder.ts` turns a drop into `update_channel` with the new parent (`"0"` for none) and then `reorder_channels` for every channel with its position in its group. A category moves as a block and only to another category's edge. Roles: only roles below your own highest can be dragged, and `reorder_roles` lists those roles in their new order.
- **Who may act on whom** is `members/mayActOn.ts`, a port of the desktop's `_may` for kick, ban and roles: never yourself or the owner, only a member whose highest role is below yours (the owner outranks everyone). Under a profile, `MemberModeration` shows **Edit roles**, a **Reason (optional)** field and **Kick** and **Ban** (asked first, with the desktop's words).
- **The trim screen** (`TrimPage.tsx`, `TrimWaveform.tsx`, `trimMath.ts`): the window is 100 ms to 5 s and inside the file (the desktop's clamp); the core's draft is closed by the screen's unmount, which covers upload, cancel and back, and by an `AppState` rule when the app has been away for more than a minute.
- **Where the phone differs from the plan or the desktop:**
  - **Saving.** The desktop's save bar becomes the design's rule: switches, choices, sliders (on lift), the icon, adding or removing a blocked extension and role colours save on touch; names, descriptions and topics save with **Save**.
  - **No `canSetState` on channel permissions.** The phone has no per-channel permission bits (only a named subset), so the Permissions page is open to Manage roles or Administrator and the server re-checks what may be granted. A role's page does gate each switch on what you hold (`roleRules.ts`).
  - **The kick and ban reason** is a field above the two buttons, sent with whichever is confirmed: the app's `confirm` has no text input, and changing both dialog hosts can't be checked on iOS here.
  - **Words new on the phone:** the role colour swatches (`ROLE_COLORS`, twelve; the desktop has no colour control), `Copy address`, `Copy fingerprint`, `Address copied`, `Fingerprint copied`, `Edit roles`, `Move <name>`, `You don't have every permission this role carries`, `Reset to inherit?` with `Every permission here goes back to Inherit.` and `Every permission here goes back to what their roles say.`, `No colour`, `Its own colour` and the swatch names, `On` and `Off` for a read-only switch, `The invites could not be loaded.` and its two kin, `The sound was closed while you were away.`
  - **The upload settings** use an inline field with **Add** instead of a text prompt, and a trailing **Remove <extension>** button instead of an iOS swipe.
  - **One commit for the three settings pages** (Voice & video, Upload settings, Private messages), not three.
  - **Not ported:** the Commands page's **Results go to** and per-command **Allowed in**, the channel editor's **Push-to-talk required**, the create dialog's **Private channel**, the stale `later versions` note on Channels (kept on Voice & video, as the plan says).
- **Known gaps:**
  - The trim screen, the Bans page, the Create channel form and a profile with Kick and Ban were not seen on a device: the trim screen needs the system file picker. The drags were never tried on the emulator or an iPhone.
  - The away rule runs when the app comes back (it has been away more than a minute), not after a minute in the background: the draft stays in the core's memory meanwhile.
  - Bans don't show who banned (the plan listed it; the desktop doesn't show it either). The Channels list sorts text and voice together by position, as the phone's own channel list does; the desktop puts text before voice in each group.
  - `usePending.ts` and `ChannelEditorPage.tsx` use an `as T` cast, and `serverSettings.ts` one `as keyof VoiceSettingsRecord`.
  - A plain back drops unsaved text without asking (the desktop asks first).
  - An upload that is already running when the user leaves the trim screen still finishes in the real core (it read its window before closing the draft) and says `<name> added`; the screen no longer goes back a second time.
  - Light theme and tablet screenshots were taken or planned but not each opened; nothing ran on the tablet emulator or an iPhone.
  - A role's colour is not shown by the desktop (`user.dart`), while the phone draws it in `MemberProfile` and `MemberRow`.
  - The sheet row for Plugins (P6) is still unregistered, so it doesn't show.
- **Tests:** `mayActOn.test.ts` has a case for each branch (yourself, the owner, the owner acting, above, equal, below, each permission); `Roles.test.tsx` pins `saving a role keeps bits the page doesn't show`, `a remote change keeps the local edit`, `everyone can't be moved or deleted` and `only roles below yours can be dragged`; `Channels.test.tsx` pins `a drop sends the list as it is now` (with a channel deleted before and during the drop, and one added), `losing manage channels closes the editor`, `create sends kind, name and parent` and `delete asks first`; `ChannelPermissions.test.tsx` pins `an empty overwrite is removed` and `bits the page does not show are kept`; `Soundboard.test.tsx` pins `the selection can not pass the limit`, `upload sends the selection` and `the draft is closed on every way out`. The facade's `bit_63_round_trips_as_a_string` and the other `convert.rs` tests pin the bits and the changes records. The phone's jest suite went from 777 tests (end of P3) to 1,026. Each page's mutations are in `.superpowers/sdd/phone-p4/progress.md`.
- **Not tested here:** an iPhone at all; a real server with the desktop open as another admin (the plan's Task 12 live check); the drags and the trim screen by hand; Windows and macOS runs of anything but CI.

## D104: Phone P5: moderating a call (2026-11-30)

(The plan `docs/superpowers/plans/2026-11-15-phone-p5-call-moderation.md` and the design §3 (P5); branch `feat/mobile-features`, pull request #55. Built by Claude Sonnet 5.5 except Task 5 (priority speaker), which Claude Opus 5.5 built.)

**Decision:** in a call on the phone, a moderator can server-mute, server-deafen, move and disconnect people and block them from music; anyone can see how the connection is doing, and get back into a call they were dropped from.

- **The facade** (`api/voice.rs`) gains `server_mute`, `server_deafen`, `move_member`, `disconnect_member`, `priority_speaker_set`, `music_blocks` and `block_from_music`, and two events that were dropped: `ConnectionStats` (`VoiceStatsRecord`, numbers as `f64`) and `VoiceRejoinFailed`.
- **`ChannelAccess` gained `mute_members`, `deafen_members`, `move_members` and `priority_speaker`**, read from each channel's own bits (overwrites included), so JavaScript does no bit arithmetic. The plan didn't list this; the rules need the permission in the member's channel.
- **Who may do what** is `mayActInVoice` in `members/mayActOn.ts`, beside P4's `mayActOn` (which keeps its answer, so P4's tests are untouched): never on the owner; on yourself the voice actions only (the desktop's `_may` allows them; the music block has no channel and is refused); otherwise only on someone you outrank; each voice action needs its permission in the member's channel; `Move to` offers the other voice channels where you hold Move members.
- **The buttons** are `members/VoiceModeration.tsx` under the profile (so the call's participant sheet and the members list both show them). Each action is sent for the channel the screen showed and only if the store still has the member there (`state/actions/voiceModeration.ts`): someone who left or was moved gets nothing.
- **Priority speaker** (Task 5): a long press on mute holds it while the finger is down, released on lift, cancel, the app leaving the front, leaving the call and unmounting. On iOS `@expo/ui` reports only that a long press happened, so a Swift modifier (`modules/voice-service/ios/HoldGestureModifier.swift`, long press then drag) reports held and not held; it was never compiled. The tap that ends a hold is dropped for 600 ms. The iOS label is centred over the bar, not over the button.
- **Connection**: the last 300 samples of the call are in the store (`voiceStats`), taken only while this device is in that call and dropped on leave; the sheet's rows and bars follow the desktop's (`connection_info.dart`, `VoiceStats.bars`). The sparkline is columns drawn with Views (the app has no SVG).
- **The reconnect bar** is the desktop's three causes and words (D88). The call is kept in the core's settings (`mobile.voice.lastCall`) while in it and forgotten on leaving or when read at the next start (so it is offered once). It is drawn by `ConnectedBar` when there is no call (Android), and on iOS, whose call bar is the floating pill, by a `ReconnectOverlay` above the tab bar. A call another device takes ends here (the core sends only the user's state with `thisDevice` false) and is offered back; leaving forgets the saved call at once.
- **Where the phone differs:** `Move to` is a list that opens under its row, not a sheet; Unblock doesn't ask; Block asks for no reason (the desktop does).
- **Known gaps:** the Swift was never compiled and nothing ran on an iPhone; the emulator step for priority speaker (hold, with the desktop in the call) and the live check with the desktop as a plain member (mute, deafen, move, disconnect; kill the app mid-call) were not run; no screenshots of the new screens were taken; the "moved" offer was not seen against a real core, and the iOS overlay's position was not seen on an iPhone.
- **Tests:** `a_channel_carries_the_voice_moderation_permissions`, `stats_reach_javascript`, `a_rejoin_failure_reaches_javascript`, `voice_admin_ids_are_strings` (Rust); the fake's moderation test; `mayActInVoice`'s table; `VoiceModeration.test.tsx` (`each action sends its call`, `an action on someone who left is not sent`, `move offers only the allowed channels`); `voiceStats.test.ts` (`stats from an old call are ignored`, the bars table); `usePrioritySpeaker.test.tsx` (`priority speaker is released on every way out`, `only with the permission`); `ReconnectBar.test.tsx` (`a call cut by the app closing offers reconnect once`, `a deliberate leave offers nothing`, `a rejoin failure shows the core's message`). Mobile: 1,092 tests.


## D105: Phone P6: managing plugins (2026-12-01)

(The plan `docs/superpowers/plans/2026-11-15-phone-p6-plugins-admin.md` and the design §3 (P6); branch `feat/mobile-features`, pull request #55. Built by Claude Sonnet 5.5 except Tasks 1 (the facade) and 3 (the install review), which Claude Opus 5.5 built.)

**Decision:** someone with Manage plugins installs, reviews, configures, starts, stops, restarts and uninstalls a server's plugins from the phone, reads a plugin's log and creates plugin channels. Dev tokens stay on the desktop.

- **The facade** (`api/plugins_admin.rs`) gains the thirteen calls the page needs and the five plugin events it used to drop (`PluginUpserted`, `PluginRemoved`, `PluginReviewUpserted`, `PluginReviewRemoved`, `PluginLogAppended`), with records for a plugin, a review, a config field and value and a log line. A package is read **in Rust from its path** (`upload_plugin_package_file`), so up to 500 MB never crosses the bridge. A config value's `Debug` prints `<hidden>`, for every value, since the record carries no kind.
- **The package limit:** no field of the protocol or the core carries `max_package_mb`, and core changes are out of scope, so the facade learns it from the server's refusal (`the zip is larger than N MB`) and keeps it per server for ten minutes (an admin can raise it, and a phone that refuses locally would never ask again). Until it is learned a file is checked against 500 MB, the most a server allows, so a huge file is never read whole. The local refusal is `MobileError.InvalidInput`; the server's own, once it reaches the phone, is `Server { code: "unknown" }`; both say `This package is over the server's limit of <N> MB.` The picker's copy of the package in the cache is deleted once the package is sent or refused.
- **Reviews are global on the server**: every admin sees every review. The phone throws a review away on every way out of its page (Cancel, back, swipe, access lost, an Install that failed after the page went), exactly once and never after Install, but **only a review this app uploaded in this run**; **Cancel** always discards. Another admin's review (open on their desktop), a dev push, or one left by a killed run is left for its owner or for the server's expiry. **Open question for the owner:** the list's **Retry** on a waiting review discards it once a new file is picked, and it can't tell another admin's from a killed run's; the plan asked for Review and Retry on every waiting review.
- **Permissions** keep what the plugin holds. The server replaces the whole list with what is sent, so a permission the plugin holds that this admin can't grant (`grantable: false`) starts on, its switch is disabled, and it is **sent** with the others; leaving it out would revoke it silently. The core announces a plugin (a crash, a restart, another admin's change) described for nobody (`grantable: false` everywhere), so an announced record keeps the viewer's `grantable` flags from the fetched one (`upsertAnnounced`).
- **Settings:** one row kind per `PluginConfigKind` in the desktop's words (`ConfigFields`), shared by the review (titled Configuration; a required field keeps **Install** off) and the plugin's page (Settings, with **Save**). A secret's text never comes to the phone: the record says only that it has a value, the page shows `••••••` with **Replace**, typed text is sent only when something was typed and dropped after the save, and saving other fields never resends it. Only changed values are sent. An install fills a Choice nobody set with its first option (the desktop does); the page sends one only when it is picked. An update's package carries no values, so its review starts from the installed plugin's settings.
- **The log** lives in the store (`pluginLogs`, 1,000 lines kept, in order of `seq`; older lines fetched on scroll up go on top and the newest give way past the cap). Reopening a log after lines were missed joins an overlap and replaces across a gap, so the order never breaks. Watching is on only while the page is open and the app is in front.
- **Where the phone differs:** a secret is dots with **Replace**, where the desktop shows a field saying `Saved. Leave empty to keep it.`; **Also delete its data and files** is a switch on the page, not in the question (the app's `confirm` holds no switch); a plugin channel type is a row under Voice without the plugin's icon (a `check` row has no icon slot); the plugins list and the plugin's page are pages in the server sheet's stack, not dialogs; text rows gained `secure` and `numeric` (iOS `numbers-and-punctuation`, which has a minus key).
- **Known gaps:** the review's expiry has no timer on the phone (the server sweeps every 60 s and removes the review, which closes the page, so Install can be pressed up to a minute late and is refused with the server's words); log watching isn't re-sent after a reconnect and watch on/off can reach the server out of order after a quick open and leave; a fetch that resolves after an event can restore a stale list, and the plugin page doesn't refetch when it already has a list; `router.replace` after Uninstall leaves two Plugins pages in the stack; Create channel makes a plain channel if the chosen plugin type goes while the form is open; the log is a 320-point list inside the page's scroll view, so a log shorter than that can't be scrolled to load older lines; Warn has no colour of its own (only `textSecondary`).
- **Tests:** Rust `a_package_is_read_from_its_path`, `every_plugin_enum_round_trips`, `plugin_events_reach_javascript`, `the_limit_is_learned_from_the_refusal`, `the_limit_a_file_is_checked_against`, `a_log_position_comes_back_whole`, `a_config_value_never_reaches_debug`; the fake's review, secret and log tests; `PluginsAdmin.test.tsx` (`an unsigned package warns before install`, `closing the review discards it`, `a big file is refused before reading`, an update's settings, an unset Choice, someone else's review, the picked copy), `PluginPage.test.tsx` (`a crash shows start again`, held permissions, a crash event, uninstall's delete-data switch), `ConfigFields.test.tsx` (`a secret isn't resent when other fields save`, `required fields block save`, `each kind renders and saves`), `PluginLog.test.tsx` (`watching stops on leave`, `the log keeps 1000 lines`, a reopened log stays in order), `pluginsAdmin.test.ts`, the create-channel tests and a `SettingsRow` test on both platforms. Mutations of the permission list, the secret branch, the required check, the unwatch calls, the reload and the review ownership each fail a test.
- **Not tested here:** a real server (the 413 on an oversized upload reaching the core intact: the server answers before reading the body, so the client may see a reset and never learn the limit; installing `examples/plugins/` packages; a permission only another admin can grant); the emulator and every screenshot; an iPhone at all (Files and iCloud picks, paths with spaces or non-ASCII letters decoded the same on both systems, AutoFill on a secret field); scrolling the log (older lines on scroll up, following only at the bottom, `maintainVisibleContentPosition` when lines are prepended).

## D106: Phone P7: camera, screen sharing and watching video (2026-12-04)

(The plan `docs/superpowers/plans/2026-11-15-phone-p7-video.md` and the design §3 (P7), §7.2; branch `feat/mobile-features`, pull request #55. Built by Claude Opus 5.5 (the C bridge, the core's native back end, every Kotlin and Swift file, screen sharing) and Claude Sonnet 5.5 (the store, tiles, stream page, camera and screen buttons). Opus also reviewed the whole diff.)

**Decision:** the phone watches cameras and screen shares in a call, turns its own camera on and shares its screen, through each system's hardware codecs (architecture B). Frames never reach JavaScript or Rust as pixels: native code decodes into a tile's surface and encodes from the camera or screen straight into the encoder; Rust gets and gives encoded H.264.

- **The seam:** a small C interface (`opencord_video.h`, `video_bridge.rs`) between native code and the core. The core gets a native back end (`video/external.rs`), gated to Android and iOS; the desktop path is unchanged. A phone share goes through `Client::native_screen_share_start`, not a branch inside `screen_share_start`.
- **Lighter defaults, Claude's calls:** a phone camera sends two layers (180p and 360p); a screen share is 720p at 30 fps at most; at most 4 hardware decoders (`VIDEO_DECODERS_MAX`), tiles past them show the avatar; in the background decoders and the camera stop and a screen share keeps going.
- **Your own camera has no track and no view id**: a native `CameraPreview` draws it; `myVoice.cameraOn` is the on-state. Video tiles are square (a SurfaceView ignores rounded corners).
- **Screen shares running** arrive in the server snapshot (`ServerSnapshot.streams`), so a stream shows before you join.
- **Ending by itself** (another app takes the camera, the system's stop chip, a failed encoder) reaches the app as `CameraStopped` and `ScreenShareStopped`; the buttons turn off and a toast says why. A sender that stops while it starts is not lost (the core remembers it).
- **Android screen share:** one VirtualDisplay into a GL fan-out to each layer's encoder (Android 14 allows one per projection), the voice service takes the `mediaProjection` type through intent actions after consent, the screen's sound is captured with Opencord's own excluded (Android 10+, needs RECORD_AUDIO; switching it mid-share isn't handled).
- **iOS screen share:** a ReplayKit broadcast extension (`dev.opencord.mobile.broadcast`, App Group `group.dev.opencord.opencord`, to be registered on the Apple account) sends frames over a unix socket in the group; no sound; no share on a simulator (its socket path is too long). The picker is opened by tapping its button in code (common practice, not documented API).
- **Review (Opus, whole diff):** no Critical; Important: a sender stopping during the publish round trip, two panes mounted at once (a duplicate Control Center listener, a shared wants owner), concurrent camera starts, a camera opened after stop (not reproduced on the emulator, guard kept). All fixed with tests that failed first, apart from the three core concurrency tests, checked by breaking the fix. Minor: detach racing GL, a codec input leaked on overflow, a late PROJECTION_OFF, the iOS accept loop, an encoder data race, non-monotonic iOS times: fixed.
- **Known gaps:** a collapsed call sheet still asks for video and holds decoders; the same view in two tiles leaves one black; the voice service's type update from the background (M4) is unverified; the iOS control bar with seven buttons has no size shrink (the Android bar does).
- **Not tested here (owed to real devices):** gates G1–G4 (4 tiles for 10 minutes, CPU and heat, iOS, APK size); a real MediaProjection run and Android 14's order of calls; the full path from JS through the core to the Android sender; capturing another app's sound; Android 14's single-app share; the release (minified) build and its ProGuard rules; `expo prebuild` must be re-run so `FOREGROUND_SERVICE_MEDIA_PROJECTION` reaches the manifest; flipping cameras on hardware; light theme and tablet; **all Swift: never compiled** (the first iOS CI run is its compile, expect fix-ups), the extension's memory under 45 MB, a real broadcast.
