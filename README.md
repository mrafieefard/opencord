# Opencord

![Opencord: Discord-style servers you run yourself](docs/images/banner.png)

Open-source, self-hostable voice, video and text chat. It pairs Discord-style UX (servers, channels, roles) with the TeamSpeak hosting model: anyone can run a server, the client connects to many servers at once, and your identity is a keypair on your device instead of a central account.

> **Status:** early development. Text chat, voice, video, screen sharing, music, end-to-end encrypted private messages and plugins/bots work. Releases are pre-releases on the beta and canary tracks ([docs/releasing.md](docs/releasing.md)).

## Screenshots

| | |
|---|---|
| ![A text channel with replies, mentions and reactions](docs/images/chat.png) | ![A voice channel with five people and a live screen share](docs/images/voice.png) |
| Text channels: replies, mentions, reactions, pins | Voice and video, with screen sharing |
| ![Watching a screen share](docs/images/voice-watch.png) | ![Files, pictures and voice messages in a channel](docs/images/chat-media.png) |
| Watching a screen share | Files, pictures and voice messages |
| ![An end-to-end encrypted private conversation](docs/images/private.png) | ![Appearance settings with the theme cards](docs/images/settings.png) |
| End-to-end encrypted private messages | Dark, light or the system's theme |

![The same channel in the light theme](docs/images/chat-light.png)

The screenshots are the app on its built-in demo data (`app/test/showcase`).

## Phones

Opencord for Android and iOS (`mobile/`) is a React Native app on the same Rust core as the desktop app: servers and channels, chat with pictures, files and voice messages, voice that keeps going with the screen off, the soundboard, and the music player with uploads. Releases carry `opencord-android.apk` and an unsigned `opencord-ios-unsigned.ipa`, which installs with a sideloading app such as AltStore. [docs/mobile.md](docs/mobile.md) is the guide, and says how to build and run it.

| | |
|---|---|
| <img src="docs/images/phone-servers.png" alt="The Servers tab on Android" width="300"> | <img src="docs/images/phone-chat-sidebar.png" alt="A server's channel list as a sidebar over a chat" width="300"> |
| The Servers tab | The channel list as a sidebar over a chat |

The phone screenshots are the app on its demo world (`EXPO_PUBLIC_FAKE_CORE=1`, `mobile/scripts/screens.sh`).

## Repository layout

| Path | Contents |
|---|---|
| `crates/opencord-server` | Server binary, and the `opencord-voice-node` binary for voice on other machines |
| `crates/opencord-voice` | Voice node: voice gateway and the SFU that forwards media, embedded in the server or run on its own |
| `crates/opencord-core` | Client core in Rust (networking, protocol, identity), used by the app through flutter_rust_bridge |
| `crates/opencord-media` | Client media engine: the voice transport, the audio engine and its voice processing, and global hotkeys |
| `crates/opencord-voicebot` | Headless voice client for tests and for checking a server's voice |
| `crates/opencord-plugins` | Plugin engine: Luau sandbox, resource limits, signing and packaging |
| `crates/opencord-plugin-cli` | The `opencord-plugin` CLI tool for developing, packing and testing plugins |
| `crates/opencord-proto` | Protobuf types generated from `proto/` |
| `crates/opencord-common` | Code shared by the server and the client core |
| `proto/` | Protocol definitions |
| `app/` | Flutter client for Linux, Windows, macOS, Android and iOS |
| `docs/` | Architecture, protocol, decision log and plans |

## Development setup (Arch Linux)

```bash
sudo pacman -S --needed rustup clang cmake ninja gtk3 pkgconf sqlite git openssl
rustup default stable
rustup component add clippy rustfmt
echo 'export PATH="$HOME/.cargo/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc
cargo install sqlx-cli --no-default-features --features sqlite,rustls
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
git clone https://github.com/flutter/flutter.git -b stable ~/.local/share/flutter
echo 'export PATH="$HOME/.local/share/flutter/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc
flutter config --enable-linux-desktop
flutter doctor
```

- The app build needs **rustup**, not only a Rust compiler: it compiles the Rust core through `rustup run`. If Arch's `rust` package is installed, pacman offers to replace it with `rustup`.
- The `flutter_rust_bridge_codegen` version must match the `flutter_rust_bridge` version in `Cargo.toml` and `app/pubspec.yaml`.
- On zsh or fish, add the two `PATH` lines to that shell's config instead of `~/.bashrc`.
- Android and iOS toolchains are not needed in Phase 1.

## Build and run

```bash
cargo build --workspace
cd app
flutter run -d linux
```

The first `flutter run` also compiles the Rust core, so it takes a while.

Two environment variables help while developing:

- `OPENCORD_MOCK=1` (or `--mock`) runs the app on built-in sample data
  instead of the Rust core, to work on the UI without a server.
- `OPENCORD_PROFILE=<name>` runs a separate copy with its own data,
  keychain entries and window, so two users can be tried on one machine:
  run a server, then `flutter run -d linux` in one terminal and
  `OPENCORD_PROFILE=friend flutter run -d linux` in another.

