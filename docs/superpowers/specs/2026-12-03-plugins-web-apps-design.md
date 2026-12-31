# Plugins: web apps instead of blocks

**Status:** the owner answered the open questions on 2026-12-03 and 2026-12-05 (§2, §17); the design stands with those answers. Nothing is built yet.

**Changed 2026-12-08 (owner; D108):** plugin pages may use any `https` website, scripts included. The website lists (`web.domains`, `web.frames`), the admin's approval and the hash of the agreed list are gone. §7 and §12 describe what is built; where §1–§3, §5, §10, §14–§17 speak of domains, they are history.

**Changes:** `2026-11-07-plugins-design.md` (the approved plugin design).
This document replaces its §11 (client runtime), §12 (blocks), §13.1 and
§13.3 (images and uploads, client side), §16 (rendering on desktop), §18
(the phone) and the client half of §19 (dev mode). It amends §4, §5, §7,
§14.3, §15, §20, §21, §22, §23 and §25. Everything else stands.

## 1. What changes, in one page

- A plugin's screen is now a **web app**: HTML, CSS and JavaScript in a
  `web/` folder of the plugin's zip. It's shown by the system's own web
  view in the plugin area (a custom channel's main area, or an activity's
  tile and large view).
- The **server scripts don't change.** They're still Lua, and they talk to
  each viewer's web app through the same view events as before.
- The page always comes **from the plugin's package**, which is signed and
  reviewed. It's never loaded from a website.
- A plugin may list **websites its web app needs** (its domains). The web
  view can reach those and nothing else. A plugin that lists none reaches
  nothing beyond the viewer's own device.
- **Before a plugin with domains opens,** the viewer sees a popup. It says
  that those websites will see their IP address, and it can be expanded to
  list the websites. The device remembers a hash of the list it agreed to;
  when an update changes the list, the popup says the websites have changed
  (§3, item 10).
- **The page talks to Opencord through `window.opencord`,** which holds only
  what a page needs to reach its plugin's server script. Everything else is
  the standard web platform, with Opencord standing in where a browser
  would show its own UI: dialogs, fullscreen, file choosing and links (§8).
- **The ideas come from Telegram's mini apps** on desktop, Android and
  iPhone: one small message bridge between the page and the app, a private
  origin and storage per app, links leaving through the system browser, and
  checks on where each bridge message comes from. Opencord builds its own
  version; no code, names or text are taken from Telegram (its apps are
  GPL).

**What this opens up:** web apps can use `<canvas>`, WebGL, Web Audio and
any web library a developer already knows. That makes the games, tile maps
and 3D that the old design put off possible without new blocks.

## 2. The owner's decisions (2026-12-03)

1. Plugin screens use the system web view, not Flutter.
2. A plugin's web app may use the network, limited to domains the
   developer lists.
3. Before a plugin channel or an activity opens, the viewer agrees that
   their IP address will be shared, and can expand the popup to see the
   domains.
4. Telegram's desktop, Android and iPhone apps are the model, to learn
   from, not to copy.
5. Web apps replace blocks and Lua client scripts (§3, item 1).
6. Scripts come only from the package (§3, item 2).
7. The popup's answer is kept per device (§3, item 4).
8. The 50 idea test plugins are retired; the two examples and the canary
   test stay (§4).
9. The popup asks once per plugin and list of domains (§3, item 10).

On 2026-12-05:

10. **WebAssembly stays on,** as on Telegram's mini apps and Discord's
    activities, which both run Unity's WebAssembly builds.
11. **`alert`, `confirm` and `prompt` open Opencord's own dialog** in the
    centre of the screen, which the viewer can turn off for that plugin.
12. **Fullscreen fills the plugin's area,** never the screen.
13. **A file input opens Opencord's file picker,** and the chosen file goes
    to the page, all inside the page's sandbox.
14. **The device keeps a hash of the agreed domain list.** When an update
    changes it, the popup says the websites have changed instead of asking
    as if for the first time.
15. **`window.opencord` holds only what the page needs to contact the
    server.** UI functions can be added later.
16. **Each plugin's storage shows in the app's storage settings,** beside
    the media cache, with its size and Clear.
