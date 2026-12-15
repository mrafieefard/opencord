# Plugin pages: no stutter when Opencord draws over them, and pages that come back as you left them

**Status:** written 2026-12-09 for the owner's review. Nothing is built.

**Changes:** `2026-12-03-plugins-web-apps-design.md` (the web apps design).
This document amends its §9.1 (desktop) and §10 (limits) and adds to §8
(the bridge). Everything else stands. Desktop only: the phone (§9.2) has
one screen and no app tabs.

## 1. What changes, in one page

There are two parts, and they touch the same code (`opencord_web_area` and
the plugin view controller), so they're planned together.

**Part A: no stutter or flash when Opencord draws over a page.** Today,
whenever a menu, dialog, toast or panel crosses a plugin page, the page is
swapped for a still picture of itself. On Linux that swap freezes the whole
app for 25–190 ms, and on every system the page can flash. Part A:

- fixes the swap on every system (§3), and makes Linux's picture cheap
  (§4);
- moves macOS to Flutter's own platform view, so Flutter draws over the
  page and no swap is needed (§5);
- moves Windows to WebView2's composition mode, drawn into a Flutter
  texture, so no swap is needed there either (§6);
- builds a small Linux test app with WPE WebKit drawn into Flutter, so the
  owner can decide whether Linux drops the swap too (§7).

**Part B: pages that come back as you left them.** Today, leaving a plugin
channel destroys its page, and coming back starts it from nothing. Part B:

- keeps **one live plugin page per app tab**: the last plugin page opened
  in it. Going to a text channel or another tab leaves the page running,
  hidden, exactly as it was (§9);
- **offloads** a page the way a browser offloads a tab when its tab opens
  a different plugin page, or closes. The page is closed, and a small note
  is kept on disk. Opening that channel again reloads the page from the
  note (§10, §11).

Neither part saves much memory per page. Part B caps how many pages are
alive at once, and that cap is what keeps memory in check.

## 2. The owner's decisions

- **2026-12-08, the stutter:** "stick to the plan": macOS uses the platform
  view, Windows uses composition mode, and Linux gets the swap fixes now
  plus a WPE test app before any decision on WPE. This changes §9.1's
  table, which had Windows on a child window and the swap on every system
  but macOS.
- **2026-12-09, keeping pages:**
  - Pages are kept automatically, with no minimize button.
  - Each app tab keeps one live page. When the person switches to another
    plugin in that tab ("switch between the plugins or load another
    webview"), the old page is offloaded, and it's loaded again when they
    come back.
  - The owner asked for pages to be offloaded "into the disk", like a
    browser's tabs.

**What offloading can and can't keep** (explained to the owner on
2026-12-09). No engine can save a running page (its DOM and JavaScript
memory) to disk and bring it back. Browsers don't either. An offloaded tab
in a browser comes back by reloading, with these restored:

- its address and history;
- its scroll position;
- typed form text;
- its `sessionStorage`.

Part B does the same. Anything a page holds only in JavaScript memory is
lost, unless the page keeps it in `sessionStorage` or on its server.

## 3. The swap today, and its fixes on every system

**How it works now.** While anything Opencord draws crosses the plugin
area, the area asks the platform for a picture of the page
(`controller.snapshot()`), shows the picture in Flutter and hides the
native view. When the overlay goes, the native view shows again and the
picture is removed. The code is in
`app/packages/opencord_web_area/lib/src/web_area.dart` (`_coverWith`,
`_uncover`) and `app/lib/ui/web_area_cover.dart`, where `WebAreaCovers`
decides what covers a page.

**What's wrong** (found in the code on 2026-12-08):

1. **Linux freezes.** The picture is encoded as PNG on the GTK main thread.
   With Flutter 3.44 on Linux, that is also the thread Dart runs on
   (`FL_UI_THREAD_POLICY_DEFAULT`). The encode was measured on the dev
   laptop (i7-13620H) at 25–51 ms for a 1280×800 page and 94–187 ms for
   2560×1600. Nothing in the app moves during that time.
