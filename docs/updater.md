# Installer and updater

Opencord installs and updates itself the way Discord does. A small launcher (`crates/opencord-launcher`) is what the Start menu, the Dock, the desktop's app list and `opencord://` links start. It starts the installed app at once, switching first to an update the app downloaded in the background. On Windows and Linux the same launcher is the installer. D71 records the decisions; `crates/opencord-update` holds the rules the launcher and the app share.

## What the user sees

They click Opencord, and the app opens. While it runs, it downloads updates in the background. When one is ready, a square with a download arrow rises under the server list. Hovering it says "Update ready" and the version. Clicking it, or pressing Enter or Space on it, covers the window and restarts onto the update, then uncovers with "Updated to <version>", and rejoins the voice channel the user was in. The square is never dismissed and never asks for anything: an update that waits installs at the next start anyway.

The launcher's splash, a small borderless window saying **Opencord** with a line under it, appears only when a start has to wait:
- "Checking for updates…"
- "Downloading update… 42%", with a bar
- "Installing update…"
- "Starting…"

When the app has started, the window closes. Escape closes it early, and the window can be dragged. The splash is drawn by hand into a pixel buffer (winit and softbuffer, Inter from `app/assets/fonts`), so it looks the same everywhere and needs no GPU. There is no logo yet.

## Where it installs

One folder per user, with no administrator needed:

| System | Folder | Launcher |
| --- | --- | --- |
| Windows | `%LOCALAPPDATA%\Opencord` | `Opencord.exe` in the folder |
| Linux | `$XDG_DATA_HOME/opencord` (`~/.local/share/opencord`) | `opencord` in the folder |
| macOS | `~/Library/Application Support/Opencord` | `/Applications/Opencord.app` |

The folder holds:
- **`app-<version>/`:** one folder per version, as its archive unpacks.
- **`update.json`:** the track.
- **`installed.json`:** the version that starts, and the track it's for. Only the launcher writes it.
- **`pending.json`:** an update the app downloaded and the launcher prepared, waiting for the next start: `{version, track, prepared_at, confirmed_at}`. Removed when the launcher switches to it, or by prune once it's stale.
- **`launching.json`** (the launcher, just before it starts the app) and **`started.json`** (the app, once it has started): `{version, at}`. Together they show a start that crashed.
- **`app.lock`:** held by the running app, so a second start doesn't switch versions under it.
- **`prepare.lock`:** held while the install folder changes: a prepare, a switch, an update.
- **`restart.json`**, **`cover.rgba`**, **`cover.shown`**, **`cover.taken`:** the update restart's hand-off (below). The new app removes all four; an old `restart.json` is removed when read.
- **`downloads/`:** the app's downloads (`<file>.part` while it downloads, then `<file>`, with `<file>.json`, `release.json` and `release.json.sig`), and a failed prepare's `<file>.error`. Prune keeps only what the waiting or the newest release needs.
- **`launcher.log`:** the launcher's log. Read this first when an update goes wrong.

Every file is written whole, through a `.partial` file and a rename. A version folder is unpacked under `app-<version>.partial` and renamed, so it appears whole or not at all. Prune keeps the version that starts, the newest other one, and the one waiting; older ones are removed.

The app's own data (servers, messages, settings, keys) lives elsewhere, under `dev.opencord…`, so updates and uninstalling never touch it.

## Updating

### The launcher's start

On a plain start, or a link, with a version installed and the track unchanged, the launcher doesn't go online:

1. **It switches to a waiting update** when `pending.json` names a version that has a whole folder, is for the track in `update.json`, is newer than the installed version on that track, and is fresh: prepared, or last confirmed by the app, less than 24 hours ago (`FRESH_FOR`). An update restart skips the age check when its `restart.json` (less than 2 minutes old) names that version. Switching rewrites `installed.json`, updates the launcher itself from the new version (Windows and Linux) and prunes, all holding `prepare.lock`, so a prepare still unpacking is waited for.
2. **It starts the installed version at once**, after writing `launching.json`. The splash shows only if step 1 takes longer than a second (`SPLASH_AFTER`).

A stale waiting update is left alone, neither switched to nor removed: the app's next check confirms it (`confirmed_at`) if it is still the newest, or replaces it.

**While the app runs,** a second start is handed to it (one instance), so the launcher switches nothing (`app_running`, which looks at `app.lock`): otherwise `installed.json` would name a version that never ran.