Only one Opencord runs at a time: launching it again brings the running
window forward and hands over any `opencord://` link it was given. On
Linux, an Opencord without a packaged desktop file writes its own to
`~/.local/share/applications/dev.opencord.opencord.desktop`, pointing at
wherever it runs from: Wayland desktops bind global keybinds only for an
app they find there. To let the browser open invite links too, run
`xdg-mime default dev.opencord.opencord.desktop x-scheme-handler/opencord`.

## Checks

CI runs these on pushes to `main` and `pre` and on pull requests.

```bash
cargo fmt --all
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cd app
flutter analyze
flutter test
flutter test integration_test -d linux
```

The acceptance checks run the app against a real server. Each starts its
own server on a free port, with its own data folders and profile, so it
leaves your server and data alone (on Linux the keychain item is shared;
see D23 in `docs/decisions.md`). They open the app window, so they need a
desktop session:

- `check_m5.sh`: a fresh install joins as owner, restarts, and is still connected.
- `check_m6.sh`: two identities chat; a new role and restriction arrive live.
- `check_v0.sh`: voice states without media. The owner joins voice and it shows live; the member joins, is moved, then disconnected.
- `check_v2.sh`: voice media with this machine's audio devices. The app joins voice and its connection comes up through the server's voice node; nothing is played.
- `check_v3.sh`: voice processing with this machine's microphone and CPU. The first run benchmarks noise suppression, voice connects with echo cancellation, noise suppression and gain control running, the level meter shows the microphone, and the system says whether hotkeys work outside the app; nothing is played.

```bash
app/tool/check_m5.sh
app/tool/check_m6.sh
app/tool/check_v0.sh
app/tool/check_v2.sh
app/tool/check_v3.sh
```

## Running a server

```bash
cargo run -p opencord-server
```

On first start the server creates `data/` (database, a self-signed TLS certificate and `voice-signing.key`, which signs voice tokens; keep both keys private), and logs the certificate fingerprint and a one-time **owner claim token**. Add the server in the app with that token to become its owner.

#### Settings and `opencord.toml`

The server's settings (its public host, voice, music and plugin limits, upload size, private-message retention and the log filter) are changed in the app, in the server's settings pages: Domains & network, Voice & video, Music, Upload settings, Private messages and Plugins. They are kept in the server's database. A setting has its value from, in this order: the server's environment (`OPENCORD_*`), then the value saved in the app, then the default. A setting the environment holds shows `Set by the server's environment (NAME).` in the app and can't be changed there.

`opencord.toml` is optional and the server never writes it. Without one the server starts on its defaults. It holds what has to be known before the database is open, and the voice nodes the server lists:

```toml
[server]
bind = "0.0.0.0:7710"
data_dir = "data"

[[voice.external_nodes]]
endpoint = "wss://voice1.example.com:7712"
secret_file = "voice1.secret"
```

The other startup keys are `server.secrets_file`, `[tls]`, `[network]`, `[acme]`, `[tunnel]`, `uploads.local_dir` and `music.allow_unsafe_sources`.

A server updated from before keeps its old file:

- The first start after the update imports the file's values for the settings that moved into the database, once. After that the file isn't read for those keys any more; a later start only logs the file's keys that differ from the app's values.
- A server installed fresh without a file also counts as imported on its first start, so a file added after that is never imported.
- Setting a key in the file after the import changes nothing. Change it in the app, or with `opencord-server setting`.

Every `OPENCORD_*` variable stays valid and overrides the app's value.

#### `opencord-server setting`

The same settings from the command line, for a server you can't reach with the app:

```bash
cargo run -p opencord-server -- setting list
cargo run -p opencord-server -- setting set voice.udp_port 7790
cargo run -p opencord-server -- setting reset voice.udp_port
```

`list` prints one line per setting: its key, its value and where the value comes from (`environment (NAME)`, `app` or `default`). `set` and `reset` print `Saved. It applies when the server starts again.`, check the value as the app does, and refuse a key that the environment of the shell you typed the command in holds. Before the server's first start they fail with `the server has not been started yet; run it once first`. `list` works before the first start.