2. **A flash when covering.** `_coverWith` sets the picture and hides the
   native view in the same step. The view is gone before the frame with the
   picture is on screen, so for a frame or two the area is empty.
3. **A flash when uncovering.** `_uncover` removes the picture and asks for
   the view in the same frame. The native view shows only after that frame,
   on `_watch`'s post-frame report.
4. **A blank area when the picture is late.** Linux waits 250 ms for the
   engine's snapshot (`kSnapshotWaitMs` in `oc_webkit.cc`), then draws a
   fallback and encodes it. Dart gives up at 300 ms (`webAreaSnapshotWait`
   in `controller.dart`). A fallback that takes over 50 ms to encode
   therefore arrives after Dart has given up, and the area shows nothing.
5. **Every popup covers every page.** `WebAreaCovers.covers` is true for
   any open popup or see-through route, wherever it is. One menu makes every
   visible page (a channel page plus activity tiles) take a picture.
6. **Hover bars flip pages back and forth.** A message's hover bar
   (`message_item.dart`) is a `WebAreaCover`. Moving the mouse along
   messages beside a page covers and uncovers it again and again.

**The fixes, on every system.** These are all in Dart, so Windows and macOS
get them too, until §5 and §6 remove their swap:

- **Cover in order.**
  1. Put the picture in.
  2. Wait until the frame that draws it has been shown: the end of that
     frame, plus one more frame.
  3. Only then hide the native view.
- **Uncover in order.**
  1. Show the native view.
  2. Wait until it has drawn: one frame after the platform confirms it's
     shown.
  3. Only then remove the picture.
- **A picture always arrives in time.** Dart waits longer than the native
  side, with margin; the builder picks the numbers from the logs (below).
  If there's no picture at all, the area shows its background with the
  plugin's icon instead of a hole.
- **Only overlapped pages are covered.**
  - Popup routes report their rectangle, as `WebAreaCover` widgets already
    do, and a page is covered only if a rectangle overlaps it.
  - A route whose rectangle can't be found still covers everything, as
    today.
  - A dialog's full-screen dimming does overlap everything, so it still
    covers every page.