**The launcher goes online first**, with the splash, when:
- nothing is installed (the first install);
- it runs as the installer, which should repair an install;
- a track switch is owed (`update.json`'s track differs from `installed.json`'s);
- the last start never got as far as "started": `launching.json` names the installed version and `started.json` doesn't. That catches a release that crashes on start.

A link waits only when nothing is installed.

Going online, it:

1. **Reads the track** from `update.json` (`{"track": "canary"}`).
2. **Finds the newest release the track takes**, as docs/releasing.md describes:
   - Stable reads `releases/latest/download/release.json`, which isn't rate-limited.
   - Canary and beta list the releases through the API and take the highest version among the channels they follow.
3. **If that is newer than the installed version:**
   - Downloads this system's archive.
   - Checks the size and SHA-256 that `release.json` gives.
   - Unpacks it beside the installed one.
4. **Updates the launcher itself (Windows and Linux)** from the copy a release carries in its app folder (`opencord-launcher`, `opencord-launcher.exe`). Windows can't overwrite a running executable, so the old one is renamed aside and removed on the next start.
5. **Starts the app.** GitHub unreachable, it gives up after 10 s and starts the installed version. With nothing installed yet, it says "Can't reach GitHub. Trying again…" and retries every 5 s.

Either way, the launcher passes on its own arguments (a link, `--autostart`) and sets three variables:
- `OPENCORD_LAUNCHER`: the launcher's path.
- `OPENCORD_VERSION`: the installed version.
- `OPENCORD_LAUNCHER_FEATURES`: what it understands, space-separated: `prepare`. An older launcher sets none, and the app then makes no background updates (below).

**Each track takes only its own builds (D91).** Beta gets betas, canary gets canaries and stable gets stable releases. SemVer sorts `0.0.2-canary.1` above every `0.0.2-beta.N`, however much later the beta was built, so versions are never compared across tracks.
- **On the same track,** an older build than the installed one is never installed.
- **With a build of another track installed,** the track's newest build replaces it, even when it sorts lower. That happens on a switch, when the user picked another track in the app: a canary user who picks stable gets stable. It also moves anyone an older launcher left on the wrong track.

A switch that fails, offline or before the track has any release, is tried again on the next start.

A build kept from before a switch comes back without a download: the folder of the version that starts and the newest other one are kept. The private-message database lets an older build open it after a newer one migrated it (`set_ignore_missing`, in `crates/opencord-core/src/private/store.rs`). Without that, the older build would move the database aside and start fresh.

### Checking and downloading in the app

The app checks only when it was started by a launcher that lists `prepare` (`Installation.features`). A build run from an archive or from source, an older launcher, and the phone apps never check. The core does the work (`crates/opencord-core/src/updates`, `api/updates.rs`); the Dart side is `app/lib/features/updates`.

- **Started.** Once the app has started and drawn its first frame, shown, hidden in the tray or on the onboarding screen, it writes `started.json` and takes `app.lock` (`mark_started`).
- **When.** The first check is 15 s later (`FIRST_CHECK_DELAY`), then every 4 hours (`CHECK_INTERVAL`). Settings → About → "Check for updates" checks at once.
- **Which build.** The launcher's rules, from `opencord-update`. The signature is checked with the key built into the core, as the launcher checks it.
- **Already waiting.** If `pending.json` names the newest build, the check confirms it and the square shows without a download.
- **Downloading.** 1 MiB ranged chunks (`CHUNK`) appended to `downloads/<file>.part`, each with its own 30 s timeout (`CHUNK_TIMEOUT`). A download carries on after a pause or a restart while `downloads/<file>.json` still matches the release; a server that ignores `Range` and answers 200 makes it start over. The hash is checked over the whole file once it's complete.
- **The voice throttle** (`throttle.rs`). Only while the user is in a call, from the call's own stats once a second:
  - a baseline from the median ping of 5 readings; a call joined partway pauses the download until it has them;
  - it starts at 256 KiB/s;
  - a reading 30 ms above the baseline, or with more than 2 % loss coming in, halves the rate, down to 32 KiB/s; still hurting there, it pauses until 3 readings in a row are calm;
  - 2 calm readings in a row raise the rate by a quarter;
  - leaving the call brings back full speed.
- **Errors** add a line to the session log and nothing else. The next check tries again.

### `--prepare`

When a download is complete, the app runs `launcher --prepare <downloads/<file>.json>` and waits for it (on macOS through `open -n -g -W`, outside its sandbox). The launcher:

