# The phone apps

Opencord for Android and iOS lives in `mobile/`. It is a React Native app (Expo SDK 58, React Native 0.88) on the same Rust client core the desktop app uses. The design is `docs/superpowers/specs/2026-10-26-mobile-client-design.md`; the plan building it is `docs/superpowers/plans/2026-10-26-mobile-client.md`.

## How it fits together

- **`crates/opencord-mobile`** is a UniFFI facade over `opencord_core::client::Client`:
  - JavaScript gets ids as decimal strings, times and sizes as numbers, and permissions as named flags (`ChannelAccess`).
  - Events are pulled in batches with `nextEvents`. `eventsAttach` starts a new generation, so a JavaScript reload takes the stream over from the old one.
- **`mobile/packages/core-native`** (`@opencord/core-native`) is the turbo-module uniffi-bindgen-react-native (`ubrn`, 0.31.0-6) builds from that crate. On Android it links the Rust library as a shared library, since a static one can't carry the system libraries cpal needs (`libandroid`, AAudio); on iOS as a static xcframework.
- **`mobile/src`** is the app:
  - `core/`: `CoreApi`, the real `NativeCore`, and `FakeCore`;
  - `state/`: the store, fed by the event loop;
  - `app/`: the routes;
  - the screens' folders.

## Plugins on the phone

A plugin channel's screen and an activity are drawn by the same renderer the desktop uses (`app/packages/opencord_blocks`), running in Flutter engines inside the React Native app. Each area is one engine, from `createArea` to `destroyArea`, whatever view shows it. At most two are alive: a plugin channel and an activity.

```
core (crates/opencord-mobile: view_open, view_input, next_view_outputs)
  │  batches pulled by generation, inputs pushed
  ▼
JavaScript (mobile/src/features/plugins: viewPump.ts, viewSession.ts, PluginArea.tsx,
            hostCalls.ts + phoneHost.ts, activityHolder.ts)
  │  the JSON strings untouched
  ▼
native module (mobile/modules/plugin-area: PluginAreaModule.kt/.swift, Areas, AreaPipe,
               PluginAreaView): an engine group, a spare engine, one MethodChannel per area
  │  dev.opencord/plugin_area: setup, batch, hostReply, back ↔ ready, input, status, hostCall
  ▼
Dart (mobile/flutter_module: area.dart, channel.dart, phone_host.dart, overlays.dart)
  └─ BlocksView from opencord_blocks, at a 44-point touch size
```

- **What JavaScript does:** opens a view on the renderer's first context input; pumps batches to the area that owns them, holding early ones until the view's id is known; answers host calls (images, fonts, users, pickers, uploads, the link question, copy, opening channels, sounds) with the phone's own controls; tells the plugin `pause` and `resume`.
- **Back:** Android's back asks the area first, while its screen is in front (a sheet pushed over it takes its own back). It closes the plugin's top dialog, modal or sheet, then asks the plugin's `app.on_back`, and leaves the screen only when neither went back. iOS's swipe-back is off while either could: a shown area holds it (`swipeBack.ts`) and the server screen turns its stack gesture off.
- **Drags:** on a phone, the sidebar's swipe is off while a plugin channel is in front; the header's sidebar button opens it.
- **A plugin channel has the whole screen:** no tab bar and no voice bar under it, in a call or not; the way back to the call is the sidebar.
- **Activities have their own page** (`ActivityPage`, route `server/[serverKey]/activity/[sessionId]`), shown over the call: the plugin's screen under a header with its name, the call's channel, a way back to the call and its menu (Close, End activity). The call shows a running activity as a tile, and the control bar's Activities button is on, as Mute is, while one runs: pressed then, it offers Open activity (one entry per activity when several run), Change activity (the picker) and Close activity (it ends for everyone, for its starter or who manages the channel). The tile, Open, or starting one from the picker opens its page. Going back keeps the activity open, paused; Close, its end or leaving the call closes it, and the page goes too.
- **The engine is warmed** while a server with plugins is open or this device is in a call, and dropped 60 seconds after.

### Building the Flutter module

