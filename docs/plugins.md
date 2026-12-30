# Opencord Plugins

Opencord plugins extend community servers with bots, custom commands, moderation rules, web hooks, background tasks, and interactive features.

Plugins are written in [Luau](https://luau.org), a fast, embeddable scripting language derived from Lua 5.1 with gradual type checking and sandboxing.

---

## What a plugin is

A plugin is an archive or directory containing a manifest, scripts, an optional web app, and static assets. Each plugin has an isolated virtual machine, its own SQLite database, dedicated file storage, and a managed server role and bot user identity.

Plugins can:
- Listen to server events (messages, members, channels, voice, etc.)
- Register slash commands with autocomplete
- Send, edit, and moderate messages
- Expose incoming web hooks
- Schedule one-shot or recurring timers
- Store structured data in SQLite and binary files in dedicated storage
- Communicate with external services over HTTPS (with permission)
- Show their own screens in custom channels and voice-call activities, as web apps

---

## The package structure

A plugin is distributed as a standard zip archive (maximum 50 MB, deflated without encryption or symlinks) with files arranged in four folders plus the root files:

```
manifest.lua          -- required manifest at root
SIGNATURE             -- optional signature file created by opencord-plugin pack
KEY-ROTATION          -- optional key rotation statement created by opencord-plugin rotate-key
server/               -- server Luau scripts (.lua or .luau)
web/                  -- the web app of api 2 plugins: html, css, js, wasm, images, fonts, sounds, video
assets/               -- images (png, jpg, webp, gif), fonts (ttf, otf), sounds (ogg, mp3, wav)
```

No files other than `manifest.lua`, `SIGNATURE`, and `KEY-ROTATION` may be placed at the root of the package. Development files such as `opencord.d.luau`, `opencord.d.ts`, `.luaurc`, and `.gitignore` are used for editor tooling and are automatically excluded when packing.

---

## The manifest (`manifest.lua`)

`manifest.lua` must return a table describing the plugin's metadata, permissions, configuration, and entry points.

```lua
return {
  id = "welcome-bot",             -- [a-z0-9-], 3–40 characters, unique per server
  name = "Welcome Bot",           -- 1–60 characters display name
  version = "1.0.0",              -- semantic version (semver)
  author = "Opencord",            -- 1–60 characters author name
  description = "Greets members, moderates banned words, and rolls dice.",
  github = "https://github.com/opencord/welcome-bot", -- optional
  license = "MIT",                -- SPDX id, "All rights reserved", or URL
  api = 2,                        -- plugin API version (1, or 2 for plugins with a web app)
  icon = "assets/icon.png",       -- optional icon under assets/

  public_key = "ed25519:…",       -- optional; added automatically by `opencord-plugin pack`

  permissions = {
    "read_members",
    "send_messages",
    "read_messages",
    "manage_messages",
    "register_commands",
  },
  domains = { "api.example.com" }, -- required only with "internet" permission

  config = {
    { key = "welcome_channel", label = "Welcome channel", kind = "channel", required = true },
    { key = "banned_words", label = "Banned words", kind = "text" },
  },

  server = { "server/main.luau" }, -- scripts executed sequentially at startup
  web = { entry = "web/index.html" }, -- the plugin's screens (api 2)
}
```

### Manifest fields

| Field | Type | Required | Description |
|---|---|---|---|
| `id` | `string` | Yes | 3–40 lowercase ASCII letters, digits, and hyphens. Must begin and end with an alphanumeric character. |
| `name` | `string` | Yes | 1–60 characters human-readable name. |
| `version` | `string` | Yes | Semantic version string (`MAJOR.MINOR.PATCH`). |
| `author` | `string` | Yes | 1–60 characters author name. |
| `description` | `string` | No | Short description (up to 280 characters). |
| `github` | `string` | No | URL of the form `https://github.com/<owner>/<repo>`. |
| `license` | `string` | Yes | SPDX identifier (e.g. `MIT`, `Apache-2.0`), `"All rights reserved"`, or a URL. |
| `api` | `number` | Yes | Plugin API version: `1`, or `2` for a plugin with a web app. |
| `icon` | `string` | No | Relative path to a `.png`, `.jpg`, `.jpeg`, or `.webp` file under `assets/`. The plugin's picture: on its messages and in the dialogs of its page. Without one its initials show. |
| `public_key` | `string` | No | Public signing key (`ed25519:...`), added by `opencord-plugin pack`. |
| `permissions` | `{ string }` | No | Array of permission names requested by the plugin. |
| `domains` | `{ string }` | No | Array of allowed hostnames when requesting the `internet` permission. |
| `config` | `{ table }` | No | Configuration fields for server admins to provide. |
| `server` | `{ string }` | No | Array of script paths under `server/` to execute on start. |
| `web` | `table` | No | `api = 2` only: `entry` (an `.html` file under `web/`). See Web Apps and Custom Channels. |

### Config fields

Admin settings are defined under `config`:

- `key`: 1–40 lowercase characters, digits, and underscores.
- `label`: 1–60 characters.
- `kind`: one of `"text"`, `"secret"`, `"number"`, `"boolean"`, `"choice"`, `"role"`, `"channel"`, or `"user"`.
- `required`: boolean (default `false`).
- `choices`: array of 1–50 strings (only when `kind = "choice"`).

---

## Permissions

All sensitive operations require explicit permissions declared in the manifest and granted by an administrator during review.

| Permission | Description |
|---|---|
| `read_messages` | Read message history and receive message creation/edit/delete events. Its pages may show that history's attachments. |
| `send_messages` | Send and edit messages in channels where the plugin's role has permission. |
| `manage_messages` | Delete messages sent by other members. |
| `attach_files` | Send attachments, images, and files with messages. |
| `read_channels` | Read channel lists and details. |
| `manage_channels` | Create, update, reorder, and delete channels. |
| `create_channel_types` | Create custom plugin channels. |
| `register_activities` | Register activities that run in voice calls. |
| `register_commands` | Register slash commands and handle autocomplete. |
| `read_members` | Read the server member list and receive member join/leave/update events. |
| `read_roles` | Read role names, colors, and permissions. |
| `manage_roles` | Create, update, and manage roles ranked below the plugin's role. |
| `manage_nicknames` | Change member nicknames. |
| `kick_members` | Kick members ranked below the plugin's managed role. |
| `ban_members` | Ban and unban members ranked below the plugin's managed role. |
| `read_invites` | List server invite links. |
| `create_invites` | Create server invite links. |
| `read_server` | Read server name, description, and settings. |
| `read_voice` | View voice states in channels. |
| `move_members` | Move or disconnect members in voice channels. |
| `mute_members` | Server-mute members in voice channels. |
| `deafen_members` | Server-deafen members in voice channels. |
| `play_soundboard` | Play soundboard sounds into voice channels. |
| `read_music` | Read current music playback and queue state. |
| `control_music` | Add tracks, skip, pause, and resume music. |
| `internet` | Make outbound HTTPS requests to approved domains. |
| `receive_web_requests` | Expose incoming HTTP web hooks under `/plugins/{id}/hooks`. |
| `accept_uploads` | Accept files uploaded from a plugin's page. |
| `talk_to_plugins` | Emit and listen to inter-plugin bus events. |

### Member Permissions

Starting voice activities requires the server member permission:
- `START_ACTIVITIES` (bit 33): start an activity in a voice call one is in. On for `@everyone` by default; can be overridden per channel with permission overwrites.

---

## Server API and Events

All API functions and type signatures are defined in `crates/opencord-plugins/api/opencord.d.luau`.

### Core Globals

- `opencord`:
  - `opencord.id: string`
  - `opencord.version: string`
  - `opencord.on(event: string, handler: function)`
  - `opencord.off(event: string, handler: function)`
  - `opencord.has_permission(permission: string): boolean`
- `log`:
  - `log.info(...)`, `log.warn(...)`, `log.error(...)`
- `messages`:
  - `messages.send(channel_id, content | { content })` *(file attachments arrive in a later milestone)*
  - `messages.edit(message_id, content)`
  - `messages.delete(message_id)`
  - `messages.fetch(channel_id, { before, limit })`
- `typing`:
  - `typing.start(channel_id)`
- `commands`:
  - `commands.register({ name, description, options }, function(cmd) ... end)`: the function runs when the command does. Registering a name again replaces it.
  - An option's `autocomplete = function(ac) ... end` suggests values with `ac:suggest({ { name, value }, ... })`, within 1 second; later it returns `false`.
  - `cmd.name`, `cmd.options`, `cmd.user`, `cmd.channel_id`.
  - `cmd:reply(content, { only_you? })` answers within 3 seconds. Later it raises `TIMEOUT: too late to reply` and writes a warning to the plugin's log.
  - `cmd:defer({ only_you? })` shows "is thinking…" and gives 15 minutes to reply. It decides where the reply goes.
  - `commands.unregister(name)`
  - Two plugins may use one name, and a plugin may use a built-in's: people pick from the list. A command's function that raises tells the member "{plugin name} ran into an error" at once.
- `channels`:
  - `channels.list()`, `channels.get(id)`, `channels.create(spec)`, `channels.update(id, spec)`, `channels.delete(id)`, `channels.reorder(order)`, `channels.set_overwrite(channel_id, spec)`
- `roles`:
  - `roles.list()`, `roles.create(spec)`, `roles.update(id, spec)`, `roles.delete(id)`, `roles.reorder(order)`
- `members`:
  - `members.list()`, `members.get(id)`, `members.add_role(user_id, role_id)`, `members.remove_role(user_id, role_id)`, `members.set_nickname(user_id, nickname)`, `members.kick(user_id, reason)`, `members.ban(user_id, reason)`, `members.unban(user_id)`
- `server`:
  - `server.get()`
- `bans`:
  - `bans.list()`
- `invites`:
  - `invites.list()`, `invites.create(spec)`
- `voice`:
  - `voice.states(channel_id?)`, `voice.move(user_id, channel_id)`, `voice.disconnect(user_id)`, `voice.mute(user_id, mute)`, `voice.deafen(user_id, deafen)`
- `soundboard`:
  - `soundboard.play(channel_id, sound_id)`
- `music`:
  - `music.state(channel_id)`, `music.add(channel_id, query)`, `music.skip(channel_id)`, `music.pause(channel_id)`, `music.resume(channel_id)`
- `db`:
  - `db.exec(sql, ...)`: executes DDL/DML, returns `{ changes: number, last_id: string }`
  - `db.query(sql, ...)`: returns `{ { [column]: value } }`
  - `db.transaction(function(tx) ... end)`
- `files`:
  - `files.put(path, data, { public = false })`
  - `files.get(path): buffer?`
  - `files.delete(path)`
  - `files.list(prefix?): { FileInfo }`
- `http`:
  - `http.request({ url, method, headers, body, timeout }): HttpResponse` (requires `internet`)
- `hooks`:
  - `hooks.on(path, function(request) return { status = 200, body = "ok" } end)` (requires `receive_web_requests`)
- `timer`:
  - `timer.after(seconds, fn): number`
  - `timer.every(seconds, fn): number`
  - `timer.cron(expression, fn): number`
  - `timer.cancel(timer_id)`
- `plugins`:
  - `plugins.emit(name, data)`
  - `plugins.on(plugin_id, name, handler)`
- `config`:
  - `config.get(key): any`

### IDs as Strings and Errors

All Opencord IDs (user IDs, channel IDs, message IDs, role IDs) are represented as decimal strings in Luau (e.g. `"14242352352352"`). Luau numbers are 64-bit IEEE-754 floats which cannot represent 64-bit integers without precision loss. Passing a number where an ID is expected produces an error.

API errors throw Luau runtime errors. Use `pcall(fn)` to catch errors where a failure is expected or recoverable.

Data sent with `view:send`, the `ui.send_*` functions or `plugins.emit` is at most 64 KiB of JSON and nests at most 128 tables deep. More than that throws an error.

---

## Storage, Files, Network, Web Hooks, and Timers

### SQLite Database
Each plugin has a dedicated SQLite database located in `data/plugins/{id}/db.sqlite`. The database runs in WAL mode with a 1 GB quota. Tables and indices are managed directly by your script using `db.exec`.

### File Storage
Binary files are stored in `data/plugins/{id}/files/` (up to 5 GB total quota). Paths must be relative and cannot escape the folder. Files with `public = true` can be served to clients via media URLs.

### Outbound Network
With the `internet` permission, plugins can perform outbound HTTPS requests via `http.request`. The target host must be explicitly listed in the manifest `domains` table. IP literals, internal private networks, and localhost are strictly blocked to prevent Server-Side Request Forgery (SSRF).

### Incoming Web Hooks
With `receive_web_requests`, plugins can listen for HTTP requests under `/plugins/{id}/hooks` and `/plugins/{id}/hooks/{path}`. Request bodies are limited to 1 MB. Framing headers (`Content-Length`, `Transfer-Encoding`, `Connection`) and cookies are automatically managed and sanitized by the server.

### Timers
Timers run asynchronously within the plugin's VM:
- `timer.after(secs, fn)`: runs once after delay (up to 365 days).
- `timer.every(secs, fn)`: runs periodically (interval at least 1 second).
- `timer.cron(expr, fn)`: runs according to standard 5-field cron syntax (`minute hour day month day-of-week`).

All timers automatically stop when the plugin is stopped or uninstalled.

---

## Developer Tooling (`opencord-plugin`)

The `opencord-plugin` command-line tool assists in creating, testing, packaging, signing, and updating plugins.

### 1. Initialize a starter plugin
```bash
opencord-plugin init my-bot
```
Creates a new directory `my-bot/` with a starter web app: `manifest.lua` (`api = 2`, `web`), `server/main.luau`, `web/index.html`, `web/app.js`, `web/style.css`, `opencord.d.ts` (types for `window.opencord`), `opencord.d.luau` (types for the server API), `.luaurc`, `.vscode/settings.json` and `.gitignore`.

### 2. Generate a signing key
```bash
opencord-plugin keygen [--out <path>]
```
Generates an Ed25519 signing key (defaulting to `~/.config/opencord-plugin/signing.key`). Prints the public key and fingerprint. The private key remains secure on your machine and is never shared or included in packages.

### 3. Pack and sign a package
```bash
opencord-plugin pack [<folder>] --key <path-to-key>
```
Embeds the public key into `manifest.lua`, computes SHA-256 digests over all files, signs the canonical listing, and outputs `<id>-<version>.zip`.

To pack without signing:
```bash
opencord-plugin pack [<folder>]
```

### 4. Key rotation
```bash
opencord-plugin rotate-key --old <old-key> --new <new-key> [<folder>]
```
Creates a `KEY-ROTATION` statement signed by the old key proving ownership transfer to the new key. When packed with `--key <new-key>`, servers pinned to the old key will verify the rotation and accept updates signed by the new key.

### 5. Live Development Mode (`dev`)
```bash
opencord-plugin dev --server <host:port> --token <ocdev_...> [--fingerprint <hex>] [<folder>]
```
Watches the plugin directory for file changes (polling every 300 ms). On start and on every save, it creates an unsigned package and pushes it directly to the server. Pushes asking for new permissions wait for admin approval on the Plugins page; pushes with existing permissions hot-reload immediately without losing stored data. Open pages reload within about a second. It connects to the live log stream and outputs timestamped logs in real time, including the page's uncaught errors, automatically reconnecting if the server restarts.

---

## Web Apps and Custom Channels

A plugin shows its own screens as a **web app**: ordinary HTML, CSS and JavaScript (or WebAssembly) packaged under `web/`. Opencord opens it in the system's web view inside a custom channel (`ui.register_channel_type`) or an activity (`ui.register_activity`). The server script stays in Luau and keeps all the plugin's data; the page talks to it through four calls.

A plugin with no screen (a bot) has no `web` in its manifest and no `web/` folder.

### 1. The manifest and the package

```lua
api = 2,
web = { entry = "web/index.html" }, -- an .html file under web/
```

- `api = 2` plugins use `web`. A manifest with `api = 2` and a `client` entry is refused, and so is `web` with `api = 1`.
- Plugins with `api = 1` still install and run on the server, but their screens show "This plugin needs an update".
- `web/` holds the app. Allowed file types: `html`, `css`, `js`, `mjs`, `json`, `wasm`, `data`; images (`png`, `jpg`, `jpeg`, `webp`, `gif`, `svg`); fonts (`woff2`, `woff`, `ttf`, `otf`); sounds (`ogg`, `mp3`, `wav`, `m4a`); video (`mp4`, `webm`). `web/_opencord` is reserved.
- `assets/` keeps the images for channel types, activities and the plugin's icon.

Each file is served with the content type its extension names: `html` as `text/html; charset=utf-8`, `css` as `text/css; charset=utf-8`, `js` and `mjs` as `text/javascript; charset=utf-8`, `json` as `application/json`, `wasm` as `application/wasm`, `data` as `application/octet-stream`, and the media types of the images, fonts, sounds and video above. Every response carries `X-Content-Type-Options: nosniff`, so the type must be right.

### 2. Where the page comes from

Each plugin on each server has a private origin. Two plugins, or one plugin on two servers, never share storage, cookies or a bridge. The page's own files are served by the Opencord app from the package.

Opencord's own media is available to the page through the same origin, as plain `<img src>` or `<audio src>`:

| Path | Serves |
|---|---|
| `/_opencord/avatar/<user id>` | A member's avatar |
| `/_opencord/attachment/<id>` | An attachment the viewer may see, in a channel where your plugin holds `read_messages` and can read the history itself |
| `/_opencord/file/<path>` | A public file of the plugin's storage |
| `/_opencord/file-token/<token>` | A private file of the plugin's storage, through a token |
| `/_opencord/image?url=…` | An internet image fetched by the server, under the server's own domains |
| `/_opencord/picked/<token>` | A file the viewer picked in the page |

These answer only image, audio, video and font types. Anything else, and every picked file, is sent as `application/octet-stream`, so a stored file or an attachment can never be loaded as a script or a style. The page never sees an Opencord token.

#### Sound and video on Linux

`<audio>` and `<video>` play the plugin's own files and the `/_opencord/` paths. On Linux a media element reads a file whole, so there it takes files up to 64 MiB only; a bigger one fails with `MEDIA_ERR_SRC_NOT_SUPPORTED`. Which formats play depends on the GStreamer plugins on the viewer's machine; Ogg, WAV and WebM are the safe ones.

#### Big files

Every file answer carries `Accept-Ranges: bytes`.

- Without a `Range` header, a file up to 64 MiB comes whole (`200`). A bigger one gets `416`, empty, with `Content-Range: bytes */<size>`: ask for it in pieces.
- With a `Range` header, the answer is `206` with at most 8 MiB of the first range. `bytes=N-` is cut to 8 MiB: ask again from the last byte plus one. `bytes=-N` gives the end of the file. A range past the end gets `416`, and a `Range` that makes no sense is ignored.
- A file the viewer picked needs nothing from the page: its `File` is read in pieces for you. The same view can read it again for 10 minutes; another view gets `404`.

The 8 MiB is the most one answer holds, not a limit on the page.

### 3. Other websites

A page may use any website over `https` (and `wss`), and nothing over plain `http`. There is no list of websites to write or approve: what your page loads and contacts is your responsibility.

Opencord sends the content policy as a header on every response, never as a `<meta>` tag the page could change:

- scripts: your files and any `https` address, plus WebAssembly. Inline scripts, `eval` and blob workers are blocked;
- styles: your files, any `https` address and inline styles;
- images, media and fonts: your files, `data:`, `blob:` and any `https` address;
- `fetch` and WebSockets: your origin and any `https` or `wss` address;
- workers: your files only;
- frames: any `https` address (see below);
- `<object>`, `<form>` targets and `<base>`: blocked.

Besides the policy, Opencord turns WebRTC off, refuses new windows, downloads, camera, microphone, location and notification requests, and keeps the main frame on the plugin's origin. A redirect from `https` to `http` is not followed.

**Put other people's text in with `textContent`, never `innerHTML`.** Markup from another member can't run a script, but it can make every viewer's page contact a website of that member's choosing, which then sees their IP address, or draw a fake form or button in your screen.

**A script from another website is your code.** It runs with `window.opencord` and everything your page holds, and it can change after your plugin was reviewed. Packaging the libraries you use under `web/` is safer.

**Websites in a frame.** A page can put any `https` website in an `<iframe>` to show a map, a video player or another site's widget:

```html
<iframe src="https://www.google.com/maps?output=embed&q=Tehran"
        sandbox="allow-scripts allow-same-origin allow-popups"></iframe>
```

- The framed site runs its own code and isn't bound by your page's rules.
- It gets no `window.opencord`, can't send events to your server script, and can't take your page away: the page itself never leaves its origin. Leave `allow-top-navigation` out of `sandbox`, and talk to a framed site only with `postMessage`, checking `event.origin`.
- Many sites refuse to be framed (`X-Frame-Options` or `frame-ancestors`); use the address they give for embedding.
- A link in the frame that opens a new window goes through "Leave Opencord?", like your own links.
- A frame whose document you write yourself (`srcdoc`, `data:`, `blob:`) is not loaded, and neither is one of your own package files. Frames are for websites.

**The admin is told.** The install and update reviews, and the plugin's page in the server settings, say that a plugin with screens can run code from, and contact, any `https` website. A development push that gives a plugin its first screen waits for review.

**The viewer is asked once.** Before a plugin's channel or activity first opens on a device, Opencord asks "Open {Plugin}?" and says that while it is open the plugin can contact other websites and run code from them, and that those websites can see the viewer's IP address and receive what they do in it. If the viewer declines, the area says "{Plugin} opens after you agree to it", with **Review** to ask again, and nothing is loaded. User settings → Privacy → Plugins lists what the viewer agreed to; **Remove** forgets the agreement and closes the plugin's open pages.

These rules are about the page. The server script still reaches only the hosts in the manifest's `domains`, with the `internet` permission.

### 4. `window.opencord`

Opencord defines `window.opencord` before the page's own scripts run. It is frozen, and nothing needs importing. `opencord.d.ts`, written by `opencord-plugin init`, has its types.

| Call | What it does |
|---|---|
| `opencord.send(name, data?)` | Sends an event to the plugin's server script, which hears it with `ui.on(name, function(view, data) … end)`. `data` is anything JSON holds, up to 64 KB. |
| `opencord.on(name, fn)` | Listens for events the server script sends with `view:send(name, data)` or `ui.send_place`, `ui.send_role` and `ui.send_all`. Returns a function that stops listening. |
| `opencord.upload(file, name?)` | Uploads a `File` or `Blob` through Opencord's upload path (up to the server's upload limit, one at a time). The server script gets `file_uploaded`, and the promise gives `{ name, size }`. The plugin needs the `accept_uploads` permission. |
| `opencord.readClipboard()` | Right after a press in the page (within a second), Opencord asks the viewer, without showing what is on the clipboard. After **Allow**, the promise gives the text. It gives `null` when refused, without a press, when the clipboard holds no text, or while an earlier question still waits. |

