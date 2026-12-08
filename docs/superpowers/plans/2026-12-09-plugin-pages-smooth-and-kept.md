# Smooth Plugin Pages and Pages Kept per Tab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Opencord drawing over a plugin page no longer freezes or flashes. macOS and Windows draw pages inside Flutter. Each app tab keeps its last plugin page alive, and a page left for another plugin comes back from a note on disk.

**Architecture:**
- **The swap:** the picture swap in `opencord_web_area` is put in order (picture first, page last) and only covers pages that are overlapped. On Linux the picture travels as raw pixels.
- **macOS and Windows:** the page moves into Flutter, as a platform view on macOS and a texture on Windows.
- **Kept pages:** a keeper keeps one plugin page alive per app tab. When it lets a page go, the controller first takes a note: the engine's session state (or the address and scroll on Windows) plus `sessionStorage`. The core keeps the note on disk, and the next open of that channel loads from it.

**Tech Stack:** Flutter with Riverpod, Dart, Rust (`opencord-core`, flutter_rust_bridge), JavaScript (`bridge.js`), WebKitGTK 4.1 (C++), WebView2 (C++/WinRT), WKWebView (Swift).

**Spec:** `docs/superpowers/specs/2026-12-09-plugin-pages-smooth-and-kept-design.md` ("§" below). It amends `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md` ("web apps §").

## Global Constraints

- **Branches and worktrees.** Both tracks start from `origin/docs/plugin-pages-smooth-and-kept`, which holds the design and this plan on top of `feat/plugin-web-apps`.

  | Track | Branch | Worktree | Pull request |
  |---|---|---|---|
  | Sonnet | `feat/plugin-pages` | `/home/amin/dev/opencord-pages-app` | One **draft** PR into `beta`, opened at CP1, titled `feat: smooth plugin pages and pages kept per tab`. Its body's first line is `Waits for #63 (feat/plugin-web-apps).` while #63 is open. Claude never merges it. |
  | Opus | `feat/plugin-pages-native` | `/home/amin/dev/opencord-pages-native` | A draft PR into `beta` titled `ci: plugin pages native (do not merge)`, only so CI runs (CI runs only on PRs into `beta`, `canary` and `main`). Closed at Task 8. |

  At each checkpoint, merge `origin/feat/plugin-web-apps` into the branch first (a merge commit). Once #63 has merged, merge `origin/beta` instead.
- **Commands:** every `cargo`, `flutter`, `dart` and `flutter_rust_bridge_codegen` command starts with `source /home/amin/dev/opencord/.superpowers/sdd/media/env.sh &&` when that file exists. Without it, export `CARGO_INCREMENTAL=0`. Run `df -h /` before each `.github/check.sh` and each desktop build, and stop if less than 5 GB is free. Never run `cargo clean`.
- **No input injected into a real desktop session.** Never run `ydotool`, `xdotool` or anything like them against the owner's desktop. Keystroke tests run only inside `xvfb-run`.
- **Standing rules for Sonnet:** you are Sonnet 5.5 in Claude Code, and `CLAUDE.md` loads by itself. Follow `GEMINI.md`'s "How to write code here" (all subsections), "Write docs from the code, not from memory" and "Reports and the ledger". Ignore its "Current work" and "When you're stuck". Don't edit `GEMINI.md`.
- **Values from the spec, exactly:**

  | Name | Value | Where |
  |---|---|---|
  | `webAreaSnapshotWait` (Dart gives up on a picture) | `Duration(milliseconds: 400)` | `controller.dart` |
  | `kSnapshotWaitMs` (Linux engine snapshot, then the fallback) | `250` (unchanged) | `oc_webkit.cc` |
  | `webAreaUncoverHold` | `Duration(milliseconds: 150)` | `web_area.dart` |
  | `webAreaNoteWait` (the whole `takeNote`, script included) | `Duration(milliseconds: 400)`; the native `sessionStorage` script gets 200 ms of it | `controller.dart` |
  | `webAreaSessionMaxBytes` (`sessionStorage` kept in a note, as UTF-8 JSON) | `1048576` | `controller.dart` |
  | `NOTE_MAX_BYTES` (one note on disk) | `3 * 1024 * 1024` | `notes.rs` |
  | `NOTE_MAX_AGE` | 30 days | `notes.rs` |
  | Server views per session | 4 (`VIEWS_PER_SESSION`, unchanged) | server |
  | Tabs | 6 (`maxTabs`, unchanged) | `voice_tabs.dart` |
- **The place key of a note:** `channel:<channel id>`, for example `channel:4021`. The storage id already names the plugin and the server. Activities never get notes.
- **Log lines** (`webAreaLogger`, which the app routes to `appLog(name: 'web_area')`): `swap <area> <step> +<ms>ms`, where `<ms>` counts from the start of that swap. The steps, in order, are `cover-asked`, `picture-received` (or `picture-missing`), `picture-shown`, `view-hidden`, `uncover-asked`, `view-shown`, `picture-removed`. Notes log `note <area> taken <bytes>B +<ms>ms`, `note <area> session-dropped <bytes>B` and `note <area> restored`.
- **UI rules:** `OcIcons`, `OcText`, `context.oc`, `OcSpinner` only. No Material icons, `InkWell` or literal colours.
- **Decisions entry:** **D111** (D108–D110 are on `feat/plugin-web-apps`). At Task 9, check `beta` and the open pull requests again, and take the next free number if D111 has gone.

## Review Focus

1. **Back to a page while it's being offloaded** (plugin A → plugin B → A again within 200 ms): one page for A in the end, loaded from the note just taken, never two and never a stale note. Tested in Task 8 (`back_during_an_offload_loads_the_new_note`).
2. **A menu opened and closed before its picture arrives:** the page ends up shown, with no picture and no hidden frame sent after the last shown one. Tested in Task 1 (`a_quick_open_and_close_leaves_the_page_shown`).
3. **Clear, uninstall or leaving the server while a kept page is hidden in a back tab:** the page closes, its note is deleted, and that tab later opens the channel fresh. Tested in Task 8 (`clear_closes_kept_pages_and_drops_their_notes`).
4. **Two tabs on one plugin channel, and one of them opens another plugin:** the shared page stays alive for the other tab. Tested in Task 3 (`a_page_another_tab_shows_is_not_released`).
5. **A note whose address isn't on the plugin's origin** (a damaged note, or a Windows note from a page that ended up elsewhere): the entry page loads instead. Tested in Task 6 (`a_note_off_the_origin_loads_the_entry`).

