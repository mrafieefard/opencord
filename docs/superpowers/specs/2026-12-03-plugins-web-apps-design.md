# Plugins: web apps instead of blocks

**Status:** the owner answered the open questions on 2026-12-03 (§17); the design stands with those answers. Nothing is built yet.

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
  list the websites. The answer is remembered, and a new domain asks again
  (§3, item 10).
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
   plugin, for the exact list of domains. An IP address belongs to the
   device and its network, so each device asks. *(Confirmed.)*
5. **The admin approves domains too.** Domains show in the install review.
   An update that adds a domain waits for the admin, like a new
   permission. Until then the web view gets only the domains already
   approved.
6. **No browser dialogs, no fullscreen.** `alert`, `confirm` and `prompt`
   do nothing, and fullscreen requests are refused. Plugins draw their own
   dialogs inside their area, so nothing that looks like Opencord appears
   over the rest of the app (anti-goal, §5 of the old design).
7. **Files are picked through Opencord.** `opencord.pickFile` replaces
   `<input type="file">`. It works the same on all five systems, and the
   file goes through Opencord's upload path and checks. The system's own
   file chooser is refused where the engine lets Opencord refuse it
   (Linux, macOS, Android). On Windows and iPhone it may still open; the
   file then stays inside the page, and leaves only to a website the viewer
   agreed to.
8. **Developer tools are on only for dev plugins.** That means plugins
   pushed with a dev token, for admins and the token's holder.
9. **Hot reload reloads the page.** `sessionStorage` survives the reload,
   so a developer can keep state. This replaces `migrate` (old §11.6).
10. **The popup is asked once, not on every open.** It's asked once per
    device, server, plugin and list of domains. After that the plugin opens
    straight away, until an update adds a domain or the viewer removes the
    agreement. *(Confirmed.)*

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
web/…               the web app: html, css, js, mjs, json, images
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

  These answer only image, audio, video and font types; anything else is
  sent as plain data the browser won't run, so a stored file or an
  attachment can never become a script. The core fetches all of these with
  the viewer's credentials, so **the page never sees an Opencord token.** A plugin without domains still has
  every image and file the old design gave it.
- **Every response carries the content policy (§7) as a header** set by
  the core, never as a `<meta>` tag the page could change.

## 7. Network and privacy

### 7.1 The lock

The rule: a plugin's page reaches its own origin, plus the domains the
admin approved and the viewer agreed to. Nothing else. Three layers keep
it:

1. **The content policy header on every response.**
   - Allowed sources:
     - scripts: the origin only, from the package;
     - styles: the origin and inline;
     - images, media and fonts: the origin, `data:` and `blob:`, plus the
       domains;
     - fetch and WebSockets: the origin plus the domains, `https://` and
       `wss://` only;
     - workers: the origin.
   - Blocked entirely: frames, objects, forms and `<base>`.
2. **Engine settings and navigation rules,** for what the policy doesn't
   cover:
   - WebRTC off: it can reveal the IP to any STUN server.
   - New windows refused, and the main frame can't leave the origin.
   - No DNS prefetching.
   - Camera, microphone, location, notifications and downloads refused.
   - Links leave only through `opencord.openLink`, after the viewer
     confirms.
3. **A canary test** on each platform (§12) that proves both layers.

| | Linux: WebKitGTK 4.1 | Windows: WebView2 | macOS, iPhone: WKWebView | Android: WebView |
|---|---|---|---|---|
| Private origin | Custom scheme | Custom scheme registration | Scheme handler | Intercepted `.invalid` https host |
| Content policy | Response header | Response header | Response header | Response header |
| WebRTC off | Engine setting | Browser switch that stops direct UDP, plus a script at document start in every frame | Script at document start in every frame | Script at document start in every frame |
| Navigation | `decide-policy` | Navigation starting | Navigation policy | URL loading override |
| Bridge origin check | One page per view, no frames | Message source checked | Main frame and origin checked | Message listener with an allowed-origin rule |

Only the Linux column is proven so far (§13). The others are the plan's
first checks on each system.

### 7.2 The admin's review

The install and update reviews (old §9.1–§9.2) list the web app's domains
under "Websites this plugin's screens connect to". New domains on an
update start unapproved. The plugin's page has the same switches, so an
admin can approve or withdraw a domain later.

A page's policy lists only domains that are approved **and** agreed to by
the viewer: a domain approved while a view opens doesn't reach that page.

### 7.3 The viewer's popup

**When:** before a plugin channel or an activity opens, if the plugin's
approved domains include any the viewer hasn't agreed to on this device.
That covers the first open, and the first open after an update adds a
domain.
- Plugins without domains never show it.
- For an activity, the person starting it sees it before starting, and
  each person opening the tile sees it before opening.

**What it says** (desktop dialog, phone sheet):

> **{Plugin} connects to other websites**
>
> While it's open, {Plugin} talks to websites outside {Server}. They'll
> see your IP address and whatever the plugin sends them.
>
> ▸ Show the websites (3)
>
> [Cancel] [Open]

- **Expanded,** it lists each domain. A `*.` domain reads "any address
  ending in .cdn.example.com".
- **After an update,** the title becomes "{Plugin} now connects to more
  websites", and the new domains are marked "New".
- The plugin's name, icon, author and "Verified" badge (old §9.4) show at
  the top, so the viewer knows who's asking.

