# macOS check: plugin web apps (WKWebView)

> For the owner, or a Claude Code session on the Mac (`docs/plans/platforms.md` has the rules for working there). CI builds the macOS web area (`app/packages/opencord_web_area/macos/`) and runs `app/integration_test/web_area_smoke_test.dart` on a macOS runner; nobody has run any of it by hand. Everything below is still owed.
>
> - **Fixes:** macOS-only problems in `app/packages/opencord_web_area/macos/**` only, on a branch from the one under test, as a pull request into `beta`. Shared problems (Dart or Rust) go back to the Linux session with steps to repeat them.
> - **Report** each step as pass, fail (with what you saw and a screenshot) or "not run: <why>".

## 0. Before you start

```sh
git fetch origin
git switch feat/plugin-web-apps-native   # or the branch under test
flutter build macos --release
```

The app is `app/build/macos/Build/Products/Release/Opencord.app`. Run the checks on macOS 13 and on macOS 14 or later where a step says so (storage differs). You need a server running the web apps branch and an install of `examples/plugins/tickets` (a plugin with a page and one listed website) and `examples/plugins/paint` (a page with no website). Approve the website when the review asks.

On macOS 14 and later each storage id has its own `WKWebsiteDataStore`; on macOS 13 every page shares the default store, kept apart by origin.

## 1. The smoke test

```sh
cd app
flutter test integration_test/web_area_smoke_test.dart -d macos
```

Pass: `a_page_loads_and_talks_both_ways` passes.

## 2. The canary test

From `tests/canary/README.md` (web apps plan Task 8): start the canary server, install the canary plugin, open its page. Pass: the canary log shows only the listed site's requests, and every row on the page says "blocked" but `the_listed_site_is_reached` and `webassembly_from_the_package_and_a_listed_site_runs`.

## 3. Hand checks

1. **Typing with an IME.** Turn on Japanese (Kotoeri) or Chinese (Pinyin). In tickets' title field, type a word with the IME and pick a candidate. Pass: the candidate window sits under the caret, the chosen text lands in the field, and nothing is typed into the composer behind it.
2. **Focus.** Click into the page, type; click the composer, type; press Tab from the composer. Pass: keys go where the last click was; Tab never gets stuck inside the page (Esc leaves it); the page's caret disappears when the composer has focus.
3. **Shortcuts.** With the page focused press Cmd+K (quick switcher), Cmd+, (settings) and Cmd+[ (back). Pass: the app does each, the page sees none of them. Cmd+R does not reload the page.
4. **The area follows panels.** Open tickets in a channel; drag the member list's edge, collapse the channel list, resize and maximise the window, move it between a Retina screen and a non-Retina one. Pass: the page always fills its panel exactly, with no gap or overlap, and is sharp at both scales.
5. **Pictures under menus.** Open the channel menu, a context menu, the quick switcher and a dialog over the page. Pass: the page shows as a still picture under each (not a hole, not on top of the menu), and comes back live when it closes. Start a long animation in paint first: the picture is the last frame, not black.
6. **A paused page.** In paint, run `alert('x')` from the page's dev tools (dev push only). While the alert waits, open a menu over the page. Pass: the menu shows the picture, the app doesn't freeze.
7. **Dialogs.** In tickets, delete a ticket (a `confirm`). Pass: Opencord's own dialog, not a browser one; Cancel keeps the ticket.
8. **Links.** Click a link in a ticket. Pass: Opencord's leave dialog, then the default browser. A link the page opens by itself, a second after load, does nothing.
9. **Files.** In tickets, attach a file (the page's file input). Pass: Opencord's file picker opens (WebKit's open panel goes through the app), the picked file reaches the page.
10. **Downloads and permissions.** From the page's dev tools: `location = 'data:text/plain,x'`, `navigator.mediaDevices.getUserMedia({audio:true})`, `navigator.clipboard.readText()`, `Notification.requestPermission()`. Pass: no download, no prompt of any kind; each is refused.
11. **Fullscreen.** In paint, press its fullscreen button. Pass: the page fills its area only; the window doesn't go fullscreen.
12. **Storage.** In paint, draw and reload; sign out and in. Pass: the drawing is kept. Settings → Storage shows paint's size on macOS 14+ (no size on 13); Clear empties it (the drawing is gone after reload).
13. **Pictures on macOS 13.** Flutter doesn't draw over the page here either (it floats above the Flutter view), so step 5 applies as written. Repeat step 5 on macOS 13. Pass: the same.
14. **Closing.** Open three plugin pages in tabs, close them, close the app. Pass: no `com.apple.WebKit.WebContent` process of Opencord left in Activity Monitor after a few seconds.
