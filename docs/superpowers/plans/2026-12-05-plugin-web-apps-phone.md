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

**Spec:** `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md` (§9.2, §16 item 2; "§" below means its sections). W1's plan, `docs/superpowers/plans/2026-12-03-plugin-web-apps.md`, defines the shared rules this plan reuses: its Global Constraints "Origin and URLs", "Content policy", "Bridge messages", "Domains" and "Exact copy" apply here word for word.

## Global Constraints

- **Starts after W1's Task 15** (the native track merged), because it needs W1's core.

  | Track | Branch | Worktree | Pull request |
  |---|---|---|---|
  | Sonnet | `feat/plugin-web-apps-phone`, from `feat/plugin-web-apps` at its Task 15 commit | `/home/amin/dev/opencord-webapps-phone` | A **draft** PR into `beta` at CP1. CI only runs on pull requests into `beta`, `canary` and `main`, so it targets `beta` from the start; its diff includes W1 until W1 merges |
  | Opus | `feat/plugin-web-apps-phone-native`, from CP1 | `/home/amin/dev/opencord-webapps-phone-native` | A draft PR into `beta` titled `ci: phone web views (do not merge)`, only for CI (the `mobile-ios` job builds iOS). Closed after Task 8 |
- **The phone's catch-up work (#55, `feat/mobile-features`)** changes `mobile/` heavily. If it's merged before W2 starts, Task 1 begins by merging `origin/beta`. If it's still open, stop and ask the owner which goes first: the two touch the same screens.
- **Commands:** every `yarn`, `npx`, `ubrn`, `adb`, `emulator` and Gradle command starts with `source mobile/scripts/env.sh &&`; every `cargo` command with `source .superpowers/sdd/media/env.sh &&` (both by absolute path to the main working copy). Run `df -h /` before builds; stop below 5 GB.
- **Bindings:** after changing `crates/opencord-mobile/src/api/`, regenerate the React Native bindings with `source mobile/scripts/env.sh && mobile/scripts/build-core.sh` (it runs `ubrn generate`), and commit them with the change.
- **iOS:**
  - CI builds it in the `mobile-ios` job.
  - The Mac runs the checks, getting and returning git bundles as before.
  - Nothing here needs a newer iOS than the app's current minimum. Features that need a newer one have a fallback:
    - a data store per identifier is iOS 17+;
    - `isInspectable` is iOS 16.4+.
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

1. **The keyboard over a plugin's text box:** the field stays visible above the keyboard on both phones, and the page's insets update. Tested in Task 5 (`the_keyboard_resizes_the_area_and_sends_insets`) and by hand on real phones.
2. **Back while the page is busy:** the back gesture first asks the page (`back`, answered by `back_handled` within 300 ms, or React Native acts), and a page that never answers can't trap the viewer. Tested in Task 5 (`a_page_that_never_answers_back_lets_the_viewer_leave`).
3. **The app going to the background with a page open:** `pause` reaches the page; on return, `resume`. If the system killed the web view's process meanwhile, the area reloads instead of staying blank. Tested in Task 3 and 4 (`a_killed_web_process_reloads_the_area`).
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
| 5 | Plugin area, activity tile and page on `plugin-web`: states, bridge actions, keyboard, back, pause | 3 | Sonnet |
| 6 | The popup as a sheet; "Plugin websites" in the You tab; web domains in the phone's plugin reviews (with #55) | 3 | Sonnet |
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
- `mobile/src/features/plugins/WebsitesSheet.tsx` (new), `mobile/src/app/(tabs)/you/` (a new "Plugin websites" row and screen; the phone has no Privacy screen): Task 6.
- Deleted in Task 7: `mobile/flutter_module/`, `mobile/modules/plugin-area/`, `mobile/plugins/withPluginArea.ts` and its test, `app/packages/opencord_blocks/`, and the core's phone `too_old` shortcut. Changed: `mobile/app.config.ts`, `.github/workflows/cicd.yml` (the Flutter steps of `mobile-android` and `mobile-ios`), `.github/check.sh` (`blocks analyze` / `blocks test`), `docs/mobile.md`, `docs/plugins.md`, `docs/decisions.md`.

---

### Task 1: The phone crate's web app functions; the TypeScript core API

**Owner:** Sonnet. **Score:** 3.

