# Windows check: plugin web apps (WebView2)

> For the owner, or a Claude Code session on the Windows PC (`docs/plans/platforms.md` has the rules for working there). CI builds the Windows web area (`app/packages/opencord_web_area/windows/`) and runs `app/integration_test/web_area_smoke_test.dart` on a Windows runner; nobody has run any of it by hand. Everything below is still owed.
>
> - **Fixes:** Windows-only problems in `app/packages/opencord_web_area/windows/**` only, on a branch from the one under test, as a pull request into `beta`. Shared problems (Dart or Rust) go back to the Linux session with steps to repeat them.
> - **Report** each step as pass, fail (with what you saw and a screenshot) or "not run: <why>".

## 0. Before you start

```powershell
git fetch origin
git switch feat/plugin-web-apps-native   # or the branch under test
flutter build windows --release
```

The app is `app\build\windows\x64\runner\Release\opencord.exe`. You need a server running the web apps branch and an install of `examples/plugins/tickets` (a plugin with a page and one listed website) and `examples/plugins/paint` (a page with no website). Approve the website when the review asks.

The WebView2 user data is in `webview2` under the storage root the app gives the web area (one profile folder per storage id under `webview2\EBWebView`). Pass for the whole check: nothing is ever written beside `opencord.exe`.

## 1. The smoke test

```powershell
cd app
flutter test integration_test/web_area_smoke_test.dart -d windows
```

Pass: `a_page_loads_and_talks_both_ways` passes.

## 2. The canary test

From `tests/canary/README.md` (web apps plan Task 8): start the canary server, install the canary plugin, open its page. Pass: the canary log shows only the listed site's requests, and every row on the page says "blocked" but `the_listed_site_is_reached` and `webassembly_from_the_package_and_a_listed_site_runs`.

## 3. Hand checks

1. **Typing with an IME.** Turn on Japanese (Microsoft IME) or Chinese (Pinyin). In tickets' title field, type a word with the IME and pick a candidate. Pass: the candidate window sits under the caret, the chosen text lands in the field, and nothing is typed into the composer behind it.
2. **Focus.** Click into the page, type; click the composer, type; press Tab from the composer. Pass: keys go where the last click was; Tab never gets stuck inside the page (Esc leaves it); the page's caret disappears when the composer has focus.
3. **Shortcuts.** With the page focused press Ctrl+K (quick switcher), Ctrl+, (settings) and Alt+Left (back). Pass: the app does each, the page sees none of them. Ctrl+F, Ctrl+P, F5 and Ctrl+R do nothing at all (no find bar, print dialog or reload).
4. **The area follows panels.** Open tickets in a channel; drag the member list's edge, collapse the channel list, resize and maximise the window, move it to a second monitor with another scale (100% and 150%). Pass: the page always fills its panel exactly, with no gap or overlap, and is sharp at both scales.
5. **Pictures under menus.** Open the channel menu, a context menu, the quick switcher and a dialog over the page. Pass: the page shows as a still picture under each (not a hole, not on top of the menu), and comes back live when it closes. Start a long animation in paint first: the picture is the last frame, not black.
6. **A paused page.** In paint, run `alert('x')` from the page's dev tools (dev push only). While the alert waits, open a menu over the page. Pass: the menu shows the picture, the app doesn't freeze.
7. **Dialogs.** In tickets, delete a ticket (a `confirm`). Pass: Opencord's own dialog, not a browser one; Cancel keeps the ticket.
8. **Links.** Click a link in a ticket. Pass: Opencord's leave dialog, then the default browser. A link the page opens by itself, a second after load, does nothing.
9. **Files.** In tickets, attach a file (the page's file input). Pass: Opencord's file picker opens (the bridge catches file inputs on Windows), the picked file reaches the page; no Windows "Open" dialog from the page itself.
10. **Downloads and permissions.** From the page's dev tools: `location = 'data:text/plain,x'`, `navigator.mediaDevices.getUserMedia({audio:true})`, `navigator.clipboard.readText()`, `Notification.requestPermission()`. Pass: no download bar, no prompt of any kind; each is refused.
11. **Fullscreen.** In paint, press its fullscreen button. Pass: the page fills its area only; the window doesn't go fullscreen.
12. **Storage.** In paint, draw and reload; sign out and in. Pass: the drawing is kept. Settings → Storage shows paint's size; Clear empties it (the drawing is gone after reload).
13. **No WebView2 runtime.** On a PC (or VM) without the runtime (uninstall "Microsoft Edge WebView2 Runtime"; Windows 10 only, Windows 11 ships it). Pass: the app starts, a plugin page shows "This needs Microsoft Edge WebView2" with a link to get it, nothing crashes. Reinstall the runtime: the page opens after Reload, without restarting.
14. **Closing.** Open three plugin pages in tabs, close them, close the app. Pass: no `msedgewebview2.exe` left in Task Manager after a few seconds.