The command can't see the running server's environment. For a key that has an `OPENCORD_*` variable, `set` and `reset` add the line `If the server's environment sets OPENCORD_PUBLIC_HOST, that still wins.` (with the key's own variable), and a variable set in the server's environment does win over what `setting` saves. With Docker, run the command in the container so it sees that environment: `docker compose exec opencord opencord-server setting list`. With systemd, change the settings in the app: the service runs as a dynamic user that owns its data, so a command typed in your own shell, or as root, is not run as the service does. The variables the unit sets (`OPENCORD_DATA_DIR` and `OPENCORD_PUBLIC_HOST`) are changed with `systemctl edit opencord-server`.

Other commands:

```bash
cargo run -p opencord-server -- fingerprint
cargo run -p opencord-server -- invite create --max-uses 10 --expires-in 86400
cargo run -p opencord-server -- reset-claim-token
```

`reset-claim-token` is for recovery: whoever uses the new token becomes the owner, even if the server already has one.

### Voice

Voice runs inside the server, on its local voice server. Media goes over UDP port 7711, so forward that port on your router as well as the server's TCP port. Clients send media to the host they connected to; change the voice address in Voice & video if that is not right for your network. The port and the address are there too.

The local voice server turns off and on in Voice & video at once, with no restart. If its port is taken, the server still starts, voice stays off, and the page says why. A new port applies when local voice next starts: at a restart, or by turning the switch off and on.

To check a server's voice, run two voicebots in the same channel. Each plays a tone and reports what it heard from the other, by user id:

```bash
cargo run -p opencord-voicebot -- --server "opencord://chat.example.com:7710/invite/CODE" --name Bot1 --tone 440 --seconds 10
cargo run -p opencord-voicebot -- --server "opencord://chat.example.com:7710/invite/CODE" --name Bot2 --tone 660 --seconds 10
```

Ports, hosting behind a home router and what to check when a call does not work are in `docs/voice.md`.

### Files and storage

Members attach files and voice messages; the server keeps each one encrypted with its own key, sealed by `secrets.key` in the data directory, and serves it only to members who can read the channel. Files stay on the server's disk (`[uploads] local_dir`) or go to an S3-compatible bucket the owner connects in the app. **Back up `secrets.key`:** without it no file can be read again. Limits, buckets, moving files and the key are in [docs/attachments.md](docs/attachments.md).

### Private messages

Friends and end-to-end encrypted private messages between server members, routed through a chosen shared server with offline delivery. How it works, the settings and how to test it by hand are in [docs/private-messages.md](docs/private-messages.md).

### Docker

`deploy/` has a Dockerfile, a compose file and a systemd unit. Each release publishes the server's image as `ghcr.io/mrafieefard/opencord-server` (`latest` for stable, `beta` and `canary` for those channels; docs/releasing.md), which the compose file runs. In `deploy/`:

```bash
echo OPENCORD_PUBLIC_HOST=chat.example.com > .env
docker compose up -d
docker compose logs | grep claim_token
```

The compose file passes `OPENCORD_PUBLIC_HOST`, and the image sets `OPENCORD_VOICE_UDP_PORT` and `OPENCORD_MUSIC_UDP_PORT`, so the app shows the public host, the voice port and the music port as set by the server's environment. Change them there.

### Voice on other machines

A voice node carries voice for the main server from another machine. The main server sends each voice channel to the node with the fewest people. When a node stops, its calls move to another node, and clients reconnect on their own.

On the node's machine, make a shared secret, and start the node once so it writes `opencord-voice-node.toml`:

```bash
cargo run -p opencord-server --bin opencord-voice-node -- generate-secret voice.secret
cargo run -p opencord-server --bin opencord-voice-node
```

In `opencord-voice-node.toml`, set `main_server` to the main server's `host:port`, and `main_fingerprint` to what `opencord-server fingerprint` prints there (leave it unset if the main server has a certificate from a public certificate authority). Set `endpoint` to the address clients reach the node at, for example `wss://voice1.example.com:7712`. Forward TCP port 7712 and UDP port 7711 to the node.

On the main server, copy `voice.secret` next to `opencord.toml` as `voice1.secret` (a name for each node) and list the node in the file, with the same endpoint:

```toml
[[voice.external_nodes]]
endpoint = "wss://voice1.example.com:7712"
secret_file = "voice1.secret"
```

Restart the main server. It logs `a voice node registered` when the node has connected. The server's own node takes calls too, unless you turn off **Local voice server** in Voice & video to use only external nodes. With it off and external nodes listed, the owner gets a notice with a **Turn on local voice** button if no node has been online for 30 seconds.

## Changing database queries

SQL queries are checked at compile time. Builds use the query data committed in `.sqlx/`, so no database is needed unless you change a query or a migration. Then create a development database and regenerate the data:

```bash
export DATABASE_URL="sqlite://$PWD/target/sqlx-dev.db"
sqlx database create
sqlx migrate run --source crates/opencord-server/migrations
cargo sqlx prepare --workspace -- --all-targets
```

## Changing the Rust API used by the app

Public functions in `crates/opencord-core/src/api/` are exposed to Dart. After changing them, regenerate the bindings and commit the result (`app/lib/src/rust/`, including the `*.freezed.dart` files, and `crates/opencord-core/src/frb_generated.rs`). The generator runs `build_runner` itself:

```bash
cd app
flutter_rust_bridge_codegen generate
```

## License

- The server and anything not listed below: [AGPL-3.0-or-later](LICENSE).
- The client app, client core, media engine, voicebot, plugin crates, shared crates and protocol definitions (`app/`, `crates/opencord-core`, `crates/opencord-media`, `crates/opencord-voicebot`, `crates/opencord-plugins`, `crates/opencord-plugin-cli`, `crates/opencord-common`, `crates/opencord-proto`, `proto/`): MPL-2.0, see the `LICENSE` file in each of those directories.

The reasoning is in [docs/decisions.md](docs/decisions.md).