17. **`opencord.readClipboard()`** lets a page read the clipboard after the
    viewer allows it in Opencord's modal. The modal doesn't show the
    clipboard's text, and Opencord reads the clipboard only after **Allow**
    (owner, 2026-12-05).
18. **Files don't pass through memory whole.** An upload from the page
    goes into a temporary file reserved for it, chunk by chunk (the owner's
    way). A file going to the page is streamed from disk in chunks: a
    package file from the cache, a picked file from where it lies, or
    handed to the engine's own file chooser as a path, with no copy at all.
    **Above 64 MB a file comes only in pieces** (owner, 2026-12-07): no
    system web view tells the app how far the page has read, and each keeps
    what the page hasn't taken yet. A request for such a file without
    `Range` gets `416` with `Content-Range: bytes */<size>`; a `Range`
    request, for any file, gets `206` with at most 8 MB of its first range
    (`bytes=N-` is cut to 8 MB). Media elements ask with `Range` already; a
    page that wants the whole file reads it piece by piece. What waits for
    a slow page is then one piece per open request.

## 3. Claude's calls (items 1, 2, 4 and 10 confirmed by the owner)

1. **Web apps replace blocks and Lua client scripts.** They don't sit
   beside them. One way to draw a plugin keeps the app, the docs and the
   tests half the size. `api = 2` marks a web app plugin. An `api = 1`
   plugin's server half still runs (bots, commands), but its channels and
   activities show "This plugin needs an update". *(Confirmed.)*
2. **Scripts only from the package.** Domains are for data, images, media,
   fonts and WebSockets, not scripts. A script from a website would change
   the plugin without a new signature or an admin's review. *(Confirmed.)*
3. **The page is never a website,** unlike Telegram's mini apps. It's
   always the package's `web/` folder, served by the core.
4. **The viewer's agreement is kept on the device,** per server and
   plugin, as a hash of the domain list (owner, 2026-12-05). An IP address belongs to the
   device and its network, so each device asks. *(Confirmed.)*
5. **The admin approves domains too.** Domains show in the install review.
   An update that adds a domain waits for the admin, like a new
   permission. Until then the web view gets only the domains already
   approved.
6. **Browser dialogs become Opencord's dialogs** (owner, 2026-12-05).
   `alert`, `confirm` and `prompt` open a dialog in the centre of the
   screen, headed with the plugin's icon and name so it can't pass for
   Opencord's own. It has "Don't show dialogs from {Plugin}"; once ticked,
   that plugin's dialogs answer at once (`alert` returns, `confirm` is
   false, `prompt` is null) until the viewer turns them back on in the
   plugin's settings row. One dialog shows at a time across the app, and a
   dialog from an area that isn't on screen waits until it is.
   **Fullscreen fills the plugin's area** (owner, 2026-12-05): the page's
   fullscreen element covers the area, never the window or the screen. An
   activity in a small tile moves to its large view first.
7. **Files are chosen through Opencord** (owner, 2026-12-05). A file input
   (`<input type="file">`, its label, `click()` or `showPicker()`) opens
   Opencord's file picker. The files the viewer picks reach the page as
   ordinary `File` objects; the page sees nothing else of the disk. Where
   the engine has its own file chooser hook (Linux, macOS, Android), it
   leads to the same picker. A file reaches the plugin's server script only
   if the page sends it with `opencord.upload`.
8. **Developer tools are on only for dev plugins.** That means plugins
   pushed with a dev token, for admins and the token's holder.
9. **Hot reload reloads the page.** `sessionStorage` survives the reload,
   so a developer can keep state. This replaces `migrate` (old §11.6).
10. **The popup is asked once, not on every open.** It's asked once per
    device, server, plugin and list of domains. After that the plugin opens
    straight away, until the list changes (its hash differs) or the viewer
    removes the agreement. *(Confirmed.)*

## 4. What stays, what goes

**Stays, from milestones 1 to 4:**
- the server runtime and every server API;
- permissions, install, update and signing;
- the Plugins tab, commands, channel types and the plugin channel kind
  with its states;
- activities: sessions, tiles, the picker, the large view, the call
  events;
- views on the server: open, close, events and their limits, uploads, the
  file routes, the image proxy;
- the core's view service and client file cache;
- the phone's React Native screens around the plugin area.

**Goes** (line counts measured on `beta`):

