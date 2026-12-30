# Server Settings in the App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Settings that are only in `opencord.toml` today are changed in the app, a new server needs no file, and the owner can turn the server's own voice off and on during a call.

**Architecture:** One table (the registry) describes every moved setting: its key, limits, environment variable, who may change it, and whether it applies at once. Values are saved in `server_meta` under `hosting.`. At startup they are put together with the environment into the same `Config` the server uses today; `AppState` hands it out as a snapshot that a change replaces. One generic request pair carries all settings, and the app draws them with one reusable section. The embedded voice node becomes something that can start and stop while the server runs.

**Tech Stack:** Rust (`opencord-server`, `opencord-voice`, `opencord-core`), sqlx with SQLite, protobuf, `tracing-subscriber` filter reloading, flutter_rust_bridge, Flutter with Riverpod.

**Spec:** `docs/superpowers/specs/2026-12-30-voice-nodes-and-stages-design.md`, §5 (behaviour) and §13 (testing). Only feature 1 is built here.

## Global Constraints

- **Branch:** `feat/server-settings`, made from `origin/beta` once this plan is merged, or from `docs/voice-nodes-and-stages` before that. One **draft** pull request into `beta`, opened at CP1 and kept open to the end. No part is merged alone: after Task 3 the file is ignored, so owners need the app's pages too. The owner merges, with a merge commit.
- Every `cargo`, `flutter`, `dart` and `flutter_rust_bridge_codegen` command starts with `source .superpowers/sdd/media/env.sh &&`. Run `df -h /` before `.github/check.sh` (the disk is 95 % full). Never run `cargo clean`.
- **Implementer: Sonnet 5.5 in Claude Code.** `CLAUDE.md` loads by itself; `GEMINI.md` doesn't. Follow these sections of it as standing rules: "How to write code here", "Write docs from the code, not from memory", "Reports and the ledger". Don't edit it.
- **`ui-rework` changes the same app pages and isn't merged.** New widgets go in new files; existing pages get only the lines that place them. Take the next free D-number, protobuf field number and request number when you build, not from this plan.
- The phone apps don't change: nothing in `mobile/` or `crates/opencord-mobile/`.
- **Order of a setting:** environment, then the app's value, then the default.
- **The config file is never written, changed or deleted by the server.**
- **An app setting never stops the server from starting.** A bad saved value falls back to the default with a log line. Bad environment values still stop it, as today.
- Exact copy:
  - `Local voice server` / `Runs voice on this server. Turn it off to use only your other voice nodes.`
  - `Nobody can join a call until another voice node connects.`
  - `Set by the server's environment ({NAME}).`
  - `Restart needed`
- Design system only (`OcIcons`, `OcText`, `OcSpace`, `context.oc`, `lib/ui/widgets`). No Material icons, literal colours or side padding on loose rows.

## Decisions this plan makes

1. **Two settings already have a switch in the app:** private messages and music. That switch stays the only one, so `private_messages.enabled` and `music.enabled` are not in the registry. `false` in the file is imported into the existing switch. `false` in the environment locks it off; `true` in the environment only allows it, as today.
2. **`server.name` and `music.bridge_domain`** also keep their existing setting. The bridge domain is saved nowhere until someone saves the music settings, so the import must save it.
3. **`voice.max_egress_mbps` is not in the app.** No code uses it: it is read from the file and ignored, although `docs/voice.md` says it caps uploads. It keeps parsing, the server logs that it has no effect, and the guide is corrected.
4. **A voice or music port that is taken no longer stops the server.** It starts without that part, logs an error and shows the reason in the app. Otherwise a port chosen in the app could lock the owner out of the page that fixes it.
5. **Ports apply when local voice next starts:** at a restart, or by turning the switch off and on.
6. **`voice.external_nodes` stays in the file** until feature 4.
7. **The offline notice is a message with a button.** An owner who isn't connected then sees the same state on the Voice & video page.
8. **Plugin limits and the heartbeat need a restart.** The spec says limits apply at once. Plugin limits are handed to each plugin when it starts, and the heartbeat to each app when it connects, so changing them live would give some plugins and apps the old value. The app says "Restart needed" beside them.
9. **`voice.max_participants_per_channel` gets a limit of 500, the heartbeat 1000–300000 ms, sign-ins 1–100000 and the command time 10–3600 s.** These four have no limits today. A file value outside them becomes the nearest allowed one, and the log says so. Environment values aren't held to them.
10. **A server with `[music] enabled = false` in its file now opens the music port.** Its music switch is off after the import, and today a server whose switch is off has the port open too. A port that is taken shows no error while the switch is off. `OPENCORD_MUSIC_ENABLED=false` keeps the port closed, as today.

## Review Focus

1. **Off, then on, with a fixed port:** the old node must have let go of its UDP port. Tests that use port 0 can't see this. Task 6, `a_node_can_start_again_on_the_same_port`.
2. **A late event from the stopped node:** it must not end the call of someone who already moved. Task 7, `an_event_from_the_old_node_ends_nobodys_call`.
3. **A start with the voice port taken:** the server starts, the owner signs in and sees why, picks another port and tries again. Task 7, `a_taken_voice_port_does_not_stop_the_server`.
4. **Settings that aren't in the registry surviving the second start:** the bridge domain, music off, private messages off. Task 3, `the_second_start_keeps_what_the_first_imported`.
5. **Lavalink music across off and on:** both nodes are "the embedded one", so the player must notice that the bridge is new. Task 7, `music_plays_again_after_local_voice_restarts`.

## Working Rules

1. **Owners.** Score 4–5 belongs to Claude Opus, the planner; 1–3 to Sonnet 5.5. Sonnet stops and reports at an Opus task.
2. **Ledger:** `.superpowers/sdd/server-settings/ledger.md` (git-ignored). One entry per task: commit, test command, failing and passing output pasted, mutations, deviations or "none".
3. **Mutations.** Each test names the change that must make it fail. Make it, see the failure, undo it, paste the failing line.
4. **Test loop:** RED, implement, GREEN, `cargo fmt --all`, commit. Run single test files while working; the full checks run at checkpoints.
5. **Checkpoints** CP1–CP3: run `.github/check.sh server` (CP1, CP2) or `.github/check.sh` (CP3), push, wait for `gh pr checks` to finish, fix every failure, paste both in the ledger, then **stop**. Only the owner lifts the stop, by name.
6. **When stuck** (the same step fails three times, or the plan and the code disagree), write the question in the ledger and stop.
7. **Commits:** Conventional Commits. Never `git add -f`.