**Lists in event data.** The server turns a table into JSON by its keys, so an empty one arrives as `{}`, not `[]`, and a page that loops over it fails. Where a list can be empty, say so: `rows` when it has items, else `json.decode("[]")`.

Messages between the page and the app pass as JSON and are accepted only from the page's main frame and its own origin. Uncaught errors and rejected promises go to the plugin's log as view errors (at most one per view every 10 seconds); admins and developers also see them in a strip under the page.

The page gets nothing about its viewer or where it is open from Opencord. The server script knows (`view_open` names the viewer and the place) and sends the page what it needs. The examples send a `hello` event with the viewer's id, name and roles.

### 5. The standard web platform

Everything else is the standard web platform. Where a browser would show its own interface, Opencord stands in:

| Standard feature | What happens |
|---|---|
| `alert`, `confirm`, `prompt` | Opencord's own dialog. A viewer can turn a plugin's dialogs off for it. |
| `element.requestFullscreen()` | The element fills the plugin's area. Right after a press (within a second), an activity's tile also moves to its large view. The element gets the class `opencord-fullscreen`, because the `:fullscreen` selector can't match. |
| `<input type="file">` | Opencord's file picker; the chosen file is streamed from disk to the page, never held whole by Opencord. |
| A link or `window.open` to `https://…` | After a press in the page, Opencord's "Leave Opencord?" dialog, then the system browser. It asks every time, also for domains the viewer trusts in messages. Without a recent press, or while an earlier link still waits, nothing. On Linux a link clicked in the page itself has already been requested from that website when the dialog shows. |
| `history.pushState`, `history.back()` | Normal. |
| `visibilitychange` | Fires when the area is hidden, the window is minimized, or the view is paused. |
| `data-opencord-theme` on `<html>` (`dark` or `light`) | The app's theme, updated live. `prefers-color-scheme` follows the system, not the app. |
| `--opencord-bg`, `--opencord-surface`, `--opencord-surface-raised`, `--opencord-text`, `--opencord-text-muted`, `--opencord-accent`, `--opencord-on-accent`, `--opencord-border`, `--opencord-danger`, `--opencord-success`, `--opencord-warning`, `--opencord-radius`, `--opencord-font` | The app's colors, radius and font, as CSS variables on `<html>`, updated live. |
| `navigator.clipboard.writeText` | Allowed right after a press, where the engine allows it. Reading goes only through `opencord.readClipboard()`. |
| `localStorage`, `sessionStorage`, IndexedDB | Kept per plugin and server by the private origin. |