## Working Rules

1. **Owners.** Scores 4–5 are Opus's (native code, the core, page life cycles), and 1–3 are Sonnet's. Sonnet never starts an Opus task.
2. **Order:**
   - **Sonnet:** Tasks 1–3, then CP1, without waiting for Opus. Task 9 comes after Task 8.
   - **Opus:** Tasks 4–6, alongside Sonnet. Task 7 is Sonnet's review of Opus's Tasks 4–6 (below). Then Opus does Tasks 8, 10–13.
   - **Task 8 starts once CP1 has passed and the ledger says `Native track done at <commit>`.**
3. **Ledger:** `/home/amin/dev/opencord/.superpowers/sdd/plugin-pages/ledger.md` (untracked, and both tracks write to it). One entry per task holds:
   - the commit;
   - the test command, with its RED and GREEN output pasted;
   - each mutation as `file:line old → new`, with its failing output pasted, or the line isn't claimed;
   - deviations, or "none". A deviation is any non-test line the plan doesn't give that changes behaviour, text, an interface or a dependency.
4. **Tests drive the path that ships.**
   - A widget test drives the real widget through `MockApp` (`test/support/app.dart`), and its fake native views are `app.webAreas` (`FakeWebAreaPlatform`).
   - A test calls a helper directly only where the plan names that helper.
   - Every test begins with a comment saying which mutation fails it.
5. **Checkpoints.**
   1. Run `.github/check.sh client` (`.github/check.sh` with no argument at CP2 and CP4).
   2. Push, then read every failed check with `gh run view <id> --log-failed`, and fix it on the branch.
   3. **Wait until no check is pending,** then paste `gh pr checks` into the ledger.
   4. Stop. Only the owner, or Opus's review written in the ledger as `CPn PASS`, lifts a checkpoint. Nothing after a checkpoint starts before that.
6. **When stuck** (the same step fails three times, or the plan and the code disagree), write the question at the end of the ledger and stop.
7. **Commits:** Conventional Commits, each ending with the `Co-Authored-By` line Claude Code gives you. Run `dart format` on the changed files before each commit.

## Milestones

| Task | What | Score | Owner |
|---|---|---|---|
| **M1 The swap, and the keeper, on the fakes** | | | |
| 1 | The swap in order: picture first, hold, placeholder, logs | 3 | Sonnet |
| 2 | Only overlapped pages are covered; popups take input | 3 | Sonnet |
| 3 | Each tab's plugin page, and the keeper that keeps it alive | 3 | Sonnet |
| CP1 | | | |
| **Native track** (Opus, alongside M1) | | | |
| 4 | Linux pictures as raw pixels at the screen's scale | 4 | Opus |
| 5 | The core keeps notes; `sessionStorage` comes back once | 5 | Opus |
| 6 | Taking a note, and loading from one, on Linux, Windows and macOS | 5 | Opus |
| 7 | Sonnet reviews Tasks 4–6 by reading | 2 | Sonnet |
| **M2 Together** | | | |
| 8 | Merge the native track; offload and restore; the server's limit | 5 | Opus |
| CP2 | | | |
| 9 | Docs, the decisions entry, the OS agents' checks | 2 | Sonnet |
| **M3 No swap on macOS and Windows** | | | |
| 10 | macOS: the page in a platform view | 5 | Opus |
| 11 | Windows: composition mode in a texture | 5 | Opus |
| CP3 | | | |
| 12 | The WPE test app, and the report to the owner | 4 | Opus |
| 13 | Live check with mixed latency; final review | 5 | Opus |
| CP4 | | | |

## File Map

- `app/packages/opencord_web_area/lib/src/`:
  - `web_area.dart`: Tasks 1, 10 and 11;
  - `controller.dart`: Tasks 1, 4 and 6;
  - `log.dart` (new): Task 1;
  - `platform.dart`, `channel_platform.dart` and `fake_platform.dart`: Tasks 4, 6, 10 and 11.

  Its tests are in `test/web_area_test.dart`, `test/controller_test.dart` and `test/channel_platform_test.dart`.
- **Linux:** `app/packages/opencord_web_area/linux/{oc_web_abi.h,opencord_web_area_plugin.cc,webkit/oc_webkit.cc}`: Tasks 4 and 6.
- **Windows:** `app/packages/opencord_web_area/windows/opencord_web_area_plugin.cpp`: Tasks 6 and 11.
- **macOS:** `app/packages/opencord_web_area/macos/Classes/OpencordWebAreaPlugin.swift`: Tasks 6 and 10.
- **Real engines:** `app/integration_test/web_area_smoke_test.dart`: Tasks 4, 6, 10 and 11.
- **Covers:**
  - `app/lib/ui/web_area_cover.dart` and `app/lib/ui/widgets/popup_route.dart`: Task 2;
  - `app/lib/features/plugins/plugin_area.dart`: Tasks 1 and 8;
  - `app/lib/app_start.dart`: Task 1.
- **Tabs and keeping:**
  - `app/lib/features/tabs/voice_tabs.dart`: Task 3;
  - `app/lib/features/tabs/plugin_page_keeper.dart` (new): Tasks 3 and 8. It lives beside the tabs it reads, because `core/providers` never imports `features/`;
  - `app/lib/core/providers/plugin_views.dart`: Task 8;
  - `app/lib/features/shell/desktop_shell.dart`: Task 3.
- **The core:**
  - `crates/opencord-core/src/views/web/notes.rs` (new), `views/web/{mod,serve,bridge,tests}.rs`, `views/client.rs` and `api/views.rs`: Task 5;
  - `crates/opencord-plugins/web/bridge.js`: Task 5;
  - the generated bindings, `app/lib/core/repository/repository.dart`, `app/lib/core/rust/rust_repository.dart` and `app/lib/core/mock/mock_repository.dart`: Task 5.