| What | Lines |
|---|---|
| The core's Lua client runtime (`crates/opencord-core/src/views/`, apart from the view service and file cache) | most of 9,800 |
| The block schema and tree diff (`opencord-plugins` `blocks.rs`, view code) | about 2,700 |
| `opencord_blocks`, the Flutter renderer | 7,400, plus 5,900 of tests |
| The phone's Flutter module, and its native wrapper and Expo config plugin | about 1,700 |
| The Flutter toolchain in the phone's builds and CI | — |
| The client half of `opencord.d.luau`, and the client chapters of `docs/plugins.md` | — |
| The client scripts of the examples (`tickets`, `paint`) | rewritten as web apps |
| The 50 idea test plugins | retired *(owner's decision)* |

## 5. The package

```
manifest.lua
server/…            unchanged
web/…               the web app: html, css, js, mjs, json, wasm, data, images
                    (png, jpg, webp, gif, svg), fonts (woff2, woff, ttf,
                    otf), sounds (ogg, mp3, wav, m4a), video (mp4, webm)
assets/…            unchanged (icons for channel types and activities)
SIGNATURE, KEY-ROTATION
```

The manifest's `client = …` becomes:

```lua
api = 2,
web = {
  entry = "web/index.html",
  domains = { "api.example.com", "*.cdn.example.com" },  -- optional
},
```

**Domain rules,** checked at install, and by `opencord-plugin pack`:
- a lowercase host name (IDNs in punycode), optionally starting `*.` for
  any subdomain;
- no bare `*`, IP addresses, ports or paths;
- not `localhost`, nor names under special-use suffixes (`.local`,
  `.localhost`, `.internal`, `.lan`, `.home.arpa`, `.invalid`, `.test`);
- `https` and `wss` only;
- at most 20 domains.

The server's own `domains` (for server internet access, old §10.7) are a
separate list and don't change.

## 6. Where the page comes from

- **A private origin for each plugin on each server.**
  - The core serves `web/` from its file cache, which it fills from the
    Opencord server by content hash, as it does now.
  - The origin's host is `<plugin id>--<12 hex of the server key>`. Two
    plugins, or one plugin on two servers, never share storage, cookies or
    a bridge.
  - The core serves it on a private scheme (`opencord-plugin://`) where
    the engine allows one. On Android it serves an intercepted
    `https://<host>.opencord.invalid`, a name that can never resolve.
- **Opencord's own media through the same origin.** The page can use plain
  `<img src>` for these paths:

  | Path | Serves |
  |---|---|
  | `/_opencord/avatar/<user id>` | A member's avatar |
  | `/_opencord/attachment/<id>` | An attachment the viewer may see, decrypted in memory, never written to disk |
  | `/_opencord/file/<path>` | A public plugin file (old §13.1) |
  | `/_opencord/file-token/<token>` | A private plugin file, through a token |
  | `/_opencord/image?url=…` | An internet image fetched by the server under the server's domains (old §13.1) |
  | `/_opencord/picked/<token>` | A file the viewer picked, to that page only, until the token is 10 minutes old or the view closes (read again for each piece), as plain data (§3, item 7) |

  These answer only image, audio, video and font types; anything else is
  sent as plain data the browser won't run, so a stored file or an
  attachment can never become a script. The core fetches all of these with
  the viewer's credentials, so **the page never sees an Opencord token.** A plugin without domains still has
  every image and file the old design gave it.
- **Every response carries the content policy (§7) as a header** set by
  the core, never as a `<meta>` tag the page could change.

## 7. Network and privacy

### 7.1 The lock

The rule: a plugin's page reaches its own origin and any website over
`https` and `wss`, and nothing over plain `http`. The page itself never
leaves its origin. Three layers keep it:

1. **The content policy header on every response.**
   - Allowed sources:
     - scripts: the origin and `https:`, plus WebAssembly; never inline
       or `eval`;
     - styles: the origin, `https:` and inline;
     - images, media and fonts: the origin, `data:`, `blob:` and `https:`;
     - fetch and WebSockets: the origin, `https:` and `wss:`;
     - workers: the origin;
     - frames: `https:`.
   - Blocked entirely: objects, forms and `<base>`.
2. **Engine settings and navigation rules,** for what the policy doesn't
   cover:
   - WebRTC off: it would send the viewer's address without a request the
     policy sees.
   - New windows refused, and the main frame can't leave the origin.
   - A frame shows an `https` address, never one of the page's files or a
     document the page writes itself (`srcdoc`).
   - Camera, microphone, location, notifications and downloads refused.
   - Links leave only after a press in the page and the viewer's
     confirmation in Opencord's "Leave Opencord?" dialog (§8).
3. **Tests** on each platform (§12) that prove both layers.

| | Linux: WebKitGTK 4.1 | Windows: WebView2 | macOS, iPhone: WKWebView | Android: WebView |
|---|---|---|---|---|
| Private origin | Custom scheme | Custom scheme registration | Scheme handler | Intercepted `.invalid` https host |
| Content policy | Response header | Response header | Response header | Response header |
| WebRTC off | Engine setting | Browser switch that stops direct UDP, plus a script at document start in every frame | Script at document start in every frame | Script at document start in every frame |
| Navigation | `decide-policy` | Navigation starting | Navigation policy | URL loading override |
| Bridge origin check | The message handler is in an isolated world, with a relay in the top frame only | Message source checked; frames have their own channel | Main frame and origin checked | Message listener with an allowed-origin rule |

Only the Linux column is proven so far (§13). The others are the plan's
first checks on each system.

### 7.2 The admin's review

The install and update reviews (old §9.1–§9.2) and the plugin's page say,
for a plugin with screens: "This plugin has screens. They can run code
from, and contact, any https website, which can see the IP address of
everyone who opens them." There is nothing to switch.

### 7.3 The viewer's popup

**When:** before a plugin's channel or activity first opens, once per
server, plugin and device. For an activity, the person starting it sees it
before starting, and each person opening the tile sees it before opening.

**What it says** (desktop dialog, phone sheet):

> **Open {Plugin}?**
>
> While it is open, {Plugin} can contact other websites and run code from
> them.
>
> Those websites can see your IP address, and the plugin can send them
> what you do in it.
>
> [Cancel] [Open]

The plugin's name, icon, author and "Verified" badge (old §9.4) show at
the top.

**Declining** leaves the area showing "{Plugin} opens after you agree to
it", with **Review** reopening the popup. Nothing loads, and nothing is
fetched.

**Taking it back:** User settings → Privacy → "Plugins" lists each server
and plugin the viewer agreed to or turned dialogs off for: **Remove** forgets
the agreement and closes any open view of that plugin, and a switch turns
its dialogs back on.

## 8. The bridge

The core puts a small script at the start of every page. It defines
`window.opencord`, with only what a page needs to reach its plugin's server
script (owner, 2026-12-05). Nothing needs importing:

| Call | What it does |
|---|---|
| `opencord.send(name, data)` | Sends a view event to the server script (old §11.4's events and limits, §10) |
| `opencord.on(name, fn)` | Listens for the server script's events to this view; returns a function that stops listening |
| `opencord.upload(file)` | Sends a `File` or `Blob` through Opencord's upload path; the server script gets `file_uploaded`, and the promise gives `{name, size}` |
| `opencord.readClipboard()` | Right after a press in the page, Opencord's modal asks, without showing the clipboard; the text is read and comes back only after **Allow**, otherwise null |

UI functions may be added later. Everything else is the standard web
platform, with Opencord standing in where a browser would show its own UI:

| Standard | What happens |
|---|---|
| `alert`, `confirm`, `prompt` | Opencord's dialog (§3, item 6) |
| `requestFullscreen()` | The element fills the plugin's area (§3, item 6) |
| `<input type="file">` | Opencord's file picker (§3, item 7) |
| A link or `window.open` to `https://…` | After a press in the page, Opencord's "Leave Opencord?" dialog, then the system browser. Without a recent press, nothing |
| `history.pushState`, `history.back()` | Normal; the phone's back gesture goes back in the page's history first, then leaves the plugin |
| `visibilitychange` | Fires when the area is hidden, minimised, or the phone goes to the background |
| `prefers-color-scheme`, `data-opencord-theme` on `<html>`, `--opencord-*` CSS variables | The app's theme, updated live |
| `navigator.clipboard.writeText` | Allowed right after a press, where the engine allows it. Reading goes only through `opencord.readClipboard()` |
| `localStorage`, IndexedDB, `sessionStorage` | Kept per plugin and server by the private origin (§6) |
| A page the app closed and loads again (desktop) | `sessionStorage` comes back with it, with its address and scroll (§9.1; added 2026-12-09) |

**Messages** between the page and the app pass both ways as JSON. A message
is accepted only from the page's main frame and its own origin, on every
system. On Android, that needs the WebView message listener with an origin
rule. An Android WebView too old to have it shows "Update Android System
WebView" rather than falling back.

**Who's viewing, and where:** the server script knows (old §10's
`view_open` names the viewer and the place), and tells its page if the page
needs to know. The page gets nothing about the viewer from Opencord
directly.

**Errors:** uncaught errors and rejected promises go to the plugin's log
as view errors, without the page doing anything (old §14.3). Admins and dev
token holders also see them in an error strip.

**Left for later:** the old client API's call members and speaking events,
opening a channel, and other UI functions. A server script can already send
a call's members from its voice events.

**Storage:** each plugin's web storage shows in the app's storage settings
(the same section as the media cache), with its size and **Clear**, which
closes that plugin's open views first. It's
also deleted when the plugin is uninstalled, or the viewer leaves the
server.

The server API doesn't change: the server script still gets
`view_open`, `view_close` and the viewer's events, and still sends to a
view.

## 9. Showing it

### 9.1 Desktop

The app gets one package of its own, `opencord_web_area`, with a widget
per plugin area and a native part per system: WebKitGTK 4.1 on Linux,
WebView2 on Windows, WKWebView on macOS.

- **Linux:** the web view runs in the app's own process, in a GTK overlay
  above the Flutter view (Flutter's Linux shell is GTK 3, which matches
  WebKitGTK 4.1). §13 shows this working. On a Wayland session, a switch
  (experimental, off by default) instead runs WebKitGTK in a helper
  process and draws the page in a Flutter texture, through a small Wayland
  compositor in the app (`2026-12-11-linux-compositor-pages-design.md`,
  D112; added 2026-12-30).
- **The widget reports its rectangle** to the native view whenever it
  moves, resizes or is clipped, so the web view follows the floating
  panels.
- **Whether Flutter can draw over the page depends on the system:**

  | System | How the web view sits in the window | Flutter over it? |
  |---|---|---|
  | Linux, by default and on X11 | A GTK overlay child above the Flutter view (Flutter has no platform views on Linux) | No (§13) |
  | Linux on Wayland, with the switch on | A Flutter texture, drawn by WebKitGTK in a helper process. WPE WebKit, tried for this earlier, was dropped | Yes |
  | Windows | WebView2's composition mode, drawn into a Flutter texture; a child window where capture can't start | Yes in composition mode |
  | macOS | Flutter's own platform view (`AppKitView`, hybrid composition) | Expected yes; the macOS task checks |

  Changed 2026-12-09 by `2026-12-09-plugin-pages-smooth-and-kept-design.md`
  (§5 to §7), and built: macOS and Windows no longer swap, and Linux's
  floating page (and Windows' child window, where capture can't start)
  swaps as below.

  Where it can't, the web view is swapped for a still picture of itself
  while an Opencord menu, dialog, toast or panel crosses the plugin area,
  or a panel animates. Input waits until the overlay goes.
- **Opencord's own native code, not a general web view package.** The
  general packages don't all offer private schemes with response headers,
  bridge origin checks, navigation control and WebRTC switches on every
  system. Linux's options also need WPE WebKit or are experimental.
- **App shortcuts still work** while the page has focus. The native view
  hands the app's shortcuts to Flutter and the rest to the page.
  Push-to-talk and the global keys already work without focus.
- **An activity's page moves between its tile and the large view without
  reloading:** the page belongs to the open view, not to the widget showing
  it.
- **Each app tab keeps one channel page alive:** the last plugin channel
  opened in it, hidden while the tab shows something else. A page that is
  closed (its tab opens another plugin, or closes, or the view limit needs
  room) leaves a note on disk, and is loaded from it next time
  (`2026-12-09-plugin-pages-smooth-and-kept-design.md`, §9 to §11; added
  2026-12-09).
- **The area's states** from old §14.3 stay: loading (until the page has
  loaded), running, error, unavailable and too old. "Declined" (§7.3) is
  added.
