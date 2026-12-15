# Plugin Web Apps on the Phone (W2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The phone shows plugin channels and activities as the same web apps as the desktop, in the system web view (WKWebView on iPhone, WebView on Android), under the same rules. The embedded Flutter engine leaves the phone.

**Architecture:**
- **The core:** W1's core already does the work: agreement, origin, content policy, serving, and messages to and from the server.
- **The phone's Rust crate** (`opencord-mobile`) exports those functions to React Native.
- **A new Expo module, `plugin-web`,** shows a web view per plugin area. It hands each file request to JavaScript, which asks the core and answers with the bytes, so the native code holds no plugin logic (as Dart does on desktop).
- **React Native** keeps drawing everything around the area.
- `mobile/flutter_module`, `mobile/modules/plugin-area`, the Expo config plugin `withPluginArea` and `opencord_blocks` are deleted.

**Tech Stack:** Rust (`opencord-mobile`, UniFFI through `ubrn`), React Native with Expo modules (Kotlin, Swift), TypeScript, Jest.

> **Read first (owner, 2026-12-08; D108).** The website lists are gone: no `web.domains`, no admin approval, no list or hash in the popup. Wherever this plan says otherwise, D108 and design §7 win:
> - **Task 6's popup** is design §7.3's: "Open {Plugin}?", two sentences, `Cancel` and `Open`, asked once per server, plugin and device. `web_app_agree(server_key, plugin_id)` takes no domains; the declined area says `{Plugin} opens after you agree to it`.
> - **The phone's plugin reviews** show one line for a plugin with screens (the desktop's `PluginScreenWarning` text), no switches; `confirm_plugin_review` takes no `granted_domains` and `SetPluginWebDomains` no longer exists.
> - **The web views** (Android and iPhone) allow any `https` frame, never one the page writes itself (`srcdoc`), and the main frame never leaves its origin. Nothing is sent over plain `http`.