**Declining** leaves the area showing "{Plugin} needs to connect to other
websites", with **Review** reopening the popup. Nothing loads, and nothing
is fetched.

**Taking it back:** User settings → Privacy → "Plugin websites" lists each
server and plugin the viewer agreed to, with **Remove**. Remove closes any
open view of that plugin.

## 8. The bridge

The core puts a small script at the start of the page that defines
`window.opencord`. It's the page's only way to Opencord.

**Messages** pass both ways as JSON. A message is accepted only from the
page's main frame and its own origin, on every system. On Android, that
needs the WebView message listener with an origin rule. An Android
WebView too old to have it shows "Update Android System WebView" rather
than falling back.

| Area | Calls and events |
|---|---|
| Starting | `opencord.ready()` hides the loading spinner. Until then, the area shows the loading state (old §14.3). |
| Context | `opencord.context`: viewer `{id, name}`, server name, the place (a channel, or an activity session and its call), theme `{mode, colors}`, platform (`desktop` or `phone`), input (`mouse` or `touch`), locale, text scale, safe-area insets |
| Server | `opencord.send(name, data)` and `opencord.on(name, fn)`: the view events of old §11.4, with the same limits (§10) |
| Surroundings | `opencord.host.on(event, fn)` for `theme`, `insets`, `connection` (lost, back), `pause` and `resume` (hidden, minimised, phone in the background), `call_members` and `speaking` (activities), `back` (phone; return `true` when handled) |
| Actions | `opencord.close()`, `opencord.openLink(url)` (the viewer confirms; the system browser opens it), `opencord.openChannel(id)`, `opencord.copy(text)` (only within a second of a press in the page), `opencord.pickFile({accept})`, which uploads through Opencord: the server script gets `file_uploaded`, and the page gets `{name, size}` or an error |
| Errors | Uncaught errors and rejected promises go to the plugin's log as view errors (old §14.3). Admins and dev token holders see them in an error strip. |

**The theme** also arrives as CSS custom properties (`--opencord-bg`,
`--opencord-text`, `--opencord-accent`, …), and `prefers-color-scheme`
follows the app's mode.

**Storage:** `localStorage` and IndexedDB work, kept per plugin and
server by the private origin. They're deleted when the plugin is
uninstalled, or the viewer leaves the server.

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
  WebKitGTK 4.1). §13 shows this working.
- **The widget reports its rectangle** to the native view whenever it
  moves, resizes or is clipped, so the web view follows the floating
  panels.
- **Whether Flutter can draw over the page depends on the system:**

  | System | How the web view sits in the window | Flutter over it? |
  |---|---|---|
  | Linux | A GTK overlay child above the Flutter view (Flutter has no platform views on Linux) | No (§13) |
  | Windows | A child window of the Flutter window. WebView2's composition mode (drawn into a Flutter texture) only if the child window fails its checks | No |
  | macOS | Flutter's own platform view (`AppKitView`, hybrid composition) | Expected yes; the first macOS task checks |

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
- **The area's states** from old §14.3 stay: loading, running, error,
  unavailable and too old. "Declined" (§7.3) is added.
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

> A viewer's device contacts any host other than its Opencord server and
> the websites the viewer agreed to, because of a plugin.

| Threat | What stops it |
|---|---|
| The page reaches a host it didn't list | §7.1's three layers |
| The page reveals the viewer's IP to a host it didn't list | Those layers, plus WebRTC off |
| One plugin reads another's storage | A private origin per plugin and server (§6) |
| The page uses Opencord's credentials | The core fetches Opencord media; tokens never enter the page (§6) |
| A frame or another origin drives the bridge | Main frame and origin checks, and no frames (§8) |
| The page passes for Opencord | It's confined to its area, has no browser dialogs, no new windows and no fullscreen (§3, item 6) |
| The page changes after review | Scripts only from the signed package (§3, item 2); no blob workers, no WebAssembly (§17, question 6) |
| A listed domain is later pointed at the viewer's own network | Not fully preventable from a web view. Special-use names are refused (§5), and the viewer agreed to that name. Noted as a known limit. |

**The canary test,** on each system:
1. A test plugin lists one domain, and a canary server on the test machine
   logs every request and UDP packet.
2. The page tries every route out:
   - fetch, XHR, images, media, fonts, CSS imports;
   - workers loading scripts, WebSocket, EventSource, `sendBeacon`;
   - frames, prefetch, preconnect;
   - form posts, link clicks with `ping`, navigation, meta refresh,
     `window.open`;
   - WebRTC with a STUN server;
   - a redirect from the listed domain to an unlisted one.
3. It passes only if the canary logs nothing and the listed domain is
   reached.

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
  - `opencord.ready` and the loading state.
- **The popup:**
  - shown only with domains;
  - remembered per device, server, plugin and domain list;
  - asked again for a new domain;
  - declining loads nothing;
  - Remove closes open views.
- **The admin review:** domains shown, and new domains unapproved until
  the admin approves them.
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

## 17. The owner's answers (2026-12-03), and one open question

1. Web apps replace blocks and Lua client scripts: yes.
2. Scripts only from the package.
3. The popup's answer is kept per device.
4. The 50 idea test plugins are retired.
5. The popup asks once per plugin and list of domains.

**Open, question 6: WebAssembly.** The policy can't limit WebAssembly to
bytes from the package: a plugin could download it from a listed website
and run it, which your answer 2 rules out. Left out for now, so web games
run on JavaScript only. Allowing it later is one line in the policy.