## Milestones

| Task | What | Score | Owner |
|---|---|---|---|
| **M1 Settings on the server** | | | |
| 1 | The registry | 2 | Sonnet |
| 2 | One config snapshot in `AppState` | 2 | Sonnet |
| 3 | File, environment and saved values; the import; no default file | 4 | Opus |
| 4 | Protocol and handlers | 3 | Sonnet |
| 5 | Changes that apply at once | 3 | Sonnet |
| CP1 | | | |
| **M2 Local voice** | | | |
| 6 | A voice node and a music bridge that really stop | 5 | Opus |
| 7 | The local voice switch | 5 | Opus |
| 8 | `opencord-server setting` | 2 | Sonnet |
| CP2 | | | |
| **M3 The app** | | | |
| 9 | Core, repository, mock and provider | 3 | Sonnet |
| 10 | The sections and pages | 3 | Sonnet |
| 11 | The offline notice | 3 | Sonnet |
| 12 | Guides, decisions entry, review scenes | 2 | Sonnet |
| 13 | Updating, going back and a live call | 4 | Opus |
| CP3 | | | |

## File Map

- `crates/opencord-server/src/hosting/mod.rs`: `Hosting`, resolving and saving.
- `crates/opencord-server/src/hosting/registry.rs`: the table.
- `crates/opencord-server/src/hosting/import.rs`: the one-time import.
- `crates/opencord-server/src/hosting/local_voice.rs`: starting and stopping the node with its bridge.
- `crates/opencord-server/src/hosting/offline.rs`: the offline notice.
- `crates/opencord-server/src/handlers/hosting.rs`: the two requests.
- `crates/opencord-server/src/config.rs`: reads the file into `Sources`; loses `DEFAULT_CONFIG_TOML` and its range checks for moved keys.
- `proto/opencord/v1/hosting.proto`: new messages.
- `crates/opencord-core/src/hosting.rs`, `api/client.rs`, `api/types.rs`, `convert.rs`.
- `app/lib/core/model/hosting.dart`, `core/providers/hosting_state.dart`.
- `app/lib/features/settings/server/hosting/`: `hosting_section.dart`, `hosting_rows.dart` (labels and copy), `local_voice_section.dart`.
- Tests: `crates/opencord-server/tests/hosting.rs`, `app/test/widget/settings/hosting_settings_test.dart`.

---

## M1 Settings on the server

### Task 1: The registry (score 2, Sonnet)

**Files:**
- Create: `crates/opencord-server/src/hosting/mod.rs`, `hosting/registry.rs`
- Modify: `crates/opencord-server/src/lib.rs`

**Interfaces:**
- Produces:

```rust
pub enum Kind {
    Bool,
    Int { min: u64, max: u64 },
    /// Empty text means "not set".
    OptionalInt { min: u64, max: u64 },
    Text { check: fn(&str) -> Result<(), String> },
}
pub enum Who { Owner, ManageServer }
pub enum Apply { AtOnce, Restart }
pub struct SettingDef {
    pub key: &'static str,
    /// For error messages: "The voice port must be between 1 and 65535".
    pub label: &'static str,
    pub env: Option<&'static str>,
    pub kind: Kind,
    pub who: Who,
    pub apply: Apply,
    get: fn(&Config) -> String,
    set: fn(&mut Config, &str) -> Result<(), String>,
}
impl SettingDef {
    pub fn get(&self, config: &Config) -> String;
    /// Checks the kind and limits, then sets it.
    pub fn set(&self, config: &mut Config, value: &str) -> Result<(), String>;
}
pub static SETTINGS: &[SettingDef];
pub fn find(key: &str) -> Option<&'static SettingDef>;
/// Keys in the file that have a home elsewhere or no effect.
pub const HANDLED_ELSEWHERE: &[&str]; // server.name, music.enabled, music.bridge_domain, private_messages.enabled
pub const RETIRED: &[&str];           // voice.max_egress_mbps
```

The table (E = has the environment variable it has today):

| Key | Kind | Who | Applies | Env |
|---|---|---|---|---|
| `server.public_host` | text: a host name or IP, no scheme, port, path or space, 1–253 characters | Owner | at once | `OPENCORD_PUBLIC_HOST` |
| `server.public_port` | optional 1–65535 | Owner | at once | `OPENCORD_PUBLIC_PORT` |
| `gateway.heartbeat_interval_ms` | 1000–300000 | Manage server | restart | `OPENCORD_HEARTBEAT_INTERVAL_MS` |
| `gateway.identify_per_minute` | 1–100000 | Manage server | at once | `OPENCORD_IDENTIFY_PER_MINUTE` |
| `log.filter` | text: `EnvFilter::try_new` accepts it, not empty | Manage server | at once | `OPENCORD_LOG` |
| `voice.enabled` | bool | Manage server | restart | `OPENCORD_VOICE_ENABLED` |
| `voice.local` | bool; `voice.mode` is `Embedded` when true, else `External` | Owner | at once | none |
| `voice.udp_port` | 1–65535 | Owner | restart | `OPENCORD_VOICE_UDP_PORT` |
| `voice.public_address` | text: `auto` or as `public_host`; empty becomes `auto` | Owner | at once | `OPENCORD_VOICE_PUBLIC_ADDRESS` |
| `voice.max_participants_per_channel` | 1–500 | Manage server | at once | none |
| `music.audio_udp_port` | 1–65535 | Owner | restart | `OPENCORD_MUSIC_UDP_PORT` |
| `uploads.max_file_mb` | `upload::MAX_FILE_MB_RANGE` | Manage server | at once | `OPENCORD_UPLOADS_MAX_FILE_MB` |
| `private_messages.undelivered_days` | 1–365 | Manage server | at once | `OPENCORD_PRIVATE_UNDELIVERED_DAYS` |
| `private_messages.max_pending_per_device` | 100–100000 | Manage server | at once | `OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE` |
| `private_messages.device_expiry_days` | 7–365 | Manage server | at once | `OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS` |
| `plugins.enabled` | bool | Manage server | restart | `OPENCORD_PLUGINS_ENABLED` |
| `plugins.max_plugins` | 1–200 | Manage server | restart | none |
| `plugins.max_package_mb` | 1–500 | Manage server | restart | none |
| `plugins.memory_mb` | 16–1024 | Manage server | restart | none |
| `plugins.handler_ms` | 10–5000 | Manage server | restart | none |
| `plugins.database_mb` | 16–10240 | Manage server | restart | none |
| `plugins.files_mb` | 16–102400 | Manage server | restart | none |
| `plugins.thinking_secs` | 10–3600 | Manage server | restart | none |