- **Uncovering waits a moment.** An uncover waits 150 ms (Claude's call),
  and a new cover in that time cancels it. Covering stays immediate.
- **Logs.** Each step of each swap is logged with its time (`name:
  'web_area'`):
  - picture asked for;
  - picture received;
  - picture on screen;
  - native view hidden;
  - native view shown;
  - picture removed.

  A live run then shows where the time goes, before and after the fixes.

## 4. Linux: a cheap picture

- **Raw pixels, not PNG.** The snapshot goes to Dart as raw pixels: the
  cairo surface's BGRA bytes, with width, height and stride. Dart builds
  the image with `ui.decodeImageFromPixels`. No PNG is encoded anywhere.
- **The blank-image check stays.** `png_of` checks whether the engine sent
  a single-colour image, and falls back if it did. That check is cheap and
  is kept.
- **Pictures at the screen's scale.** The fallback in `snapshot_fallback`
  draws at logical size today, which makes the picture blurry on a scaled
  screen. Both the engine's snapshot and the fallback use the device scale.
- **The measurement is repeated afterwards,** at 1280×800 and 2560×1600 on
  the dev laptop, and goes in the pull request.

Linux keeps the swap; §7 is how it might lose it.

## 5. macOS: Flutter's platform view

- **What changes.** The WKWebView moves from a subview above the Flutter
  view (`parent.addSubview(area.container)` in
  `OpencordWebAreaPlugin.swift`) into Flutter's platform view
  (`AppKitView`), as §9.1 always intended. Flutter then draws over the
  page itself, so macOS needs no pictures and no swap.
- **The page still belongs to the open view, not to the widget.**
  - The controller keeps the WKWebView.
  - Each platform view the factory makes is an empty container, and the
    controller's web view is put into it.
  - An activity moving between its tile and the large view therefore still
    doesn't reload.
- **The checks** (the macOS agent, `docs/plans/web-apps-check-macos.md`):
  - menus, dialogs and toasts drawn over the page;
  - focus, keys and typing in other scripts (input methods);
  - scrolling and right-click;
  - dropping files on the page;
  - an element filling the area (fullscreen);
  - dev tools;
  - an activity moving between tile and large view;
  - a video playing behind a menu.
- **If a check fails and can't be fixed,** macOS keeps today's floating
  view with §3's fixed swap, and the pull request says why.

## 6. Windows: composition mode

- **What changes.** WebView2 is created with a composition controller
  (`CreateCoreWebView2CompositionController`) instead of a child window.
  - Its visual is captured with Windows Graphics Capture into a Direct3D
    texture, which Flutter shows as a GPU surface texture.
  - The page is drawn inside Flutter, so Flutter draws over it and Windows
    needs no swap.
- **Input is sent to the page by the app.**
  - Mouse and pointer input (touch and pen) go through `SendMouseInput` and
    `SendPointerInput`.
  - Keys go to the page through focus.
  - The cursor follows `CursorChanged`.
- **Prior art.** The `webview_windows` Flutter package builds this same
  pipeline: a composition controller, Graphics Capture and a texture.
  Read it before writing ours, and check its licence before reusing any of
  its code.
- **The checks** (the Windows agent, `docs/plans/web-apps-check-windows.md`):
  - everything in §5's list;
  - touch and pen;
  - two screens with different scales;
  - how late video in the page is (the Zomboid map, a YouTube embed);
  - a PC without a working GPU.
- **If capture can't start on a machine,** that machine falls back to
  today's child window with §3's fixed swap, and the app log says why.
- **Graphics Capture needs Windows 10 version 1903 or later.** The builder
  checks this against the app's minimum Windows version.

## 7. Linux: a WPE test app, before any decision

WebKitGTK can't draw into Flutter, but WPE WebKit can: it hands out each
frame as a buffer, which could become a Flutter texture (`FlTextureGL`).

- **What gets built.** A small throwaway Flutter app on Linux that shows
  WPE WebKit in a texture. It lives under `.superpowers/` or the scratch
  space, not in the app.
- **What it measures:**
  - frame time at 1080p and 1440p;
  - CPU use;
  - how late input arrives;
  - scrolling;
  - typing in other scripts (input methods);
  - video;
  - which packages it needs on Arch, Ubuntu and Fedora.
- **The result goes to the owner** with a recommendation. The owner decides
  whether Linux moves to WPE. Moving is a separate change, not part of this
  one.

## 8. Order of work for Part A

1. §3 and §4: the swap fixes, plus Linux's raw pixels. They're small and
   help every system at once.
2. §5: macOS.
3. §6: Windows.
4. §7: the WPE test app.

Part B (§9–§12) may start any time after step 1. It doesn't depend on
steps 2–4.

## 9. Part B: one live page per tab

**Today:**
- `pluginViewProvider` (`app/lib/core/providers/plugin_views.dart`) is
  `autoDispose`. When no widget shows a channel's page, its controller is
  disposed: the web view is destroyed and the server view closed.
- App tabs (`app/lib/features/tabs/voice_tabs.dart`) don't keep pages
  alive. Only the front tab's place is built.
- Activities are already kept alive by `activity_sessions.dart`, which
  listens to their providers while the person is in the session.

**What changes:**
- **Each tab remembers its plugin page:** the last plugin channel opened
  in it. This is a new field on `VoiceTab`, which follows the navigation the
  way `text` does in `_followText`: opening a plugin channel sets it, and
  opening a text channel, a conversation or a voice channel leaves it as
  it was. A new tab starts without one (Claude's call).
- **A new keeper of live pages** keeps each tab's plugin page alive, in
  the same way activities are kept alive.
  - Going plugin page → `#general` → back, in one tab, never reloads the
    page.
  - At most 6 tabs (`maxTabs`) means at most 6 kept channel pages.
- **A page in a tab at the back stays alive and hidden.**
  - Its native view is hidden, as it is today when no widget shows it.
  - The page gets `visibilitychange` and the engine slows it down.
  - Its server view stays open, so it keeps getting the server's events.
  - Going back to that tab shows it exactly as it was, with no reload.
- **Two tabs on the same channel share one page,** because they have the
  same place and the same provider.
- **Activities don't change:** they're kept while in the session, as now,
  and are never offloaded.

**The server's limit.** The server allows 4 open views per session
(`VIEWS_PER_SESSION`), and activities count towards it.
- Before opening a page would go past 4 on a server, the keeper offloads
  that server's hidden page that was shown longest ago.
- If no hidden page is left to offload, the open fails as it does today,
  with the error state and **Reload**.
- The limit stays at 4 (Claude's call). Older servers enforce 4 anyway, so
  raising it would help only new servers.

## 10. Offloading a page

**When a page is offloaded:**
- its tab opens a different plugin channel;
- its tab closes;
- the server's limit needs room (§9).

**A note is also taken, without closing the page,** whenever a kept page
goes hidden: its tab goes to the back, or the tab moves to a text channel.
Quitting the app therefore needs no step of its own: after a restart, each
page comes back from the note taken when it was last hidden. A page that
was on screen at quit and was never hidden comes back from its older note,
or fresh (Claude's call: no exit hook).

A page shown by another tab, or kept by an activity, isn't offloaded.

**The note.** Taking it is one small step added in front of today's
`shutDown`. The note holds:

| Kept | Linux, macOS | Windows |
|---|---|---|
| Address and back/forward history | The engine's session state, saved as bytes (`webkit_web_view_get_session_state` and `_serialize`; `WKWebView.interactionState`, macOS 12+, the app needs 13) | The main frame's address only, if it's on the plugin's own origin |
| Scroll position and typed form text | In the session state, for the main frame and its frames (an embedded site's address too) | The main frame's scroll position only, read by script |
| `sessionStorage` of the plugin's origin | Read by a script in the main frame | The same |
| Which plugin files it was made with | The plugin's web files hash or version | The same |
| A picture of the page | Only where the engine can take one of a hidden page; kept in memory, never on disk | The same |

**How the note is taken.** The page is already hidden at this point,
because its widget has gone.
1. The note is read, waiting at most 200 ms for the `sessionStorage`
   script (Claude's call).
2. The web view is destroyed and the server view closed, as `shutDown`
   does today.
3. A pending upload is dropped, waiting prompts are dropped and fullscreen
   ends, as on any close today.

**Size.** `sessionStorage` over 1 MB isn't kept (Claude's call), and the
log says so. The rest of the note is small.

**On disk** (Claude's call; the owner asked for disk):
- Notes are kept by the core, beside the plugin's web storage and keyed by
  place.
- They're deleted along with that storage:
  - **Clear** in the storage settings;
  - uninstalling the plugin;
  - leaving the server.
- A note older than 30 days is dropped (Claude's call).
- A new note for a place replaces its old one.

## 11. Coming back

Opening a channel whose page has a note:

1. **The view opens as usual:** a new view, and the server script gets
   `view_open` as it does today.
2. **The picture shows** under the loading state, if there is one.
3. **The page loads from the note instead of the entry address.**
   - Linux and macOS: the session state is restored and its current item
     loaded (`webkit_web_view_restore_session_state` and
     `webkit_web_view_go_to_back_forward_list_item`; setting
     `interactionState`).
   - Windows: the saved address loads, and the scroll position is put back
     once the page has loaded.
4. **`sessionStorage` is written back** by the core's start script, before
   the page's own scripts run. It goes only into the first document that
   the restored view loads.
5. **The page shows when it has loaded,** as today.

**What can't come back:** addresses that belong to one view only. A
picked file (`/_opencord/picked/<token>`) ends with its view, so a restored
page that points at one gets nothing. The page's own addresses
(`opencord-plugin://<host>/<path>`) carry nothing of the view, so they work
under the new one.

**When the note isn't used:**
- **The plugin's web files changed** since the note: the note is dropped and
  the page starts fresh.
- **The restore fails** (an error, or `pluginLoadWait` passes): the note is
  dropped and the page starts fresh once, by itself.
- **Reload** (the area's button) drops the note and starts fresh, so a
  broken note is never a trap.

**For plugin authors** (`docs/plugins.md` gets a section):
- A page can come back from a note. Its address, scroll, form text and
  `sessionStorage` return, but its JavaScript memory doesn't.
- The page should keep what matters in `sessionStorage` (or on its server)
  and write it on `visibilitychange`.
- Its server view is a new one, so it hears `view_open` again and should
  ask the server for fresh data.
- No new `window.opencord` call is needed: this uses the standard web
  platform, as §8 of the web apps design prefers.

## 12. Changes to the web apps design

- **§9.1's table:**
  - macOS: a platform view, and Flutter draws over it.
  - Windows: composition mode, with the child window as a fallback.
  - Linux: an overlay with the fixed swap. WPE is pending §7.
- **§9.1:** a new item for the keeper and the notes (§9–§11).
- **§8's table:** a row saying `sessionStorage` comes back with an
  offloaded page.
- **§10's limits:**
  - one kept channel page per app tab;
  - notes are dropped after 30 days;
  - `sessionStorage` over 1 MB isn't kept in a note.

## 13. Testing

**Dart tests:**
- **Swap order,** with a fake platform that records calls and frames:
  - the picture is drawn before the view is hidden;
  - the view is shown before the picture goes;
  - the hold cancels a flip;
  - only overlapped pages are covered;
  - a missing picture gives the icon background.
- **Keeper:**
  - one live page per tab, the last plugin channel opened in it;
  - going to a text channel and back keeps the page;
  - a page is offloaded when its tab opens another plugin channel, or
    closes;
  - two tabs on one channel share a page;
  - the server limit offloads the hidden page shown longest ago;
  - activities are never offloaded.
- **Notes:**
  - a note is passed to the platform when the page comes back;
  - a note is dropped on Reload, on a plugin update, on Clear and when a
    restore fails;
  - the 1 MB `sessionStorage` cap.

**Native tests:**
- **Linux:** a test in the package's WebKitGTK test setup (as in §13 of
  the web apps design) round-trips a note: an embedded page's address hash,
  the scroll position, a form field and `sessionStorage`.
- **Windows and macOS:** steps are added to the two check plans for their
  agents.

**Live:**
- Run on the real local server with `live.sh` and several members, with
  mixed latency (15–25 ms and up to 150 ms).
- A test plugin whose page animates and counts server events:
  - check that it keeps counting in a back tab;
  - check that it comes back at the same spot after an offload.
- The Zomboid Map plugin
  (`/home/amin/dev/opencord-plugin/zomboid-map`) comes back at the same
  map spot on Linux. This is expected, not yet proven: the site keeps the
  spot in its address hash, inside an embedded frame, and the note must
  restore that frame's address.
- The swap timing logs before and after §3 and §4, in the pull request.

## 14. Left to the builder

- The exact wait times, picked from the logs.
- How a popup route reports its rectangle.
- Where the core keeps notes on disk, within §10's rules.
- How the native side confirms that the view has been shown (an event, or
  a reply to `setFrame`).
- Whether each engine can take a picture of a hidden page. Where it can't,
  the page comes back without a picture.
- Branches: the plan's two tracks and one draft pull request into
  `beta`, which says it waits for #63 while #63 is open (the plan's Global
  Constraints).