**Storage** shows in User settings → Windows & behavior → Plugin storage, with its size and **Clear**, which closes that plugin's open pages first. It is also cleared when the plugin is uninstalled or the viewer leaves the server.

#### When a page comes back

In the desktop app, a channel's page isn't closed just because the viewer leaves the channel. Each app tab keeps the last plugin channel opened in it running. While the viewer reads a text channel or another tab, that page is hidden: it gets `visibilitychange`, its view stays open and it still receives your events. Coming back shows it as it was.

The page is closed when its tab opens another plugin channel, when its tab closes, or when the server's limit of 4 open views needs room (the hidden page seen longest ago goes first). Your script gets `view_close`. The app keeps a note of the page on the device, and loads the page from it next time, also after a restart:

| What comes back | Linux and macOS | Windows |
|---|---|---|
| The page's address | With its back and forward history | The address only, if it's one of your own pages |
| Scroll position | Also inside frames | The page's own only, not inside frames |
| Text typed into forms | Yes | No |
| Where a framed website had gone | Yes | No: the frame starts at its `src` |
| `sessionStorage` | Yes, up to 1 MB | Yes, up to 1 MB |

JavaScript memory doesn't come back: variables, what's drawn on a canvas, open connections. So:

- Keep what matters in `sessionStorage` or on your server. Write it as it changes, or on `visibilitychange`.
- The page that comes back has a new view: your script gets `view_open` again with a new `view.id`, and the page should ask it for fresh data.
- Nothing new to call: this is the standard web platform.