- [ ] **Step 1: Write the failing tests** in `registry.rs`:
  - `every_setting_reads_back_what_it_set`: for each setting, set a valid value that isn't the default, then `get` returns it. Mutation: point one `set` at another field.
  - `values_outside_the_limits_are_refused`: `voice.udp_port` `"0"` and `"65536"`, `plugins.memory_mb` `"15"` and `"1025"`, `server.public_host` `"https://a.example"`, `"a b"`, `"a.example:80"` and `""`, `log.filter` `"a=b=c"`, each with an error that starts with the label. Mutation: drop the range check.
  - `every_moved_field_is_accounted_for`: destructures `ServerSection`, `GatewaySection`, `LogSection`, `VoiceSection`, `MusicSection`, `UploadsSection`, `PrivateMessagesSection` and `PluginsSection` **without `..`**, and asserts each field's key is in `SETTINGS`, `HANDLED_ELSEWHERE`, `RETIRED` or a list of startup keys in the test. A new config field then doesn't compile until someone decides where it goes. Mutation: remove `plugins.files_mb` from the table.
- [ ] **Step 2: Run** `cargo test -p opencord-server --lib hosting::registry`. Expected: doesn't compile, `SETTINGS` is missing.
- [ ] **Step 3: Implement** the table and `SettingDef`.
- [ ] **Step 4: Run it again.** Expected: 3 passed.
- [ ] **Step 5: Commit** `feat(server): describe the settings that move to the app`.

### Task 2: One config snapshot in `AppState` (score 2, Sonnet)

**Files:**
- Modify: `crates/opencord-server/src/state.rs` and every file that reads `state.config` (about 56 places)

**Interfaces:**
- Produces: `AppState::config(&self) -> Arc<Config>` and `AppState::set_config(&self, config: Config)`. The field becomes private (`RwLock<Arc<Config>>`), so the compiler finds every reader. Nobody keeps the snapshot across an `.await` that can take long: read it again.

- [ ] **Step 1: Write the failing test** `a_changed_config_is_seen_by_the_next_reader` in `state.rs`: read, `set_config` with `max_participants_per_channel = 3`, and `voice::config(&state).max_participants_per_channel == 3`. Mutation: `set_config` does nothing.
- [ ] **Step 2: Run it.** Expected: doesn't compile.
- [ ] **Step 3: Implement**, and change the readers.
- [ ] **Step 4:** Run `cargo test -p opencord-server`. Expected: everything that passed before passes. `git grep -nE "state\.config\b[^(]" -- crates/opencord-server` must print nothing.
- [ ] **Step 5: Commit** `refactor(server): hand out the config as a snapshot`.

### Task 3: File, environment, saved values and the import (score 4, Opus)