**Interfaces** (UniFFI exports in `crates/opencord-mobile/src/api/plugins.rs`, wrapping W1's core functions one to one):
- `view_open(server_key, channel_id) -> ViewOpenRecord` and `view_open_activity(server_key, session_id, channel_id, activity_key) -> ViewOpenRecord`. The context argument goes. `ViewOpenRecord` is a UniFFI enum: `Web { view_id, storage_id, origin, entry_url, show_errors, dev }`, `NeedsAgreement { info: WebAppInfoRecord, new_domains }`, `TooOld { view_id }`, `NeedsUpdate { view_id }`.
- `web_app_fetch(view_id, url) -> WebAppResponseRecord { status: u16, headers: Vec<HeaderRecord { name, value }>, body: Vec<u8> }`.
- `web_app_init_script(view_id, context_json) -> String`.
- The agreement functions: `web_app_agreement(server_key, plugin_id) -> AgreementRecord`, `web_app_agree(server_key, plugin_id, domains)`, `web_app_agreements() -> Vec<WebsiteAgreementRecord>`, `web_app_forget(server_key, plugin_id)`, `web_app_storage_ids(server_key, plugin_id: Option<String>) -> Vec<String>`.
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
  | `respond(areaId, requestId, status, headersJson, body: Uint8Array)` | Answers a file request |
  | `reload(areaId)` | Reloads the page |
  | `destroyArea(areaId)` | Removes the area |
  | `clearStorage(storageId): Promise<void>` | Deletes a plugin's web storage |
  | `support(): Promise<'ok' \| 'webview_too_old'>` | Says whether this phone can show plugins (on Android, all three WebView features) |
- Events:

  | Event | Fields |
  |---|---|
  | `fetch` | `areaId`, `requestId`, `url` |
  | `message` | `areaId`, `json`, `sincePressMs` |
  | `loadFailed` | `areaId`, `message` |
  | `processGone` | `areaId` |
  | `navigationBlocked` | `areaId`, `url` |
- `available` is false without the native module, as `plugin-area` does now.
- `mobile/src/test/fakeWeb.ts`: records calls, `deliver(areaId, json, sincePressMs?)`, `requestFile(areaId, url)` and `kill(areaId)`.
- Requests are answered by `viewSession` through `core.webAppFetch`. A request unanswered after 30 s is ended by the native side with a network error.

- [ ] **Failing tests:** `the_module_forwards_events_to_listeners`, `a_file_request_is_answered_from_the_core`, `an_unavailable_module_does_nothing`, `unmounting_the_view_keeps_the_area`.
- [ ] **Implement, pass** (`yarn typecheck && yarn test`).
- [ ] **Mutation:** drop the headers from `respond` → `a_file_request_is_answered_from_the_core` fails.
- [ ] **Commit** `feat(mobile): the plugin-web module's TypeScript side`.

**CP1** (Sonnet).

### Task 3: Android native web view

**Owner:** Opus. **Score:** 5.

**What it does:**
- **One `WebView` per area.**
- **Serving:** `shouldInterceptRequest` sends a `fetch` event and blocks only that worker thread until `respond` or 30 s. Requests to any other host get an empty 403.
- **Messages:** a `WebMessageListener` named `opencord`, with the allowed-origin rule set to the area's own origin, and checked for the main frame.
- **At document start, in every frame,** the bridge (W1) and the WebRTC lock.
- **Navigation:** `shouldOverrideUrlLoading` allows only the own origin.
- **Refused:**
  - new windows;
  - script dialogs (`onJsAlert`, `onJsConfirm`, `onJsPrompt` cancel), the file chooser (`onShowFileChooser` returns false) and fullscreen (`onShowCustomView` ignored);
  - permission requests (camera, microphone, location, MIDI, protected media);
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
- **One `WKWebView` per area**, with a `WKURLSchemeHandler` for `opencord-plugin` that answers through `fetch`/`respond` with the policy header.
- **Storage:** `WKWebsiteDataStore(forIdentifier:)` per storage id on iOS 17+. Otherwise the default store, cleared per origin.
- **Messages:** a script message handler `opencord`, accepting only main-frame messages from the own origin.
- **Document-start scripts** (all frames) for the bridge and the WebRTC lock.
- **Navigation:** a navigation delegate allows only the own origin, and refuses new windows.
- **No script dialogs** (the UI delegate shows nothing) and no element fullscreen. A file input still opens the system picker on iPhone (it can't be refused there); the file stays in the page.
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
- **`viewSession.ts`** opens through `core.viewOpen`. On `Web`, it builds the context and asks `core.webAppInitScript`, then calls `createArea`. It routes every message by the W1 bridge table:
  - `send` and `error` → `core.viewInput`;
  - `ready`, `close`, `open_link` (the confirm `phoneHost.ts` uses for links today), `open_channel`, `copy` (only when `sincePressMs` ≤ 1000), `pick_file` (the system picker, then `core.viewUpload`, then `picked`) and `back_handled` → React Native;
  - core outputs `event` and `state` → `post`, or a reload.

  The context holds: viewer, server, place, theme, platform `phone`, input `touch`, locale, text scale and safe-area insets.
- **`PluginArea.tsx`** shows these states, with W1's copy:
  - loading until `ready` (15 s, then `This plugin is taking too long`);
  - error with Reload;
  - `This plugin needs an update`;
  - too old;
  - `This plugin closed its view`;
  - declined (Task 6);
  - `Update Android System WebView`.
- **Host events to the page:**
  - `theme`;
  - `insets`, including the keyboard's height;
  - `pause` and `resume`, from `AppState` and when the area is hidden;
  - `connection`;
  - `call_members` and `speaking`, for activities, from the voice state;
  - `back`: the swipe or button asks the page with an `id`. `back_handled {handled: true}` within 300 ms keeps the viewer on the page; otherwise React Native closes the top sheet or leaves.
- **`processGone`** reloads the area once. A second one within a minute shows the error state.
- **The activity tile, page and picker** use the same session.
- **Removed:** the engine warm-up (`warmUp.ts`) and its tests.

**Tests** (Jest, on the fake module and core):
- `the_area_shows_loading_until_ready`
- `messages_route_to_the_core_and_actions_to_the_app`
- `the_keyboard_resizes_the_area_and_sends_insets`
- `a_page_that_never_answers_back_lets_the_viewer_leave`
- `back_handled_keeps_the_viewer`
- `pause_and_resume_follow_the_app`
- `a_dead_web_process_reloads_once_then_errors`
- `an_api_1_plugin_shows_needs_update`
- `an_old_webview_shows_the_update_message`
- `an_activity_opens_its_own_view`

Update `PluginArea.test.tsx`, `PluginPane.test.tsx`, `activities.test.tsx`, `viewSession.test.ts`, `hostCalls.test.ts` and `phoneHost.test.ts`; delete `warmUp.test.ts` and `viewPump.test.ts` if their files go.

- [ ] **Commit** `feat(mobile): plugin areas are web apps`.

### Task 6: The popup sheet; "Plugin websites"

**Owner:** Sonnet. **Score:** 3 (the owner's consent popup).

**What it does:**
- **`WebsitesSheet.tsx`** is the popup of design §7.3 as a bottom sheet, with W1's exact copy: the plugin's icon, name, author and Verified badge; the IP text; an expandable list of websites with wildcards and `New` tags; `Cancel` and `Open`. It's shown:
  - on `NeedsAgreement`;
  - before starting an activity (`core.webAppAgreement`).
- **Declined area:** `{Plugin} needs to connect to other websites`, with `Review`.
- **You tab → "Plugin websites"** (a new row and screen under `(tabs)/you`):
  - lists the agreements;
  - `Remove` forgets the agreement, closes that plugin's open views and clears its storage (`clearStorage` for each of `core.webAppStorageIds`).
- **Leaving a server, or a plugin's uninstall,** clears the storage too.
- **The phone's plugin reviews** (from #55, "managing plugins"): under the permissions, `Websites this plugin's screens connect to` with a switch per domain and `New` tags; the confirm sends `granted_domains` (the phone crate's `confirm_plugin_review` gains it); the plugin's page saves changes through `SetPluginWebDomains` (W1 Task 2). Until W2, a review confirmed on the phone approves no domains, and a desktop admin approves them on the plugin's page.

**Tests:**
- `the_sheet_shows_the_websites_and_the_ip_text`
- `declining_loads_nothing`
- `agreeing_reopens_the_view`
- `starting_an_activity_asks_first`
- `remove_closes_the_open_view_and_clears_storage`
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
  - the back gesture;
  - background and return;
  - a killed web process;
  - the popup sheet.
- **Live check** on the dev server with several members at mixed latency: tickets and paint on the phone and desktop together; an activity shared between a phone and a desktop.
- **Final whole-branch review,** then the fix pass.

**CP4** (Opus): the checks green, the ledger complete, then report to the owner.