- **Docs:** `docs/plugins.md`, `docs/decisions.md`, `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md` (§8, §9.1, §10) and `docs/plans/web-apps-check-{windows,macos}.md`: Task 9.

---

## M1 The swap, and the keeper, on the fakes

### Task 1: The swap in order

**Owner:** Sonnet. **Score:** 3 (what the person sees on every system).

**Files:**
- Modify `app/packages/opencord_web_area/lib/src/{web_area,controller}.dart` and `lib/opencord_web_area.dart` (exports).
- Create `lib/src/log.dart`.
- Modify `app/lib/features/plugins/plugin_area.dart`, `app/lib/ui/web_area_cover.dart` (`CoverableWebArea.placeholder`) and `app/lib/app_start.dart`.
- Test in `app/packages/opencord_web_area/test/web_area_test.dart`.

**Interfaces:**
- **Produces:**
  - `typedef WebAreaLogger = void Function(String message);` and `WebAreaLogger webAreaLogger = debugPrint;`, both in `log.dart` and exported;
  - `const webAreaUncoverHold = Duration(milliseconds: 150);`, exported;
  - `webAreaSnapshotWait` becomes 400 ms;
  - `WebArea({..., Widget? placeholder})`;
  - `CoverableWebArea({..., Widget? placeholder})`, passed through.
- **Today's behaviour, for reference:**
  - `_coverWith` sets the picture and `_showView = false` in one `setState`, then calls `_report()`.
  - `_uncover` removes the picture and sets `_showView = true` in one `setState`.
- **New behaviour:**
  - **Cover:**
    1. Ask `controller.snapshot()`.
    2. On a picture: `setState(_picture = picture)`, with the view still shown. On null: `setState(_placeholder = true)`.
    3. `await SchedulerBinding.instance.endOfFrame` twice: the frame that paints it, plus one.
    4. Then, if this is still the latest cover and the area is still covered: `_showView = false` and `_report()`.
  - **Cover while a held uncover is pending:** the view never showed again and the picture is still up. Cancel the hold timer, ask for no new snapshot, and do nothing else.
  - **Uncover:**
    1. Bump `_cover`.
    2. Start a `Timer(webAreaUncoverHold)`.
    3. When it fires and the area is still uncovered: `_showView = true`, then await the `setFrame` future that `_report()` now returns (`Future<void>?`, null when nothing changed).
    4. Then `await SchedulerBinding.instance.endOfFrame`.
    5. Then, if still uncovered, remove the picture or placeholder (`setState`).
  - **Disposal:** `dispose()` cancels the timer.
  - **Building:** `build` shows the picture while there is one, whether `covered` is true or not (the picture stays up through the hold). Otherwise it shows `placeholder` while `_placeholder`, and otherwise `SizedBox.expand()`.
  - **Logs:** each step calls `webAreaLogger` with the Global Constraints line, timed by one `Stopwatch` per swap.
- **The app's side:**
  - **`app_start.dart`:** next to `WebAreaPlatform.instance = platform`, set `webAreaLogger = (message) => appLog(message, name: 'web_area');`.
  - **`plugin_area.dart`:** pass `placeholder:` to `CoverableWebArea`: a `ColoredBox(color: colors.chat)` holding `Center(child: Icon(OcIcons.extension, size: 48, color: colors.textMuted))`, with `key: const ValueKey('web-area-placeholder')`.

- [ ] **Step 1: Write the failing tests** in `web_area_test.dart`, using the file's `start`, `_app` and `view()` helpers. Pump with `tester.runAsync` wherever a real PNG is decoded, as the existing cover test does.
  - **`the_picture_is_on_screen_before_the_page_hides`.** Fails if the view is hidden in the same step as the picture is set.
    1. Cover.
    2. Once the snapshot is decoded and one frame is pumped, expect `find.byType(RawImage)` once **and** `view().visible == true`.
    3. After two more pumps, expect `view().visible == false`.
  - **`the_page_shows_before_the_picture_goes`.** Fails if the picture goes in the same step as the view shows.
    1. Cover, then uncover.
    2. `pump(webAreaUncoverHold)`, then one more `pump()`: expect `view().visible == true` **and** `RawImage` still found.
    3. `pump()` again: expect `RawImage` not found.
  - **`a_cover_within_the_hold_keeps_the_page_hidden`.** Fails if the hold timer is dropped.
    1. Cover (picture shown, view hidden), then uncover.
    2. After 100 ms, cover again, then pump 500 ms.
    3. `platform.calls` holds exactly one `snapshot:` entry, and no `setFrame` with `visible` after the first hidden one.
  - **`a_quick_open_and_close_leaves_the_page_shown`** (Review Focus 2). Fails if the snapshot's reply is used without checking that it's still the latest cover.
    1. Set `snapshotDelay = 200 ms`.
    2. Cover, then uncover at 50 ms, then pump 800 ms.
    3. Expect `view().visible == true`, no `RawImage`, and the last `setFrame` call `visible`.
  - **`a_missing_picture_shows_the_placeholder`.** It replaces `a_slow_snapshot_shows_the_background`, and fails if a missing picture leaves the area empty.
    1. Set `snapshotDelay = 2 s`, with `placeholder: const ColoredBox(key: ValueKey('ph'), color: Color(0xFF123456))`.
    2. After `webAreaSnapshotWait` plus three pumps, expect `find.byKey(ValueKey('ph'))` and `view().visible == false`.
  - **`each_swap_step_is_logged`.** Fails if any one log call is removed.
    1. Collect `webAreaLogger` into a list, and restore it in `addTearDown`.
    2. Cover and uncover.
    3. The steps, read from each line's third word, equal `['cover-asked','picture-received','picture-shown','view-hidden','uncover-asked','view-shown','picture-removed']`.
  - **Existing tests:** update `a_covered_area_shows_its_picture_and_hides_the_view` and `the_page_keeps_focus_after_a_cover` for the hold. Each gets `await tester.pump(webAreaUncoverHold)` after uncovering. Their assertions don't change.