**Files:**
- Create: `crates/opencord-server/src/hosting/import.rs`, `crates/opencord-server/tests/hosting.rs`, `crates/opencord-server/tests/fixtures/opencord-before-app-settings.toml` (today's `DEFAULT_CONFIG_TOML`, copied byte for byte)
- Modify: `config.rs`, `hosting/mod.rs`, `server.rs`, `main.rs`, `cli.rs`, `testing/server.rs`

**Interfaces:**
- Produces:

```rust
/// What the file and the environment say, before the database is open.
pub struct Sources {
    /// Startup keys from the file, and every environment variable applied.
    /// Moved keys the environment doesn't hold have their default.
    pub base: Config,
    /// Setting key -> the environment variable that holds it.
    pub held: BTreeMap<&'static str, &'static str>,
    /// Moved, handled-elsewhere and retired keys as the file has them.
    pub file: BTreeMap<String, toml::Value>,
    pub file_found: bool,
}
impl Sources { pub fn read(path: &Path, env: impl Fn(&str) -> Option<String>) -> Result<Self, ConfigError>; }

pub struct Hosting { /* base, held, saved: RwLock<BTreeMap<&'static str, String>>, change: tokio::sync::Mutex<()> */ }
impl Hosting {
    /// The environment, then the saved value, then the base.
    pub fn resolved(&self) -> Config;
    pub fn held_by(&self, key: &str) -> Option<&'static str>;
    pub fn default_of(&self, def: &SettingDef) -> String;
}
/// For commands that run without the server: also before the first start,
/// without creating a database.
pub async fn resolve_offline(sources: Sources) -> anyhow::Result<Config>;

// In server.rs:
/// Base = config, nothing held, no import.
pub async fn start(config: Config) -> anyhow::Result<ServerHandle>;
/// What `main` uses.
pub async fn start_from(sources: Sources) -> anyhow::Result<ServerHandle>;
```

**Rules for this task:**
- Saved keys are `hosting.<key>` in `server_meta`; the marker is `hosting.imported`. (`voice.` is taken by the voice settings.)
- `Sources::read` parses the file as a `toml::Table`, takes the moved keys out, then parses what is left into `Config`. So unknown keys still stop the server, and a wrong value in a moved key doesn't.
- `start(config)` applies saved values over `config` but never imports. `TestServer` depends on this: `restart(|config| …)` must keep winning over what the first start had.
- **The import runs right after `bootstrap::initialize` and before `tls::load_or_generate`:** the first certificate is made for `public_host`. It is one transaction with the marker.
- It takes the **file's** values, not the environment's, and skips values equal to the default and keys already saved. A number outside its limits is imported as the nearest allowed value and logged. Port 0 (any free port, for tests) and values of the wrong type are skipped and logged.
- The name a new server starts with is the environment's, then the file's `server.name`, then the default. `Sources.file` holds it, so `bootstrap::initialize` can't take it from `base` alone.
- **Environment values keep exactly today's checks,** including the limits that exist today for uploads, private messages and plugins. Limits that are new in the registry don't apply to them, and port 0 stays allowed.
- `resolve_offline` without the marker (updated, but not started yet) uses the file's values as the import would, without saving them.
- `voice.mode = "external"` imports as `voice.local = false`.
- `private_messages.enabled = false` is saved into `OwnerSettings.enabled`, `music.enabled = false` into `MusicSettings.enabled`, even over a saved `true`. `music.bridge_domain` is saved into `MusicSettings` only when none were saved yet.
- After resolving, `config.private_messages.enabled` and `config.music.enabled` are the environment's value, or `true`.
- On later starts one log line names the file's keys whose values differ from the ones in use, and says the app's are used. A non-zero `max_egress_mbps` logs that it has no effect.

- [ ] **Step 1: Write the failing tests** in `tests/hosting.rs` (they call `Sources::read` with a map as the environment, and `start_from`):
  - `a_new_server_needs_no_file`: starts from a path that doesn't exist; afterwards the file still doesn't exist. Mutation: write a default file.
  - `the_old_default_file_still_loads_and_imports_nothing`: with the fixture, only the marker is saved. Mutation: remove `max_egress_mbps` from `RETIRED`.
  - `a_changed_file_is_imported_once`: `udp_port = 7800`, `mode = "external"`, `max_file_mb = 10` are used on the first start; the file then says `max_file_mb = 20` and the second start still uses 10. Mutation: import without looking at the marker.
  - `the_second_start_keeps_what_the_first_imported`: a file with `bridge_domain = "music.example"`, `[music] enabled = false` and `[private_messages] enabled = false`; after two starts the bridge domain is `music.example` and both switches are off, and turning private messages on in the app survives a third start. Mutation: don't save the music settings.
  - `the_environment_wins_and_the_files_value_waits`: file 10, environment 20: 20 is used and held; started without the variable, 10 is used. Mutation: import the resolved value.
  - `private_messages_allowed_by_the_environment_stay_off_when_the_owner_turned_them_off`. Mutation: treat environment `true` as a held value.
  - `a_new_servers_name_comes_from_the_file`. Mutation: seed from `base`.
  - `the_first_certificate_names_the_files_public_host`. Mutation: import after the certificate is made.
  - `a_file_value_over_a_new_limit_becomes_the_limit`: 1000 people per channel become 500, not 99. Mutation: skip invalid numbers.
  - `an_environment_value_is_checked_as_before`: heartbeat 500 and voice port 0 still start. Mutation: check it with the registry.
  - `a_bad_moved_value_in_the_file_does_not_stop_the_server` (`udp_port = "x"`), and `an_unknown_key_in_the_file_still_does`. Mutation: parse the whole file into `Config` first.
  - `a_bad_saved_value_falls_back_to_the_default`: writes `hosting.voice.udp_port = "x"` into the database, then starts. Mutation: return the error.
- [ ] **Step 2: Run** `cargo test -p opencord-server --test hosting`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** Move the tests in `config.rs` that covered the default file and the ranges to the new functions; delete `DEFAULT_CONFIG_TOML`, `Loaded.created` for the server, and the moved range checks. The voice node program keeps its own file as it is.
- [ ] **Step 4:** `fingerprint` and `create_invite` take the config from `resolve_offline`. Add `the_fingerprint_command_works_before_the_first_start`, which also asserts no database file was made. Mutation: open the database without checking that it exists. Add `an_invite_made_before_the_first_start_after_an_update_names_the_files_host`. Mutation: ignore the file in `resolve_offline`.
- [ ] **Step 5: Run** `cargo test -p opencord-server`. Expected: all pass.
- [ ] **Step 6: Commit** `feat(server): keep the server's settings in its database`.

### Task 4: Protocol and handlers (score 3, Sonnet)

**Files:**
- Create: `proto/opencord/v1/hosting.proto`, `crates/opencord-server/src/handlers/hosting.rs`
- Modify: `requests.proto` (two requests, one result), `gateway.proto` (`Ready`), `handlers/mod.rs`, `gateway/identify.rs`, `hosting/mod.rs`
- Test: `crates/opencord-server/tests/hosting.rs`

**Interfaces:**
- Produces:

```proto
message FetchHostingSettings {}
message HostingChange {
  string key = 1;
  // Missing: back to the default.
  optional string value = 2;
}
message UpdateHostingSettings { repeated HostingChange changes = 1; }

enum HostingKind { HOSTING_KIND_UNSPECIFIED = 0; HOSTING_KIND_BOOL = 1; HOSTING_KIND_INT = 2; HOSTING_KIND_OPTIONAL_INT = 3; HOSTING_KIND_TEXT = 4; }
message HostingSetting {
  string key = 1;
  string value = 2;          // what is saved, or held
  string default_value = 3;
  // The environment variable that holds it; empty when it can be changed.
  string locked_by = 4;
  bool restart_needed = 5;   // saved, but the running server uses another value
  HostingKind kind = 6;
  uint64 min = 7;
  uint64 max = 8;
}
message LocalVoice {
  bool running = 1;
  string problem = 2;        // why voice didn't start
  string music_problem = 3;  // why the music bridge didn't start
  uint32 other_nodes_online = 4;
}
message HostingSettings {
  // Only the settings this member may change, in the registry's order.
  repeated HostingSetting settings = 1;
  LocalVoice local_voice = 2;
}
```

  `Ready` gains `bool hosting_settings`, always true: older servers leave it false, and the app then shows none of this.
- `Hosting::update(state, user_id, changes) -> Result<(), ApiError>` and `hosting::to_proto(state, user_id) -> proto::HostingSettings`.

**Rules for this task:**
- All changes are checked first (known key, permission, not held, valid, no key twice), then saved in one transaction. One bad change refuses the whole request.
- `hosting.change` is held for the whole update. **Never hold `state.write_lock()` here:** Task 7 calls `place_unassigned`, which takes it.
- At-once settings go into the running config with `state.set_config`. Restart settings keep their running value; `restart_needed` is "resolved differs from running".
- Until Task 7, `voice.local` behaves as a restart setting: changing the running config's `voice.mode` without stopping the node would leave the two disagreeing.
- A change is logged with the user and the keys.
- Fetching needs Manage server or ownership. Errors: `only the server's owner can change {label}`, `{label} is set by the server's environment ({NAME})`, `there is no setting called {key}`.

- [ ] **Step 1: Write the failing tests:**
  - `a_change_is_saved_used_and_survives_a_restart` (`voice.max_participants_per_channel` = 1: the second person can't join; also after `restart`). Mutation: skip `set_config`.
  - `one_refused_change_saves_nothing`: a member with Manage server sends `uploads.max_file_mb` and `voice.udp_port` together; forbidden, and the upload limit is unchanged. Mutation: check and save one at a time.
  - `members_see_only_the_settings_they_may_change`: a member with Manage server gets no `server.public_host`; one without it is refused. Mutation: drop the filter.
  - `a_held_setting_is_locked_and_refuses_changes`. Mutation: leave out the held check.
  - `a_restart_setting_says_so_until_the_restart` (`plugins.max_plugins`; setting it back clears `restart_needed`). Mutation: compare with the default.
  - `resetting_returns_to_the_default`. Mutation: save an empty value.
- [ ] **Step 2: Run** `cargo test -p opencord-server --test hosting`. Expected: doesn't compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it again.** Expected: all pass.
- [ ] **Step 5: Commit** `feat(server): change the server's settings from the app`.

### Task 5: Changes that apply at once (score 3, Sonnet)

**Files:**
- Modify: `rate_limit.rs`, `attachments/mod.rs`, `cli.rs`, `main.rs`, `domains/mod.rs`, `hosting/mod.rs`
- Test: `crates/opencord-server/tests/hosting.rs`

**Interfaces:**
- Consumes: `Hosting::update`.
- Produces: `RateLimits::set_identify_per_minute(&self, u32)`; `Attachments::max_file_bytes()` reads a value that `set_max_file_bytes(&self, u64)` changes; `cli::init_tracing(filter: &str) -> LogControl` with `LogControl::set(&self, filter: &str) -> anyhow::Result<()>` (`fmt().with_env_filter(..).with_filter_reloading()` and its `reload_handle()`), passed to the server as an `Option`.
- These copies of settings are made when the server starts, so each needs its own setter. Everything else reads `state.config()` already.

**Rules for this task:**
- A changed `uploads.max_file_mb` sends `UploadSettingsUpdate` to everyone, as `handlers/uploads.rs` does: apps check the limit themselves.
- `main` starts logging with `OPENCORD_LOG` or `info`, and sets the saved filter once the database is open. `RUST_LOG`-style mistakes in a saved filter never stop the server.
- Changing `server.public_host` keeps the previous name valid for signing in until the server restarts (`bindable_names` also gets it): people behind a proxy or tunnel are bound to the name they used.

- [ ] **Step 1: Write the failing tests:**
  - `a_new_upload_limit_reaches_everyone_and_is_enforced`: a second member gets the event with the new `max_file_bytes`, and a larger upload is refused. Mutation: skip the event.
  - `the_sign_in_limit_changes_at_once`. Mutation: change only the config.
  - `the_log_filter_changes_at_once` (unit test in `cli.rs`, with a subscriber that isn't global and a writer that collects lines): a debug line is missing, then appears after `set("debug")`. Mutation: `set` does nothing.
  - `the_old_public_host_still_signs_in_until_a_restart`. Mutation: replace the name.
- [ ] **Step 2: Run them.** Expected: they fail on the old values.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them again.** Expected: all pass.
- [ ] **Step 5: Commit** `feat(server): apply limits, addresses and logging without a restart`.

**CP1:** Working Rule 5. Open the draft pull request. Its description says that it isn't to be merged before CP3.

---

## M2 Local voice

### Task 6: A node and a bridge that really stop (score 5, Opus)

**Files:**
- Modify: `crates/opencord-voice/src/node/mod.rs`, `node/runtime.rs`, `bridge/mod.rs`, `bridge/udp.rs`, `crates/opencord-server/src/voice/nodes.rs`, `state.rs`, and readers of `embedded()` and `music_bridge`

**Interfaces:**
- Produces:

```rust
impl VoiceNode {
    /// Ends every session and returns once both UDP sockets are closed.
    pub async fn stop(&self);
    /// For connections made from now on.
    pub fn set_public_address(&self, address: Option<String>);
}
impl MusicBridge { pub async fn stop(&self); }

pub struct Embedded { pub node: VoiceNode, pub bridge: Option<MusicBridge>, pub generation: u64 }
impl VoiceNodes {
    pub fn embedded(&self) -> Option<VoiceNode>;                 // a clone
    pub fn music_bridge(&self) -> Option<MusicBridge>;           // replaces AppState::music_bridge
    pub fn embedded_generation(&self) -> Option<u64>;
    pub fn install_embedded(&self, node: VoiceNode, bridge: Option<MusicBridge>) -> u64;
    /// Takes the node and its channels out in one step.
    pub fn remove_embedded(&self) -> Option<(Embedded, Vec<i64>)>;
    pub fn external_online(&self) -> u32;
}
```

**Rules for this task:**
- `commands.closed()` isn't enough for `stop`: the receiver is dropped before the runtime that owns the sockets. Drop the sockets first, then signal.
- The embedded node moves inside the existing mutex, so that a channel can't be assigned to a node being removed.

- [ ] **Step 1: Write the failing tests:**
  - `a_node_can_start_again_on_the_same_port` in `opencord-voice`: start on port 0, note the port, then 20 times: `stop().await` and start on that port, without waiting or retrying. The same for the bridge. Mutation: signal before dropping the sockets.
  - `removing_the_embedded_node_frees_its_channels` in `nodes.rs`: two channels on it, one on node A; after removal exactly the two are returned and the next assignment goes to A. Mutation: leave the assignments.
  - `each_embedded_node_has_its_own_generation`. Mutation: a constant.
- [ ] **Step 2: Run** `cargo test -p opencord-voice` and `cargo test -p opencord-server --lib voice::nodes`. Expected: don't compile.
- [ ] **Step 3: Implement.** `ServerHandle::shutdown` uses `stop().await` for both.
- [ ] **Step 4: Run both and** `cargo test -p opencord-server`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(voice): let a voice node stop and start again`.

### Task 7: The local voice switch (score 5, Opus)

**Files:**
- Create: `crates/opencord-server/src/hosting/local_voice.rs`
- Modify: `server.rs`, `music/mod.rs`, `music/player.rs`, `voice/mod.rs`, `hosting/mod.rs`
- Test: `crates/opencord-server/tests/hosting.rs`, `tests/music_bridge.rs`

**Interfaces:**
- Consumes: Task 6's `VoiceNodes`, Task 4's `Hosting::update`.
- Produces: `local_voice::start(state: &Arc<AppState>) -> Result<(), String>` (the error is what the owner reads), `local_voice::stop(state: &Arc<AppState>)`, `local_voice::status(state) -> proto::LocalVoice`, and `voice::on_node_event(state, generation: Option<u64>, event)` where `None` is an external node.

**Rules for this task:**
- **Start** takes the config as it will be **after** the request: the save bar sends a new port and the switch together. It puts the ports in the running config, so a new port needs only off and on. Start the node, then the bridge, install both, start the tasks that carry node events, music frames, bridge events and public address changes, call `set_listening`, `music::announce_settings`, then `place_unassigned`. The server's own startup uses the same function.
- A bridge that can't start leaves voice running and music without this server's bridge; its reason goes into `music_problem`, which is empty while music is off in its settings.
- **Stop:** under `write_lock`, `remove_embedded`; release it; `stop().await` both; `set_listening`; `announce_settings`; `place_unassigned`.
- Each start has its own `CancellationToken`, and `stop` cancels it. The task that follows public address changes doesn't end by itself: it waits on the network and holds a clone of the bridge, which keeps the frame channel open too.
- **Turning on** starts first and saves after: if it can't start, the request is refused with the reason and nothing is saved. If saving fails, the node is stopped again. **Turning off** saves first.
- `voice.local = true` sent while it is saved as on but not running tries again. While the running server has `voice.enabled = false`, the switch is only saved.
- `on_node_event` checks the generation **after** taking `write_lock`, next to the removal.
- `music::supported` becomes: music allowed by the environment, and either this server's bridge is there or `external_nodes` isn't empty.
- `bridge_moved` also returns true when the player was given the embedded bridge and its generation has changed.
- Reasons: `UDP port {port} is already in use on the server.`, `The server isn't allowed to use UDP port {port}.`, otherwise `Voice couldn't start on UDP port {port}: {error}`.

- [ ] **Step 1: Write the failing tests:**
  - `turning_local_voice_off_moves_the_call_to_another_node`: with fake node A registered, a member in a call gets a `VoiceServerUpdate` for A, keeps the voice state, and A gets the member's command. Mutation: skip `place_unassigned`.
  - `turning_it_off_without_another_node_keeps_people_waiting_and_on_brings_them_back`. Mutation: remove voice states on stop.
  - `it_turns_on_without_a_restart_on_a_server_started_with_it_off`: also asserts `/info` shows the UDP port and `music_settings.supported` became true. Mutation: skip `set_listening`.
  - `a_taken_port_keeps_the_switch_off_and_says_why`: the test holds the port; the request fails with the reason and the saved value stays `false`. Mutation: save before starting.
  - `a_taken_voice_port_does_not_stop_the_server`: starts with the port held; the owner signs in, reads `problem`, sends another `voice.udp_port` and `voice.local = true` **in one request**, and `running` is true. Mutations: return the error from startup; start with the saved port.
  - `a_stopped_node_leaves_no_task_behind`: after `stop`, a public address change reaches no bridge, and the old bridge's frame receiver has ended. Mutation: don't cancel the token.
  - `a_taken_music_port_leaves_voice_running`, with a `music_problem` only while music is on. Mutation: fail the start on a bridge error.
  - `an_event_from_the_old_node_ends_nobodys_call`: calls `on_node_event` with the old generation and a `Disconnected` for the member's current channel and session. Mutation: ignore the generation.
  - `ten_quick_switches_end_as_the_last_one` on a fixed port, with a member in a call. Mutation: don't hold `hosting.change`.
  - `music_plays_again_after_local_voice_restarts` in `music_bridge.rs`: with the fake Lavalink, off and on gives the player a new voice state for the new bridge. Mutation: compare only the `NodeId`.
- [ ] **Step 2: Run** `cargo test -p opencord-server --test hosting --test music_bridge`. Expected: the new tests fail.
- [ ] **Step 3: Implement.** A changed `voice.public_address` also calls `VoiceNode::set_public_address` (`auto` is `None`) and sets the bridge's address. One function decides the bridge's address at startup, on a detected change and on this change, in today's order: the detected IPv4, then `voice.public_address` when it is an IP. Test `the_music_address_is_the_same_live_and_after_a_restart`, also for going back to `auto`. Mutation: let the setting win over the detected address.
- [ ] **Step 4: Run** `cargo test -p opencord-server`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(server): turn the local voice server off and on`.

### Task 8: `opencord-server setting` (score 2, Sonnet)

**Files:**
- Modify: `crates/opencord-server/src/cli.rs`, `main.rs`

**Interfaces:**
- Consumes: `SETTINGS`, `Sources`, the import from Task 3.
- Produces: `Command::Setting { action: SettingCommand }` with `List`, `Set { key, value }`, `Reset { key }`.

`list` prints one line per setting: key, value, and `environment (NAME)`, `app` or `default`. `set` and `reset` run the import first when it hasn't happened, use the registry's checks, and print `Saved. It applies when the server starts again.` A held key is refused with the variable's name. Before the first start they fail with the existing "not initialized" error.

- [ ] **Step 1: Write the failing tests:** `a_wrong_port_can_be_reset_from_the_command_line` (mutation: delete another key), `set_refuses_a_held_or_unknown_key_and_a_bad_value` (mutation: skip the registry's check), `set_before_the_first_start_after_an_update_keeps_the_files_other_values` (mutation: skip the import).
- [ ] **Step 2: Run** `cargo test -p opencord-server --lib cli`. Expected: doesn't compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it again.** Expected: all pass.
- [ ] **Step 5: Commit** `feat(server): change settings from the command line`.

**CP2:** Working Rule 5.

---

## M3 The app

### Task 9: Core, repository, mock and provider (score 3, Sonnet)

**Files:**
- Create: `crates/opencord-core/src/hosting.rs`, `app/lib/core/model/hosting.dart`, `app/lib/core/providers/hosting_state.dart`
- Modify: core `api/client.rs`, `api/types.rs`, `convert.rs`; app `core/rust/core_api.dart`, `core_mapping.dart`, `rust_repository.dart`, `core/repository/repository.dart`, `core/mock/mock_repository.dart`, `core/model/snapshot.dart`, `core/providers/server_state.dart`; generated bindings
- Test: `crates/opencord-core/tests/client.rs`, `app/test/unit/hosting_state_test.dart`

**Interfaces:**
- Produces (Dart):

```dart
enum HostingKind { toggle, number, optionalNumber, text }
class HostingSetting { final String key, value, defaultValue; final String? lockedBy; final bool restartNeeded; final HostingKind kind; final int min, max; }
class LocalVoice { final bool running; final String problem, musicProblem; final int otherNodesOnline; }
class HostingSettings { final List<HostingSetting> settings; final LocalVoice localVoice; HostingSetting? operator [](String key); }

Future<HostingSettings> fetchHostingSettings(String serverKey);
/// A null value goes back to the default.
Future<HostingSettings> updateHostingSettings(String serverKey, Map<String, String?> changes);

final hostingProvider = AsyncNotifierProvider.autoDispose.family<HostingNotifier, HostingSettings, String>(…); // change(), retry()
```

  `ReadySnapshot` and `ServerData` gain `hostingSettings` (bool, default false). The provider fetches again on a new session, as `networkProvider` does with `epoch`.
- The mock holds every key with its default, keeps changes, refuses values outside the limits with the server's sentence, and can be told: held keys, a local voice problem, how many other nodes are online.

- [ ] **Step 1: Write the failing tests:** core `hosting_settings_can_be_read_and_changed` against a real test server (mutation: drop the change's value in the conversion); Dart `the provider reads again after a reconnect` (mutation: don't listen to `epoch`) and `a refused change keeps the old values` (mutation: set the state before the answer).
- [ ] **Step 2: Run them.** Expected: don't compile.
- [ ] **Step 3: Implement**, then `cd app && flutter_rust_bridge_codegen generate`; commit the generated files too.
- [ ] **Step 4: Run** `cargo test -p opencord_core --test client hosting`, `flutter test test/unit/hosting_state_test.dart` and `flutter analyze`. Expected: all pass, no issues.
- [ ] **Step 5: Commit** `feat(core): read and change the server's settings`.

### Task 10: The sections and pages (score 3, Sonnet)

**Files:**
- Create: `app/lib/features/settings/server/hosting/hosting_section.dart`, `hosting_rows.dart`, `local_voice_section.dart`
- Modify: `server_settings.dart`, `voice_page.dart`, `network/network_page.dart`, `music/music_page.dart`, `music/music_settings_section.dart`, `music/lavalink_section.dart`, `uploads_page.dart`, `private_messages_page.dart`, `plugins/plugins_page.dart`
- Test: `app/test/widget/settings/hosting_settings_test.dart`

**Interfaces:**
- Consumes: `hostingProvider`, `PendingValue`, `SettingsSection`, `SettingsSwitchRow`, `SettingsRow`, `OcTextField`.
- Produces: `HostingSection({required String serverKey, required String title, String? footer, required List<HostingRow> rows})` and `HostingRow({required String key, required String title, String? subtitle, String? unit})`.

**What each page gets:**

| Page | Section | Rows (title: subtitle) |
|---|---|---|
| Voice & video, first | Voice on this server | `voice.local` (copy above); `voice.enabled` "Voice and video: Turned off, nobody sees calls on this server"; `voice.max_participants_per_channel` "People per voice channel"; `voice.udp_port` "Voice port (UDP): Forward it on your router too"; `voice.public_address` "Voice address: Where apps send voice. auto uses the address they reached this server with" |
| Domains & network, after Public address | Invite address | `server.public_host` "Host name or IP: Used in invite links. People already here keep the address they added"; `server.public_port` "Port: Only when it differs from the main port" |
| Domains & network, last | Connections and logs | `gateway.identify_per_minute` "Sign-ins per minute from one address: Raise it when many people share an address"; `gateway.heartbeat_interval_ms` "Heartbeat" (ms); `log.filter` "Log filter: For example info, or opencord_server=debug" |
| Music, last | Music port | `music.audio_udp_port` "Music port (UDP): Lavalink on another machine must reach it" |
| Upload settings, after Blocked file types | Largest file | `uploads.max_file_mb` "Largest file" (MB) "The limit for the owner, and the most any role can get" |
| Private messages, last | Waiting messages | `undelivered_days` "Keep undelivered messages" (days); `max_pending_per_device` "Most waiting for one device"; `device_expiry_days` "Forget a device after" (days) |
| Plugins, last | Limits for plugins | `enabled` "Run plugins"; `max_plugins` "Most plugins"; `max_package_mb` "Largest plugin file" (MB); `memory_mb` "Memory for each" (MB); `handler_ms` "Time for one event" (ms); `database_mb` "Database for each" (MB); `files_mb` "Files for each" (MB); `thinking_secs` "Time to answer a command" (seconds) |

**Rules for this task:**
- A row the server didn't send isn't drawn, and a section without rows isn't either. So a member with Manage server who isn't the owner never sees owner settings.
- Nothing is fetched or shown when `hostingSettings` is false (an older server), or when the member neither owns the server nor has Manage server: Music also opens with Manage music and Plugins with Manage plugins, and the server refuses them. Everything else on those pages works as before.
- The plugin limits show whatever state the plugin list is in (off, empty, failed to load), so `plugins.enabled` can be turned back on.
- With voice on, local voice not running and `otherNodesOnline == 0`, the first section shows `No voice node is online. Nobody can join a call until one connects.` above the rows.
- The Voice & video page shows for Manage server when `voiceEnabled || hostingSettings`. With voice off it shows only the first section, so voice can be turned back on.
- A held row is disabled, with the locked sentence as its subtitle. `restart_needed` adds `Restart needed` under the row. A value that differs from the default has a ghost `Reset` button, as Main port does.
- Changes wait for the save bar, and only the changed keys are sent. Numbers are typed; the server's sentence shows in the bar when one is refused.
- A text field's controller lives in a `State`, is disposed there, and takes the outside value only when that changed.
- Turning Local voice server off while `otherNodesOnline == 0` asks with `confirm_dialog.dart`: title `Turn off local voice?`, body as above, button `Turn off`. Cancelling leaves the switch on.
- `localVoice.problem` shows as an `InlineError` above the rows with a `Try again` button that sends `voice.local = true`. `musicProblem` shows the same way without a button. The section reads again every 5 seconds while it is open, for the node count and the state.
- Texts that name the file change: private messages becomes `Private messages are turned off by the server's environment (OPENCORD_PRIVATE_ENABLED).`; music becomes `Music isn't running on this server: it needs voice on this server, or a voice node with music.`; the Lavalink hint likewise. The last text on the voice page ("arrive with later versions") goes: those features exist.

- [ ] **Step 1: Write the failing tests:**
  - `an older server shows no hosting sections`. Mutation: ignore `hostingSettings`.
  - `the voice page can turn voice back on when it is off`. Mutation: keep the old `voiceEnabled` condition.
  - `a member with Manage server sees no owner settings`. Mutation: draw missing keys with their default.
  - `a member with only Manage music or Manage plugins sees no error and nothing is fetched`. Mutation: watch the provider without the check.
  - `plugins can be turned back on when their list doesn't load`. Mutation: draw the section only beside the list.
  - `the voice page says when no voice node is online`. Mutation: drop the line.
  - `a held setting is locked and names its variable`. Mutation: leave the switch enabled.
  - `only changed settings are sent`. Mutation: send all rows.
  - `turning local voice off alone asks first`, and with a node online it doesn't. Mutation: ask never.
  - `a voice problem can be tried again`. Mutation: send nothing.
  - `typing keeps the cursor in place` while the 5-second read arrives. Mutation: set the controller's text in `build`.
  - `a refused number shows the server's reason in the bar`. Mutation: swallow the error.
- [ ] **Step 2: Run** `flutter test test/widget/settings/hosting_settings_test.dart`. Expected: fails.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `flutter test test/widget/settings` and `flutter analyze`. Then `git grep -n "opencord.toml\|config file" -- app/lib ':!app/lib/src'` must print only lines about the app's own files or generated ones; paste it.
- [ ] **Step 5: Look at it.** Render every changed page from the mock in dark and light, at 940 px and 1440 px, to PNG, and read each picture: aligned edges, nothing cut off, locked and "Restart needed" states included. Paste the paths in the ledger.
- [ ] **Step 6: Commit** `feat(app): change the server's settings in the app`.

### Task 11: The offline notice (score 3, Sonnet)

**Files:**
- Create: `crates/opencord-server/src/hosting/offline.rs`
- Modify: `proto/opencord/v1/network.proto`, `server.rs`, `voice/control.rs`, core `network.rs` and `api/types.rs`, app `core/model/network.dart`, `core/rust/core_mapping.dart`, `core/providers/providers.dart`
- Test: `crates/opencord-server/tests/voice_nodes.rs`, `app/test/unit/hosting_state_test.dart`

**Interfaces:**
- Produces: `enum NoticeAction { NOTICE_ACTION_UNSPECIFIED = 0; NOTICE_ACTION_TURN_ON_LOCAL_VOICE = 1; }`, and `ServerNotice.action` with it.

**Rules for this task:** the owner gets the notice once, when voice is on, `external_nodes` isn't empty, local voice isn't running, and no node has been online for 30 seconds without a break (also counted from the server's start). A node coming back ends the wait and allows the next notice. Key `voice.offline`, title `No voice node is online`, body `Nobody can join a call until one connects.` The app's message gets a `Turn on local voice` button, through `audioNoticeProvider`'s existing action; it calls `updateHostingSettings(serverKey, {'voice.local': 'true'})` for the server that sent the notice, and shows the reason if it fails. Without other nodes there is no notice: the owner was asked when turning it off.

- [ ] **Step 1: Write the failing tests** (the 30 seconds are a parameter of the watcher, so tests use a short one): `the_owner_hears_once_when_every_node_is_gone` (mutation: send on every check), `a_node_that_reconnects_in_time_causes_no_notice` (mutation: send at once), `no_notice_while_local_voice_runs` (mutation: drop the condition); Dart `the button turns local voice on for that server` (mutation: use the server in front).
- [ ] **Step 2: Run them.** Expected: fail.
- [ ] **Step 3: Implement**, and generate the bindings again.
- [ ] **Step 4: Run them again.** Expected: all pass.
- [ ] **Step 5: Commit** `feat: tell the owner when no voice node is online`.

### Task 12: Guides, decisions entry, review scenes (score 2, Sonnet)

**Files:**
- Modify: `README.md`, `docs/voice.md`, `docs/domains.md`, `docs/music.md`, `docs/private-messages.md`, `docs/protocol.md`, `docs/decisions.md`, `deploy/Dockerfile` (comments), the server settings scenes in `app/test/showcase`

- [ ] **Step 1:** Replace instructions to edit moved keys with where the setting is in the app. The README keeps a short example file with only the startup keys and `[[voice.external_nodes]]`, says that a file is optional, and explains the import, that the file isn't read for moved keys afterwards, and `opencord-server setting`.
- [ ] **Step 2:** In `docs/voice.md`, remove the claim that `max_egress_mbps` caps the upload and say that the setting has no effect.
- [ ] **Step 3:** `docs/protocol.md`: the two requests, the messages and the notice's action, copied from the `.proto` files.
- [ ] **Step 4:** The decisions entry, in the last entry's shape, written from the diff. It records "Decisions this plan makes" as built.
- [ ] **Step 5:** Every key and variable named in the guides exists: grep each one, paste the result.
- [ ] **Step 6: Commit** `docs: the server's settings are in the app`.

### Task 13: Updating, going back and a live call (score 4, Opus)

- [ ] **Step 1: Update.** Take the server from the latest `beta` release. Give it a data folder with members, messages, music settings and an edited `opencord.toml` (another voice port, `max_file_mb`, `bridge_domain`, private messages off). Stop it, start the new server on a copy, and compare: `/info`, the limits, both switches, the ports in use. The file's checksum hasn't changed.
- [ ] **Step 2: Go back.** Start the old release on that same folder. It starts, with the file's values and all messages. Start the new one again: the app's values are back and nothing is imported twice.
- [ ] **Step 3: Docker.** Build the image, start it with the compose file's variables, and see them locked in the app. A new volume holds no `opencord.toml`.
- [ ] **Step 4: Live call.** In network namespaces, as `app/tool/check_voice_tabs.sh` does (nothing on the owner's desktop), with one voice node on the side and members at 20 ms and 150 ms: turn local voice off and on five times during a call with Lavalink music and with an uploaded song. Record how long each member hears nothing, and that everyone hears everyone at the end. Then the same without the other node.
- [ ] **Step 5:** Review the whole diff (`gh pr diff`), run the mutations of Review Focus 1–5 again, and write the results in the ledger.
- [ ] **Step 6:** Windows, macOS and a real router aren't tested here: the pull request says so.

**CP3:** Working Rule 5. The pull request leaves draft; the owner merges.