The page starts fresh instead when your plugin's web files changed, when the note is older than 30 days, when loading from it fails, after **Reload**, and after the plugin's storage is cleared. A note isn't kept if it is over 3 MB, and the app keeps at most 256 notes and 64 MB of them, dropping the oldest. A page that was still on screen when the app quit comes back from an older note, or fresh. On Windows the note is read by a script beside yours, so a page that replaces `JSON.stringify`, `Array.from` or `MessageChannel` can spoil its own note.

#### Linux: pages drawn inside Opencord (experimental)

A viewer on a Wayland session can turn on **Draw plugin pages inside Opencord (experimental)** in User settings → Windows & behavior → Plugin pages. It is off by default. Your page runs the same way, with the same rules, but its picture is drawn by Opencord, so menus and dialogs open over the live page. Your page isn't told which way it is drawn, so don't depend on any of these:

- **Dropped files.** A file dragged onto the page doesn't reach it. Offer `<input type="file">` too.
- **Input methods.** They aren't supported, so a viewer may be unable to type Chinese or Japanese, for example.
- **Drag and drop.** Dragging out of the page doesn't work, and neither does HTML drag and drop inside the page: a drag is called off as it starts (`dragend` follows `dragstart` at once, with dropEffect `none`). Use pointer events to move things, and call `preventDefault()` on `dragstart` so that no drag starts.
- **Touchpad.** Two fingers scroll the page. Your page gets `wheel` events with small whole-pixel deltas, not a mouse wheel's steps, and one event for each way of a diagonal move. Pinching does nothing.
- **Touch and pen** reach the page as mouse input: no touch events, no multi-touch, no pen pressure.
- **Clipboard** carries text only.
- **Developer tools** aren't available. To inspect a dev plugin's page, turn the switch off and save, close all the plugin's pages (also one a tab keeps) and open the page again, or restart the app.
- **Popups** (`<select>` lists, the context menu) stay inside the page's area.
- **Sharpness.** At 125% and 150% display scale the page may look soft.