- [ ] **Step 2: Run** `cd app/packages/opencord_web_area && flutter test test/web_area_test.dart`. Expect the new tests to fail.
- [ ] **Step 3: Implement** as in Interfaces.
- [ ] **Step 4: Run** the package's tests, then `cd app && flutter test test/widget/plugins/`. Expect everything to pass. A plugin widget test that waited for the old order gets a pump of `webAreaUncoverHold`, and nothing else changes.
- [ ] **Step 5: Mutations** (one per test above), pasted.
- [ ] **Step 6: Commit** `fix(plugins): a page hides only after its picture shows, and shows before it goes`.

### Task 2: Only overlapped pages are covered

**Owner:** Sonnet. **Score:** 3.

**Files:**
- Modify `app/lib/ui/web_area_cover.dart` and `app/lib/ui/widgets/popup_route.dart`.
- Test in `app/test/widget/plugins/web_area_cover_test.dart`.

**Interfaces:**
- **`OcPopupRoute.buildPage`:** wraps `content` (inside the layout, around the popup itself) in `WebAreaCover(inflate: popupMargin, child: ...)`.
- **`WebAreaCover`** gains `final double inflate` (default 0). It reports `rect.inflate(inflate)`, so a popup's shadow stays covered.
- **`WebAreaCovers.drawsOver(route)`:** `route is OcPopupRoute` returns **false**. Those routes report their own rectangle instead. Dialogs (`_OcDialogRoute`), other `PopupRoute`s and see-through pages still cover everything.
- **`WebAreaCovers`** gains `bool get popupOpen`: true while an `OcPopupRoute` is pushed. The observer tracks them in a set of their own.
- **`CoverableWebArea`:**
  - passes `interactive: widget.interactive && !(_covers?.popupOpen ?? false)`. A page beside an open menu keeps showing, but a click on it reaches the menu's barrier and closes the menu, as today;
  - listens for `popupOpen` changes with the existing `_check`, so it rebuilds.

