# Plugin web apps W1: handoff (2026-12-07)

The work moved to another machine. This is the state when it stopped. The task ledger (every task's real test output) is not in the repository; the owner carries it over at `.superpowers/sdd/plugin-web-apps/ledger.md`.

- Plan: `docs/superpowers/plans/2026-12-03-plugin-web-apps.md`
- Spec: `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md`

## Branches

| Branch | Head | Pull request | Holds |
|---|---|---|---|
| `feat/plugin-web-apps` | this commit, on top of `30d4e59b` | #63, draft, into `beta` | Tasks 1–3, 9–14, both checkpoints |
| `feat/plugin-web-apps-native` | `eac1f050` | #64, draft, "do not merge" | Tasks 4–8 |

#63 passed every check at `30d4e59b`. The commit adding this file is documentation only; `check.sh` was not run for it.

## Not done

1. **#64's CI at `eac1f050` was not read** (run 47927959796). The Windows and macOS code for the Range rule has only ever been built by CI. Neither platform has been run by hand.
2. **`Native track done at <commit>` is not written.** Write it in the ledger only when #64 is green.
3. **No one has reviewed checkpoint 2.**
4. **Task 15** (merge the native branch into `feat/plugin-web-apps`), CP3, Task 16, CP4.

## For Task 15

- Follow the plan's Task 15. Expect a conflict in `crates/opencord-core/src/views/mod.rs`: both branches removed the Lua client tests.
- Also remove the `ignore` on `_claimView` in the app, and add `the_definitions_cover_the_bridge`.
- Document the large-file rule in `docs/plugins.md` (owner's decision, `eac1f050`):
  - Every file answer carries `Accept-Ranges: bytes`.
  - Without `Range`, a file up to 64 MiB comes whole (200). A bigger one gets 416, empty, with `Content-Range: bytes */<size>`.
  - With `Range`, 206 with at most 8 MiB of the first range; `bytes=N-` is cut to 8 MiB and the page asks again from `last + 1`. `bytes=-N` works. A range past the end gets 416. An invalid `Range` is ignored.
  - Picked files need no change in pages: the bridge reads them in pieces. A picked file's token can be read again by the same view for 10 minutes; another view gets 404.
  - The 8 MiB limit is per answer, not per page.
- **Don't document `<audio>` or `<video>` from plugin files yet.** With a private WebKitGTK build they fail at any size (`MEDIA_ERR_SRC_NOT_SUPPORTED`), while the same file plays from a `blob:` URL. Check on a distribution WebKitGTK first.

## Open questions for the owner

1. If WebKit's sandbox can't start (Ubuntu 24.04+ without an AppArmor profile), WebKit aborts **the whole app**. Ship a profile, or check before the first web area and refuse with a message?
2. The DMA-BUF renderer is turned off on Linux. Details in the ledger.
3. Encoding the covered page's PNG takes longer than the 300 ms wait at 1280×800, so the cover shows a plain background. Worth passing raw pixels instead (changes the platform interface)?

## Known gaps

- `opencord_web_area` calls `mallopt(M_MMAP_THRESHOLD, 1 MiB)`, which changes glibc behaviour for the whole Linux app.
- A plugin uninstalled while the app is closed or offline keeps its stored data.
- Flutter tooltips can fall under the plugin page.
- Tests that failed on the old, overloaded machine but passed in CI: several in `opencord-media`, `opencord-voicebot`, `opencord-server`'s plugin tests, and the old Lua client view tests. `music_panel_test`'s seek test and `opencord_blocks`' `list_sends_scroll_events` are flaky.

## Machine setup

- Rust stable (1.99.1 here), Flutter 3.44.0, `sqlx-cli`, Node and yarn for `mobile/`. The system packages are those of the Linux jobs in `.github/workflows/cicd.yml`, including `libwebkit2gtk-4.1-dev`, `xvfb` and `xdotool`.
- `CLAUDE.md` expects `.superpowers/sdd/media/env.sh` (carried over with the ledger; fix its paths).
- With a distribution WebKitGTK, `itest.sh` in this folder (on the native branch) and the old private-build setup are not needed.
- Give it plenty of disk: the Rust target directory reached 90 GB. `check.sh` takes about two hours on a loaded machine.