**Spec:** `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md` (§8, §9.2, §16 item 2, and the owner's 2026-12-05 decisions in §2; "§" below means its sections). W1's plan, `docs/superpowers/plans/2026-12-03-plugin-web-apps.md`, defines the shared rules this plan reuses: its Global Constraints "Origin and URLs", "Content policy", "Content types", "`window.opencord`", "Bridge messages", "`bridge.js` also", "Theme variables", "Picked files", "Domains" and "Exact copy" apply here word for word. `bridge.js` is the same file.

## Global Constraints

- **Starts after W1's Task 15** (the native track merged), because it needs W1's core.

  | Track | Branch | Worktree | Pull request |
  |---|---|---|---|
  | Sonnet | `feat/plugin-web-apps-phone`, from `feat/plugin-web-apps` at its Task 15 commit | `/home/amin/dev/opencord-webapps-phone` | A **draft** PR into `beta` at CP1. CI only runs on pull requests into `beta`, `canary` and `main`, so it targets `beta` from the start; its diff includes W1 until W1 merges |
  | Opus | `feat/plugin-web-apps-phone-native`, from CP1 | `/home/amin/dev/opencord-webapps-phone-native` | A draft PR into `beta` titled `ci: phone web views (do not merge)`, only for CI (the `mobile-ios` job builds iOS). Closed after Task 8 |
- **The phone's catch-up work (#55, `feat/mobile-features`)** changes `mobile/` heavily. If it's merged before W2 starts, Task 1 begins by merging `origin/beta`. If it's still open, stop and ask the owner which goes first: the two touch the same screens.
- **Where this runs:** the implementer server, like W1. The worktrees are made beside `/home/amin/dev/opencord`; Task 1 starts with `git fetch origin` and `git worktree add -b feat/plugin-web-apps-phone /home/amin/dev/opencord-webapps-phone origin/feat/plugin-web-apps` (after W1's Task 15 is pushed).
- **Commands:** every `yarn`, `npx`, `ubrn`, `adb`, `emulator` and Gradle command starts with `source mobile/scripts/env.sh &&` (tracked in git); every `cargo` command with `source /home/amin/dev/opencord/.superpowers/sdd/media/env.sh &&` when that untracked file exists, else with `CARGO_INCREMENTAL=0` exported. Check once that `node`, `yarn`, `adb` and the Android SDK work; if one doesn't, stop and report which. Run `df -h /` before builds; stop below 5 GB.
- **Bindings:** after changing `crates/opencord-mobile/src/api/`, regenerate the React Native bindings with `source mobile/scripts/env.sh && mobile/scripts/build-core.sh` (it runs `ubrn generate`), and commit them with the change.
- **iOS:**
  - CI builds it in the `mobile-ios` job.
  - The Mac runs the checks, getting and returning git bundles as before.
  - Nothing here needs a newer iOS than the app's current minimum. Features that need a newer one have a fallback:
    - a data store per identifier is iOS 17+;
    - `isInspectable` is iOS 16.4+;
    - WebAssembly needs iOS 16+ (`'wasm-unsafe-eval'`); before that, a plugin's WebAssembly doesn't run, and the docs say so.
- **Android:**
  - `minSdkVersion` stays 26.
  - `androidx.webkit` provides the message listener with an allowed-origin rule (`WEB_MESSAGE_LISTENER`), the document-start script (`DOCUMENT_START_SCRIPT`) and a storage profile per plugin (`MULTI_PROFILE`).
  - A WebView without all three shows `Update Android System WebView` with the body `Opencord needs a newer Android System WebView to open plugins. Update it from Google Play, then try again.` There's no fallback.
- **Android's origin:**
  - pages load from `https://<origin host>.opencord.invalid/…`, answered by `shouldInterceptRequest`;
  - `.invalid` never resolves, so nothing reaches the network;
  - the content policy is the same as W1's, with `'self'` meaning that origin;
  - the native part maps `opencord-plugin://<host>/<p>` to `https://<host>.opencord.invalid/<p>` when loading, and back when it sends `fetch`, so the core and TypeScript only ever see the `opencord-plugin://` form. The docs tell developers not to hard-code `location.origin`.
- **No input injected into the owner's desktop.** Emulator input through `adb shell input` goes to the emulator only, and is allowed.
- **Standing rules for Sonnet** as in W1 (the `GEMINI.md` sections, the ledger, mutations, commits). Ledger: `/home/amin/dev/opencord/.superpowers/sdd/plugin-web-apps-phone/ledger.md`.
- **UI:** the phone's own design system and its sheet component (`mobile/src/ui/`). Apple and Material feel, no desktop copy (owner, 2026-10-29).
- **Decisions entry: D108** (D107 is W1's; check `beta` and open pull requests at Task 7 and take the next free number if it's gone).

## Review Focus

1. **The keyboard over a plugin's text box:** the field stays visible above the keyboard on both phones (the web view resizes; the page sees a smaller viewport). Tested by hand on real phones (Task 9) from the check documents.
2. **Back in a page with its own history:** the back gesture goes back in the page's history (`history.pushState` entries) first, then leaves the plugin; a page can't trap the viewer, because back never waits for the page. Tested in Task 5 (`back_goes_through_page_history_then_leaves`).
3. **The app going to the background with a page open:** the page's `visibilitychange` fires (hidden, then visible). If the system killed the web view's process meanwhile, the area reloads instead of staying blank. Tested in Task 3 and 4 (`a_killed_web_process_reloads_the_area`).
4. **A message from a frame or another origin on Android:** ignored. Tested in Task 3 (`messages_from_other_origins_are_ignored`).
5. **The network canary on both phones:** nothing reaches an unlisted address. Task 9.

## Working Rules

As W1's Working Rules 1–7, with these checkpoints: CP1 after Task 2; CP2 after Tasks 5–7; CP3 after Task 8; CP4 after Task 9. At each checkpoint, `yarn typecheck`, `yarn lint` and `yarn test` in `mobile/` pass, plus `.github/check.sh client`. Then push, and read every failed check (the `mobile-android` and `mobile-ios` jobs too).

## Milestones

| Task | What | Score | Owner |
|---|---|---|---|
| 1 | The phone crate's web app functions and the TypeScript core API, with the fake | 3 | Sonnet |
| 2 | `plugin-web` module: TypeScript side and a fake native module | 3 | Sonnet |
| CP1 | | | |
| 3 | Android native web view | 5 | Opus |
| 4 | iOS native web view, and the Mac's check document | 5 | Opus |
| 5 | Plugin area, activity tile and page on `plugin-web`: states, bridge messages, dialogs, files, links, back | 3 | Sonnet |
| 6 | The popup as a sheet; "Plugins" in the You tab; plugin storage in Storage; web domains in the phone's plugin reviews (with #55) | 3 | Sonnet |
| 7 | Remove Flutter from the phone; `opencord_blocks` goes; CI; docs; D108 | 2 | Sonnet |
| CP2 | | | |
| 8 | Merge the native track; the phone on the real modules | 3 | Sonnet |
| CP3 | | | |
| 9 | The canary on an Android emulator and an iPhone; real-phone checks; live check; final review | 5 | Opus |
| CP4 | | | |

## File Map

- `crates/opencord-mobile/src/api/plugins.rs`, `types.rs`, `views.rs`: Task 1. `mobile/src/core/api.ts`, `mobile/src/core/native.ts` (and the generated bindings), `mobile/src/core/fake/FakeCore.ts`: Task 1.
- `mobile/modules/plugin-web/` (new: `expo-module.config.json`, `package.json`, `src/`, `android/`, `ios/`): TypeScript and fake (Task 2), `android/` (Task 3), `ios/` (Task 4).
- `mobile/src/features/plugins/`: `viewSession.ts`, `usePluginSession.ts`, `PluginArea.tsx`, `ActivityTile.tsx`, `ActivityPage.tsx`, `ActivityPicker.tsx`, `hostCalls.ts`, `phoneHost.ts`, `areaSetup.ts`, `keyboardOverlap.ts`, `swipeBack.ts`, `callInput.ts`, `viewPump.ts`. Removed: `warmUp.ts`, `limits.ts` if only the engine used them, `src/test/fakeArea.ts`, `src/app/dev/plugin-area.tsx`. Task 5.
- `mobile/src/features/plugins/WebsitesSheet.tsx` (new), `mobile/src/app/(tabs)/you/` (a new "Plugins" row and screen; the phone has no Privacy screen), `mobile/src/features/you/StoragePage.tsx` (from #55): Task 6.
- Deleted in Task 7: `mobile/flutter_module/`, `mobile/modules/plugin-area/`, `mobile/plugins/withPluginArea.ts` and its test, `app/packages/opencord_blocks/`, and the core's phone `too_old` shortcut. Changed: `mobile/app.config.ts`, `.github/workflows/cicd.yml` (the Flutter steps of `mobile-android` and `mobile-ios`), `.github/check.sh` (`blocks analyze` / `blocks test`), `docs/mobile.md`, `docs/plugins.md`, `docs/decisions.md`.

---

### Task 1: The phone crate's web app functions; the TypeScript core API

**Owner:** Sonnet. **Score:** 3.

**Interfaces** (UniFFI exports in `crates/opencord-mobile/src/api/plugins.rs`, wrapping W1's core functions one to one):
- `view_open(server_key, channel_id) -> ViewOpenRecord` and `view_open_activity(server_key, session_id, channel_id, activity_key) -> ViewOpenRecord`. The context argument goes. `ViewOpenRecord` is a UniFFI enum: `Web { view_id, storage_id, origin, entry_url, show_errors, dev }`, `NeedsAgreement { info: WebAppInfoRecord, changed: bool }`, `TooOld { view_id }`, `NeedsUpdate { view_id }`.
- `web_app_fetch(view_id, url) -> WebAppResponseRecord { status: u16, headers: Vec<HeaderRecord { name, value }>, body: Vec<u8> }`.
- `web_app_init_script(view_id) -> String`; `web_app_pick(view_id, path) -> PickedFileRecord { token, name, type, size }`.
- The settings functions (W1 Task 4): `web_app_agreement(server_key, plugin_id) -> AgreementRecord`, `web_app_agree(server_key, plugin_id, domains)`, `web_app_plugin_settings() -> Vec<PluginSettingRecord>`, `web_app_forget(server_key, plugin_id)`, `web_app_set_dialogs_allowed(server_key, plugin_id, allowed)`, `web_app_storages() -> Vec<WebStorageRecord>`, `web_app_forget_storage(storage_id)`.
- **Kept:** `plugin_asset_file` (`PluginIcon.tsx` shows channel type and activity icons with it). **Removed:** `plugin_image_file` (and from the core if nothing else uses it), and `view_upload`'s `node_id` (it becomes `view_upload(view_id, path) -> UploadRecord { name, size }`, as the page's `pick_file` needs).
- The core's phone platform stops sending `too_old` for every view; it opens web apps as on desktop.
- `mobile/src/core/api.ts` and `native.ts` gain the same calls with TypeScript types. The fake core (`mobile/src/core/fake/FakeCore.ts`) answers each.

- [ ] **Step 1: Failing tests:** Rust `a_phone_view_opens_a_web_app` (the core on the phone platform answers `Web`, not `too_old`), `the_records_carry_every_field`; Jest `the_core_api_maps_view_open`, `fetch_returns_bytes_and_headers`.
- [ ] **Step 2: Run them** and paste the RED.
- [ ] **Step 3: Implement,** regenerate the bindings, and keep the phone building.
- [ ] **Step 4:** `cargo test -p opencord-mobile`; `yarn typecheck && yarn test` in `mobile/`.
- [ ] **Mutation:** leave the phone's `too_old` shortcut in → `a_phone_view_opens_a_web_app` fails.
- [ ] **Step 5: Commit** `feat(mobile): web app functions for the phone`.

### Task 2: `plugin-web`: TypeScript side and a fake native module

**Owner:** Sonnet. **Score:** 3 (every later task builds on these shapes).

**Interfaces** (the native tasks implement the same names):
- `PluginWebView` component, props `{ areaId: string; style?: ViewStyle }`. It hosts the area's web view; unmounting it only detaches the view, and only `destroyArea` destroys it, so an activity's page moves between its tile and its page without reloading.
- Module functions:

  | Function | What it does |
  |---|---|
  | `createArea(areaId, config: { storageId, origin, entryUrl, initScript, devTools }): Promise<void>` | Makes an area's web view |
  | `post(areaId, json)` | Sends a message to the page |
  | `respond(areaId, requestId, status, headersJson, body: Uint8Array \| null, filePath: string \| null)` | Answers a file request: bytes, or a file the native part streams in 256 KB chunks (W1's "Big files never pass through memory whole"; JavaScript never holds a big file) |
  | `reload(areaId)` | Reloads the page |
  | `destroyArea(areaId)` | Removes the area |
  | `clearStorage(storageId): Promise<void>` | Deletes a plugin's web storage; only called with no open area of that storage id |
  | `support(): Promise<'ok' \| 'webview_too_old'>` | Says whether this phone can show plugins (on Android, all three WebView features) |
  | `answerDialog(areaId, requestId, ok, text)` | Answers a `dialog` event |
  | `answerFiles(areaId, requestId, uris)` | Answers a `chooseFiles` event (Android's own file chooser hook) |
  | `goBack(areaId): Promise<boolean>` | Goes back in the page's history; false when there's none |
  | `storageSize(storageId): Promise<number \| null>` | The plugin's web storage in bytes, null where the system can't tell |
- Events:

  | Event | Fields |
  |---|---|
  | `fetch` | `areaId`, `requestId`, `url` |
  | `loaded` | `areaId` |
  | `dialog` | `areaId`, `requestId`, `kind`, `message`, `defaultText` |
  | `chooseFiles` | `areaId`, `requestId`, `accept`, `multiple` |
  | `openLink` | `areaId`, `url`, `sincePressMs` |
  | `message` | `areaId`, `json`, `sincePressMs` |
  | `loadFailed` | `areaId`, `message` |
  | `processGone` | `areaId` |
  | `navigationBlocked` | `areaId`, `url` |
- `available` is false without the native module, as `plugin-area` does now.
- `mobile/src/test/fakeWeb.ts`: records calls, `deliver(areaId, json, sincePressMs?)`, `requestFile(areaId, url)` and `kill(areaId)`.
- Requests are answered by `viewSession` through `core.webAppFetch`. A request unanswered after 30 s is ended by the native side with a network error.

- [ ] **Failing tests:** `the_module_forwards_events_to_listeners`, `a_file_request_is_answered_from_the_core`, `a_file_answer_passes_a_path_not_bytes`, `an_unavailable_module_does_nothing`, `unmounting_the_view_keeps_the_area`, `an_unanswered_dialog_is_answered_once_on_destroy`.
- [ ] **Implement, pass** (`yarn typecheck && yarn test`).
- [ ] **Mutation:** drop the headers from `respond` → `a_file_request_is_answered_from_the_core` fails.
- [ ] **Commit** `feat(mobile): the plugin-web module's TypeScript side`.

**CP1** (Sonnet).

### Task 3: Android native web view

**Owner:** Opus. **Score:** 5.

**What it does:**
- **One `WebView` per area.**
- **Serving:** `shouldInterceptRequest` sends a `fetch` event and blocks only that worker thread until `respond` or 30 s; a file answer becomes a `FileInputStream`. Requests to any other host get an empty 403.
- **Messages:** a `WebMessageListener` named `opencord`, with the allowed-origin rule set to the area's own origin, and checked for the main frame.
- **At document start, in every frame,** the bridge (W1) and the WebRTC lock.
- **Navigation:** `shouldOverrideUrlLoading` allows only the own origin; `http(s)` navigations and new windows (`onCreateWindow`) become `openLink`.
- **Dialogs:** `onJsAlert`, `onJsConfirm` and `onJsPrompt` send `dialog` and keep the `JsResult` until `answerDialog`; `onJsBeforeUnload` is cancelled.
- **The file chooser:** `onShowFileChooser` sends `chooseFiles` and passes `answerFiles`' URIs to its callback. `bridge.js` catches most file inputs first.
- **Fullscreen:** `onShowCustomView` is ignored; the bridge's in-page fullscreen applies.
- **`loaded`** on `onPageFinished` for the main frame. **`goBack`** uses `canGoBack`/`goBack`. **`storageSize`** is the profile folder's size.
- **Refused:**
  - permission requests (camera, microphone, location, MIDI, protected media) and clipboard reads;
  - file access and content access;
  - geolocation;
  - downloads.
- **Mixed content:** blocked.
- **Safe Browsing:** stays on.
- **Developer tools:** remote debugging only for dev plugins in debug builds.
- **Storage:** a `MULTI_PROFILE` profile per storage id; `clearStorage` deletes the profile.
- **The renderer process dying** (`onRenderProcessGone`) sends `processGone` and returns true, so the app survives and the area reloads.
- **Presses:** a touch-down listener tracks them for `sincePressMs`.
- **Keyboard:** `adjustResize` behaviour inside the area.

- [ ] **Step 0:** a small test build on the emulator: one area loads a page with the policy header, a message goes both ways, and `RTCPeerConnection` is absent. Fix anything before building the rest.
- [ ] **Tests:** Kotlin unit tests (`AreaRequestsTest`: other hosts refused, a 30 s timeout, the headers copied), and instrumented checks on the emulator:
  - `messages_from_other_origins_are_ignored`
  - `the_page_cannot_leave_its_origin`
  - `a_killed_web_process_reloads_the_area` (`adb shell am crash` on the renderer, or `chrome://crash`)
  - `storage_is_per_storage_id`
- [ ] **Write `docs/plans/web-apps-check-android.md`:** the canary; typing with Gboard in English and Persian; the keyboard over a field; the back gesture and button; background and return; a killed renderer; storage per plugin; a phone whose WebView lacks a feature (an emulator image with an old WebView).
- [ ] **Commit** `feat(mobile): plugin web views on Android`.

### Task 4: iOS native web view

**Owner:** Opus. **Score:** 5.

**What it does:**
- **One `WKWebView` per area**, with a `WKURLSchemeHandler` for `opencord-plugin` that answers through `fetch`/`respond` with the policy header; a file answer is sent in 256 KB `didReceive` chunks, read off the main thread.
- **Storage:** `WKWebsiteDataStore(forIdentifier:)` per storage id on iOS 17+. Otherwise the default store, cleared per origin.
- **Messages:** a script message handler `opencord`, accepting only main-frame messages from the own origin.
- **Document-start scripts** (all frames) for the bridge and the WebRTC lock.
- **Navigation:** a navigation delegate allows only the own origin; `http(s)` navigations and new windows become `openLink`.
- **Dialogs:** the UI delegate's alert, confirm and prompt panels send `dialog` and keep the completion handler until `answerDialog`.
- **Files:** iOS has no file chooser hook, so `bridge.js` catches file inputs; one it misses opens the system picker, and the file stays in the page.
- **Fullscreen:** element fullscreen off; the bridge's in-page fullscreen applies.
- **`loaded`** on `didFinish`. **`goBack`** uses `canGoBack`/`goBack`. **`storageSize`** from the data store's folder on iOS 17+, else null.
- **Media:** no media capture. `allowsInlineMediaPlayback` on; autoplay needs a gesture.
- **Developer tools:** `isInspectable` only for dev plugins (iOS 16.4+).
- **The content process ending** (`webViewWebContentProcessDidTerminate`) sends `processGone`.
- **Presses:** a gesture recognizer that never cancels touches tracks `sincePressMs`.
- **Keyboard:** the scroll view's content insets follow it.

- [ ] **Step 0:** the same small test build, in CI's `mobile-ios` job and on the Mac.
- [ ] **Write `docs/plans/web-apps-check-ios.md`:**
  - the canary;
  - typing with the Japanese and Persian keyboards;
  - the keyboard over a field;
  - the back swipe;
  - background and return;
  - a killed web process;
  - storage per plugin.
- [ ] **Commit** `feat(mobile): plugin web views on iOS`.

### Task 5: The plugin area on `plugin-web`

**Owner:** Sonnet. **Score:** 3.

**What it does:**
- **`viewSession.ts`** opens through `core.viewOpen`. On `Web`, it asks `core.webAppInitScript(viewId, startJson)` (`fileInputs` is `engine` on Android, `bridge` on iPhone), then calls `createArea`, and answers `fetch` through `core.webAppFetch`. It routes messages by the W1 bridge table, the same as desktop:
  - `send` and `error` → `core.viewInput` (`error` also shows an error strip when `showErrors`);
  - `upload_*` → a temporary file, `core.viewUpload`, then `uploaded`, with W1 Task 9's limits (refused above the server's upload limit, aborted past the declared size, one at a time per view, deleted after the answer, on close and at start);
  - `pick_files` (iPhone only; Android's hook goes to `chooseFiles`) → the system picker, `core.webAppPick` per file, then `picked`;
  - `read_clipboard` → only with `sincePressMs` ≤ 1000: the clipboard modal (W1's copy, no clipboard text shown) through the phone's dialog host; the clipboard is read only after `Allow`, then `clipboard`. (On iPhone this also avoids the system's paste banner until the viewer allows.)
  - `fullscreen` → an activity moves to its page;
  - core outputs `event` → `post`; `state` → a reload or the closed state.
- **After `loaded`, and on every theme change,** `theme` goes to the page.
- **`dialog`:** one at a time across the app, through the phone's dialog host, centred, with W1's copy and `Don't show dialogs from {Plugin}`; answered at once when the plugin's dialogs are off. A dialog from an area that isn't on screen waits until it is; closing the view answers it as cancelled.
- **`chooseFiles`** (Android's hook): the same system picker, answered with `answerFiles`.
- **`openLink`:** only with `sincePressMs` ≤ 1000, through the confirm `phoneHost.ts` uses for links today, then the system browser.
- **`PluginArea.tsx`** shows these states, with W1's copy:
  - loading until `loaded` (15 s, then `This plugin is taking too long`);
  - error with Reload;
  - `This plugin needs an update`;
  - too old;
  - `This plugin has no screen`;
  - `This plugin closed its view`;
  - declined (Task 6);
  - `Update Android System WebView`.
- **Back:** the swipe or button calls `goBack`; when it returns false, React Native closes the top sheet or leaves. It never waits on the page.
- **Hiding the area** (another screen on top, or the app in the background) keeps the web view but lets the engine fire `visibilitychange`.
- **`processGone`** reloads the area once. A second one within a minute shows the error state.
- **The activity tile, page and picker** use the same session.
- **Removed:** the engine warm-up (`warmUp.ts`), `hostCalls.ts`' block host calls, and their tests.

**Tests** (Jest, on the fake module and core):
- `the_area_shows_loading_until_loaded`
- `messages_route_to_the_core_and_actions_to_the_app`
- `back_goes_through_page_history_then_leaves`
- `dialogs_queue_one_at_a_time`
- `a_hidden_area_waits_to_show_its_dialog`
- `an_upload_past_its_declared_size_is_aborted`
- `turned_off_dialogs_answer_at_once`
- `a_picked_file_reaches_the_page`
- `reading_the_clipboard_asks_first`
- `the_clipboard_is_read_only_after_allow`
- `an_upload_reaches_the_server_and_answers`
- `a_link_without_a_press_is_dropped`
- `a_dead_web_process_reloads_once_then_errors`
- `an_api_1_plugin_shows_needs_update`
- `an_old_webview_shows_the_update_message`
- `an_activity_opens_its_own_view`

Update `PluginArea.test.tsx`, `PluginPane.test.tsx`, `activities.test.tsx`, `viewSession.test.ts` and `phoneHost.test.ts`; delete `warmUp.test.ts`, `hostCalls.test.ts` and `viewPump.test.ts` if their files go.

- [ ] **Commit** `feat(mobile): plugin areas are web apps`.

### Task 6: The popup sheet; "Plugin websites"

**Owner:** Sonnet. **Score:** 3 (the owner's consent popup).

**What it does:**
- **`WebsitesSheet.tsx`** is the popup of design §7.3 as a bottom sheet, with W1's exact copy: the plugin's icon, name, author and Verified badge; the IP text; an expandable list of websites with wildcards; `Cancel` and `Open`; the `changed` title. It's shown:
  - on `NeedsAgreement`;
  - before starting an activity (`core.webAppAgreement`).
- **Declined area:** `{Plugin} needs to connect to other websites`, with `Review`.
- **You tab → "Plugins"** (a new row and screen under `(tabs)/you`): each `core.webAppPluginSettings()` row; `Remove` forgets the agreement and closes that plugin's open views; `Allow dialogs` switches its dialogs.
- **Storage** (the "Storage and logs" page from #55, beside the media cache): `Plugin storage`, each `core.webAppStorages()` row with `storageSize` and `Clear` (close that plugin's open areas first, then `clearStorage`, then `core.webAppForgetStorage`). If #55 isn't in yet, the section goes on the new "Plugins" screen instead.
- **Leaving a server, or a plugin's uninstall,** clears its storage the same way.
- **The phone's plugin reviews** (from #55, "managing plugins"): under the permissions, `Websites this plugin's screens connect to` with a switch per domain and `New` tags; the confirm sends `granted_domains` (the phone crate's `confirm_plugin_review` gains it); the plugin's page saves changes through `SetPluginWebDomains` (W1 Task 2). Until W2, a review confirmed on the phone approves no domains, and a desktop admin approves them on the plugin's page.

**Tests:**
- `the_sheet_shows_the_websites_and_the_ip_text`
- `declining_loads_nothing`
- `agreeing_reopens_the_view`
- `starting_an_activity_asks_first`
- `remove_closes_the_open_view`
- `the_storage_section_lists_sizes_and_clears`
- `a_changed_list_shows_the_changed_title`
- `leaving_a_server_clears_its_web_storage`
- `the_review_shows_domains_and_sends_the_ticked_ones`

- [ ] **Commit** `feat(mobile): agree to a plugin's websites before opening it`.

### Task 7: Remove Flutter from the phone; docs

**Owner:** Sonnet. **Score:** 2.

**Delete:**
- `mobile/flutter_module/`;
- `mobile/modules/plugin-area/`;
- `mobile/plugins/withPluginArea.ts` and its test, and its entry in `app.config.ts`;
- `src/test/fakeArea.ts`;
- `src/app/dev/plugin-area.tsx`;
- `app/packages/opencord_blocks/`, with what only its tests read: `opencord_plugins::{blocks, view}`, `crates/opencord-plugins/tests/patches.rs` and `tests/fixtures/patches/` (check `crates/opencord-server/tests/plugins/definitions.rs` first);
- `.github/check.sh`'s `blocks analyze` and `blocks test`;
- the Flutter steps of the `mobile-android` and `mobile-ios` jobs in `cicd.yml`;
- the core's phone `too_old` shortcut, if Task 1 left any trace.

**Checks:**
- The greps `grep -rn "flutter_module\|plugin-area\|opencord_blocks\|withPluginArea" mobile app .github docs --include=*` come back empty, apart from the decisions history.
- `docs/mobile.md` and `docs/plugins.md` describe the phone's web apps from the code.
- `docs/decisions.md` has **D108**: why the engine left, the Android WebView requirement, and how files reach the native views.

- [ ] **Commit** `refactor(mobile): the Flutter engine leaves the phone`, then `docs: the phone shows plugins as web apps; D108`.

**CP2** (Sonnet).

### Task 8: Merge the native track

**Owner:** Sonnet. **Score:** 3.

- **Merge** `feat/plugin-web-apps-phone-native` (a merge commit), and close its `do not merge` pull request.
- **Build the Android app** with the real module: `yarn android` on the emulator.
- **iOS:** goes through CI and the Mac.
- **Run all Jest and Kotlin tests.**
- **Check:** `PluginWebView` mounts the native view, and `available` is true in a real build.

- [ ] **Commit** `feat(mobile): plugin web views on both phones`.

**CP3** (Sonnet).

### Task 9: Canary, real phones, live check, final review

**Owner:** Opus. **Score:** 5.

- **W1's canary plugin** on the Android emulator and on an iPhone (through the Mac agent). It passes only if nothing reaches an unlisted address and the listed site works.
- **Real phones** (the owner for Android, the Mac agent for iPhone, from `docs/plans/web-apps-check-{android,ios}.md`):
  - typing in several keyboards, including Persian;
  - the keyboard over fields;
  - the back gesture with and without page history;
  - background and return;
  - a killed web process;
  - the popup sheet, a plugin dialog, a file input, fullscreen, a link.
- **Live check** on the dev server with several members at mixed latency: tickets and paint on the phone and desktop together; an activity shared between a phone and a desktop.
- **Final whole-branch review,** then the fix pass.

**CP4** (Opus): the checks green, the ledger complete, then report to the owner.
