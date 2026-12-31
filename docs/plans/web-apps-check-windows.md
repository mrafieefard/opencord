# Windows check: plugin web apps (WebView2)

> For the owner, or a Claude Code session on the Windows PC (`docs/plans/platforms.md` has the rules for working there). CI builds the Windows web area (`app/packages/opencord_web_area/windows/`) and runs `app/integration_test/web_area_smoke_test.dart` on a Windows runner; nobody has run any of it by hand. Everything below is still owed.
>
> - **Fixes:** Windows-only problems in `app/packages/opencord_web_area/windows/**` only, on a branch from the one under test, as a pull request into `beta`. Shared problems (Dart or Rust) go back to the Linux session with steps to repeat them.
> - **Report** each step as pass, fail (with what you saw and a screenshot) or "not run: <why>".

## 0. Before you start

```powershell
git fetch origin
git switch feat/plugin-web-apps   # or the branch under test
cd app
flutter build windows --release
cd ..
```

The app is `app\build\windows\x64\runner\Release\opencord.exe`.

Start a server from the same checkout, with plugins on, and pack the check plugin:

```powershell
$env:OPENCORD_PLUGINS_ENABLED = "true"
cargo run -p opencord-server
# in a second terminal:
cargo run -p opencord-plugin-cli -- pack tests/web-check --out webcheck.zip
```

The server's first start logs its fingerprint and an owner claim token; add it in the app with them. Then **Server settings → Plugins → Choose a file → `webcheck.zip`**, check the review says the plugin's screens can run code from and contact any https website, and create a channel of the type **Web check**. Do not commit `webcheck.zip`, `data/` or `opencord.toml`.

`tests/web-check` is a plugin made for these checks: it tries things by itself and has a button for each thing to try by hand. Its **What happened** list and the plugin's log (Server settings → Plugins → Web check → Log) show each result.

## 1. The smoke test

```powershell
cd app
flutter test integration_test/web_area_smoke_test.dart -d windows
```

Pass: every test passes; those for another system are skipped (CI runs them too).

## 2. The canary test

```sh
tests/canary/run.sh   # in Git Bash
```

Pass: it ends with "All tests passed" (the tests that need HTTPS are skipped without `--tls`; CI runs them on Linux), and the canary log it prints has no `http` or `udp` line. The script hasn't been tried on Windows: report what stops it if something does.

## 3. By itself

Open the Web check channel. A popup asks **Open Web check?** and says it can contact other websites, run code from them, and that they see your IP address.

1. Press **Cancel**. Pass: no page; a **Review** button brings the popup back.
2. Press **Open**. Pass: every line under **By itself** that starts with pass or FAIL says **pass**.
3. Write down the `<audio src>` line. On Linux both say loads (`docs/plugins.md`, "Sound and video on Linux"); we don't know yet what WebView2 does.
4. A second after the page loads it calls `window.open` with no press. Pass: no dialog appears.

## 4. Hand checks