- **WebKitGTK must be installed.** The app loads it while running, and
  never links it when it's built, so the Linux app still starts on a
  machine without it. If the library is missing, the area says "Plugins
  need WebKitGTK 4.1" and names the package to install. The Linux
  packaging notes list it as an optional dependency.

### 9.2 The phone

An Expo module of Opencord's own, `plugin-web`, replaces `plugin-area`
and the embedded Flutter module. It uses WKWebView on iPhone and the
system WebView on Android, with the private origin, the content policy,
the bridge and its origin checks from §6 to §8.
`react-native-webview` isn't used, because its Android bridge can't tell
which frame or origin sent a message. React Native draws the popup as a
sheet, plus the area's states and the back handling.

## 10. Limits

Old §21 stands. These are new or changed:

| Limit | Value |
|---|---|
| Domains per plugin | 20 |
| `web/` files | Within the package limits of old §21 |
| Events to a view / from a view | 60 / 30 per second (unchanged) |
| Event payload | 64 KB (unchanged) |
| Web storage per plugin and server | The engine's own quota |
| Web views open at once | 4 per session (the server's existing `VIEWS_PER_SESSION`, unchanged) |
| Channel pages kept alive (desktop) | 1 per app tab |
| A closed page's note | Dropped after 30 days; at most 3 MiB, and 256 notes or 64 MiB in all |
| `sessionStorage` in a note | Over 1 MB isn't kept |
| A picked file | None of Opencord's own: it's streamed from disk, never held whole (§2, item 18) |
| A file answer without `Range` | 64 MB; above it, `416` and pieces of at most 8 MB with `Range` (§2, item 18) |
| An upload from the page | The server's upload limit; it's written to a temporary file chunk by chunk |

## 11. Dev mode

- `opencord-plugin init` makes a starter web app:
  - `web/index.html`, `web/app.js` and `web/style.css`;
  - `opencord.d.ts`, the bridge's types, which editors use without a
    build step.
- `opencord-plugin dev` pushes changed files as it does now. Open views
  reload their page within about a second.
- Developer tools open for dev plugins (§3, item 8).
- The terminal's live log also shows the page's uncaught errors and
  rejected promises, within the server's view error limit (one report per
  view every 10 seconds).