- [ ] **Step 1: Write the failing tests** with the file's `_twoPages` (two activity pages side by side, 1440×900).
  - **`a_menu_covers_only_the_page_under_it`.** Fails if `drawsOver` still covers for `OcPopupRoute`.
    1. Open an `OcMenu` (`showOcMenu`, from a button at the left page's top-left corner) whose box overlaps the left page only.
    2. After 400 ms, the left area is hidden (its last `setFrame` isn't `visible`), and the right area is still visible.
  - **`a_page_beside_a_menu_takes_no_presses`.** Fails if `interactive` ignores `popupOpen`.
    1. Open the same menu.
    2. The right area's last `setFrame` says `interactive: false`.
    3. After the menu closes, it says `true` again.
  - **`a_dialog_still_covers_every_page`.** Fails if `_OcDialogRoute` was excluded too.
    1. Open `showOcDialog`.
    2. Both areas are hidden.
- [ ] **Step 2: Run** `cd app && flutter test test/widget/plugins/web_area_cover_test.dart`. Expect the new tests to fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `flutter test test/widget/plugins/ test/widget/shell/`. Expect them to pass.
- [ ] **Step 5: Mutations**, pasted.
- [ ] **Step 6: Commit** `fix(plugins): a menu hides only the pages under it`.

### Task 3: Each tab's plugin page, and the keeper

**Owner:** Sonnet. **Score:** 3 (what lives and what's destroyed).

**Files:**
- Modify `app/lib/features/tabs/voice_tabs.dart` and `app/lib/features/shell/desktop_shell.dart`.
- Create `app/lib/features/tabs/plugin_page_keeper.dart`. It lives in `features/`, beside the tabs it reads; nothing in `core/` imports it.
- Tests in `app/test/unit/shell/voice_tabs_test.dart` and `app/test/widget/plugins/plugin_page_keeper_test.dart` (new).

**Interfaces:**
- **In `voice_tabs.dart`:**
  - `final class PluginChannelPlace { const PluginChannelPlace(this.serverKey, this.channelId); final String serverKey; final int channelId; }`, with `==`, `hashCode` and `toString` as `TextChannelPlace` has them.
  - `VoiceTab.pluginPage: PluginChannelPlace?` (constructor default null), and `copyWith({..., PluginChannelPlace? pluginPage})`.
  - `PluginChannelPlace? pluginPlaceOf(Ref ref, Selection selection)`: the channel `textPlaceOf` would look up, when its `kind == ChannelKind.plugin`; otherwise null.
  - `VoiceTabsNotifier._followPlugin(Selection)`, called beside `_followText` from both listeners in `build`. A non-null place that differs from the front tab's `pluginPage` replaces it. Null leaves it as it was.
  - `add()` gives the new tab `pluginPage: null`.
  - Closing a tab keeps `pluginPage` in its `ClosedTab`, so Reopen Closed Tab brings it back.
- **`plugin_page_keeper.dart`:**
  - `final pluginPageKeeperProvider = NotifierProvider<PluginPageKeeper, Set<ChannelPlace>>(PluginPageKeeper.new);`
  - `class PluginPageKeeper extends Notifier<Set<ChannelPlace>>`. Its state is the set of channel places kept alive.
  - It `ref.listen`s to `voiceTabsProvider` (with `fireImmediately: true`). The wanted set is `{for (tab in tabs) if (tab.pluginPage case final p?) ChannelPlace(p.serverKey, p.channelId)}`.
  - Each newly wanted place is kept with `_kept[place] = ref.listen(pluginViewProvider(place), (_, _) {})`, as `activity_sessions.dart` keeps activities. A place no longer wanted calls `_release(place)`, which (in this task) does `_kept.remove(place)?.close()`. Task 8 puts the offload in front of that close.
  - **The shell keeps it alive:** in `desktop_shell.dart`, `ref.listenManual(pluginPageKeeperProvider, (_, _) {})` beside the `webStorageJanitorProvider` line.

- [ ] **Step 1: Write the failing tests.**
  - **In `voice_tabs_test.dart`** (the file's container setup; add a plugin channel `Channel(id: 14, kind: ChannelKind.plugin, name: 'board', position: 4)` to `_channelsA`):
    - **`a_tab_remembers_its_last_plugin_channel`.** Fails if `_followPlugin` clears the field on a text channel. Select 14, then 10: `front.pluginPage == PluginChannelPlace(_a, 14)`.
    - **`a_new_tab_starts_without_a_plugin_page`.** Fails if `add()` copies it. Select 14, then `add()`: the new tab's `pluginPage` is null, and the first tab's is still `(_a, 14)`.
  - **In `plugin_page_keeper_test.dart`** (`MockApp.pump`, the mock server's `tickets` plugin channel via `ticketsChannel(app)`; open channels through `navigationProvider` as `plugin_area_place_test.dart` does). For the second plugin channel, add one more channel of the tickets type to the mock server through the mock repository's channel creation, as the channel tests do. Name it `tickets-2`.
    - **`a_tab_keeps_its_plugin_page_while_it_shows_a_text_channel`.** Fails if the keeper doesn't keep the front tab's page.
      1. Open tickets, then `#general`.
      2. No `dispose:<area>` in `app.webAreas.calls`.
      3. The area's last `setFrame` is hidden.
      4. Opening tickets again makes no new `create:`.
    - **`a_page_in_a_back_tab_stays_alive`.** Fails if the keeper reads only the front tab.
      1. Tab 1 on tickets; `add()` a tab, which shows `#general`.
      2. No `dispose:`.
      3. `activate(tab1)` shows the same area, with no new `create:`.
    - **`opening_another_plugin_in_the_tab_releases_the_old_page`.** Fails if `_release` doesn't close the subscription.
      1. Tickets, then tickets-2, in one tab.
      2. `dispose:<tickets area>` is recorded.
      3. The mock repository's closed views include the tickets view id.
    - **`closing_a_tab_releases_its_page`.**
    - **`a_page_another_tab_shows_is_not_released`** (Review Focus 4). Fails if the keeper releases by tab rather than by the set of wanted places.
      1. Tabs 1 and 2 both on tickets.
      2. Tab 2 opens tickets-2.
      3. No `dispose:` for the tickets area.
- [ ] **Step 2: Run** both files. Expect the new tests to fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `cd app && flutter test test/unit/shell/ test/widget/plugins/ test/widget/shell/`. Expect them to pass.
- [ ] **Step 5: Mutations**, pasted.
- [ ] **Step 6: Commit** `feat(plugins): each tab keeps its plugin page alive`.

### CP1

Follow Working Rule 5 with `.github/check.sh client`, and open the Sonnet track's draft PR (Global Constraints). The PR body lists Tasks 1–3, written from `git diff`, plus the before and after of a live swap's log lines if you could run the app. Otherwise it says "not run live".

---

## Native track (Opus)

### Task 4: Linux pictures as raw pixels at the screen's scale

**Owner:** Opus. **Score:** 4 (main-thread native code).

**Files:**
- Modify `linux/oc_web_abi.h` (`OC_WEB_ABI_VERSION 6`), `linux/webkit/oc_webkit.cc` and `linux/opencord_web_area_plugin.cc`.
- Modify `lib/src/{platform,channel_platform,fake_platform,controller}.dart`.
- Test in `test/{channel_platform,controller}_test.dart` and `app/integration_test/web_area_smoke_test.dart`.

**Interfaces:**
- **Dart:**
  - `enum WebAreaPixelFormat { png, bgra }`
  - `class WebAreaPixels { const WebAreaPixels({required this.bytes, required this.width, required this.height, required this.stride, required this.format}); ... }`
  - `WebAreaPlatform.snapshot(int area)` returns `Future<WebAreaPixels?>`.
  - The channel's reply is either a `Uint8List` (a PNG, from Windows and macOS as today) or a map `{'bgra': Uint8List, 'width': int, 'height': int, 'stride': int}` (Linux).
  - `WebAreaController.snapshot()` decodes PNG with `instantiateImageCodec`, as today, and `bgra` with `ui.decodeImageFromPixels(..., ui.PixelFormat.bgra8888, ..., rowBytes: stride)`.
  - The fake's `picture` stays a PNG `Uint8List`. A new `pixels` field (a `WebAreaPixels?`) wins when it's set.
- **Linux:**
  - `OcWebSnapshotDone` becomes `(void* user, const uint8_t* bgra, int width, int height, int stride)`.
  - `png_of` becomes `pixels_of`. It keeps the one-colour check and drops the PNG encode.
  - The fallback draws at `gtk_widget_get_scale_factor`: the surface is `width*scale` × `height*scale`, with `cairo_surface_set_device_scale`.
  - The engine's snapshot is sent at whatever size it comes.
  - The plugin copies the bytes into `fl_value_new_uint8_list` once.

- [ ] **Step 1: Write the failing tests:**
  - `a_raw_picture_becomes_an_image` (in `controller_test.dart`, with `pixels` of 2×1 BGRA and a stride of 8): the image is 2×1. Fails if `bgra` goes to the PNG codec.
  - `a_linux_picture_map_is_read` (in `channel_platform_test.dart`).
  - `a_covered_page_gives_a_sharp_picture` (smoke test, Linux only): with the device pixel ratio at 2 under Xvfb (`GDK_SCALE=2`), the picture of a 200×100 area is 400×200 and not one colour. Fails if the fallback draws at logical size.
- [ ] **Step 2: Measure before.** In a scratch harness (the one in the session scratchpad, `pngbench`, or a fresh one), time `snapshot` → reply at 1280×800 and 2560×1600 on the dev laptop. Write the numbers in the ledger.
- [ ] **Step 3: Implement**, then run the package tests and the smoke test under `xvfb-run`.
- [ ] **Step 4: Measure after.** The same two sizes, in the ledger. The time on the main thread must be under 10 ms at 2560×1600, or the ledger says why not.
- [ ] **Step 5: Commit** `perf(plugins): Linux sends a covered page's picture as raw pixels`.

### Task 5: The core keeps notes; `sessionStorage` comes back once

**Owner:** Opus. **Score:** 5 (data on disk, served to pages).

**Files:**
- Create `crates/opencord-core/src/views/web/notes.rs`.
- Modify `views/web/{mod,serve,bridge}.rs`, `views/client.rs`, `api/views.rs` and `crates/opencord-plugins/web/bridge.js`.
- Regenerate the bindings (`cd app && flutter_rust_bridge_codegen generate`).
- Modify `app/lib/core/repository/repository.dart`, `app/lib/core/rust/rust_repository.dart` and `app/lib/core/mock/mock_repository.dart`.
- Tests in `views/web/tests.rs`, `notes.rs` and `app/test/unit/state/plugin_views_test.dart` (for the mock).

**Interfaces:**
- **Storage on disk:**
  - `Notes::new(plugins_dir)` keeps `<plugins_dir>/notes/<storage id>/<hex sha256 of place>.json`, which holds `{"place", "files", "saved_ms", "note"}`.
  - `files` is the hex SHA-256 of the view's web files, sorted by path, as `path\tsha256\n` lines.
- **API:**
  - `web_app_save_note(view_id, place, note) -> Result<(), CoreError>` (a web view that is open; at most `NOTE_MAX_BYTES`, else `InvalidInput "the note is too big"`).
  - `web_app_load_note(view_id, place) -> Result<Option<String>, CoreError>`. It gives None, and deletes the file, when the files hash differs or the note is older than `NOTE_MAX_AGE`.
  - `web_app_drop_note(storage_id, place)`.
  - `web_app_forget_storage` also removes `notes/<storage id>/`.
  - Notes older than `NOTE_MAX_AGE` are pruned once when the views part starts.
  - Files are written to a temporary name first, then renamed.
- **Start settings:** `init_script` accepts `"session"`, a JSON string holding an array of `[string, string]` pairs of at most `webAreaSessionMaxBytes`. Anything else is `InvalidInput`.
  - `web_app_init_script(view_id, start)` keeps the pairs in the view's `Open` and puts `"restoreSession": true` into the bridge settings. The pairs themselves never go into the script.
  - `GET /_opencord/session` for that view answers once: `200`, `application/json; charset=utf-8`, `nosniff`, the content policy, and the pairs. After that it answers `404`. It's the one `/_opencord/` path that answers JSON, and only to its own view.
- **`bridge.js`:** when `start.restoreSession` is true, a synchronous `XMLHttpRequest` to `/_opencord/session`. On `200`, `sessionStorage.setItem` each pair. Any failure is caught, and the page starts without them.
  - **If an engine refuses a synchronous request to the scheme** (Task 6's `the_session_comes_back_through_the_bridge` shows it), fall back on that engine only:
    - the pairs go into the start settings themselves, escaped as the theme is;
    - `bridge.js` writes them only when `sessionStorage.length === 0`;
    - `docs/plugins.md` says that a page which empties its `sessionStorage` and then moves to another of its pages may get the old pairs back there.

    Write this in the ledger as a deviation.
- **Dart:**
  - `Future<void> saveWebNote(String viewId, String place, String note)`
  - `Future<String?> loadWebNote(String viewId, String place)`
  - `Future<void> dropWebNote(String storageId, String place)`

  The mock keeps notes in memory with the same rules, and has a `mockWebFilesVersion` per plugin that stands for the files hash.

- [ ] **Tests** (each with its mutation):
  - `a_note_comes_back_for_the_same_files`
  - `a_note_for_other_files_is_dropped`
  - `a_note_older_than_30_days_is_dropped`
  - `a_too_big_note_is_refused`
  - `forgetting_a_storage_drops_its_notes`
  - `notes_need_an_open_view`
  - `the_session_is_served_once_to_its_view_only` (a second fetch gets `404`; another view gets `404`)
  - `a_bad_session_is_refused`
  - `the_script_carries_no_session_values`
  - Mock: `the_mock_drops_a_note_after_an_update`
- [ ] **Run** `cargo test -p opencord-core views::web` and `cd app && flutter test test/unit/state/`.
- [ ] **Commit** `feat(plugins): the core keeps notes of plugin pages and gives back their session`.

### Task 6: Taking a note, and loading from one

**Owner:** Opus. **Score:** 5 (three engines).

**Files:**
- Modify `lib/src/{platform,channel_platform,fake_platform,controller}.dart`.
- Modify `linux/{oc_web_abi.h,opencord_web_area_plugin.cc,webkit/oc_webkit.cc}` (ABI 7), `windows/opencord_web_area_plugin.cpp` and `macos/Classes/OpencordWebAreaPlugin.swift`.
- Tests in `test/controller_test.dart` and `app/integration_test/web_area_smoke_test.dart`.

**Interfaces:**
- **Dart:**
  - `class WebAreaNote { final Uint8List? engineState; final String? url; final double scrollX, scrollY; final String? session; final WebAreaPixels? picture; Map<String, Object?> toJson(); factory WebAreaNote.fromJson(Map<String, Object?>); }`. The JSON holds `{"v": 1, "engine": base64 | null, "url", "sx", "sy", "session"}` and never the picture.
  - `WebAreaPlatform.takeNote(int area) -> Future<WebAreaNote?>`
  - `WebAreaConfig.restore: WebAreaNote?`
  - `WebAreaController.takeNote()` waits at most `webAreaNoteWait`. It drops a `session` over `webAreaSessionMaxBytes` (UTF-8) and logs `session-dropped`.
- **Native:**
  - **The `sessionStorage` script.** All three engines run it in an isolated world where the engine has one. It reads `JSON.stringify(Array.from({length: sessionStorage.length}, (_, i) => { const k = sessionStorage.key(i); return [k, sessionStorage.getItem(k)]; }))`.
  - **It reads only after the page has had its chance to save.** It first waits until `document.visibilityState === 'hidden'` (listening for `visibilitychange` if it isn't yet), then one more task (`setTimeout(0)`), then reads. The page hears `visibilitychange` before the note, and its handler's writes are in the note. The whole wait stays within 200 ms. If the page never goes hidden in that time, the script reads anyway.
  - **Linux:** `webkit_web_view_get_session_state` + `webkit_web_view_session_state_serialize`. To restore: `webkit_web_view_session_state_new`, `webkit_web_view_restore_session_state`, then `webkit_web_view_go_to_back_forward_list_item` on the current item.
  - **macOS:** `interactionState`.
  - **Windows:** `Source`, plus `scrollX`/`scrollY` read by script. To restore: navigate to `url`, and after the first load, `scrollTo`.
  - **The picture,** where the engine can take one of a hidden page within the wait; otherwise null.
  - **The origin check.** Restoring checks that the restored current address (or `url`) starts with `config.origin + '/'`. Otherwise it loads `entryUrl`.

- [ ] **Tests:**
  - `a_note_survives_json` (controller test)
  - `a_big_session_is_left_out_of_the_note`
  - **Smoke tests,** on all three systems in CI:
    - **`a_note_brings_the_page_back`.**
      - **Setup:** the page sets `#spot` with `history.replaceState`, scrolls to y = 500 in a 3000 px page and fills an input. It writes its `sessionStorage` pair **only inside its `visibilitychange` handler**.
      - **Then:** take the note while hiding the area, dispose, and create with `restore`.
      - **Expect:** the address hash, scroll and input come back on Linux and macOS, and the address and scroll on Windows. `note.session` holds the pair everywhere.
      - **Mutation:** read the session at once, without waiting for hidden, and the pair is missing.
    - **`the_session_comes_back_through_the_bridge`.**
      - **Setup:** the restored page's init script is the real `bridge.js`, wrapped as `bridge.rs`'s `init_script` wraps it, with `restoreSession: true`. Build it in the test from `crates/opencord-plugins/web/bridge.js`, or through the core if the smoke test can reach it. The test's `WebAreaFiles` answers `/_opencord/session` once, with the noted pairs, then `404`.
      - **Expect:** the page reports `sessionStorage` holding the pair at its first script, on all three systems in CI.
      - **Mutation:** answer `404` at once, and the pair is missing.
    - `a_note_off_the_origin_loads_the_entry` (Review Focus 5). A note whose `url` (Windows) or state (Linux and macOS, from another origin's page) points elsewhere loads the entry page.
- [ ] **Run** the package tests, and the smoke test under `xvfb-run` on Linux. Windows and macOS run in CI on the Opus PR.
- [ ] **Commit** `feat(plugins): a plugin page can be noted and loaded back`. Write `Native track done at <commit>` in the ledger.

### Task 7: Sonnet reads Tasks 4–6

**Owner:** Sonnet. **Score:** 2.

After CP1 passes and the ledger says the native track is done, read `git diff <CP1 base>...origin/feat/plugin-pages-native` against this plan. Write each finding in the ledger with its file:line and the fact it rests on (a test that should fail, or a rule in this plan). Don't change the native branch. Opus answers each finding in Task 8.

---

## M2 Together

### Task 8: Merge; offload and restore; the server's limit

**Owner:** Opus. **Score:** 5 (page life cycle, concurrency, data on disk).

**Files:**
- Merge `feat/plugin-pages-native` into `feat/plugin-pages`, close the CI-only PR, and answer Task 7's findings.
- Modify `app/lib/core/providers/plugin_views.dart`, `app/lib/features/tabs/plugin_page_keeper.dart` and `app/lib/features/plugins/plugin_area.dart`.
- Tests in `app/test/widget/plugins/plugin_page_keeper_test.dart`.

**Interfaces:**
- **`PluginViewController`:**
  - **`Future<WebAreaNote?> takeNoteNow()`:** takes and saves the note while the page stays alive. The keeper calls it when a kept page goes hidden.
  - **`Future<void> offload()`:** `takeNoteNow`, then `shutDown(const PluginViewLoading())`, while keeping the controller.
  - **`Future<void> dropNote()`:** for Reload.
  - **`WebAreaPixels? restorePicture`:** shown under the spinner while a restored page loads.
  - **`_open`:** loads the note with `loadWebNote` after the view opens. If there is one, `WebAreaConfig.restore` is set and `start['session']` is filled.
  - **A failed restore** (`WebAreaLoadFailed`, or `pluginLoadWait` passing): drop the note, then reopen fresh once.
- **`PluginPageKeeper`:**
  - `_release(place)` awaits `offload()` before closing its subscription.
  - A place wanted again during the offload is reopened (`controller.reopen()`) once the offload ends, never twice.
  - A kept place that stops being shown gets `takeNoteNow()`.
  - **A kept page offloaded for room reopens when it's shown again.** Its controller sits in `PluginViewLoading` with no view, and `setTheme` alone never reopens it, because `_theme` is already complete and `shutDown` cancelled `_loadTimer`. So when `controller.shown` becomes true on a controller with no view and no open in flight, the controller calls `reopen()`, which loads from the note.
  - It tracks `shownAt` per place from `PluginArea` (`controller.shown = true/false`).
- **`PluginViewRegistry.makeRoom(String server)`:** before a channel view opens, if `_live` holds 4 or more open views on `server` (activities count), offload the hidden kept channel page with the oldest `shownAt`. If there's none, open anyway, and the server's refusal shows as today.
- **`PluginWebData.clear`:** also drops the storage's notes (the core does this in `forget_storage`). Kept pages close through `closeAll`, as today.
- **Reload** (`PluginArea._reload`): `await controller.dropNote()`, then invalidate.

- [ ] **Tests** (each with its mutation):
  - `a_page_left_for_another_plugin_comes_back_from_its_note` (the `create:` of the second open carries `restore` and the start JSON has `session`)
  - `back_during_an_offload_loads_the_new_note` (Review Focus 1)
  - `a_hidden_kept_page_gets_a_note`
  - `reload_starts_fresh`
  - `a_failed_restore_starts_fresh_once`
  - `the_limit_offloads_the_page_shown_longest_ago`
  - `a_page_offloaded_for_room_comes_back_when_its_tab_does` (mutation: drop the reopen when shown, and no new `create:` appears)
  - `activities_are_never_offloaded`
  - `clear_closes_kept_pages_and_drops_their_notes` (Review Focus 3)
  - `a_restored_page_shows_its_picture_while_loading`
- [ ] **Run** `cd app && flutter test test/widget/plugins/ test/unit/`.
- [ ] **Commit** `feat(plugins): a plugin page left for another comes back as it was`.

### CP2

Follow Working Rule 5 with `.github/check.sh` (no argument). Opus also runs Task 13's live steps 1–3 on Linux and writes what it saw in the ledger, before CP2 passes.

### Task 9: Docs, the decisions entry, the OS agents' checks

**Owner:** Sonnet. **Score:** 2.

**Files:**
- Modify `docs/plugins.md` (a section "When a page comes back", under "The standard web platform").
- Modify `docs/decisions.md` (D111).
- Modify the web apps design's §8 (a `sessionStorage` row), §9.1 (the table and a keeper item) and §10 (the three limits in §12 of the spec).
- Modify `docs/plans/web-apps-check-{windows,macos}.md` (steps for notes, and for no swap once Tasks 10–11 land).

- [ ] **Write each from `git diff`,** and grep every name and number you write. The plugins.md section says exactly what §11 "For plugin authors" says: what comes back, what doesn't, `visibilitychange`, and a new view id.
- [ ] **Commit** `docs(plugins): pages kept per tab, notes and the swap`.

---

## M3 No swap on macOS and Windows

### Task 10: macOS, the page in a platform view

**Owner:** Opus. **Score:** 5.

**Files:**
- Modify `macos/Classes/OpencordWebAreaPlugin.swift` (a `FlutterPlatformViewFactory` for `opencord_web_area/view`).
- Modify `lib/src/{platform,channel_platform,fake_platform,web_area}.dart`.
- Modify `app/integration_test/web_area_smoke_test.dart`.

**Interfaces:**
- `sealed class WebAreaSurface` with `WebAreaFloating()`, `WebAreaPlatformView(String viewType)` and `WebAreaTexture(int textureId)`. `create` returns it, and the controller exposes `surface`.
- **For `WebAreaPlatformView`, `WebArea` builds** an `AppKitView(viewType:, creationParams: {'area': area})`. It sends no `setFrame` and takes no snapshot, so `covered` is ignored.
- **The page stays with the controller.** The factory's view is an empty container, and the controller's `WKWebView` is moved into the newest one. An activity moving between tile and large view still doesn't reload.
- **If a web apps check fails and can't be fixed,** `create` returns `WebAreaFloating()`, and the PR says why.

- [ ] **Tests:**
  - `a_platform_view_area_takes_no_pictures` (package tests, on the fake);
  - `a_page_moves_between_platform_views_without_reloading` (smoke test, macOS CI).
- [ ] **Hand checks:** add §5's list to `docs/plans/web-apps-check-macos.md` for the macOS agent.
- [ ] **Commit** `feat(plugins): macOS shows plugin pages inside Flutter`.

### Task 11: Windows, composition mode in a texture

**Owner:** Opus. **Score:** 5.

**Files:**
- Modify `windows/opencord_web_area_plugin.cpp`: a composition controller, Windows Graphics Capture of its visual, and a Direct3D texture registered as a Flutter GPU surface texture.
- Modify `lib/src/{platform,channel_platform,web_area}.dart`: for `WebAreaTexture`, a `Texture` plus `Listener`/`MouseRegion`, whose events go to the platform as `pointer(area, ...)`, with the cursor from the native side.
- Modify `app/integration_test/web_area_smoke_test.dart`.

**Interfaces:**
- `WebAreaPlatform.pointer(int area, WebAreaPointer event)`, where `WebAreaPointer` carries `kind` (`mouse`, `touch`, `pen`), `phase`, `position` in logical pixels, `buttons` and `scrollDelta`.
- `WebAreaController.cursor`, a `ValueListenable<MouseCursor>`.
- **Keys go to the page through focus,** with the app's shortcuts kept as today.
- **Prior art:** read the `webview_windows` package's composition, capture and texture code first. Check its licence before reusing any of it, and write the licence in the ledger.
- **If capture can't start,** that machine falls back to the child window (`WebAreaFloating()`) with the fixed swap, and the log says why.
- **Graphics Capture needs Windows 10 version 1903 or later.** Check the app's minimum Windows version and write it in the ledger.

- [ ] **Tests:** `a_texture_area_sends_its_pointer_events` (package tests, on the fake); `a_page_draws_into_its_texture` (smoke test, Windows CI: a red page gives a texture that isn't one colour).
- [ ] **Hand checks:** add §6's list to `docs/plans/web-apps-check-windows.md`.
- [ ] **Commit** `feat(plugins): Windows shows plugin pages inside Flutter`.

### CP3

Follow Working Rule 5, with the Windows and macOS CI jobs green. The OS agents' hand checks are listed as owed in the PR body.

### Task 12: The WPE test app, and the report

**Owner:** Opus. **Score:** 4.

- [ ] **Build** a throwaway Flutter Linux app under `/home/amin/dev/wpe-flutter-test` (not in the repo) that shows WPE WebKit in an `FlTextureGL`.
- [ ] **Measure §7's list.**
- [ ] **Write the report** to the owner with a recommendation, in the session and in the ledger. The owner decides; nothing changes in the app.

### Task 13: Live check and final review

**Owner:** Opus. **Score:** 5.

- [ ] **Live, on Linux:** the real local server, `live.sh`, several members, latencies of 15–25 ms and up to 150 ms.
  1. The swap log before and after, at 1280×800 and 2560×1600. Paste it into the PR.
  2. A page that animates and counts server events keeps counting in a back tab. It comes back at the same spot after another plugin was opened in its tab, and after a restart.
  3. The Zomboid Map plugin (`/home/amin/dev/opencord-plugin/zomboid-map`) comes back at the same map spot.
- [ ] **Review** the whole diff (`gh pr diff`) against the spec. Update `GEMINI.md`'s standing rules with this round's lessons, at the owner's approval.

### CP4

Follow Working Rule 5 with `.github/check.sh`. Mark the PR ready, with what was tested and what's owed (the Windows and macOS hand checks). The owner merges.