`mobile/scripts/build-flutter.sh android|ios [--release]` builds `mobile/flutter_module`:
- **Android:** AARs into `flutter_module/build/host/outputs/repo`. Debug is x86_64 only, for the emulator; release is arm64 and x86_64. The config plugin `mobile/plugins/withPluginArea.ts` adds that repository and Flutter's to the Gradle build.
- **iOS:** unsigned frameworks into `mobile/modules/plugin-area/ios/Frameworks` (the app that embeds them is signed when it's built).

CI's Phone jobs install Flutter and run it before building the app. `PLUGIN_GATES=1` compiles in Stage A's measurements (`flutter_module/lib/src/gates.dart`).

The APK holds only arm64 and x86_64, the processor types the core is built for, and its native libraries are compressed (`useLegacyPackaging`): the Flutter engine adds about 9 MB to the download instead of 18.

### Hand checks for real phones

None of these has been run on a real phone, and **none on an iPhone**. "Emulator" means it was run on the Android emulator against a local server (the plugins M4 ledger, Task 16).

| Check | Android | iPhone |
|---|---|---|
| Open a plugin channel; open its modal; close it with its button and with back | emulator | not run |
| Type in a plugin's text field with the keyboard up: the whole sheet stays above it | emulator | not run |
| The iPhone's swipe-back with a plugin's modal open | — | not run |
| Rotate with a plugin screen open: it redraws and keeps its state | emulator | not run |
| Switch the theme, then the font size, with a plugin screen open | not run (Android restarts the app on a font change) | not run |
| A plugin's image, user, rich text, file picker and upload, link, copy and sound | emulator | not run |
| Start an activity in a call; draw; put the call away and bring it back: the drawing is there | emulator | not run |
| End an activity: `This activity ended`, then the grid | emulator | not run |
| Two phones in one call: the other sees the tile and every stroke; the other ends it | not run | not run |
| A plugin turned off and on: the open channel says it's unavailable, then opens | not run | not run |
| The tablet: the channel list beside a plugin screen; an activity at tablet width | not run | not run |
| A call from another app arrives while an activity is open | not run | not run |
| The app killed in the background, reopened on a plugin channel | not run | not run |
| The members sheet (chat header on phone, 3rd column on tablet): search, presence indicators, role groupings | fake world | not run |
| Member profile: avatar with presence, role chips, member-since date, identity key, copy fingerprint, volume and mute | fake world | not run |
| The server button: header button on Android, search tab bar slot on iOS while inside a server | fake world | not run |
| Server settings sheet: member and online counts, Hosting row ("Open on a computer"), Leave server | fake world | not run |
| Profile page: avatar photo picker and square crop, display name, status picker (Online, Idle, DND) | fake world | not run |
| Voice & audio settings: noise suppression, volume sliders, microphone test with live LevelMeter | fake world | not run |
| Sounds settings: soundboard volume and mute toggle, voice sound cues toggles | fake world | not run |
| Storage and logs: media cache calculation and clear cache, session log export | fake world | not run |
| Voice cue timing: deafening and undeafening each play one sound against a real server | not run | not run |
| Full-screen video playback with native controls | fake world | not run |
| Audio file playback with seek scrubber | fake world | not run |
| Text file preview modal up to 256 KB | not run | not run |
| Autocomplete for text channels (`#`) | fake world | not run |
| Autocomplete for members (`@`) and emoji (`:`) | not run | not run |
| Emoji picker sheet with categories and search | fake world | not run |
| Syntax highlighted code blocks in common languages | not run | not run |
| Reconnecting banner with `Retry now` and disabled composer | not run | not run |
| Server identity changed screen with fingerprint comparison | fake world | not run |
| Invite sheet with copy link | fake world | not run |
| The system share sheet opened from an invite | not run | not run |
| Switcher search across channels, servers, and members | not run | not run |
| Text chat in a voice channel, open as a sheet | fake world | not run |
| Multi-client chat sync against a real server with desktop beside it | not run | not run |
| Messages tab, private chat, friends, requests, the words sheets, privacy (screens only) | fake world | not run |
| Private messages, Scenario 1: a friend request with one side offline (docs/private-messages.md) | emulator | not run |
| Private messages, Scenario 2: messages both ways with one side offline | emulator | not run |
| Private messages, Scenario 3: the phone as a second device of a desktop's identity, approved on the desktop | emulator | not run |
| Private messages, Scenario 3: the desktop as a second device of the phone's identity, approved on the phone | emulator | not run |
| Private messages, Scenario 3b: comparing words, and an unapproved copy of the identity | emulator | not run |
| Private messages, Scenario 4: the desktop moves a chat, the phone taps **Move too** | emulator | not run |
| Private messages, Scenario 5: message requests on and off | emulator | not run |
| Private messages, Scenario 6: blocking | emulator | not run |
| Private messages, Scenario 7: both apps killed mid-conversation | emulator | not run |
| The private messages key after a reinstall, and after the app's data is cleared: what the Messages tab and any notice show | emulator | not run |
| Running a server: Roles list and a role's page (colour swatches, switches, Not set) | fake world | not run |
| Running a server: drag a role to reorder it; only roles below yours have a handle | not run | not run |
| Running a server: Channels list, a text and a voice channel's page, Permissions and one overwrite | fake world | not run |
| Running a server: drag a channel under another category, out of every category, and a category as a block | not run | not run |
| Running a server: Overview, Voice & video, Commands | fake world | not run |
| Running a server: Upload settings (add, remove, Block programs), Private messages | not run | not run |
| Running a server: Soundboard settings and sounds, a sound's page | fake world | not run |
| Running a server: the trim screen (system file picker, waveform, window handles, Play, Upload) | not run | not run |
| Running a server: Members, Invites | fake world | not run |
| Running a server: Bans, Unban, and Kick and Ban from a profile with a reason | not run | not run |
| Running a server: a change on the phone seen on the desktop as another admin, and the reverse (roles, channels) | not run | not run |
| Running a server: the pages in the light theme and at tablet width | not run | not run |
| Plugins: the list, a plugin's page, its settings and log, installing from a package on the phone | fake world | not run |
| Plugins: install `examples/plugins/` packages from a file pushed to the emulator, configure one, crash and restart it, read its log, create its channel, uninstall it with its data | not run | not run |
| Plugins: as another admin on the desktop, a review opened and backed out of on the phone is left alone; a permission only the desktop admin can grant stays on after the phone changes another | not run | not run |
| Plugins: the log scrolls up to load older lines and follows new ones only at the bottom | not run | not run |

## Using the app

### Installing it

- **Android 8.0 and up:** download `opencord-android.apk` from a release on GitHub and open it on the phone. Android asks to let your browser or files app install apps; allow it once. A newer APK installs over the old one and keeps your identity and servers. (A release carries the APK once it is signed with Opencord's key: docs/releasing.md, "Phone apps".)
- **iPhone (iOS 16.4 and up):** download `opencord-ios-unsigned.ipa` from a release. It isn't signed, since Opencord isn't on the App Store yet, so install it with a sideloading app such as [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io), which signs it with your Apple ID. With a free Apple ID the app has to be signed again every 7 days; the sideloading app can do that for you. TestFlight comes later.

### Your identity

The first screen offers **Create an identity**, which asks only what people should call you, or **Import a backup**, a backup file made by the desktop app or by the phone. The identity is a key kept in the phone's keystore (Android) or keychain (iOS), not an account: back it up from **You → Back up your identity**, or losing the phone loses it.

### Servers

- **Add one** with **+** on the Servers tab. Paste an invite link (`opencord://…`) or type `host:port`. Opening an invite link on the phone opens this sheet too. A server with a self-signed certificate shows its fingerprint first; trust it only if it matches the one the server's owner gave you. A new server's first member pastes its **claim token** (under the field) to become its owner.
- **The list** shows each server's last message, unread and mention counts, and whether it is connected. A server you're in voice on shows the speaker beside it. Long-press a server to mark it as read, retry its connection, copy its address or leave it.

### Inside a server

- **The channel list** fills the screen: text channels, voice channels with who is in them, and what music plays.
- **Opening a text channel** slides the list away. Swipe right from the left half of the chat, or tap ☰, to bring it back as a sidebar; tap the chat, or swipe left, to close it. Back from the sidebar goes to the full list.
- **Chat:**
  - Type in the field at the bottom. It grows up to six lines, and the messages don't move while you type.
  - The clip button attaches photos and files.
  - Long-press a message to **Copy text**. On your own messages you can also **Edit** it, and **Delete** it, which people with the Manage messages permission can do to anyone's.
  - Scrolling down closes the keyboard. **Jump to latest** brings you back to the newest messages.
  - **Syntax highlighted code blocks:** fenced code blocks (` ```lang `) render with syntax highlighting for common languages using highlight.js with dark and light themes (blocks over 400 lines or 20 KB stay plain).
  - **Autocomplete:** typing `@` suggests matching server members (up to 8 matches); typing `#` autocompletes text channels; typing `:` suggests emoji.
  - **Emojis:** the smiley button opens the emoji picker sheet with Unicode emojis, organized by categories with quick search and recently used emojis.
  - **Media & Previews:**
    - **Videos:** MP4 and common video attachments show a video player tile with playback duration. Tapping downloads the file and opens one full-screen `VideoView` in a modal with native controls.
    - **Audio files:** audio files (MP3, OGG, M4A, WAV, FLAC) download on tap, then play directly in the chat row with play/pause, position timer, and an interactive seek scrubber.
    - **Text previews:** text files from the desktop's preview list, up to 256 KB, offer an in-app selectable monospace text preview modal with share.
  - **Text in voice channels:** voice channels with text enabled display a **Chat** button in the call header, opening the channel's chat pane as a sheet over the call on phones and as a side column on tablets.
  - **Reconnecting & Identity changes:**
    - When a server is reconnecting or has failed with `Incompatible`, a connection banner appears above messages with a **Retry now** button (no retry after a rejection, kick or ban); messages remain visible at 60% opacity with composer disabled.
    - If a server's identity key changes, chat is greyed out and a full-screen **Server identity changed** warning opens showing trusted vs present fingerprints, with buttons to **Disconnect** or destructive **Forget server**.
  - **Invites:** generate instant invite links with custom expiration (1 hour, 1 day, 7 days, Never) and max uses (1, 5, 10, 25, 100, No limit), with quick **Share** via the system share sheet and **Copy** to clipboard.
  - **Switcher / Search:** tap search to find channels on every server, the servers, and members of the last opened server, ranked by prefix, then word prefix, then substring, instantly navigating on tap.
- **Voice messages:** hold the mic beside the field to record, and let go to send. Slide left to cancel, or slide up to lock the recording and keep both hands free; a locked recording can be stopped and heard before it is sent. Voice messages play in the chat at 1×, 1.5× or 2×.
- **Members:** tap the people button in the chat header (or view the 280 pt right column on tablet width ≥ 1000 pt). Members are grouped with voice participants first (`In this voice channel`), followed by hoisted roles in hierarchy order, then `Online` and `Offline` (collapsed after 30). Tapping a member opens their profile with their avatar, status badge, role chips, `Member since` date, identity key fingerprint with copy button, and local volume and mute controls.
- **The server button and settings:** on Android, tap the three-dots menu button in the header (or tap the server's name in the channel list). On iOS, while inside a server, the tab bar's Search tab transforms into the `Server` tab. Both open the server settings sheet with server icon, name, member and online counts, the Hosting row (`Open on a computer` for the owner, or, with voice on, a member who can manage the server or the music; later plans register additional admin rows), and `Leave server`.

### Running a server

The server sheet (the server button, then a row) has a page for each part of running a server. A row shows only to someone who may open it, the desktop's rule; the server checks every change again, and its refusal is a toast with its own words, with the control back where it was. A setting that is a switch, a choice or a slider saves when you touch it (a slider when your finger lifts); text (names, descriptions, topics) saves with **Save** in the header. Losing the permission closes the page with `You no longer have access to this.`

| Row | Who sees it | What it holds |
|---|---|---|
| Overview | Manage server | The icon (**Add a picture**, **Change**, **Remove**), name and description, **Open to anyone with the address**, and the address and fingerprint with **Copy address** and **Copy fingerprint**. |
| Voice & video | The server has voice, and Manage server | The screen share cap (resolution, frame rate, viewers per stream), cameras (allowed, how many at once), **Highest voice bitrate**, and the AFK channel and **Move idle people after**. |
| Commands | Manage server | Every command on or off, grouped by where it comes from. |
| Soundboard | The server has voice, and Manage server or Manage soundboard | With Manage server, the soundboard's switches, cooldown and **Most sounds**. With Manage soundboard, the sounds, **Upload sound** and **Preview**. A sound's page has its name, emoji, volume and **Delete sound**. |
| Private messages | Manage server | **Private messages** and **Only between friends**; when the server's config file turns them off, the first switch is off and disabled. |
| Channels | Manage channels | See below. |
| Roles | Manage roles | See below. |
| Members | Kick members, Ban members or Manage roles | Everyone on the server, searched by name; a tap opens their profile. |
| Upload settings | Manage server | The blocked file types: add one, remove one, **Block programs**. |
| Invites | Manage server | The invites with who made each, its uses and when it ends; **Create invite** opens the invite sheet; a row's menu has **Copy link**, **Copy code** and **Revoke invite**. |
| Bans | Ban members | Who is banned, since when and why, with **Unban**. |
| Plugins | Manage plugins | See below. |

Hosting stays on the desktop (its row says `Open on a computer`), and so do dev tokens.

- **Channels:**
  - The list is the channel list's order (channels with no category, then each category with its channels), a handle on every row. Dropping a channel under another category moves it there, then every channel's position is sent from the list as it is then; a category moves with its channels and only to another category's edge.
  - **+** in the header makes a channel (text or voice, its name, a topic for text, its category) or a category. A channel's page has its name, topic, category, for a voice channel the bitrate, user limit and **Text chat in this channel**, then **Permissions** and **Delete channel** (asked first).
  - **Permissions** lists the roles and members with their own settings (`@everyone` first) and **Add role or member**; one of them lists the permissions a channel can allow or deny, each **Deny**, **Inherit** or **Allow**. A setting that becomes empty is removed, not saved.
- **Roles:**
  - The list shows each role's colour and member count, `@everyone` last. A role below your own highest (all, for the owner) has a handle; dropping one sends the new order of the roles you may move. `@everyone`, a plugin's role and a role at or above yours can't be moved or edited.
  - A role's page has its name, **Colour** (a set of twelve swatches, new on the phone), **Display separately**, **Allow anyone to @mention it**, **Maximum file size**, **Copy role ID**, every permission as a switch and **Delete role**. A permission you don't hold is disabled.
  - A role's permissions are kept as the exact bits the server holds (a decimal string; the phone never does arithmetic on them), so a role saved from the phone keeps bits it has no name for.
- **Members:** under a profile, wherever it opens, **Edit roles** (the roles you may give: below your own, not `@everyone`, not a plugin's; giving one also needs every permission it carries), a **Reason (optional)** field and **Kick** and **Ban**, each asked first with the desktop's words and sent with the reason. Nothing shows for yourself, the owner, or someone whose highest role is at or above yours.
- **Trimming a sound:** **Upload sound** picks an audio file and opens it in the trim screen: its waveform with a window of up to 5 seconds, dragged by its body or either edge, **Play**, **Normalize loudness**, **Volume**, a name of 2 to 32 characters, an emoji and **Upload**. The file is closed on upload, on **Cancel**, on back, and when the app has been away for more than a minute (`The sound was closed while you were away.`).

### Private messages

The phone has the desktop's end-to-end encrypted private messages and friends (docs/private-messages.md): the same core, the same keys and the same words. The phone is a device of its own: a phone that imported a desktop's identity has no chat key until one of your other devices approves it.

- **The Messages tab,** between Servers and You. Its badge counts unread messages in chats that aren't muted.
  - At the top: a `Message requests` row with its count, when someone who isn't your friend wrote first, and the notices about your own devices (below).
  - Then your chats, newest first: avatar, name, the last message, its time, the unread count, and a bell with a line through it when muted.
  - Swipe a chat right for **Read**, left for **Close** (it comes back with the next message). Long-press it for **Mute notifications**, **Close conversation** and **Block**.
  - The header's button opens **Friends**. On a tablet the list and the open chat are side by side.
- **Friends:** **Online**, **All**, **Pending** (incoming requests to accept or decline, sent ones to cancel, and a `Spam` section) and **Blocked** (to unblock).
- **Starting a chat:** a member's profile on a server has **Message** and **Add friend** (`Pending` once sent, `Friends` after). **Message** is missing where the server doesn't carry private messages, and where it carries them only between friends, for anyone who isn't your friend.
- **A chat** works as a server's chat does: the field, long-press to **Copy text**, **Edit** or **Delete** your own. A message waits with a clock until it's sent; one that couldn't be sent says `Not sent. Tap to retry`. Older messages load as you scroll up.
  - The header shows the lock, or a shield once you've compared words. Its `⋯` menu has **Mute notifications**, **Block** and **Remove friend**.
  - A message request has **Accept**, **Ignore** and **Block** in the field's place.
  - Where the server carrying the chat changed, a line names the new one. When the other side moved the chat, a card offers **Move too**. The phone can't move a chat itself yet (Not there yet).
- **Comparing words:** the lock opens **End-to-end encryption**: 16 words in a 4×4 grid, **They match** and **They don't match**. When their keys change, the chat says so in the field's place, with **Compare words** and **Use new keys anyway**; nothing is written to the new keys until you choose.
- **Your own devices,** at the top of the Messages tab, with the desktop's words:
  - On a phone that has your chats, another device signed in as you with other keys shows `A device signed in as you with different keys. Approve it only if it's yours.` **Approve** shows the 16 words to compare with that device (`Approve this device`); **They match** gives it the keys to your chats. **Not mine** refuses it.
  - On a phone that has no chats yet while another of your devices has: `Your other devices use different keys. Approve this device on one of them so they share your chats.` Until it's approved the phone sends nothing. Tap **Approve** on the other device and **Compare words** here: both show the same 16 words (here with **They match** off). **They match** on the other device sends its keys; the notice here becomes `Your device ABCD wants to give this device its keys.`, and **Compare words** opens `Take its keys`, where **They match** takes them. **Keep new keys** stops waiting instead and keeps this phone's own keys, until the app starts again.
  - A device is named `Your device` and the first four characters of its id.
- **Privacy:** **You → Privacy** has **Friend requests** and **Message requests**. Each switch saves when you touch it.
- **The keys stay on the phone.** The private messages are kept in a database sealed with a 32-byte key in the phone's keystore (Android, through expo-secure-store's encrypted storage) or keychain (iOS, `AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY`), under the desktop's name for it, `opencord.private.key`. If that key can't open the database, the phone says once `Your private messages on this device couldn't be opened, so this device starts fresh. New messages will arrive normally.` Your identity is kept; this phone's chat history is lost. What a reinstall does to the key on each system is a hand check (below).

### Plugins

The **Plugins** row (Manage plugins) is the desktop's Plugins page, in the desktop's words.

- **The list:** **Installed plugins** (icon, name, version, whether it is running, stopped or crashed), then any reviews **Waiting for review**, each with **Review** and **Retry**. **Choose a file** in the header picks a package from Files (any file type; the server says what isn't a plugin). The phone refuses one over the server's limit before reading it: `This package is over the server's limit of <N> MB.` The phone learns that limit from the server's first refusal, so until then it only refuses over 500 MB, and the limit is asked about afresh every ten minutes.
- **The review** shows what is being installed (`Install <name>` or `Update <name>`, with `This replaces <name> <version> by <author>`), who signed it (`Verified: github.com/…`, `Signed`, `Unsigned: anyone could have changed this plugin. Install it only if you trust where it came from.`, or `GitHub publishes a different key`, always above the button), its permissions as switches, the hosts it may reach, its settings and its licence (`I accept the licence` first when it has one). A permission you can't grant yourself shows with a note and can't be turned on. One the plugin already holds stays on and is sent, because the server replaces the whole list. Closing the review any way but **Install** (Cancel, back, swiping it down) throws it away on the server, but only a review this app uploaded; another admin's, or a dev push, is left for them. **Cancel** always discards. **Retry** on a waiting review discards it and picks the package again.
- **A plugin's page** is one page: **Overview** (version, author, GitHub, licence, signature, key fingerprint, installed and updated, storage), **Permissions** (a switch each; each switch sends the whole granted list), **Settings**, **Running** (a switch) and **Restart**, **Log**, and **Uninstall** (a switch **Also delete its data and files**, then a question). A plugin that crashed says `Plugin has crashed` with **Start again**.
- **Settings** has a row for each kind of field: text, number (`Must be a valid number`), switch, a choice, a role, a channel or a member (`Select role...`, `Select channel...`, `Select user...`) and a secret. A required one is marked `*` and keeps **Save** (or **Install**) off until it is filled. Only what changed is sent. A secret is never shown or kept on the phone: a saved one shows as `••••••` with **Replace**, and saving other settings leaves it alone. In an update's review the settings start from the installed plugin's.
- **The log** shows the newest 100 lines (older ones load as you scroll up), new ones as they are written while the page is open and the app is in front, at most 1,000. It follows new lines only while it is scrolled to the bottom. **Share** sends the lines as text.
- **Plugin channels:** **+** in Channels also offers each plugin channel type (under Voice) with its description; one chosen makes the channel through its plugin, with a name and a category.

### Voice

- **Join** from a voice channel's page. Mute, deafen, the soundboard and leave are at its foot.
- **While in voice**, a bar shows the channel (and what music plays) above the tab bar, and floats above the field in a chat. Tap it, or pull it up, to open the call, which fills the screen; pull the call down to put it away. While an activity runs, the call's Activities button is on and opens a menu to open, change or close it.
- **Tap a person** to set how loud they are for you, or to mute them for you alone.
- **Moderating a call.** Under a person's profile (a tap in the call, or the members list) the actions you may take show, as on the desktop: **Server mute** and **Server deafen** (switches, on when set), **Move to** (the voice channels you may move people into, not their own), **Disconnect**, and **Block from music** or **Unblock**. Each needs its permission in *their* channel, and you must outrank them (the owner outranks everyone; nobody acts on the owner). Mute, deafen, move and disconnect work on yourself too, as on the desktop; the music block does not.
- **Priority speaker.** With the permission in the channel, press and hold the mute button: priority speaker is on while your finger is down, with a tick and the label **Priority speaker**. It lets go when you lift, when the press is cancelled, when the app leaves the front, and when you leave the call.
- **Connection.** The signal-bars button in the call's header (three bars: ping under 150 ms and loss under 2 %; two from 150 ms or 2 %; one from 300 ms or 8 %) opens **Connection**: the ping over the last five minutes, average and last ping, packet loss, jitter and the voice node. Before the first measurement it says **Waiting for the first measurement.**
- **Getting back in.** When this device is out of a call it didn't leave, a bar where the call bar would be says why and offers **Reconnect** or **Dismiss**: `Opencord closed while you were in <channel>.` (once, at the next start), `Your call in <channel> moved to another device.`, or `Couldn't get back into <channel>: <the server's reason>`. Leaving on purpose offers nothing.
- **Video.** A person's camera fills their tile (square, with their name over a dark strip). At most 4 videos decode at once, so beyond them a tile keeps the person's avatar. A screen share running in the channel shows as a tile; tap it to watch (it opens a page with the picture, a volume and a mute for it, and stops when you leave the page). Going to the background stops decoding and your camera, and a screen share keeps going.
- **Your camera.** The **camera** button shows when the phone can send one, the server allows cameras and you may use video. The first time asks for the camera, and a refusal says how to allow it. Your own picture is a small preview you can drag to a corner (a button flips front and back). The phone sends two sizes (180p and 360p), never 720p. When another app takes the camera or it fails, it turns off and a message says so.
- **Sharing your screen.** The **screen** button shows when the phone can and your access allows. Android asks for the system's consent, then shares at 720p and 30 fps at most, with the screen's sound on Android 10 and up (not Opencord's own). iPhone starts a broadcast from the system picker (or Control Center) through Opencord's broadcast extension, with no sound for now, and only on a device: a simulator has none. When the system ends the share, the button turns off and says so.
- **Voice keeps going** with the screen off or another app in front. Android shows a notification while it does.
- **The soundboard** plays a sound for everyone in the channel. Long-press one to **Preview** it for yourself, or to make it a favourite.

### Music

In a voice channel with music, **Music** opens the player at half height; pull it up for the whole queue. It shows what plays, with play and pause, skip, seek, shuffle and repeat, and your own music volume. Below that:
- **Up next:** swipe a song away, or long-press it to move it;
- **Search:** finds songs to add;
- **Recently played.**

The upload button sends audio files from the phone for the server to play, with progress, cancel and retry.

### The You tab

- **Your profile:** tap the top card to open the **Profile** page:
  - **Profile picture:** your avatar at 96 pt with **Edit** to take a new square photo or pick one from the library (with crop), or remove it. When updated, the picture uploads to each connected server, catching up offline servers on their next connect.
  - **Status:** choose between **Online** (*Shown as online*), **Idle** (*Away for now*), or **Do not disturb** (*No notifications*). Your status badge updates everywhere and syncs across servers.
  - **Display name:** change your public name across all servers.
  - **Your identity:** view your key's monospace fingerprint with **Copy public key**, and back up your identity key to a passphrase-encrypted file.
- **Voice & audio:**
  - **Noise suppression:** choose between **Off** (*Sends the microphone as it is*), **Standard** (*Removes steady noise; very light*), or **High** (*Also keyboards and dogs; heavier*). On lower-end hardware, if High noise suppression drops frames, it automatically falls back to Standard with a notification.
  - **Volume:** adjust **Input volume** (microphone gain) and **Output volume** sliders from 0 % to 200 %.
  - **Microphone test:** tap **Test** to hear your microphone loopback and observe the live accent-colored **LevelMeter** bar (−60 to 0 dBFS). Audio routing automatically configures for recording, and the test safely stops when joining a call, leaving the page, or backgrounding the app.
- **Sounds:**
  - **Soundboard volume:** control how loud soundboard sounds and previews play (0 % to 100 %), with a toggle to **Mute all soundboards**.
  - **Voice sounds:** toggle individual voice sound cue groups heard only by you: *Joining and leaving*, *Others joining and leaving*, *Mute and unmute*, and *Deafen and undeafen*.
- **Storage and logs:**
  - **Media cache:** calculates the total size of cached thumbnails, pictures and voice messages kept on device. Tap destructive **Clear media cache** (confirmed with a prompt) to wipe cached files while preserving active downloads.
  - **Logs:** **Export this session's log** shares it through the system share sheet (never containing passwords, keys, or messages; the device model shows as `unknown` until the core init signature accepts device metadata). If the previous session ended unexpectedly, an option to **Export the last session's log** is provided.
- **Privacy:** **Friend requests** (*Let people send you friend requests.*) and **Message requests** (*Let people who aren't your friends message you.*), each saved when touched (see "Private messages").
- **Appearance & Music:** switch theme (**System**, **Light**, or **Dark**); under Music preferences, set your personal music volume, **Mute music**, and **Lower music while people talk**; and view the app and core versions.

### Not there yet

| What | When |
|---|---|
| Notifications when the app is closed | A later plan, with a push relay on the server. Private messages too. |
| Moving a private chat to another server from the phone | Later: the phone answers a move with **Move too** but has no relay menu to start one. Move it from the desktop. |
| A private chat's unsent text kept when the app is killed | Later: the phone's field doesn't keep a draft across a restart (the desktop's does). A message already sent and waiting is kept by the core and goes after the next start. |
| Hosting settings (domains, Lavalink, local songs, storage), and dev tokens | The desktop. |
| A list of your own uploaded songs | Later: the server can't list a member's uploads yet. |
| Trusting a server again after its certificate changed | Later. Until then, forget the server from the identity changed warning and add it again. |

## Developing

### Once per machine

- **Node** 26 (`mobile/.nvmrc`) and **Yarn** 1.22.
- **Java** 17.
- **The Android SDK:**
  - with **NDK 27.1.12297006**, React Native 0.88's;
  - `mobile/scripts/env.sh` points at `$ANDROID_HOME`, or `~/sdk/android` when it isn't set.
- **Rust:**
  - the targets `x86_64-linux-android` and `aarch64-linux-android`;
  - on a Mac, also `aarch64-apple-ios` and `aarch64-apple-ios-sim`;
  - `cargo install cargo-ndk --locked`.
- **Emulators:** the phone emulator is `Pixel_7` (API 33, x86_64). `yarn emulator tablet` makes `Pixel_Tablet` from the same system image the first time.
- **Dependencies:** `cd mobile && yarn install`.

Every `yarn`, `npx`, `ubrn`, `adb`, `emulator` and Gradle command for the phone apps starts with `source mobile/scripts/env.sh &&`.

### Commands

From `mobile/`:

| What | Command |
|---|---|
| Build the core for the emulator (x86_64, debug) and regenerate the bindings | `yarn core:android` |
| The same, both ABIs in release (what CI ships) | `scripts/build-core.sh android --release` |
| Regenerate the bindings from the newest Android build | `yarn core:bindings` |
| Are the committed bindings current? | `scripts/check-bindings.sh` |
| Start an emulator | `yarn emulator` or `yarn emulator tablet` |
| Build and install the app | `yarn android` (first build about 15 minutes, then a couple) |
| The same on the fake world | `yarn android:fake` |
| Metro, for an installed build | `npx expo start --dev-client`, then `adb reverse tcp:8081 tcp:8081` |
| Type check, lint, tests | `yarn typecheck && yarn lint && yarn test` |
| Licences of production packages | `yarn licenses:check` |
| Screenshots of the running app | `scripts/screens.sh <task> <name>=<route> … [--tablet]` |
| The app icon, from Inter | `yarn icons` |

`.github/check.sh mobile` runs the facade's clippy and tests, the bindings check, and the app's checks. It needs an Android build of the core first, since the bindings are generated from one.

### Generated files

Never edit these by hand: regenerate them, and commit them with the change that caused it.

- **The bindings:**
  - `mobile/packages/core-native/src/generated/`
  - `mobile/packages/core-native/cpp/generated/`
- **The turbo-module glue ubrn writes beside them:**
  - `src/index.tsx`, `src/NativeCoreNative.ts`
  - `cpp/opencord-core-native.{cpp,h}`
  - `android/` (`build.gradle`, `CMakeLists.txt`, `cpp-adapter.cpp`, the Kotlin module and package, the manifest)
  - `ios/CoreNative.{h,mm}`
  - `CoreNative.podspec`

  It names the ABIs, so it always comes from the targets in `ubrn.config.yaml`. `scripts/build-core.sh` takes care of that, even after a one-ABI debug build.
- **Not committed:**
  - `mobile/android` and `mobile/ios`: `expo prebuild` makes them from `app.config.ts`;
  - the Rust libraries ubrn copies into the package (`jniLibs`, the xcframework);
  - the icons are committed, but `yarn icons` remakes them.

### A server for the emulator

Run one on this machine with `cargo run -p opencord-server`. The emulator reaches it at `10.0.2.2:7710`. Its certificate is self-signed, so adding it goes through the trust step.

### Voice on the emulator

- **The other side:** a voicebot in the same channel plays a tone and, when it stops, reports what it heard from each user: `cargo run -p opencord-voicebot -- --server "<invite>" --tone 440 --seconds 60`. The phone shows it speaking while its tone arrives.
- **The microphone:** the emulator (`yarn emulator` starts it with `-allow-host-audio`) records this machine's default input. To give it a voice, play speech into a null sink and move the emulator's capture there:
  - `pactl load-module module-null-sink sink_name=oc_null`;
  - `espeak-ng -w speech.wav "…"` and `paplay --device=oc_null speech.wav`;
  - `pactl move-source-output <qemu's index from pactl list short source-outputs> oc_null.monitor`;
  - afterwards, move it back and `pactl unload-module` the sink.

  The core's noise suppression removes a steady tone, so it has to be speech. The emulator's microphone arrives very quiet (about −61 dBFS at its peak), so loudness is checked on a real phone.
- **The core's logs** don't reach logcat. A panic on one of its threads is silent: look at what the system logs around it, such as AAudio opening and closing streams (`adb logcat | grep AAudio`).

### Without a server

`yarn android:fake` (or `EXPO_PUBLIC_FAKE_CORE=1` when starting Metro) runs the app on `FakeCore`'s fixed world, which uses its own identity:
- **Night Owls:** connected, with chat, voice and music.
- **Rust Club:** reconnecting.
- **Weekend Raid:** refused.

`EXPO_PUBLIC_FAKE_SCENARIO=empty` starts with no identity and no servers.

### iPhone hand checks

Certain features require manual verification on physical iOS hardware:
- **Installing a plugin from Files:** on Plugins, **Choose a file** opens Files; a package picked there (including one with spaces or non-ASCII letters in its name, and one from iCloud Drive) reaches the review. A **Number** setting's keypad has a minus sign (`numbers-and-punctuation`), and a secret's field offers no AutoFill or suggestions.
- **Priority speaker and the Swift that makes it:** `modules/voice-service/ios/HoldGestureModifier.swift` and the ExpoUI pod dependency were written on Linux and never compiled. Build on the Mac; then, with the right permission, hold the mute button (it must hold while the finger is down, let go on lift and on a swipe away, and not toggle mute afterwards), put the app in the background while holding.
- **The reconnect bar:** in a call, kill the app, open it again: the bar offers the call once; **Reconnect** rejoins.  On iOS the bar floats above the tab bar (its place is a guess, never seen).
- **Photo picker and crop:** select a picture from the camera and Photos library, verify the 1:1 square crop interface, and check that the resulting avatar uploads and scales correctly.
- **Microphone test with audio routing:** verify the microphone loopback test works through the built-in speaker/earpiece, and test switching between AirPods or Bluetooth audio devices (audio session activation and switching).
- **High noise suppression on older iPhones:** verify audio performance and frame latency with High noise suppression on older hardware (e.g., iPhone 11), ensuring graceful fallback to Standard if audio threads lag.
- **Voice cue sounds:** confirm Join, Leave, Mute, Unmute, and Deafen cues play audibly with headphones and that Leave does not clip before audio session deactivation.
- **Voice cue timing against a real server:** confirm that deafening and undeafening each play one single sound on both iPhone and Android against a real server, verifying that the 50 ms / 100 ms debounce hold prevents double sounds.
- **Video player & Picture in Picture:** open a video attachment from chat into the full-screen player, verify playback controls and audio track playback, and test Picture-in-Picture transitions when swiping to background.
- **Share sheet with invite:** open the Invite sheet, tap **Share**, and verify the native iOS `UIActivityViewController` opens with the server link and recipient options.
- **Emoji sheet with keyboard interaction:** open the emoji sheet from the composer, verify smooth sheet presentation without layout jumps, and ensure seamless transition when tapping into the text input to raise the iOS keyboard.
- **The private messages key after a reinstall:** with a few private chats on the iPhone, delete the app and install it again, import the same identity, and note whether the keychain kept `opencord.private.key` (iOS can keep keychain entries across a reinstall) and what the Messages tab shows: the earlier chats, an empty list, or the fresh-start sentence. Then restore an encrypted backup of that iPhone onto another iPhone, where `AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY` is meant to leave the key behind, and note the same. Record what happened; none of it has been run.
- **Scenario 3 with an iPhone** (docs/private-messages.md): the iPhone imports a desktop's identity and is approved from the desktop, both showing the same 16 words; then the reverse, a desktop importing the iPhone's identity and approved from the iPhone. Messages from a third person reach both only after approval.

### Android's minimum is 8.0

The app needs Android 8.0 (API 26), AAudio's first version, which cpal needs for sound: linking against API 24 fails on `-laaudio`. `expo-build-properties` sets the app's `minSdkVersion` to 26.

### iOS's minimum is 16.4

That is Expo SDK 58's template. `scripts/build-core.sh ios` builds the core for it (`IPHONEOS_DEPLOYMENT_TARGET`). Without that, the C in the core's crates (Opus, ring, SQLite) is compiled for the SDK's own iOS version while Rust links for iOS 10, and the link fails on `___chkstk_darwin`.

React Native is built from source on iOS (`buildReactNativeFromSource` in `app.config.ts`), which makes the first build slower. `@react-native-menu/menu` 2.0.0 imports `"RCTBridge.h"` as a local header, and the precompiled React core doesn't provide it.

The simulator build is for Apple Silicon only: the core's xcframework has `aarch64-apple-ios` and `aarch64-apple-ios-sim` slices, so a simulator build passes `ARCHS=arm64`. (CI builds for phones, where arm64 is the only architecture.) An Intel Mac's simulator would need `x86_64-apple-ios` added to `ios.targets` in `ubrn.config.yaml`.