## 12. Security

**Old anti-goal 2** becomes:

> A viewer's device contacts another host because of a plugin's screen
> only after the viewer agreed to open it, and never over plain `http`.

| Threat | What stops it |
|---|---|
| A website learns the viewer's IP without their knowledge | The popup before the screen first opens (§7.3) |
| Someone on the way reads or changes what the page loads | `https` only (§7.1) |
| Another member's text runs as the plugin | No inline script or `eval`, and no written frames (§7.1). Injected markup can still make the page contact a website: authors use `textContent` |
| The page changes after review | Not stopped: a script may come from any `https` address (owner, D108) |
| One plugin reads another's storage | A private origin per plugin and server (§6) |
| The page uses Opencord's credentials | The core fetches Opencord media; tokens never enter the page (§6) |
| A frame or another origin drives the bridge | Main frame and origin checks (§8); on Linux, no frame can see the handler; the bridge is made only in the top frame |
| The page passes for Opencord | It's confined to its area; its dialogs are headed with its own icon and name, one at a time, and can be turned off; no new windows; fullscreen stays inside its area (§3, item 6) |
| The page reads the disk | It gets only files the viewer picks in Opencord's picker (§3, item 7) |
| The page reaches the viewer's own network | Only an address answering over `https` with a trusted certificate. Known limit. |