### 6. WebAssembly and game engines

WebAssembly is allowed. Opencord's package zip already compresses the files, and the page is served with the content types above, so builds from game engines need these settings:

- **Unity WebGL:** set *Compression Format* to **Disabled** (files ending in `.br` or `.gz` are not allowed) and turn *Decompression Fallback* off. Name the loader files with the extensions above (`.js`, `.wasm`, `.data`).
- On iPhone, WebAssembly needs iOS 16 or later.
- Inline scripts and `eval` are blocked, so bundle scripts into files under `web/`.

### 7. Custom channel types, server side

The server script registers what the page is shown in:

```luau
ui.register_channel_type("tickets", { name = "Tickets", description = "…", icon = "assets/ticket.png" })  -- permission create_channel_types
ui.register_activity("paint", { name = "Paint together", description = "…", icon = "assets/paint.png" })   -- permission register_activities

ui.on("ticket.create", function(view, data) … end)          -- an event from a page
view:send("ticket.created", { ticket = ticket })            -- an event to one page
ui.views(place?)                                            -- the open views
ui.send_place(place, name, data)                            -- to every view of a channel or session
ui.send_role(role_id, name, data)                           -- to the open views of members with a role
ui.send_all(name, data)                                     -- to every open view
```

A `View` has `id`, `user` (with `roles`), `place` and `send`. `opencord.on("view_open", …)` and `opencord.on("view_close", …)` tell the script when a page opens and closes.