1. checks the signature of `downloads/release.json` when it has a key;
2. checks that the manifest's tag, version, track and platform match the download;
3. checks the archive's size and SHA-256;
4. unpacks it to `app-<version>.partial`, checks the app's executable is there, and renames the folder;
5. writes `pending.json`.

It shows no window, starts nothing, doesn't prune and never touches `installed.json`. It holds `prepare.lock`, waiting up to 10 minutes for it. The exit code says how it went: 0 prepared, 1 failed, 3 busy. On a failure it also writes one line to `downloads/<file>.error`, because on macOS `open` doesn't pass the exit code on: the app there reads `pending.json` instead. The app starts no check while a prepare runs. Once prepared, the square appears.

### The update restart (`--cover`)

Clicking the square:

1. The app notes the voice channel the user is in, with mute and deafen, and leaves it.
2. It covers its window: the square glides to the middle, a wave fills the window, and "Updating Opencord" fades in.
3. It captures that covered frame into `cover.rgba` (`OCCV`, then the width, height and row stride as little-endian 32-bit words, then RGBA rows, in physical pixels), and writes `restart.json`: `{from, to, at, voice, window, cover}`, with the voice channel as `{server_key, channel_id, muted, deafened}` (`muted` is the user's own mute, kept under a deafen) and the window's place and size in physical pixels.
4. It starts `launcher --after-pid <pid> --cover` without waiting for it.
5. The launcher opens a borderless window over the app's, with that picture, and writes `cover.shown`.
6. The app exits once `cover.shown` appears, or after 3 s. It quits; it never hides to the tray.
7. The launcher switches to the waiting update and starts it, keeping its window up.
8. The new app reads `restart.json` before it configures its window. Less than 2 minutes old, it opens already covered. On Windows and Linux its window shows only with its first frame; macOS shows the window from launch, so there the window and its view take the cover's colour (#4D55D6) in case anything shows before that frame. Once that frame is on the screen (or after 5 s), it writes `cover.taken`, and the launcher closes its window and exits. Without `cover.taken`, the launcher closes after 30 s (`TAKEN_WAIT`).
9. The new app plays the cover back: a check mark and "Updated to <version>", then the wave pulls back and the square folds away as the rail takes its room back. It removes the four hand-off files, and rejoins the voice channel once its server connects (for up to 30 s), with mute and deafen as they were and camera and screen share off. If it can't, it shows nothing.

**A failed update:** if the new app's version isn't `restart.json`'s `to`, the launcher didn't switch. The cover plays back without the check or the caption, and the square comes back, since the update still waits. The session log says so.

**Wayland** doesn't let a window choose its place, so the launcher can't cover the app's window there: the app's runner reports no place, and the app writes `"cover": false` and starts the launcher without `--cover`. The new app still opens covered.

**Reduce motion:** nothing moves. The cover fades in and out over 0.2 s.

**Settings → About → "Restart",** with an update waiting, restarts onto it at once, without the cover.

### Signing

- **How it works.** CI signs `release.json` with an Ed25519 key, the `UPDATE_SIGNING_KEY` secret in the `release` environment. The signature is published as `release.json.sig`.
- **What checks it.** Launchers and the app's core built with the matching `UPDATE_PUBLIC_KEY` variable (as `OPENCORD_UPDATE_PUBLIC_KEY`) accept only signed releases. `release.json` lists every file's hash, so its signature covers the downloads. A public key of the wrong shape fails the build (`crates/opencord-update/build.rs`); one whose bytes aren't a valid key makes the launcher refuse to update rather than crash.
- **CI refuses half a setup.** The release job fails before anything is released if only one of the two is set, if the key from the secret isn't `UPDATE_PUBLIC_KEY`, or if `release.json.sig` doesn't verify against `UPDATE_PUBLIC_KEY`.
- **Without the key,** the launcher and the app trust HTTPS to github.com alone.

**Turning it on**

**Order matters.**
- `UPDATE_PUBLIC_KEY` is a repository variable, so the moment it is set, every branch's next launcher build demands signatures.
- A branch still on the old workflow can't see a secret kept in the `release` environment. Its `Sign` step would warn and publish an unsigned release, which its own new launchers then refuse. On Windows and Linux they would already have replaced themselves, so that track would stop updating.

So:
1. The workflow changes reach `beta`, `canary` and `main`, through the usual pull requests from one track to the next.
2. Only then does the owner set the key. This happens once, on the owner's machine:
   1. Create the `release` environment (Settings → Environments), allowing only `beta`, `canary` and `main` to deploy.
   2. Run:
      ```sh
      mkdir -p ~/.config/opencord-release && cd ~/.config/opencord-release
      openssl genpkey -algorithm ed25519 -out update-key.pem && chmod 600 update-key.pem
      gh secret set UPDATE_SIGNING_KEY --env release --repo mrafieefard/opencord < update-key.pem
      openssl pkey -in update-key.pem -pubout -outform DER | openssl base64 -A \
        | gh variable set UPDATE_PUBLIC_KEY --repo mrafieefard/opencord
      ```
   3. Back `update-key.pem` up offline. There is no rotation, so if it is lost or leaked, every user has to reinstall by hand.

   The plan says this to the owner, and Claude doesn't run these commands.
3. The owner releases on every track soon afterwards, so each track has a signed release.

## The track

The track is built into each release's launcher, from its branch: CI sets `OPENCORD_TRACK` to the channel. So the installer from a canary release installs canary.

- **Windows and Linux.** Running the installer sets the track in `update.json`, even over an existing install, since the user chose that installer.
- **macOS.** Installing is dragging the app over, so the launcher notes which track's disk image set the track (`installer_track`). A launcher from another track's disk image sets its own track on its first start. The macOS launcher doesn't update itself: a newer disk image replaces it.

**In the app**, Settings → About → Updates shows Stable, Canary and Beta. Choosing one asks "Switch to Stable?", warning that the build may be older than the current one. Confirming writes `update.json` and restarts on that track's newest build. With a launcher that lists `prepare`, the Updates section has "Check for updates", which checks at once, and, with an update waiting, "Update ready" with a Restart button. With an older launcher, "Check for updates now" restarts, and the launcher updates as it starts (`--after-pid` waits for the old app to end first). A copy run from an archive or from source isn't installed: the section says it doesn't update itself.

## Installing

The release files (docs/releasing.md):

| System | Installer | Without installing |
| --- | --- | --- |
| Windows | `opencord-setup-windows-x64.exe` | `opencord-windows-x64.zip` |
| macOS | `opencord-setup-macos.dmg` | `opencord-macos.zip` |
| Linux | `opencord-setup-linux-x64` | `opencord-linux-x64.tar.gz` |

**Windows and Linux.** The launcher is the installer: run from anywhere but the install folder, it installs. It copies itself in, sets the track, and makes the app findable, then updates and starts the app like any launch. Everything is per user:
- **Windows:**
  - Start menu and desktop shortcuts. They carry the AppUserModelID `dev.opencord.opencord`, which the app sets on itself when the launcher started it, so pinning the app to the taskbar pins the launcher.
  - The `opencord://` and `opencords://` links.
  - An entry under Settings → Apps that runs `Opencord.exe --uninstall`. Uninstalling asks first; `--quiet` skips the question.
- **Linux:**
  - `~/.local/share/applications/dev.opencord.opencord.desktop`, the same file the app writes for itself, launching the launcher.
  - The links, through `xdg-mime`.
  - `opencord --uninstall` removes it.

**macOS.** The disk image holds the launcher as `Opencord.app`, to drag to Applications. It downloads the app on its first start.

**Where links and login go.** Started by the launcher, the app points everything at the launcher rather than at its version folder, which the next update removes:
- links (the Windows registry; the Linux desktop file, via `crates/opencord-media/src/hotkeys/portal.rs`)
- launch at login:
  - **Windows:** the Run key.
  - **Linux:** the autostart file.
  - **macOS:** a LaunchAgent, since a login item would name this version's bundle.

The macOS app is sandboxed. Two entitlement exceptions let it write `~/Library/Application Support/Opencord/` (for the track) and `~/Library/LaunchAgents/`.

## Not done

- **Code signing.** Windows SmartScreen warns about the unsigned installer, and macOS needs the quarantine removed from `Opencord.app` (docs/packaging.md). Ad hoc signing also means macOS asks for permissions again after each update, since each version is a new bundle.
- **Links on macOS** reach the installed app directly, through its own `Info.plist`, not through the launcher. They work, but don't update first. The launcher would need Apple Events to take them.
- **Rolling back.** The previous version stays on disk, but nothing switches back to it automatically if a new one fails to start.
- **A logo** for the splash, the shortcuts and the Linux desktop file.
