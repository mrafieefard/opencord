# Plugin Web Apps on Desktop (W1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the desktop (Linux, Windows, macOS), a plugin's channel and activity screens are web apps from its signed package, shown by the system's web view. They reach only the websites the developer listed, the admin approved and the viewer agreed to.

**Architecture:**
- **Server:** reads `api = 2` manifests with a `web` table, keeps the admin's approval of each domain, and serves the `web/` files as it serves assets.
- **Core (Rust):** replaces the Lua client runtime. It checks the viewer's agreement, opens the view, serves every file with the content policy, and carries messages between the page and the server script.
- **App:** a new Flutter package, `opencord_web_area`, has one native part per system. The plugin area and activity tiles show it in place of the block renderer.

The native parts get their bytes from the core through Dart (native → method channel → Dart → core), so the three native parts hold no plugin logic.

**Tech Stack:** Rust (`opencord-plugins`, `opencord-server`, `opencord-core`, sqlx, protobuf, flutter_rust_bridge), Flutter with Riverpod, WebKitGTK 4.1, WebView2, WKWebView, JavaScript for the bridge and the examples.

**Spec:** `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md` (with the owner's 2026-12-05 decisions, its §2 items 10–16). "§" below means its sections. Where it's silent, `docs/superpowers/specs/2026-11-07-plugins-design.md` stands ("old §").

## Global Constraints

- **Branches and worktrees:**

  | Track | Branch | Worktree | Pull request |
  |---|---|---|---|
  | Sonnet | `feat/plugin-web-apps`, from `docs/plugins-web-apps` (it holds the design and this plan) | `/home/amin/dev/opencord-webapps` | One **draft** PR into `beta`, opened at CP1, never merged by Claude |
  | Opus | `feat/plugin-web-apps-native`, from CP1's commit | `/home/amin/dev/opencord-webapps-native` | A draft PR into `beta` titled `ci: native web areas (do not merge)`, only so CI runs: CI runs on pull requests into `beta`, `canary` and `main`, not on other branches. Closed after Task 15 |
- **Where this runs:** the implementer server, which pulls `origin/docs/plugins-web-apps` (the design and both plans). `/home/amin/dev/opencord` is the main working copy there too (a link on the server). Worktrees are made beside it.
- **Commands:** every `cargo`, `flutter`, `dart` and `flutter_rust_bridge_codegen` command starts with `source /home/amin/dev/opencord/.superpowers/sdd/media/env.sh &&` when that file exists (it's untracked, so a machine may not have it). Without it, export `CARGO_INCREMENTAL=0` and check once that `cargo --version`, `flutter --version` and `flutter_rust_bridge_codegen --version` work; if one doesn't, stop and report which. Run `df -h /` before each `.github/check.sh` and each Flutter desktop build. Stop and report if less than 5 GB is free. Never run `cargo clean`. Both tracks may share one `CARGO_TARGET_DIR`: after merging the other track, `touch` the changed Rust files before building.
- **Codegen:** after changing `crates/opencord-core/src/api/`, run `cd app && flutter_rust_bridge_codegen generate` and commit the generated files with the change. Only the Opus track changes the core's API before Task 15.
- **Merging with other work:** voice tabs is already in `beta` (#61); Task 1 starts by merging `origin/beta`. The phone's catch-up work (#55, `feat/mobile-features`) is still open and also changes the bindings: whichever lands second regenerates them (FRB and `ubrn`). Generated files are never hand-merged.
- **No input injected into a real desktop session** (the owner's laptop, or the server's own desktop). Never run `ydotool`, `xdotool` or anything like them against it. Keystroke tests run only inside Xvfb (`xvfb-run`), where `xdotool` is allowed. Otherwise, use in-app test hooks or list the check as a hand check.
- **The phone doesn't change in W1.** `app/packages/opencord_blocks`, `mobile/flutter_module`, `mobile/modules/plugin-area` and `mobile/plugins/withPluginArea.ts` stay, since the phone still uses them. For `ViewPlatform::Phone`, the core sends the one batch `{"seq":1,"ops":[{"op":"too_old"}]}` for every plugin view and runs nothing. The phone's CI jobs must stay green.
- **Standing rules for Sonnet:** you are Sonnet 5.5 in Claude Code; `CLAUDE.md` loads by itself. Follow `GEMINI.md`'s "How to write code here" (all subsections), "Write docs from the code, not from memory" and "Reports and the ledger". Ignore its "Current work" and "When you're stuck". Don't edit `GEMINI.md`.
- **Origin and URLs:**
  - scheme `opencord-plugin`;
  - origin host `<plugin id>--<first 12 hex chars of SHA-256 of the server key>`; that host is also the storage id;
  - package path `web/<p>` is served at `/<p>`;
  - the entry URL is `opencord-plugin://<host>/<entry without "web/">`;
  - `/_opencord/…` is reserved for the core (§6).
- **Content policy,** exactly, from the core on every response (`{domains}` is each domain that is **both** in `ViewOpened.web_domains` **and** in the viewer's agreement, as `https://d`, plus `wss://d` in `connect-src` only; a `*.` domain becomes `https://*.x`):

  ```
  default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: {domains}; media-src 'self' data: blob: {domains}; font-src 'self' data: {domains}; connect-src 'self' {domains}; worker-src 'self'; frame-src 'none'; child-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'; manifest-src 'none'; frame-ancestors 'none'
  ```

  Every response also carries `X-Content-Type-Options: nosniff`. Inline scripts, `eval` and blob workers are blocked (the owner's "scripts only from the package"); WebAssembly is allowed (owner, 2026-12-05). The docs say both; that Unity builds need "Compression Format" set to Disabled (the zip compresses them; `.br` and `.gz` files aren't allowed) and "Decompression Fallback" off; that WebAssembly needs iOS 16 or later on iPhone (`'wasm-unsafe-eval'`); and that the in-page fullscreen can't make the `:fullscreen` CSS selector match (use the `opencord-fullscreen` class `bridge.js` adds).
- **Content types,** exactly, for `web/` files by extension (every response has `nosniff`, so these must be right): `html` `text/html; charset=utf-8`; `css` `text/css; charset=utf-8`; `js`, `mjs` `text/javascript; charset=utf-8`; `json` `application/json`; `wasm` `application/wasm`; `data` `application/octet-stream`; `png` `image/png`; `jpg`, `jpeg` `image/jpeg`; `webp` `image/webp`; `gif` `image/gif`; `svg` `image/svg+xml`; `woff2` `font/woff2`; `woff` `font/woff`; `ttf` `font/ttf`; `otf` `font/otf`; `ogg` `audio/ogg`; `mp3` `audio/mpeg`; `wav` `audio/wav`; `m4a` `audio/mp4`; `mp4` `video/mp4`; `webm` `video/webm`.
- **`/_opencord/…` answers only image, audio, video and font types,** taken from the file's own bytes or extension. Anything else, and every picked file (`/_opencord/picked/<token>`), is sent as `application/octet-stream`, so the browser never runs or styles it. This closes the route of a stored file, an attachment or a picked file loaded as a script.
- **`window.opencord`** (owner, 2026-12-05: only what the page needs to contact the server; UI functions come later). Defined by `bridge.js` before the page runs, frozen, nothing to import:
  - `opencord.send(name: string, data?: any): void`
  - `opencord.on(name: string, fn: (data: any) => void): () => void` (the result stops listening)
  - `opencord.upload(file: Blob, name?: string): Promise<{name: string, size: number}>`
  - `opencord.readClipboard(): Promise<string | null>` (owner, 2026-12-05): only within a second of a press in the page; Opencord shows a modal that asks without showing the clipboard's text (owner, 2026-12-05), and reads the clipboard only after `Allow`. Null when refused, without a press, or when the clipboard holds no text. The engines' own clipboard reading stays refused.

  Everything else is the standard web platform with Opencord standing in (design §8): dialogs, fullscreen, file inputs, links, history, `visibilitychange`, theme, clipboard writes after a press.
- **Bridge messages** (JSON, written by `bridge.js` only; one page per view). The core handles rows marked *core*, the app (Dart) the rest:

  | Page → app | Fields | Handled by |
  |---|---|---|
  | `send` | `name`, `data` | core |
  | `error` | `message`, `stack` | core (`ReportViewError`); app too, for the error strip when `showErrors` |
  | `upload_start` | `id`, `name`, `size`, `type` | app |
  | `upload_chunk` | `id`, `seq`, `data` (base64 of at most 256 KB) | app (written to a temporary file) |
  | `upload_end` | `id` | app (core `view_upload`, then `uploaded`) |
  | `pick_files` | `id`, `accept`, `multiple` | app (Opencord's picker, then core `web_app_pick` per file, then `picked`) |
  | `fullscreen` | `on` | app (an activity tile moves to its large view) |
  | `read_clipboard` | `id` | app (`sincePressMs` ≤ 1000, then the modal) |

  | App → page | Fields | Sent by |
  |---|---|---|
  | `event` | `name`, `data` (a server view event) | core |
  | `uploaded` | `id`, then `name` and `size`, or `error` | app |
  | `picked` | `id`, then `files` (`[{token, name, type, size}]`) or `cancelled: true` | app; the bridge fetches each `/_opencord/picked/<token>` into a `File`, sets the input's `files` and fires `input` and `change` |
  | `theme` | `mode` (`dark` or `light`), `vars` (the `--opencord-*` values) | app, after load and on every change |
  | `fullscreen_exit` | | app (the area shrank, or the view lost its large view) |
  | `clipboard` | `id`, `text` (a string, or null) | app |

  Dialogs, links and the engine's own file chooser go native → Dart directly (channel protocol, Task 3), not through these messages.
- **`bridge.js` also** (no API, it just happens):
  - reports uncaught errors and rejected promises as `error`;
  - where the engine has no file chooser hook (Windows; iPhone in W2), turns file inputs (`click` on the input or its label, `click()`, `showPicker()`) into `pick_files`. Where it has one (Linux, macOS; Android in W2), it leaves file inputs alone, and the hook opens Opencord's picker (owner, 2026-12-05);
  - implements the Fullscreen API inside the page: the element is fixed over the whole page with the class `opencord-fullscreen`; `document.fullscreenElement`, `fullscreenchange` and Escape work. The engine's own fullscreen is refused natively;
  - applies `theme` as `data-opencord-theme` on `<html>` and the CSS variables;
  - removes WebRTC (`RTCPeerConnection` and its relatives are undefined);
  - receives through a non-configurable `__opencordReceive`.
- **Theme variables** (`theme.vars`, set by `bridge.js` on `<html>`), mapped from `context.oc`'s matching tokens: `--opencord-bg`, `--opencord-surface`, `--opencord-surface-raised`, `--opencord-text`, `--opencord-text-muted`, `--opencord-accent`, `--opencord-on-accent`, `--opencord-border`, `--opencord-danger`, `--opencord-success`, `--opencord-warning`, `--opencord-radius` (with `px`), `--opencord-font` (a font-family list). The `theme` in `start_json` and in the `theme` message is `{"mode": "dark"|"light", "vars": {name: value}}`.
- **Big files never pass through memory whole** (owner, 2026-12-05):
  - **Responses:** `web_app_fetch` answers with bytes *or* a file on disk. Package files (from the client file cache, by hash) and picked files come as a file, and the native part streams it to the engine in chunks of at most 256 KB: WebKitGTK through a `GFileInputStream`, WebView2 through `SHCreateStreamOnFileEx`, WKWebView through one `didReceive` per chunk, Android through a `FileInputStream`. Only generated answers (an avatar, a server-fetched image, a decrypted attachment) are bytes.
  - **Files picked for the page:** with an engine's own file chooser hook, the engine gets the picked paths and gives the page disk-backed `File`s: nothing is copied. Without one, the page fetches `/_opencord/picked/<token>`, streamed from the picked file where it lies. No size limit beyond the page's own.
  - **Uploads from the page:** the owner's way. `upload_start` reserves a temporary file for that upload under `<data>/plugins/uploads/` (refused above the server's upload limit); the bridge sends the blob in 256 KB chunks into it; the core uploads from the file, then deletes it.
- **Domains:** at most 20, lowercase host names, optional `*.` prefix, and `https`/`wss` only. Refused:
  - IP addresses;
  - `localhost`;
  - names ending `.localhost`, `.local`, `.internal`, `.lan`, `.home.arpa`, `.invalid` or `.test`.

  They need no server permission, and they're not the server's `domains`.
- **Exact copy:**
  - Popup title `{Plugin} connects to other websites`; when the hash changed, `{Plugin}'s websites have changed` (no `New` tags for the viewer: the device keeps only the hash)
  - Popup body `While it's open, {Plugin} talks to websites outside {Server}. They'll see your IP address and whatever the plugin sends them.`
  - Expander `Show the websites ({n})` / `Hide the websites`; a wildcard row `Any address ending in .{rest}`
  - Buttons `Cancel`, `Open`
  - Declined area `{Plugin} needs to connect to other websites`, button `Review`
  - Old-plugin area `This plugin needs an update`
  - A plugin with no `web`: `This plugin has no screen`
  - Not loaded in 15 s: `This plugin is taking too long`; closed by the server script: `This plugin closed its view`; each with `Reload`
  - Windows without WebView2: `Plugins need Microsoft Edge WebView2`, then `Install the WebView2 Runtime from Microsoft, then restart Opencord.`
  - WebKitGTK missing: `Plugins need WebKitGTK 4.1`, then `Install libwebkit2gtk-4.1-0 (Debian, Ubuntu) or webkit2gtk-4.1 (Arch, Fedora), then restart Opencord.`
  - Admin review heading `Websites this plugin's screens connect to`, new rows tagged `New`
  - Clipboard modal: header with the plugin's icon and `{Plugin}`; title `{Plugin} wants to read your clipboard`; body `It will see whatever you last copied.`; buttons `Don't allow` and `Allow`. No part of the clipboard is shown
  - Plugin dialog: header with the plugin's icon and `{Plugin}`; the message; for `prompt`, a text field; buttons `OK` (and `Cancel` for `confirm` and `prompt`); checkbox `Don't show dialogs from {Plugin}`
  - Privacy section `Plugins`; a row `{Plugin} on {Server}`; `Agreed to its websites` with button `Remove` when there's an agreement; switch `Allow dialogs`; empty `No plugin settings yet.`
  - Storage section `Plugin storage` (beside `Media cache`); a row `{Plugin} on {Server}` with its size and button `Clear`; toast `{Plugin}'s storage cleared`; empty `No plugin has stored anything.`
  - Manifest errors: `client scripts were replaced by web/ in plugin API 2`, `web needs api = 2`, `web.entry must be an .html file under web/`, `web.domains can't be an IP address: {d}`, `web.domains has an invalid name: {d}`, `web.domains can't be a local name: {d}`, `web.domains has more than 20 names`, `web/_opencord is reserved`
- **UI rules:** `OcIcons`, `OcText`, `context.oc`, `OcSpring`, `OcButton`, `OcDialog`, `pushPopup`/`OcMenu` only. No Material icons, `InkWell` or literal colours.
- **Numbers taken:** migration `0018` (none used on any branch as of 2026-12-05); decisions entry **D107** (D100–D101 are in `beta`, D102–D106 on the open #55). At Task 14, check `beta` and open pull requests again and take the next free number if D107 has gone.

## Review Focus

1. **A redirect from a listed domain to an unlisted one** (`fetch`, image, WebSocket upgrade): refused. Tested in Task 8 (`a_redirect_to_an_unlisted_site_reaches_nothing`).
2. **A page that tries to leave its origin** (`location`, meta refresh, `window.open`, a link click, a form post): nothing loads, and the page stays. Tested in Task 8 (`the_page_cannot_leave_its_origin`).
3. **An update that adds a domain while the view is open:** the open page keeps its old policy, and the next open asks. Tested in Task 4 (`a_new_domain_asks_again_and_leaves_the_open_view_alone`).
4. **The same plugin on two servers:** two origins, two storages, two agreements. Tested in Task 4 (`one_plugin_on_two_servers_shares_nothing`) and Task 5 (`storage_is_per_storage_id`).
5. **The viewer declines, or removes an agreement, while a view is open:** declining loads nothing, and Remove closes the open view. Tested in Task 10 (`declining_loads_nothing`, `remove_closes_the_open_view`).
6. **A page that floods dialogs:** one dialog at a time across the app, each headed with the plugin's name, and "Don't show dialogs" stops them at once. Tested in Task 9 (`dialogs_queue_one_at_a_time`, `turned_off_dialogs_answer_at_once`).
7. **A covered page that can't draw** (paused by its own dialog): the cover shows the area's background within 300 ms instead of hanging. Tested in Task 3 (`a_slow_snapshot_shows_the_background`).
8. **Covering the area while the viewer types in the page:** after the swap back, the page still has its text and focus. Tested in Task 11 (`the_page_keeps_focus_after_a_cover`) on the fake; a hand check for the native views.

## Working Rules

1. **Owners.** Scores 4–5 are Opus's (native code, real time, security); 1–3 are Sonnet's. Sonnet never starts an Opus task.
2. **Order:**
   - **Sonnet:** Tasks 1–3, CP1, then 9–14 (CP2), without waiting for Opus. They use the fakes from Task 3.
   - **Opus:** Tasks 4–8, from CP1's commit, alongside Sonnet.
   - **Task 15** starts once the ledger says `Native track done at <commit>`. If it doesn't, stop and report "waiting for the native track".
3. **Ledger:** `/home/amin/dev/opencord/.superpowers/sdd/plugin-web-apps/ledger.md` (untracked; both tracks write to it). One entry per task:
   - the commit;
   - the test command with its RED and GREEN output, pasted;
   - each mutation with its failing output, pasted;
   - deviations, or "none".
4. **Mutations.** Every test named below names the mutation that must fail it. Run it, paste the failure, undo it.
5. **Checkpoints:** run `.github/check.sh` (with no argument at CP1 and CP4, `client` otherwise), run the phone's Jest tests (the command in `cicd.yml`), push, read every failed check with `gh run view <id> --log-failed` (the phone's jobs must be green too), fix on the branch, paste the finished `gh pr checks`, then stop for Opus's review. At CP1, open the draft PR. No later milestone starts before the review's PASS.
6. **When stuck** (the same step fails three times, or the plan and code disagree): write the question at the end of the ledger and stop.
7. **Commits:** Conventional Commits, each ending with the `Co-Authored-By` line Claude Code gives you.

## Milestones

| Task | What | Score | Owner |
|---|---|---|---|
| **M1 Server, package, shared shapes** | | | |
| 1 | `api = 2`, `web` table, `web/` folder, domain rules | 3 | Sonnet |
| 2 | Approving domains: migration, review, dev push, `GetPluginWebApp`, serving `web/` | 3 | Sonnet |
| 3 | `opencord_web_area` Dart side with a fake; repository shapes and mock; admin review UI | 3 | Sonnet |
| CP1 | | | |
| **Native track** (Opus, alongside M2) | | | |
| 4 | Core: open, agreement, policy, serving, bridge script, storage record; remove the Lua client runtime; phone `too_old` | 5 | Opus |
| 5 | Linux native web area (WebKitGTK), proven by tests under Xvfb | 5 | Opus |
| 6 | Windows native web area (WebView2) and its check document | 5 | Opus |
| 7 | macOS native web area (WKWebView) and its check document | 5 | Opus |
| 8 | The canary test | 5 | Opus |
| **M2 App on the fake** | | | |
| 9 | Plugin area and activity tiles on `WebArea`; bridge actions | 3 | Sonnet |
| 10 | The popup, the declined state, the Privacy list | 3 | Sonnet |
| 11 | Covering: picture swap under overlays | 3 | Sonnet |
| 12 | App shortcuts while the page has focus | 2 | Sonnet |
| 13 | CLI starter, `opencord.d.ts`, type and doc cleanup | 2 | Sonnet |
| 14 | Examples as web apps; retire the 50 test plugins; docs | 3 | Sonnet |
| CP2 | | | |
| **M3 Together** | | | |
| 15 | Merge the native track; repository on the real core; remove desktop blocks code | 3 | Sonnet |
| CP3 | | | |
| 16 | Live check on a real server with mixed latency; Windows and macOS agent checks; final review | 5 | Opus |
| CP4 | | | |

## File Map

- `crates/opencord-plugins/src/manifest.rs`, `package.rs`, `limits.rs`, `lib.rs`: Task 1. `crates/opencord-plugins/web/bridge.js` (Task 4), `web/opencord.d.ts` (Task 13).
- `proto/opencord/v1/plugins.proto`, `requests.proto`; `crates/opencord-server/migrations/0018_plugin_web_domains.sql`; `crates/opencord-server/src/plugins/{install,review,dev,assets,mod}.rs`, `handlers/plugins.rs`: Task 2.
- `crates/opencord-core/src/views/`: `client.rs` (rewired), `client_files.rs` (kept), and new `web/{mod,origin,policy,serve,agreements,bridge}.rs`. Removed: the Lua runtime modules and their tests. `crates/opencord-core/src/api/views.rs`, `api/types.rs`: Task 4.
- `app/packages/opencord_web_area/`: Dart side (Task 3); `linux/` (Task 5), `windows/` (Task 6), `macos/` (Task 7). `app/linux/runner/my_application.cc`: Task 5.
- `app/lib/features/plugins/`, `app/lib/core/providers/plugin_views.dart`, `app/lib/core/rust/`: Tasks 3, 9, 15. `features/settings/user/privacy_page.dart`: Task 10. `ui/web_area_cover.dart` (new), `ui/widgets/toast.dart`, `features/chat/message_item.dart`: Task 11. `features/shell/shortcuts.dart`: Task 12.
- `examples/plugins/{tickets,paint}/`, `docs/plugins.md`, `docs/decisions.md`, `docs/plans/plugin-ui-test-ideas.md`, `docs/plans/web-apps-check-{windows,macos}.md`.
- CI: `.github/workflows/cicd.yml` and `.github/check.sh` (the Linux WebKitGTK headers, the web area package's analyze and test, the Xvfb canary).

---

## M1 Server, package, shared shapes

### Task 1: `api = 2`, the `web` table, the `web/` folder, domain rules

**Owner:** Sonnet. **Score:** 3 (what may reach the network).

**Files:** Modify `crates/opencord-plugins/src/{lib,manifest,package,limits}.rs`; tests beside them.

**Interfaces:**
- `pub const API_VERSION: u32 = 2;`
- `pub struct WebApp { pub entry: String, pub domains: Vec<String> }` and `Manifest.web: Option<WebApp>` (serde).
- `Manifest.client` stays for `api = 1` manifests, which still install (their screens show "This plugin needs an update").
- Rules:
  - with `api = 2`, `client` is refused and `web` is optional (a bot has no screen);
  - with `api = 1`, `web` is refused;
  - `web.entry` must be an `.html` path under `web/` that exists (checked in `check_files`).
- Domain checks reuse `valid_host` and `is_ip`, and add the local-name rules of Global Constraints. The `internet` permission isn't needed.
- `package.rs`:
  - the folder `web/` joins `server`, `client` and `assets`, with extensions `html, css, js, mjs, json, wasm, data, png, jpg, jpeg, webp, gif, svg, woff2, woff, ttf, otf, ogg, mp3, wav, m4a, mp4, webm`;
  - a path starting `web/_opencord/` or equal to `web/_opencord` is refused.

- [ ] **Step 0:** `cd /home/amin/dev/opencord && git fetch origin`. If `/home/amin/dev/opencord-webapps` doesn't exist, make it: `git worktree add -b feat/plugin-web-apps /home/amin/dev/opencord-webapps origin/docs/plugins-web-apps`. If it exists, `git switch -c feat/plugin-web-apps` inside it. Then, in the worktree, `git merge origin/beta` (a merge commit) and build once before changing anything.
- [ ] **Step 1: Write failing tests** in `manifest.rs` and `package.rs`:
  - `an_api_2_plugin_names_its_web_app` (a manifest with `api = 2` and `web = { entry = "web/index.html", domains = {"api.example.com","*.cdn.example.com"} }` evaluates; `domains` come back in order);
  - `api_2_refuses_client_and_api_1_refuses_web` (both exact messages);
  - `a_web_entry_is_html_under_web` (`web/main.js`, `index.html`, `web/../x.html` each refused with the exact message; `check_files` refuses a missing entry);
  - `local_and_odd_domains_are_refused`: each of `localhost`, `a.localhost`, `x.local`, `x.internal`, `x.lan`, `x.home.arpa`, `x.invalid`, `x.test`, `1.2.3.4`, `[::1]`, `*`, `*.`, `EXAMPLE.com`, `a b.com`, `x.com/path`, `x.com:80`, `https://x.com`, `foo..bar` gives its exact message; `xn--bcher-kva.example`, `*.cdn.example.com` pass; 21 domains refused;
  - `a_package_may_hold_a_web_folder` (every listed extension accepted under `web/`; `web/.env`, `web/x.exe`, `web/_opencord/x.js` refused);
  - `web_files_count_toward_the_package_limits` (a 21 MB `web/big.js` refused).
  - Update existing tests that pin `API_VERSION` or the folder list.
- [ ] **Step 2: Run them**, expecting failures naming `web` or the missing constants.
- [ ] **Step 3: Implement.** A domain list starting `*.` is stored as written. Error wording: exactly the Global Constraints strings (with `{d}` shown by the existing `shown`).
- [ ] **Step 4: Run:** `cargo test -p opencord-plugins` → all pass.
- [ ] **Mutations:** drop the `.internal` rule → `local_and_odd_domains_are_refused` fails; allow `client` with api 2 → `api_2_refuses_client_and_api_1_refuses_web` fails.
- [ ] **Step 5: Commit** `feat(plugins): web apps in the manifest and the package`.

### Task 2: Approving domains; `GetPluginWebApp`; serving `web/`

**Owner:** Sonnet. **Score:** 3 (the admin's approval decides what the network may reach).

**Files:** Modify `proto/opencord/v1/plugins.proto`, `requests.proto`; create `crates/opencord-server/migrations/0018_plugin_web_domains.sql`; modify `crates/opencord-server/src/plugins/{mod,install,review,dev,assets}.rs`, `handlers/plugins.rs`, `.sqlx/`; tests in `crates/opencord-server/tests/plugins/`.

**Interfaces:**
- **Migration 0018:** `plugin_web_domains(plugin_id TEXT NOT NULL REFERENCES plugins (id) ON DELETE CASCADE, domain TEXT NOT NULL, granted_by INTEGER NOT NULL REFERENCES users (id), granted_at INTEGER NOT NULL, PRIMARY KEY (plugin_id, domain))`. One row per approved domain.
- **Proto:**
  - `message WebDomainGrant { string domain = 1; bool granted = 2; }`
  - `Plugin` gains `repeated WebDomainGrant web_domains = <next free field>`
  - `PluginReview` gains `repeated string new_web_domains = 8`
  - `ConfirmPluginReview` gains `repeated string granted_domains = 5`
  - `message GetPluginWebApp { string plugin_id = 1; }` (a request; next free request number) answered by `message PluginWebApp { string plugin_id = 1; string name = 2; string author = 3; string icon_hash = 4; bool verified = 5; uint32 api = 6; repeated string domains = 7; string entry = 8; }`, where `domains` are the approved ones of a running plugin and `entry` is empty for a plugin without `web`; else `NotFound`. Any member may ask.
  - `ViewOpened` gains `repeated string web_domains = 7` (the approved domains) and `bool dev = 8`, true only when the plugin is a dev push **and** the viewer gets `show_errors` (design §3, item 8).
- **Review:** domains start granted for a new install (like permissions) and keep their state for an update; new ones are ungranted until ticked, and listed in `new_web_domains`.
- **Install and update** write the granted set into `plugin_web_domains`; domains the new version no longer lists are removed.
- **`asks_for_more`** also checks `web.domains`, so a dev push with a new domain waits for review.
- **`ClientFiles`:** for `api = 2`, `web/` and `assets/`, with `entry` = `web.entry`; for `api = 1`, `client/` and `assets/` as today, so apps from before W1 keep showing old plugins until they update.
- **`message SetPluginWebDomains { string plugin_id = 1; repeated string granted = 2; }`** (MANAGE_PLUGINS, like `SetPluginPermissions`): the admin approves or withdraws a domain later, from the plugin's page. Needed because an app that doesn't know about domains (the phone until W2) confirms reviews with an empty `granted_domains`, which approves none.
- **`PluginInstalled`/update events** carry the plugin with its grants as today.

- [ ] **Step 1: Write failing tests** (in `crates/opencord-server/tests/plugins/web_domains.rs`):
  - `a_new_domain_waits_for_the_admin` (install with `a.com`; update adds `b.com`; before confirming, `GetPluginWebApp.domains` is `["a.com"]` and the review's `new_web_domains` is `["b.com"]`; after confirming with `granted_domains=["a.com","b.com"]`, both);
  - `an_unticked_domain_is_not_approved` (confirm with only `a.com`);
  - `removed_domains_lose_their_approval`;
  - `a_dev_push_with_a_new_domain_waits_for_review`;
  - `a_stopped_plugin_has_no_web_app` (NotFound);
  - `dev_tools_only_for_those_who_see_errors` (a dev plugin: `dev` true for an admin, false for a member);
  - `any_member_may_ask_for_a_web_app` (no permission needed);
  - `web_files_are_served_and_client_files_are_not` (an api 2 plugin: `GET /plugins/{id}/assets/web/index.html?v=<hash>` answers the file; `ViewOpened.files` lists `web/index.html` and no `client/` path);
  - `an_api_1_plugin_still_serves_its_client_files`;
  - `an_admin_approves_a_domain_later` (`SetPluginWebDomains`; a member without MANAGE_PLUGINS is refused);
  - `the_review_lists_domains_per_plugin` (plugin A's `x.com` approval doesn't cover plugin B's).
- [ ] **Step 2: Run them**, expecting compile failures for the proto fields.
- [ ] **Step 3: Implement.** Refresh `.sqlx/` with `cargo sqlx prepare --workspace` against a scratch SQLite database with every migration applied (see `.sqlx` changes in the commit of migration 0016).
- [ ] **Step 4: Run:** `cargo test -p opencord-server --test plugins` and `cargo test -p opencord-plugins` → pass.
- [ ] **Mutations:** grant a new domain automatically on update → `a_new_domain_waits_for_the_admin` fails; keep removed domains → `removed_domains_lose_their_approval` fails.
- [ ] **Step 5: Commit** `feat(server): web app domains, approved by the admin`.

### Task 3: The web area's Dart side with a fake; repository shapes; the admin review

**Owner:** Sonnet. **Score:** 3 (every later task builds on these shapes).

**Files:** Create `app/packages/opencord_web_area/{pubspec.yaml, lib/opencord_web_area.dart, lib/src/{controller,platform,channel_platform,fake_platform,web_area}.dart, test/*}`; modify `app/pubspec.yaml`, `app/lib/core/rust/core_api.dart`, `app/lib/core/repository/repository.dart`, `app/lib/core/mock/mock_repository.dart`, `app/lib/core/rust/rust_repository.dart`, `app/test/support/fake_core.dart`, `app/lib/features/settings/server/...` review page (find where permissions show today) and its test.

**Rules:** `pubspec.yaml` declares no plugin platforms yet; Tasks 5, 6 and 7 each add their own, so desktop builds stay green at CP1. `.github/check.sh` gains `web area analyze` and `web area test` (the package's `flutter analyze` and `flutter test`).

**Interfaces** (exact, the native tasks implement the same channel):
- `class WebAreaResponse { final int status; final Map<String, String> headers; final Uint8List? body; final String? filePath; }` (exactly one of `body` and `filePath`)
- `abstract class WebAreaFiles { Future<WebAreaResponse> fetch(String url); }`
- `class WebAreaConfig { final String storageId; final String origin; final String entryUrl; final String initScript; final bool devTools; final WebAreaFiles files; }`
- `sealed class WebAreaEvent`: `WebAreaLoaded`, `WebAreaLoadFailed(String message)`, `WebAreaGone`, `WebAreaNavigationBlocked(String url)`, `WebAreaOpenLink(String url, int? sincePressMs)`, `WebAreaDialog(WebAreaDialogRequest request)`, `WebAreaChooseFiles(WebAreaFileRequest request)`, `WebAreaFocus(bool focused)`, `WebAreaShortcut(int index)`.
- `class WebAreaDialogRequest { final String kind /* alert, confirm, prompt */; final String message; final String? defaultText; void answer({required bool ok, String? text}); }` and `class WebAreaFileRequest { final List<String> accept; final bool multiple; void answer(List<String> paths); }`: answered exactly once; dropping one answers `ok: false` / no files.
- `enum WebAreaAvailability { checking, ready, webkitMissing, webview2Missing, failed }`
- `class WebAreaController { WebAreaController(WebAreaConfig config, {WebAreaPlatform? platform}); Stream<String> get messages; Stream<WebAreaEvent> get events; ValueListenable<WebAreaAvailability> get availability; void post(String json); Future<void> reload(); Future<ui.Image?> snapshot(); set shortcuts(List<SingleActivator> value); Future<void> dispose(); }` and `static Future<int?> WebAreaPlatform.storageSize(String storageId)` (null where the system can't tell). `snapshot()` gives up after 300 ms and returns null (a page paused by its own dialog may not draw), and the covered area then shows its plain background.
- `class WebArea extends StatefulWidget { const WebArea({required this.controller, this.covered = false}); }`: reports its frame and visibility to the platform on every layout change. While `covered`, it shows `controller.snapshot()` (nothing for `null`) and hides the native view. **The controller owns the native view, not the widget:** unmounting a `WebArea` only hides the view, and only `controller.dispose()` destroys it, so an activity's page moves between its tile and the large view without reloading.
- `abstract class WebAreaPlatform` with `ChannelWebAreaPlatform` (method channel `opencord/web_area`) and `FakeWebAreaPlatform` (records calls; `deliver(areaId, json)`, `fail(areaId, message)`, `pressShortcut(areaId, index)`; serves `fetch` through the config's files).
- **Channel protocol.** Dart → native: `create {area, storageId, storageRoot, origin, entryUrl, initScript, devTools, shortcuts}` (`storageRoot` is `<data>/web-apps`, the core's data folder; every native part keeps its web storage under it, never beside the app's own files), `setFrame {area, x, y, width, height, visible}` (logical pixels in the Flutter view), `post {area, json}`, `reload {area}`, `focus {area}`, `snapshot {area}` (PNG bytes or null), `setShortcuts {area, shortcuts}`, `dispose {area}`, `clearStorage {storageId, storageRoot}` (only called with no open area of that storage id). Shortcuts are `{key: <logical key id>, control, shift, alt, meta}`. Dart → native also: `storageSize {storageId, storageRoot}` → bytes or null. Native → Dart: `fetch {area, url}` → `{status, headers, body}` or `{status, headers, file}` (the native part streams the file itself), `loaded {area}`, `dialog {area, kind, message, defaultText}` → `{ok, text}` (native waits; the page is paused meanwhile), `chooseFiles {area, accept, multiple}` → `{paths}` (the engine's own file chooser hook, where there is one), `openLink {area, url, sincePressMs}` (a top-level navigation or new window to an `http(s)` URL, refused by the native side), `message {area, json, sincePressMs}` (milliseconds since the last pointer or key press inside the web view, null for none: the native part tracks presses, since presses inside the page don't reach Flutter), `loadFailed {area, message}`, `processGone {area}`, `navigationBlocked {area, url}`, `focus {area, focused}`, `shortcut {area, index}`. `create` fails with code `webkit_missing` on Linux without WebKitGTK and `webview2_missing` on Windows without the WebView2 runtime.
- **Repository shapes** (Dart, with the mock; `RustRepository` throws `RepoException('Web apps arrive with the native track')` until Task 15):
  - `sealed class ViewOpen`: `ViewOpenWeb(viewId, storageId, origin, entryUrl, showErrors, dev)`, `ViewOpenNeedsAgreement(WebAppInfo info, bool changed)`, `ViewOpenTooOld(viewId)`, `ViewOpenNeedsUpdate(viewId)`
  - `class WebAppInfo { String pluginId, name, author; String? iconHash; bool verified; List<String> domains; }`
  - `Future<ViewOpen> openView(server, channel)` and `openActivityView(server, session)` (replacing the context argument, which is gone)
  - `Future<AgreementState> websiteAgreement(server, pluginId)` (`covered`, or `needs(info, changed)`), for starting an activity
  - `Future<void> agreeToWebsites(server, pluginId, domains)` (the core stores only the hash), `Future<List<PluginSetting>> pluginSettings()` (`server`, `serverName`, `pluginId`, `pluginName`, `agreed`, `dialogsAllowed`), `Future<void> forgetWebsites(server, pluginId)`, `Future<void> setDialogsAllowed(server, pluginId, bool allowed)`
  - `Future<String> webAppInitScript(String viewId, String startJson)` (the bridge with the app's start settings, `{"theme": {...}, "fileInputs": "engine"|"bridge"}`; nothing from other people is embedded)
  - `Future<String?> readClipboardText()` (the app's own clipboard; called only after `Allow`)
  - `Future<PickedFile> webAppPick(String viewId, String path)` (`token`, `name`, `type`, `size`)
  - `Future<List<WebStorage>> webStorages()` (`storageId`, `server`, `serverName`, `pluginId`, `pluginName`), `Future<void> forgetWebStorage(String storageId)`
  - `Future<WebAreaResponse> fetchForView(String viewId, String url)`
  - `Future<UploadedFile> viewUpload(String viewId, String path)` (`name`, `size`; replaces the node-id form)
  - `viewInput`, `viewOutputs` and `closeView` stay.
- **The fake core/mock** answers every new call; `FakeWebAreaPlatform.deliver(areaId, json, {int? sincePressMs})`, `load(areaId)`, `askDialog(areaId, kind, message)`, `chooseFiles(areaId)`, `clickLink(areaId, url, sincePressMs)`.
- **Admin review UI:** under the permissions list, `Websites this plugin's screens connect to` with a switch per domain and a `New` tag from `new_web_domains`. The confirm sends `grantedDomains`. The installed plugin's page lists its domains with the same switches, saved through `SetPluginWebDomains`.

- [ ] **Step 1: Write failing tests:** package tests `the_controller_forwards_messages_and_events`, `a_covered_area_shows_its_picture_and_hides_the_view`, `the_frame_follows_the_widget` (move and resize in a `ListView`, frame reported), `moving_the_widget_keeps_the_page` (unmount and mount elsewhere: no `dispose` or `create` on the platform), `a_slow_snapshot_shows_the_background`, `a_missing_webkit_reports_webkit_missing`; app tests `review_lists_web_domains_with_new_tags`, `confirming_sends_the_ticked_domains`, `the_plugin_page_switches_domains`.
- [ ] **Step 2: Run:** `cd app/packages/opencord_web_area && flutter test`; expect missing files.
- [ ] **Step 3: Implement** the Dart package, the repository shapes and the mock, the review page.
- [ ] **Step 4: Run:** `flutter test` in the package and `app`; `flutter analyze` in both.
- [ ] **Mutations:** skip hiding the native view while covered → `a_covered_area_shows_its_picture_and_hides_the_view` fails; send every domain as granted → `confirming_sends_the_ticked_domains` fails.
- [ ] **Step 5: Commit** `feat(app): the web area package, its fake and the domain review`.

**CP1** (Sonnet): as Working Rules 5. Opus reviews and starts the native track from this commit.

---

## Native track (Opus)

### Task 4: Core: open, agreement, policy, serving

**Owner:** Opus. **Score:** 5 (what leaves the device, and which credentials reach a page).

**Files:** `crates/opencord-core/src/views/` (rewired; new `web/{mod,origin,policy,serve,agreements}.rs`), `api/{views,types}.rs`, `connection.rs` if the event routing changes; remove the core's Lua runtime modules and tests (`api_app, api_ui, back, call, carry, context, dialogs, draw, frames, handlers, lists, modals, runtime, storage, timers, definitions_tests, tests/{paint,tickets}.rs`). **Keep** `opencord_plugins::{blocks, view}`, `crates/opencord-plugins/tests/patches.rs` and `tests/fixtures/patches/`: `opencord_blocks`' Dart tests read them (`patches_test.dart`, `theme_test.dart`), and that package stays until W2. Adapt `crates/opencord-server/tests/plugins/definitions.rs` to what's left.

**Interfaces (Rust, FRB):**
- `pub async fn view_open(server_key, channel_id) -> Result<ViewOpen, CoreError>`, `view_open_activity(server_key, session_id, channel_id, activity_key) -> Result<ViewOpen, CoreError>` (today's arguments without `context_json`); `ViewOpen` as Task 3's Dart sealed class (`NeedsAgreement` carries `WebAppInfo { plugin_id, name, author, icon_hash, verified, domains }` and `changed: bool`, true when an earlier hash was stored).
- The core never sends `OpenView` before the agreement's hash matches the approved list's; it first asks `GetPluginWebApp`. If `ViewOpened.web_domains` then hashes differently (an admin changed approvals in between), the core closes the view and returns `NeedsAgreement { changed: true }`; the policy never lists a domain the viewer hasn't agreed to.
- `api = 1` → `NeedsUpdate`; `api > 2` → `TooOld`; an empty `entry` → an error view with `This plugin has no screen`; a server that doesn't know `GetPluginWebApp` (from before W1) → `NeedsUpdate`; on the phone every plugin view → `TooOld` (the literal batch) with no request sent. The per-session view cap stays the server's.
- `pub async fn web_app_fetch(view_id, url) -> Result<WebAppResponse, CoreError>` (`status`, `headers: Vec<(String, String)>`, `body: WebAppBody` = `Bytes(Vec<u8>)` or `File(String)`, a path the native part streams): serves `/…` from the plugin's `web/` files by hash (reusing the client file cache), `/_opencord/avatar/{user}`, `/_opencord/attachment/{id}` (decrypted in memory, never written to disk), `/_opencord/file/{path}`, `/_opencord/file-token/{token}`, `/_opencord/image?url=…` (the server's image route), each with the policy header. Anything else → 404 with the policy header. An unknown view → an error.
- `pub fn web_app_init_script(view_id, start_json) -> Result<String>` (FRB sync): `bridge.js` with the app's start settings (`{"theme": {mode, vars}, "fileInputs": "engine"|"bridge"}`) embedded as serialized JSON with `<`, `>`, `&`, U+2028 and U+2029 escaped, so the page doesn't flash the wrong theme. Nothing from other people (names, server data) is embedded in it. The app passes it as `WebAreaConfig.initScript`.
- `pub fn web_app_pick(view_id, path) -> Result<PickedFile, CoreError>`: a one-use token for a file the viewer picked, served once at `/_opencord/picked/<token>` to that view only (as `application/octet-stream`, a `File` body streamed from where the file lies), and forgotten when fetched, after 10 minutes, or when the view closes.
- Page messages `{"t":"send","name":…,"data":…}` and `{"t":"error",…}` arrive by `view_input`; `send` goes to the server as a view event, `error` as `ReportViewError`. Server view events, reload (`ViewScriptsUpdate`) and close reach the app as `ViewOutput { view_id, json }` with `{"t":"event",…}`, `{"t":"state","state":"reload"|"closed","reason":…}`.
- `pub async fn web_app_agreement(server_key, plugin_id) -> Result<AgreementState, CoreError>` (`Covered`, or `NeedsAgreement { info, changed }`; asks `GetPluginWebApp`), for starting an activity.
- `pub async fn view_upload(view_id, path) -> Result<UploadedFile, CoreError>` (`name`, `size`): the node id goes; the page gets the answer as `uploaded`.
- **Kept:** `plugin_asset_file` (channel type and activity icons in `channel_row.dart`, `activity_picker.dart`, `create_channel_dialog.dart`, and the phone's `PluginIcon.tsx`). **Removed:** `plugin_image_file` (the image block's), once its users are gone (Task 15 on desktop).
- `crates/opencord-plugins/web/bridge.js` is written here (the core includes it): the bridge table of Global Constraints, receiving through a non-configurable `__opencordReceive`, freezing its surface. It does what Global Constraints' "`bridge.js` also" lists; dialogs, links and the engine's file chooser stay native (Tasks 5–7). `opencord.d.ts` follows in Task 13.
- `opencord-mobile`'s exported functions keep their names, arguments and results; the adaptation happens inside (its `view_open` drops the context and returns `too_old` as today), so the phone's bindings and React Native code don't change.
- Agreements and dialog settings: `<data>/plugins/web-settings.json`, atomic writes, keyed by server key and plugin id: `{plugin_name, server_name, domains_hash, agreed_at, dialogs_allowed}`. `domains_hash` is the lowercase hex SHA-256 of the approved domains, sorted, joined by `\n`; **no domain names are stored**. Any change of the list asks again (`changed: true` when a hash was stored before); another server → its own entry. `web_app_agree(server_key, plugin_id, domains)`, `web_app_plugin_settings()`, `web_app_forget(server_key, plugin_id)` (clears only the agreement; the dialog setting stays), `web_app_set_dialogs_allowed(server_key, plugin_id, allowed)` (FRB).
- Storages: recorded in the same file at open (storage id, server and plugin names); `web_app_storages()`, `web_app_forget_storage(storage_id)`. The app clears the native storage, then forgets the record.

- [ ] **Step 1:** Write the tests (names only, the assertions are the test names) and run them, pasting the RED (missing items or failures): `the_origin_host_is_plugin_dashes_server_hash`, `the_policy_lists_exactly_the_approved_domains` (exact string, wildcards, `wss` only in connect-src), `a_response_carries_the_policy_on_every_status` (200, 404, /_opencord/…), `a_fetch_serves_package_files_by_hash`, `each_extension_has_its_content_type`, `attachments_are_decrypted_in_memory_and_never_written`, `no_open_request_before_agreement`, `agreement_covers_exactly_the_approved_list`, `a_new_domain_asks_again_and_leaves_the_open_view_alone`, `any_change_of_the_list_asks_with_changed`, `the_settings_file_holds_no_domain_names`, `a_picked_file_is_served_once_to_its_view_only`, `package_and_picked_files_are_answered_as_files`, `forgetting_websites_keeps_the_dialog_setting`, `dialog_settings_are_per_server_and_plugin`, `one_plugin_on_two_servers_shares_nothing`, `an_api_1_plugin_needs_an_update`, `the_phone_gets_the_too_old_batch`, `page_messages_reach_the_server_and_back`, `view_errors_are_reported_once_per_window`, `a_reload_reaches_the_page`, `opencord_media_is_never_served_as_script_or_style` (a stored `.js` and an HTML attachment come back as `application/octet-stream`), `the_bridge_refuses_unknown_messages`, `an_older_server_means_needs_update`, `a_domain_approved_mid_open_is_not_in_the_policy`, `the_init_script_embeds_nothing_from_others`, `bridge_exposes_only_its_four_calls` (the keys of `window.opencord` are exactly `send`, `on`, `upload` and `readClipboard`, and it's frozen), `file_inputs_follow_the_start_setting`, `a_plugin_without_web_has_no_screen`, `removing_the_lua_runtime_leaves_no_lua_in_the_core` (grep: no `mlua` in `crates/opencord-core/Cargo.toml`).
- [ ] **Step 2:** Implement; regenerate bindings; commit `feat(core): plugin web apps`.
- [ ] **Step 3:** `cargo test -p opencord_core`, `cargo clippy -p opencord_core -p opencord-mobile --all-targets -- -D warnings`, `cargo test -p opencord-mobile` (the phone crate compiles against the new API).

### Task 5: Linux native web area (WebKitGTK)

**Owner:** Opus. **Score:** 5.

**Files:** `app/packages/opencord_web_area/linux/`: the Flutter plugin `.so` (never links WebKitGTK) and a second library `libopencord_web_area_webkit.so` linked against `webkit2gtk-4.1`, `dlopen`ed on first use, exposing a C ABI (`oc_web_create`, `oc_web_set_frame`, `oc_web_post`, …). `app/linux/runner/my_application.cc`: the FlView goes into a `GtkOverlay` owned by the runner; the plugin finds it.

**Rules:**
- Context per storage id (`WebKitWebsiteDataManager` under `<storageRoot>/<storage id>/`), WebKit sandbox on (if its web process can't start, the area shows the error state; there's no unsandboxed fallback), scheme registered as secure and CORS-enabled, `enable-webrtc` and `enable-media-stream` off, `javascript-can-access-clipboard` off and DOM paste requests refused (clipboard reads), DNS prefetch off, downloads refused, permission requests refused, `decide-policy` allows only the own origin's main frame (an `http(s)` navigation or new window becomes `openLink`; anything else is refused); `script-dialog` handled asynchronously through Dart's `dialog` (`webkit_script_dialog_ref`, answer, close; `beforeunload` dialogs refused); `run-file-chooser` through Dart's `chooseFiles` (`webkit_file_chooser_request_select_files`); `enter-fullscreen` refused (the bridge's in-page fullscreen applies); `loaded` on `WEBKIT_LOAD_FINISHED`; `storageSize` is the size of `<storageRoot>/<storage id>/`. **`snapshot`:** `webkit_web_view_get_snapshot` first; if it hasn't answered in 250 ms (the page is paused by its own dialog, and the web process can't draw), `gtk_widget_draw` the view into an image surface instead: the UI process keeps the last frame. Proven in Xvfb on 2026-12-05: 11–34 ms normally; with the page paused, the WebKit snapshot only answered after the dialog closed (3.4 s), and `gtk_widget_draw` gave the picture in 20 ms. If that picture is all one colour (a GPU-only frame), return null. Dev tools only with `devTools`. Button and key presses in the view are tracked for `sincePressMs`.
- Scheme requests go to Dart `fetch` (answered asynchronously, ended with a WebKit error after 30 s); a `file` answer is streamed from disk through a `GFileInputStream`.
- Messages from the page's script message handler `opencord` only (bridge JS posts to it); one per view, no frames (the policy forbids frames).
- `create` fails with `webkit_missing` when the library can't be loaded; the app never fails to start (test: run with `LD_LIBRARY_PATH` hiding it).
- Shortcut combinations from `setShortcuts` are checked in the key handler before the page gets them and reported; all other keys go to the page.
- First, the test build's unchecked items (§13), as checks inside Xvfb:
  - typing with `xdotool` inside the Xvfb display (IME: at least dead-key `é`), focus moving between Flutter and the page. where `xdotool` isn't installed, these tests skip with a printed note; CI installs it and runs them;
  - the Flutter menu over the page (picture swap);
  - the WebKitGTK missing path;
  - persistence of `localStorage` across restarts, separate per storage id.

**Tests:** an integration test in `app/integration_test/web_area_linux_test.dart` run with `xvfb-run`: `it_loads_a_page_with_its_policy_header`, `a_paused_page_still_has_a_picture` (an `alert` open, `snapshot` answers within 300 ms with the page's last frame), `a_large_file_streams_without_filling_memory` (a 300 MB file reaches the page while the app's resident memory grows by less than 50 MB), `a_picked_file_is_a_disk_backed_file`, `keystrokes_reach_the_page_and_app_shortcuts_do_not`, `storage_is_per_storage_id`, `the_area_follows_its_widget`, `a_covered_area_shows_a_picture`, `webkit_missing_is_reported_and_the_app_starts`. This task edits `cicd.yml` (the only task that does, until Task 15): `libwebkit2gtk-4.1-dev` in every Linux job that builds the app, the release job included, and the Xvfb tests (with `xdotool`) in the Linux client job.

- [ ] **Step 0:** the plugin platform `linux` in the package's pubspec, the shim library, and the Xvfb test harness, before the rest.
- [ ] Commit per step as needed: `feat(web-area): WebKitGTK on Linux`.

### Task 6: Windows native web area (WebView2)

**Owner:** Opus. **Score:** 5.

Child window of the Flutter window, `create` via `CoreWebView2Environment` with its user data folder at `<storageRoot>/webview2` (never the default beside the exe, which is read-only under Program Files), with `AdditionalBrowserArguments="--webrtc-ip-handling-policy=disable_non_proxied_udp --force-webrtc-ip-handling-policy"` and a custom scheme registration; one profile per storage id (`ProfileName`), cleared by deleting the profile; `WebResourceRequested` on the scheme → Dart `fetch` (a deferral; a `file` answer streamed through `SHCreateStreamOnFileEx`); navigation start cancelled off-origin; permission requests (including `ClipboardRead`), downloads (`DownloadStarting` cancelled), dev tools (unless dev) and password prompts off; new windows and off-origin `http(s)` navigation become `openLink`; script dialogs (`AreDefaultScriptDialogsEnabled` off) go through Dart's `dialog` with a deferral; the host window never goes fullscreen (the bridge's in-page fullscreen applies); no file chooser hook exists, so `bridge.js` catches file inputs; `loaded` on `NavigationCompleted`; `storageSize` is the profile folder's size; messages via `WebMessageReceived` with the source checked against the origin; shortcuts via the controller's `AcceleratorKeyPressed`; `CapturePreview` for `snapshot`; the bridge script and the WebRTC lock injected at document start in every frame. Pin an exact WebView2 SDK version and fetch it at build.

- [ ] **Step 0:** a small test build in CI, with the plugin platform `windows` added: one area loading a page with the policy header, a message both ways, and WebRTC absent. Fix before building the rest.
- [ ] CI builds it; `message` carries `sincePressMs`. Write `docs/plans/web-apps-check-windows.md`: the canary test steps, and hand checks for typing with an IME, focus, shortcuts, the area following panels, pictures under menus, a missing WebView2 runtime.

### Task 7: macOS native web area (WKWebView)

**Owner:** Opus. **Score:** 5.

`AppKitView` platform view (Flutter draws over it; `snapshot` may return null). `WKURLSchemeHandler` for the scheme with the policy header (a `file` answer sent in 256 KB `didReceive` chunks, read off the main thread); `WKWebsiteDataStore(forIdentifier:)` per storage id on macOS 14+, else the default store with per-origin removal; clipboard reads refused (no paste access granted); a message handler accepting only main-frame messages from the own origin; document-start scripts for the bridge and the WebRTC lock (all frames); `WKNavigationDelegate` allows only the own origin (`http(s)` navigations and new windows become `openLink`); no media capture; the UI delegate's alert, confirm and prompt panels go through Dart's `dialog`, and its open panel through `chooseFiles`; element fullscreen off (the bridge's in-page fullscreen applies); `loaded` on `didFinish`; `storageSize` from the data store's folder on macOS 14+, else null; `isInspectable` with `devTools`; key equivalents forwarded for `setShortcuts`; deployment target stays 13.0.

- [ ] **Step 0:** the same small test build in CI for macOS first (platform `macos` added).
- [ ] CI builds it; `message` carries `sincePressMs`. Write `docs/plans/web-apps-check-macos.md` with the same checks as Windows, plus: Flutter over the page works, so no picture swap there.

### Task 8: The canary test

**Owner:** Opus. **Score:** 5 (the page's only way out, and the proof that there's no other).

- `tests/canary/`: a canary server (Rust test binary or Python in CI) logging every TCP request and UDP packet; a test plugin page trying every route of §12, plus code from anywhere but the package. Tests: `a_redirect_to_an_unlisted_site_reaches_nothing`, `the_page_cannot_leave_its_origin`, `only_package_javascript_runs` (a blob script or worker of fetched text, `<script src="/_opencord/file/x.js">`, an attachment or a picked file loaded as a script: all fail), `webassembly_from_the_package_and_a_listed_site_runs`, `webassembly_from_an_unlisted_site_is_never_fetched`, `the_listed_site_is_reached`, `webrtc_reveals_nothing`, `dialogs_go_through_opencord`, `fullscreen_stays_in_the_area`, `a_file_input_gives_only_picked_files`, `a_link_without_a_press_goes_nowhere`, `the_clipboard_cannot_be_read`. Runs under Xvfb in CI on Linux; on Windows and macOS from the check documents. Mutations: drop the policy header → fails; allow a second navigation → fails.
- [ ] Commit `test(plugins): the canary test`. Then write `Native track done at <commit>` in the ledger.

---

## M2 App on the fake

### Task 9: Plugin area and activity tiles on `WebArea`

**Owner:** Sonnet. **Score:** 3.

**Files:** `app/lib/core/providers/plugin_views.dart`, `app/lib/features/plugins/{plugin_area,activity_tile,activity_picker}.dart`, stop using `blocks_host.dart` and `blocks_theme.dart` (Task 15 deletes them).

**Interfaces:** `pluginViewProvider` (family by `ViewPlaceRef`) now exposes `PluginViewState`: `loading`, `open(WebAreaController, viewId)`, `needsAgreement(info, changed)`, `declined(info)`, `needsUpdate`, `tooOld`, `noScreen`, `error(message, details?)`, `closed(reason)`, `webkitMissing`, `webview2Missing`. `WebAreaFiles` for a view is `repository.fetchForView(viewId, url)`.

Behaviour:
- The init script from `repository.webAppInitScript(viewId, startJson)` (`fileInputs` is `engine` on Linux and macOS, `bridge` on Windows). Loading lasts until `WebAreaLoaded`; not loaded in 15 s shows `This plugin is taking too long` with Reload.
- After load and on every theme change, `theme` goes to the page.
- **Messages by the bridge table:** `send` and `error` to the core (`viewInput`); `error` also shows in an error strip at the area's bottom when `showErrors`; uploads go into a temporary file reserved by `upload_start` under `<data>/plugins/uploads/` and are answered with `uploaded`: an `upload_start` above the server's upload size limit (the one the composer uses) is refused, an upload is aborted once its bytes pass the declared size, one upload at a time per view (a second gets `uploaded` with an error), and the file is deleted after `viewUpload` answers, when the view closes, and for leftovers when the app starts; `pick_files` opens the app's file picker, then `webAppPick` per file, then `picked`; `read_clipboard` with `sincePressMs` ≤ 1000 shows the clipboard modal (one at a time, hidden areas wait, like dialogs); only after `Allow` does it read the clipboard and answer `clipboard` with the text; otherwise null, and the clipboard is never read; `fullscreen` moves an activity tile to its large view.
- **Dialogs** (`WebAreaDialog`): one at a time across the app (a queue). A dialog from an area that isn't visible (a background tab, a hidden tile, a minimised window) waits until the area is visible again; the page is paused meanwhile, and closing the view answers it as cancelled. If the plugin's dialogs are turned off, they're answered at once (`alert` ok; `confirm` false; `prompt` null). Otherwise a centred `OcDialog` with the exact copy; ticking `Don't show dialogs from {Plugin}` calls `setDialogsAllowed(false)`. Message text is shown as plain text, at most 2,000 characters.
- **The engine's file chooser** (`WebAreaChooseFiles`): the same app picker, answered with the paths.
- **Links** (`WebAreaOpenLink`): only with `sincePressMs` ≤ 1000, through the leave dialog of `features/chat/links.dart`; otherwise logged and dropped.
- **Server outputs:** `{"t":"state","state":"reload"}` reloads; `closed` shows `This plugin closed its view` with Reload.
- **Activities:** the tile and the large view show the same controller (design §9.1).

**Tests** (widget, on the fake platform): `the_area_shows_loading_until_loaded`, `messages_route_to_the_server_and_actions_to_the_app`, `theme_reaches_the_page`, `a_dev_push_reloads_the_page`, `a_link_asks_before_leaving`, `a_link_without_a_press_is_dropped`, `dialogs_queue_one_at_a_time`, `turned_off_dialogs_answer_at_once`, `a_hidden_area_waits_to_show_its_dialog`, `an_upload_past_its_declared_size_is_aborted`, `an_upload_over_the_server_limit_is_refused`, `prompt_returns_the_typed_text`, `reading_the_clipboard_asks_first`, `the_clipboard_is_read_only_after_allow` (the fake's clipboard read count is 0 while the modal is open and after `Don't allow`), `the_modal_shows_no_clipboard_text`, `a_clipboard_read_without_a_press_returns_null`, `a_refused_clipboard_read_returns_null`, `a_picked_file_reaches_the_page`, `an_upload_reaches_the_server_and_answers`, `fullscreen_moves_an_activity_to_its_large_view`, `an_api_1_plugin_shows_needs_update`, `an_activity_tile_opens_and_closes_its_own_view`, `the_page_survives_moving_to_the_large_view`, `errors_show_only_to_those_who_see_errors`. Update `plugin_area_test.dart`, `activity_tile_test.dart`, `activity_picker_test.dart`.

- [ ] Commit `feat(app): plugin areas are web apps`.

### Task 10: The popup, the declined state, Privacy and Storage settings

**Owner:** Sonnet. **Score:** 3 (the owner's consent popup).

**Files:** new `app/lib/features/plugins/website_agreement.dart`; `app/lib/features/settings/user/privacy_page.dart`; `app/lib/features/settings/user/app_pages.dart` (a `_PluginStorageSection` beside `_MediaCacheSection`); tests.

Behaviour (copy exactly from Global Constraints):
- **The popup** on `needsAgreement`: plugin name, icon, author, Verified badge, the IP text, the expander listing the current domains (wildcards as written). The title follows `changed`. `Cancel` → declined state; `Open` → `agreeToWebsites` with the listed domains, then reopen. `Review` in the declined area reopens it.
- **Starting an activity** first asks `websiteAgreement(server, pluginId)` and shows the same popup when needed; agreeing starts the activity, cancelling starts nothing.
- **Privacy → `Plugins`:** each `pluginSettings()` row; `Remove` → `forgetWebsites` and closes every open view of that plugin on that server; `Allow dialogs` → `setDialogsAllowed`.
- **Storage → `Plugin storage`:** each `webStorages()` row with `WebAreaPlatform.storageSize` (`—` when null) and `Clear` → close that plugin's open views on that server first (the engines can't empty storage in use), then `clearStorage(storageId)`, then `forgetWebStorage`, then the toast.
- **Leaving a server, and a plugin's uninstall** (its `PluginUser.installed` turning false), clear that storage the same way, views first.

**Tests:** `the_popup_shows_the_websites_and_the_ip_text`, `the_expander_lists_domains_with_wildcards`, `a_changed_list_shows_the_changed_title`, `declining_loads_nothing` (no `openView` after Cancel, no `fetchForView`), `agreeing_reopens_the_view`, `starting_an_activity_asks_first`, `the_privacy_page_lists_removes_and_switches_dialogs`, `remove_closes_the_open_view`, `the_storage_section_lists_sizes_and_clears`, `clearing_closes_the_open_views_first`, `leaving_a_server_clears_its_web_storage`, `an_uninstall_clears_its_web_storage`. Showcase scenes: the popup and the plugin dialog, dark and light.

- [ ] Commit `feat(app): agree to a plugin's websites; plugin settings and storage`.

### Task 11: Covering: the picture swap

**Owner:** Sonnet. **Score:** 3.

**Files:** new `app/lib/ui/web_area_cover.dart` (`WebAreaCovers` registry: rects of visible covers, and a counter of popup routes); `app/lib/main.dart` (or where the root navigator lives) registers a `NavigatorObserver` counting `PopupRoute`s; `toast.dart` and `message_item.dart`'s overlay entries wrap their content in `WebAreaCover`; floating panels register while animating; `WebArea` reads `WebAreaCovers` and sets `covered` when a route is open or a cover's rect intersects it. On macOS (`snapshot` null by design) nothing is swapped. Elsewhere, a snapshot that times out shows the area's plain background while it's covered.

**Tests:** `a_popup_route_covers_every_web_area`, `a_toast_covers_only_the_areas_under_it`, `the_page_keeps_focus_after_a_cover`, `a_menu_far_away_does_not_cover` (a cover rect elsewhere). Showcase: a plugin area with a menu open over it.

- [ ] Commit `feat(app): pictures stand in for web views under menus and dialogs`.

### Task 12: App shortcuts while the page has focus

**Owner:** Sonnet. **Score:** 2.

`plugin_area.dart` computes the `SingleActivator`s of `shellShortcuts(platform)` plus the bound in-app keybinds, sends them with `controller.shortcuts`, and on `WebAreaShortcut(index)` invokes the matching intent through `Actions.maybeInvoke` of the shell's context. Push-to-talk and global hotkeys already work without focus (native hooks), so they're not sent.

**Tests:** `shortcuts_are_sent_to_the_native_view`, `a_pressed_shortcut_runs_its_intent`, `editing_keys_are_not_sent` (Ctrl+C/V/X/A/Z/Y never in the list).

- [ ] Commit `feat(app): shortcuts work while a plugin has focus`.

### Task 13: CLI starter, types, doc and type cleanup

**Owner:** Sonnet. **Score:** 2.

`opencord-plugin init` makes `manifest.lua` (`api = 2`, `web`), `server/main.luau`, `web/index.html` (external `app.js`, a strict `<meta>` is not added; the core sends the policy), `web/app.js`, `web/style.css`, `opencord.d.ts` (from `crates/opencord-plugins/web/opencord.d.ts`: the `opencord` global of Task 4's bridge, with `send`, `on`, `upload` and `readClipboard` only), `.vscode/settings.json`; `opencord.d.luau` keeps only the server API. `dev` and `pack` check the manifest and package of Task 1 already; `dev` prints page errors from the log. Tests in the CLI crate: `init_makes_a_working_web_app` (pack of the starter passes `check_files`), `init_files_parse` (the d.ts passes `tsc --noEmit` if `node_modules` is available, else the test is skipped with a printed note). (`opencord.d.ts` is written from the bridge table in Global Constraints; `the_definitions_cover_the_bridge`, comparing it with `bridge.js`, runs at Task 15.)

- [ ] Commit `feat(cli): opencord-plugin starts web apps`.

### Task 14: Examples as web apps; retire the 50 test plugins; docs

**Owner:** Sonnet. **Score:** 3.

- **The examples are rewritten, not removed** (the owner allowed either, 2026-12-05): they're the live check's end-to-end plugins and the docs' samples. The server scripts' Lua API is unchanged.
- `examples/plugins/tickets/`: `web/index.html`, `web/app.js`, `web/style.css`; the server events as today, plus one the server script sends on `view_open` with the viewer's name and roles (the page gets nothing about the viewer otherwise); tickets, filters, modals as plain HTML; attachments through `<input type="file">` and `opencord.upload`; no domains.
- `examples/plugins/paint/`: `<canvas>` drawing with pointer events, shared through the server script's existing events; no domains.
- **The server scripts change only where the old client read what pages no longer get:** both send the page a `hello` event on `view_open` with the viewer's id, name and roles; paint's server script also sends the session's viewers when they change (the old client's `call_members_change` and `app.viewer`). Their server tests are updated and pass. The Lua client test fixtures of the old examples go.
- `docs/plans/plugin-ui-test-ideas.md` (and any 50-plugin folder `opencord-plugin/idea-test` if it's in the repo): replaced by a short note that the test plugins were retired with blocks (owner, 2026-12-03).
- `docs/plugins.md`: rewrite the client chapters for web apps from the code (package `web/`, manifest `web`, domains and approval, the popup and its hash, `window.opencord`'s four calls, the standard web features and how Opencord stands in for dialogs, fullscreen, file inputs and links, storage, the content policy and what it blocks, the content types, WebAssembly with Unity's settings and the iOS 16 note, the fullscreen class, dev mode, limits); `docs/packaging.md`: WebKitGTK 4.1 is an optional dependency on Linux, needed only for plugin screens. `docs/decisions.md` **D107** (what changed, why, how the domains are approved and agreed to, the security rules, what was removed).

**Tests:** `the_example_plugins_pack` (each example passes `check_files` and `pack`), the existing server tests of both examples, `no_docs_mention_removed_client_lua` (grep the docs for the removed names; write the list in the test).

- [ ] Commit per item: `feat(examples): tickets as a web app`, `feat(examples): paint as a web app`, `docs: plugins are web apps; D107`.

**CP2** (Sonnet).

---

## M3 Together

### Task 15: Merge the native track; the real core; remove the desktop blocks code

**Owner:** Sonnet. **Score:** 3.

- Merge `feat/plugin-web-apps-native` (a merge commit). `touch` changed Rust files, rebuild. `RustRepository` uses the real core API; regenerate bindings. The mock stays for tests.
- Delete from the app: `blocks_host.dart`, `blocks_theme.dart`, leftover `PluginBlocksController`, the app's dependency on `opencord_blocks` in `app/pubspec.yaml`, and `pluginImageFile` from the Dart core API and repository (then remove `plugin_image_file` from the core if the phone crate no longer exports it; otherwise W2 removes it). `opencord_blocks` and `opencord_plugin_host` stay in the repo (the phone). Grep: no `opencord_blocks` in `app/lib`.
- `the_definitions_cover_the_bridge`: every name in `bridge.js`'s `window.opencord` is in `opencord.d.ts` and the reverse.
- Tests: all of both tracks. The integration test and the canary run locally under Xvfb.

- Close the Opus track's `do not merge` pull request.

- [ ] Commit `feat: plugin web apps on the desktop`.

**CP3** (Sonnet).

### Task 16: Live check; per-OS checks; final review

**Owner:** Opus. **Score:** 5.

- The real desktop app on the dev server with the tickets and paint examples, several members with mixed latency (as `live.sh` does), the popup with a test plugin listing domains, the canary plugin, a dev push, a redirecting domain. Typing, IME, focus, shortcuts and the picture swap by hand (the owner's hand checks are listed, not injected).
- The Windows and macOS agent runs `docs/plans/web-apps-check-{windows,macos}.md`; their results go into the ledger.
- Final whole-branch review; fix pass; GEMINI.md lessons if the owner approves; `gh pr ready` after the owner says so.

**CP4** (Opus): the PR checks green, the ledger complete, then report to the owner.