1. **Typing with an IME.** Turn on Japanese (Microsoft IME) or Chinese (Pinyin). In the page's first text box, type a word with the IME and pick a candidate. Pass: the candidate window sits under the caret, the chosen text lands in the box, and nothing is typed into the app around it.
2. **Focus.** Click into the page and type; open `#general`, click the message box and type; press Tab from there. Pass: keys go where the last click was, Tab never gets stuck inside the page, and the page's caret disappears when the message box has focus.
3. **The keyboard comes back.** Click into the page's text box. Press Ctrl+K and type: the letters appear in the quick switcher. Press Esc, then type. Pass: no key goes nowhere. Then press **prompt** and type without clicking first: the letters appear in the dialog Opencord shows.
4. **Shortcuts.** With the page focused, press Ctrl+K (quick switcher), Ctrl+, (settings) and Alt+Left (back). Pass: the app does each and **Keys this page received** doesn't show it. Ctrl+F, Ctrl+P, F5 and Ctrl+R do nothing at all (no find bar, print dialog or reload).
5. **The area follows panels.** Drag the member list's edge, collapse the channel list, resize and maximise the window, and move it to a second monitor with another scale (100% and 150%). Pass: the page always fills its panel exactly, with no gap or overlap, and stays sharp.
6. **Pictures under menus.** Open the channel menu, a context menu, the quick switcher and a dialog over the page. Pass: the page shows as a still picture under each (not a hole, not on top of the menu, not black), with the turning square at its last position, and it moves again when the menu closes.
7. **Dialogs.** Press **alert**, **confirm** and **prompt**. Pass: Opencord's own dialogs, not the browser's; what happened shows your answer.
8. **A covered page that asks.** Press **alert in 3 s**, open the quick switcher and wait. Pass: the app doesn't freeze, the alert is Opencord's dialog, and the page answers again after both are closed.
9. **Links.** Press the link, then **window.open**. Pass: each shows Opencord's "Leave Opencord?" dialog, then the default browser.
10. **Files.** Press the page's file input. Pass: one file picker, opened by Opencord; the chosen file's name and size appear under What happened. Press **upload the file**: it says uploaded.
11. **Refused things.** Press **go to a data: address**, **A download**, **microphone**, **notifications** and **clipboard.readText**. Pass: no download, no prompt of any kind, no line starting with FAIL, and the page stays.
12. **The clipboard.** Press **write the clipboard**, then **opencord.readClipboard**. Pass: Opencord asks first; after Allow the page shows `from web check`.
13. **Fullscreen.** Press **fullscreen**. Pass: the square's panel fills the page's area only; the window doesn't go fullscreen.
14. **Storage.** Quit Opencord, start it and open the channel again: **loads kept on this device** went up. Settings → Storage lists the plugin; **Clear** empties it (the count starts at 1 again).
15. **Developer tools.** Server settings → Plugins → Web check → Dev tokens → Create, then run the command shown, replacing `opencord-plugin` with `cargo run -p opencord-plugin-cli --` and adding `tests/web-check` at the end. Open the channel again and right-click the page. Pass: inspecting is offered and opens. An ordinary member (join with an invite from a second profile) is not offered it.
16. **No WebView2 runtime.** On a PC (or VM) without the runtime (uninstall "Microsoft Edge WebView2 Runtime"; Windows 10 only, Windows 11 ships it). Pass: the app starts, a plugin page shows "This needs Microsoft Edge WebView2" with a link to get it, nothing crashes. Reinstall the runtime: the page opens after Reload, without restarting.
17. **Closing.** Open three plugin pages in tabs, close them, close the app. Pass: no `msedgewebview2.exe` left in Task Manager after a few seconds.
18. **Round corners.** Open the plugin channel and look at the bottom two corners; then start the activity (voice channel, Activities) and look at all four corners of its tile, large and (after **Back to grid** in the channel's header) small. Pass: the page's corners follow the panel's and the tile's rounding, with nothing square sticking out, also after resizing the window and under a menu (the still picture).
19. **The activity preview.** In the grid, move over the activity and press it. Pass: the call's controls show above it and aren't hidden by the page, the pointer is a hand, the press only makes the activity large (nothing is drawn or pressed inside the page), and while it is small, typing goes to the app. Right-press the small one: the menu offers **Close**. In the large view the page takes presses and typing again, fills the tile with no bar of the app's above it, and **Back to grid** and **Close activity** are in the channel's header.

The WebView2 user data is in `webview2` under the storage root the app gives the web area (one profile folder per storage id under `webview2\EBWebView`). Pass for the whole check: nothing is ever written beside `opencord.exe`.

## 5. Pages kept per tab, and their notes

For a branch with kept plugin pages (`feat/plugin-pages` or later). Pack the counting plugin too, install it and create a channel of the type **Counter**:

```powershell
cargo run -p opencord-plugin-cli -- pack app/integration_test/plugins/page-counter --out counter.zip
```

Its page counts the server's ticks, one a second. Do not commit `counter.zip`.

1. **Kept in its tab.** Open the Counter channel, replace the text in its box with `hello` and scroll about halfway. Open `#general`, wait ten seconds and come back. Pass: no loading, the count went up by about ten while you were away, and the box and the scroll are as you left them.
2. **Kept in a back tab.** The same, with another app tab in front instead. Pass: as above.
3. **Back after another plugin.** In the same tab, open the Web check channel, then Counter again. Pass: the page loads again, the count goes on from where it was (not from 0), and the scroll is where you left it. The box is empty: Windows doesn't keep typed text.
4. **Back after a restart.** Open `#general`, quit Opencord, start it and open Counter. Pass: as in step 3.
5. **Clear.** User settings → Windows & behavior → Plugin storage → **Clear** for Page Counter, then open the channel. Pass: the count starts at 0 and the box says `typed`.
6. **Switching at the limit.** Make five plugin channels and open four of them, each in its own app tab. In one tab, switch to the fifth and back several times quickly. Pass: no error state, no endless loading, and the other three tabs' pages are still as you left them.

## 6. Only once the page is drawn inside Flutter

Skip this until the branch under test has WebView2's composition mode (smooth plugin pages design §6; from plan Task 11 on feat/plugin-pages). Then step 6 of section 4 changes: a menu or dialog draws over the page, which keeps moving. When the first page opens, the app log says either `pages are drawn inside Flutter, on <the GPU>` or `pages are drawn in windows: <why>`; write down which.

1. Menus, dialogs and toasts draw over the page, with no still picture and no flash.
2. Focus, keys and typing with an IME; scrolling and right-click; dropping a file on the page; fullscreen; developer tools.
3. Mouse, touch and pen work in the page, and the pointer changes over links and text boxes.
4. An activity moves between its tile and the large view without reloading.
5. A video keeps playing behind a menu. Write down whether it looks late (try a YouTube embed or the map).
6. Two screens with different scales: the page stays sharp and fills its panel on both.
7. On a PC without a working GPU (or a VM), expect texture mode on the software adapter: the app log says `pages are drawn inside Flutter, on Microsoft Basic Render Driver`. Write down that line, the app's CPU use with the Zomboid map or a video playing in the page (Task Manager), and how late the map or video looks. A child window (with the still picture under menus) appears only where Flutter itself draws in software; then the log says `pages are drawn in windows: …`.
8. Click in a text box in the page, then on the app outside the page (the message box, a channel name): typing goes to the app, not the page. Click the page again: typing goes back to it.
9. A `<select>` list, the page's right-click menu and the IME's candidate window open at the page, not at the window's top-left corner, also with the page scrolled into a panel lower down.
10. Type in a text box in the page, open a menu over it (right-click a channel), close it with Escape or a click outside: typing goes to the page again without clicking it.
11. Drop a file on a page that takes files (a page with a drop zone, or the file test plugin): it reaches the page. The page sees the drag only as it ends, so a drop zone in the page doesn't light up while you drag; write down whether that matters. Drop a file on the chat or the music player off the page: it goes to the app as before. With a menu open over the page, a file dropped there doesn't reach the page.