#### Uploads

When a page calls `opencord.upload(file)`, Opencord uploads it to the server. A file the viewer picks for the page stays on their device unless the page uploads it. The server script receives `file_uploaded` with `event.view` (`{ id, place, user }`) and `event.file` (`{ id, name, size, content_type }`). Handling uploads requires the `accept_uploads` permission. The script keeps the file with `files.put`:

```lua
opencord.on("file_uploaded", function(event)
    -- Requires 'accept_uploads' permission in manifest.lua
    local dest_path = "uploads/" .. event.file.name
    files.put(dest_path, event.file)
    log.info("Saved upload " .. event.file.name .. " to " .. dest_path)
end)
```

### 8. Dev mode and the phone

`opencord-plugin dev` pushes changed files as you save, and open pages reload within about a second. On a dev plugin, members who can manage plugins get developer tools (right-click the page, then inspect); a page that was already open at the first push gets them when it's opened again. Linux pages drawn inside Opencord have none (§5). The terminal's live log shows the page's uncaught errors and rejected promises.

The phone apps don't open web apps yet: a web plugin's screens show that the plugin needs an app update there, and the server script and everything else about the plugin work as usual.

---

## Activities

An activity is an interactive, collaborative application that members run together inside an active voice call (such as a shared whiteboard, a game, or collaborative notes).

### 1. Starting an Activity