**The tests:**
1. A smoke test on each desktop: `https` is reached, nothing is sent over
   `http`, a written frame asks for nothing, and a link leaves the page in
   place.
2. A canary on Linux with real TLS (`tests/canary/`): every route to a
   plain `http` and UDP listener, redirects from `https` to `http`, forms,
   objects, other origins' workers, WebRTC, and a framed site looking for
   the bridge.

## 13. The Linux test build (2026-12-03)

A scratch Flutter 3.44 app on this machine, with WebKitGTK 2.54.1 and KDE
Plasma, on Wayland and through XWayland:

- **Two web views drew correctly inside the Flutter window,** in a GTK
  overlay, each loaded from its own private scheme origin. Each origin was
  a secure context.
- **The content policy header was honoured,** and with WebRTC switched
  off, the canary server logged nothing. Blocked: fetch, images,
  WebSocket, EventSource, `sendBeacon` (it returns `true` but sends
  nothing), frames, prefetch, fonts, a form post, a link click with
  `ping`, navigation and `window.open`. `RTCPeerConnection` was absent.
  The listed domain and the package's own files loaded.
- **A Flutter widget placed over a web view was hidden by it,** as
  expected. This is why §9.1 swaps in a picture.
- **Not checked yet:**
  - typing and input methods, and focus moving between Flutter and the
    page (the screen locked mid-test);
  - Flutter menus and dialogs over a web view;
  - resizing while panels animate;
  - drawing under X11, where only the logs were read;
  - loading WebKitGTK while running (the test build linked it when built);
  - Windows and macOS.

  These go to the first tasks, and to the per-OS agent on Windows and
  macOS.