Any member connected to a voice channel who holds the `START_ACTIVITIES` permission (member permission bit 33, enabled for `@everyone` by default, or configured via channel permission overwrites) can start an activity from the call bar's Activities button. Starting an activity launches a session in that call; all participants in the voice call see its tile on the call's stage and can open its interactive view. An opened activity's page fills its tile, with nothing of Opencord's drawn over or above it, so let the page fill whatever size and shape it is given: it is wide and large when shown large, and a short strip across the stage in the grid, where it takes no input. Up to 4 activity sessions can run simultaneously in one call.

### 2. Registering Activities

Server scripts register activities during initialization:

```luau
ui.register_activity(key: string, spec: ActivitySpec)
```

- `key`: 1 to 40 characters (`[a-z0-9_]`), unique per plugin.
- `spec: ActivitySpec = { name: string, description: string?, icon: string? }`:
  - `name`: 1 to 60 characters display name shown in the picker and on the stage tile.
  - `description`: optional short description (up to 200 characters) shown in the picker.
  - `icon`: optional path to an image under `assets/` (e.g. `assets/paint.png`).

Registering activities requires the `register_activities` permission in `manifest.lua`. Each plugin may register up to 20 activities.

### 3. Activity Lifecycle Events

Server scripts handle activity sessions by listening for lifecycle events:

```luau
opencord.on("activity_start", function(event: ActivityStartEvent)
    -- event.session: ActivitySession
    -- event.starter: User
    -- event.call: { channel_id: string, member_ids: { string } }
end)

opencord.on("activity_end", function(event: ActivityEndEvent)
    -- event.session: ActivitySession
    -- event.reason: "ended" | "plugin" | "call_empty" | "plugin_stopping" | "unavailable"
end)
```

- `ActivitySession`:
  - `id: string`: unique decimal session ID.
  - `activity: string`: the activity key.
  - `channel_id: string`: ID of the voice channel where the session runs.
  - `starter_id: string`: user ID of the member who started it.
  - `started_at_ms: number`: creation timestamp in milliseconds.
- `ActivityStartEvent`:
  - `session: ActivitySession`: the newly started session.
  - `starter: User`: user who initiated the activity (`id`, `name`, `bot`).
  - `call: { channel_id: string, member_ids: { string } }`: voice channel ID and sorted user IDs currently in the call.
- `ActivityEndEvent`:
  - `session: ActivitySession`: the session that ended.
  - `reason: string`: one of:
    - `"ended"`: ended by the session starter, a channel manager (`manage_channels`), or the only member with it open.
    - `"plugin"`: ended by the plugin via `activity.finish`.
    - `"call_empty"`: all members left the voice call.
    - `"plugin_stopping"`: the plugin was stopped, turned off, uninstalled, or failed to start.
    - `"unavailable"`: the plugin restarted or updated without registering this activity again, or the activity became unavailable.

### 4. Ending an Activity from Script

A plugin can end its own running activity session at any time:

```luau
activity.finish(session: ActivitySession | string) -> boolean
```

Requires the `register_activities` manifest permission. Takes an `ActivitySession` table or its string `id`. Returns `true` if the session was active and was ended, or `false` otherwise. The end is broadcast to callers and dispatches `activity_end` with reason `"plugin"`.

### 5. Activity View Places and Messaging

When a member clicks **Open** on an activity tile, a view opens with an activity place:

```luau
-- ViewPlace:
{
    kind = "activity",
    session_id = "<session_id>",
    channel_id = "<voice_channel_id>",
    activity = "<activity_key>",
}
```

Server scripts query and broadcast to activity views using `ViewPlaceSelector` (`{ session_id: string } | { channel_id: string } | ViewPlace`):
- `ui.views(place?: ViewPlaceSelector): { View }`: passing `{ session_id = session.id }` returns all open views for that session.
- `ui.send_place(place: ViewPlaceSelector, name: string, data: any): number`: passing `{ session_id = session.id }` broadcasts the event `name` with `data` payload to all members viewing that activity session.

On the desktop, **Open** shows the activity large on the call's stage. Back in the grid it is a live preview: it takes the stage's whole width, keeps running and drawing, and gets **no pointer or keyboard input**; a press on it makes it large again, and a right press offers **Close**. It has no fixed shape, so lay your page out for any width and height (a board of a fixed shape is centred in it by your own CSS or script).

### 6. Who Has an Activity Open

A page is told nothing about the call by Opencord: the server script knows who has an activity open and tells the page. `opencord.on("view_open", function(event) … end)` runs when a view of the session opens, and `opencord.on("view_close", …)` when one closes; `event.view` has the viewer (`user`) and the `place`. A script keeps the list of viewers per `session_id` and sends it to the session's views with `ui.send_place({ session_id = session_id }, "viewers", { viewers = list })`. The paint example does this, and also sends each new view a `hello` event with the viewer's own id, name and roles.

### 7. When a Session Ends

An activity session ends when:
1. The starter, a member with `manage_channels` in the voice channel, or the only member who has it open chooses **End activity** (`"ended"`).
2. The plugin server script calls `activity.finish(session)` (`"plugin"`).
3. The last participant disconnects from the voice channel (`"call_empty"`).
4. The plugin is stopped, turned off, uninstalled, or fails to start (`"plugin_stopping"`). A restart or update that registers the activity again keeps the session.
5. The plugin restarts or updates without registering the activity again (`"unavailable"`).

When ended, the activity's tile is removed from the stage, any open views receive a `closed` event with reason `"activity_ended"`, and `activity_end` fires on the server.

### 8. View Pausing and Resuming

An open activity page is paused (it gets `visibilitychange`, with `document.visibilityState` set to `"hidden"`) whenever its area is not visible to the user:
- The activity tile is collapsed into the stage's side strip because another tile is focused.
- The user navigates to another channel, server, or settings screen.
- The desktop window is minimized or hidden.

When the view returns to the screen, it is shown again (`visibilitychange` with `"visible"`). The page's memory, state, and timers are preserved across pauses.

### 9. Activity Limits

| Limit | Value | Description |
|---|---|---|
| Activities per plugin | 20 | Maximum activities registered per plugin (`ACTIVITIES_PER_PLUGIN`) |
| Activity sessions per call | 4 | Maximum active sessions in a single voice call (`ACTIVITY_SESSIONS_PER_CALL`) |
| Activity key | 1–40 chars | ASCII letters, numbers, and underscores (`[a-z0-9_]`) |
| Activity name | 1–60 chars | Display name in picker and stage tile |
| Activity description | Up to 200 chars | Optional description in picker |

### 10. Example: Shared Paint Activity

A complete shared whiteboard activity is located in `examples/plugins/paint/`:
- `examples/plugins/paint/manifest.lua`: requests the `register_activities` permission.
- `examples/plugins/paint/server/main.luau`: registers the `paint` activity with `ui.register_activity`, receives drawing strokes via `ui.on("stroke", ...)`, validates point coordinates (on the board or a margin around it) and color choices, stores up to 300 strokes per session in memory, sends canvas history to new viewers in batches of 30 strokes, and broadcasts strokes with `ui.send_place({ session_id = session.id }, ...)`.
- `examples/plugins/paint/web/`: a `<canvas>` that fills the page, centred on a board of 1600 × 1000 units and showing more around it in a page of another shape (zooming out when someone has drawn further out), with color and width buttons, a Clear button, mouse and touch drawing with pointer events, stroke thinning, and a "You and 2 others" line from the viewers the server script sends (`hello` and `viewers`).

---

## Runtime Limits and Quotas

| Resource | Limit |
|---|---|
| Unpacked zip files | Max 2,000 files, max 200 MB total |
| Single package file | Max 50 MB |
| Luau VM memory | 128 MB (server) |
| CPU execution budget | 100 ms per event handler (~100,000,000 instructions) |
| SQLite database | 1 GB per plugin |
| File storage | 5 GB per plugin |
| Web hook payload | Max 1 MB request body |
| HTTP request timeout | Max 10 s (`timeout` option) |
| CPU share | 25 % of one core, averaged over 10 seconds; past it, events wait in the queue. Plugin threads run at a lower priority. |
| Registered commands | Max 100 commands per plugin |
| Commands thinking at once | Max 100 per plugin |
| Active timers | Max 1,000 active timers per plugin |
| Log history | Kept up to 5,000 lines in memory and disk per plugin |
| Open views | Max 4 views open per session |
| View bandwidth | Max 512 KiB/s to view, max 128 KiB/s from view |
| View events rate | Max 60 to view / max 30 from view per second |
| External image fetch | Max 10 MiB, max 40 megapixels |
| File tokens | Good for 1 hour |
| Custom channel types | Max 20 channel types per plugin |
| Activities per plugin | Max 20 activities per plugin |
| Activity sessions per call | Max 4 activity sessions running in one call |
| Error reports | At most 1 per view per 10 seconds, max 2,000 characters |
| Web storage (`localStorage`, IndexedDB) | The web engine's own quota, per plugin and server |
| Upload from a page | The server's upload limit |

---

## Example Plugins

Three complete, real-world examples are included in the repository under `examples/plugins/`:

- **Welcome Bot** (`examples/plugins/welcome-bot/`): A server bot demonstrating slash commands, event handlers (member joins, message moderation), background statistics tracking with SQLite, and configuration options.
- **Maps** (`examples/plugins/maps/`): A custom channel type that shows Google Maps in a frame, with a search box.
- **Support Tickets** (`examples/plugins/tickets/`): A custom channel type with a web app, demonstrating custom channels (`ui.register_channel_type`), plain HTML for the ticket list, a `<dialog>` for new tickets, a file input with `opencord.upload`, a layout that follows the window's width, SQLite persistence for tickets and replies, and role-based permissions (`ui.send_role`).
- **Shared Paint** (`examples/plugins/paint/`): A collaborative whiteboard activity for voice calls demonstrating `ui.register_activity`, activity sessions, `ui.send_place` by session, a `<canvas>` web app with touch and mouse drawing synchronized across callers, and a live list of who has the board open from `view_open` and `view_close`.

---

## Protecting Your Work

Code executed on Opencord cannot be hidden from the machines running it: server scripts run on the server administrator's hardware, and web apps run on viewers' devices. Opencord does not support bytecode obfuscation or encryption.

To protect intellectual property and commercial offerings:
1. **License & Terms:** State your terms clearly in the `license` field. Administrators must read and accept this license when installing the plugin.
2. **License Keys & Secrets:** Use `kind = "secret"` in your manifest configuration. Secrets are stored securely and never broadcast to client apps.
3. **External Services:** Keep core business logic or proprietary algorithms on your own external backend service. Use the `internet` permission to query your service with authentication tokens supplied through secret configuration fields.