## 14. Protocol changes

- No new `Identify` feature: an app from before W1 already shows "too
  old" for a plugin whose `api` is above its own (old §11.7). The phone
  shows it for every plugin view until W2.
- A new request, `GetPluginWebApp`, tells the app a plugin's approved
  domains before it opens a view. A W1 app on a server from before W1
  (which answers that it doesn't know the request) shows "This plugin
  needs an update": such a server only has `api = 1` plugins.
- The core's view stream to the app changes from drawing batches to
  bridge messages. The server's `ViewMessage` and `SendViewEvent` are
  unchanged.
- The manifest's `web` table replaces `client`. Install and update
  reviews carry the domains, and the admin's approval of new domains.

## 15. Testing

- **The canary test** on all five systems (§12).
- **The bridge:**
  - each call and event;
  - messages from a frame or another origin are refused;
  - the loading state until the page has loaded;
  - dialogs, fullscreen, file inputs and links going through Opencord, and
    a plugin's dialogs turned off and on again;
  - the hash: an unchanged list opens at once, any change asks again with
    "websites have changed".
- **The popup:**
  - shown only with domains;
  - remembered per device, server, plugin and domain list;
  - asked again for a new domain;
  - declining loads nothing;
  - Remove closes open views.
- **The admin review:** domains shown, and new domains unapproved until
  the admin approves them.
- **Storage settings:** each plugin's storage listed with its size;
  Clear empties it.
- **Desktop:**
  - the area follows its widget;
  - the picture swap under menus, dialogs and panels;
  - shortcuts while the page has focus;
  - several views at once;
  - the missing-WebKitGTK message.
- **The examples** (`tickets`, `paint`) as web apps, end to end on a real
  server, with mixed latency (as every live test now has).
- **Real phones and real Windows and macOS machines:** typing, input
  methods, focus, the keyboard and back gestures.

## 16. Milestones and size

1. **W1, desktop, all three systems.**
   - The package and manifest, the reviews with domains, the core's
     serving and content policy, the bridge, the popup and the Privacy
     list.
   - `opencord_web_area` for Linux, Windows and macOS.
   - Dev mode, the docs, the examples rewritten, and the canary tests.
   - Removing the Lua client runtime, the blocks and the desktop renderer.
   - Windows and macOS code is written here and checked by the per-OS
     agent.
   - **About the size of milestone 2.**
2. **W2, the phone.** Starts once W1's two tracks are merged (W1's Task 15).
   - The `plugin-web` module for Android and iPhone, and the popup sheet.
   - Removing the Flutter module and the Flutter toolchain from the phone.
   - Real-phone checks.
   - **About a third of milestone 2.**

Between W1 and W2, the phone shows plugin channels and activities as
"needs an update". Only `beta` has them so far.

## 17. The owner's answers (2026-12-03 and 2026-12-05)

1. Web apps replace blocks and Lua client scripts: yes.
2. Scripts only from the package.
3. The popup's answer is kept per device.
4. The 50 idea test plugins are retired.
5. The popup asks once per plugin and list of domains.

6. WebAssembly stays on (2026-12-05), as on Telegram's mini apps and
   Discord's activities. A listed website could therefore supply
   WebAssembly code; JavaScript still comes only from the package. On
   iPhone, WebAssembly needs iOS 16 or later.
