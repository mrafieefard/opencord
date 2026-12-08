// SPDX-License-Identifier: MPL-2.0

//! Type definitions tests (plan Task 21, design 2026-11-07 §10.3).

use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, RwLock, Weak};
use std::time::Duration;

use opencord_plugins::sandbox::{Vm, VmLimits};
use opencord_server::plugins::api;
use opencord_server::plugins::database::PluginDb;
use opencord_server::plugins::logbook::PluginLog;
use opencord_server::plugins::net::{NetGuard, PluginNet};
use opencord_server::plugins::queue::EventQueue;
use opencord_server::plugins::runtime::PluginEnv;

#[tokio::test]
async fn definitions_match_the_api() {
    let vm = Vm::new(&VmLimits {
        memory_bytes: 64 * 1024 * 1024,
        handler_time: Duration::from_secs(5),
    })
    .unwrap();

    let env = Arc::new(PluginEnv {
        state: Weak::new(),
        plugin_id: "test".to_owned(),
        user_id: 1,
        version: "1.0.0".to_owned(),
        plugin_name: "Test".to_owned(),
        assets: Arc::new(HashSet::new()),
        granted: Arc::new(RwLock::new(HashSet::new())),
        log: PluginLog::new("test", None),
        budget: vm.budget().clone(),
        server: tokio::runtime::Handle::current(),
        net: PluginNet::new(Arc::new(NetGuard::new(&[]))).unwrap(),
        db: PluginDb::unused(),
        files_dir: PathBuf::new(),
        files_bytes: 0,
        files_lock: Arc::new(tokio::sync::Mutex::new(())),
        files_reads: Arc::new(tokio::sync::Semaphore::new(10)),
        views_heard: Default::default(),
        sessions_heard: Default::default(),
        views_skip_logged: Default::default(),
        hooks: Arc::new(RwLock::new(HashSet::new())),
        queue: Arc::new(EventQueue::default()),
        timers: Arc::new(Mutex::new(HashMap::new())),
        next_timer_id: Arc::new(std::sync::atomic::AtomicU64::new(1)),
        config_values: Arc::new(RwLock::new(HashMap::new())),
    });

    vm.budget().start(Duration::from_secs(5));
    api::install(&vm, &env).unwrap();
    vm.budget().stop();

    // 1. Walk API globals for all function names
    let globals = vm.lua.globals();
    let api_tables = [
        "opencord",
        "log",
        "http",
        "db",
        "messages",
        "typing",
        "commands",
        "channels",
        "roles",
        "members",
        "bans",
        "invites",
        "server",
        "voice",
        "soundboard",
        "music",
        "files",
        "hooks",
        "timer",
        "plugins",
        "config",
        "ui",
        "activity",
    ];

    let mut api_functions = BTreeSet::new();
    for table_name in api_tables {
        let table: mlua::Table = globals
            .get(table_name)
            .unwrap_or_else(|_| panic!("global table '{table_name}' must exist"));
        for pair in table.pairs::<String, mlua::Value>() {
            let (fn_name, val) = pair.unwrap();
            if matches!(val, mlua::Value::Function(_)) {
                api_functions.insert(format!("{table_name}.{fn_name}"));
            }
        }
    }

    // 2. Read crates/opencord-plugins/api/opencord.d.luau
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let d_luau_path = manifest_dir
        .parent()
        .unwrap()
        .join("opencord-plugins")
        .join("api")
        .join("opencord.d.luau");

    let content = std::fs::read_to_string(&d_luau_path).unwrap_or_else(|err| {
        panic!(
            "could not read opencord.d.luau at {}: {err}",
            d_luau_path.display()
        )
    });

    // 3. Parse declare blocks for function names
    let mut declared_functions = BTreeSet::new();
    let mut current_table: Option<String> = None;
    let mut in_client_only = false;

    for line in content.lines() {
        let trimmed = line.trim();
        if trimmed == "--- Client only" {
            in_client_only = true;
        }
        if let Some(rest) = trimmed.strip_prefix("declare ") {
            if let Some((name, _)) = rest.split_once(':') {
                let name = name.trim();
                current_table = Some(name.to_owned());
                if name == "ui" {
                    in_client_only = false;
                }
            }
        } else if trimmed.starts_with('}') {
            current_table = None;
        } else if let Some(table_name) = &current_table {
            if trimmed.contains("Client only") {
                in_client_only = true;
                continue;
            } else if trimmed.contains("Server only") {
                in_client_only = false;
                continue;
            }
            // Check for function declaration: `<fn_name>: (`
            // or `["<fn_name>"]: (` for a name that is a keyword.
            if let Some((fn_name, rest)) = trimmed.split_once(':') {
                let fn_name = fn_name.trim();
                let fn_name = fn_name
                    .strip_prefix("[\"")
                    .and_then(|name| name.strip_suffix("\"]"))
                    .unwrap_or(fn_name);
                let rest = rest.trim();
                if rest.starts_with('(')
                    && !fn_name.contains(' ')
                    && !in_client_only
                    && table_name != "app"
                {
                    declared_functions.insert(format!("{table_name}.{fn_name}"));
                }
            }
        }
    }

    // Assert the two sets are equal
    let missing_in_d_luau: Vec<_> = api_functions.difference(&declared_functions).collect();
    let extra_in_d_luau: Vec<_> = declared_functions.difference(&api_functions).collect();

    assert!(
        missing_in_d_luau.is_empty() && extra_in_d_luau.is_empty(),
        "definitions mismatch!\nMissing in opencord.d.luau: {missing_in_d_luau:?}\nExtra in opencord.d.luau: {extra_in_d_luau:?}"
    );
}

// Fails if docs/plugins.md misses the Activities section, activity API, events, reasons, START_ACTIVITIES, limits, or paint example.
// To make it fail: remove or rename the "## Activities" section or any required symbol from docs/plugins.md.
#[test]
fn activities_docs_and_definitions() {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let docs_path = manifest_dir
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .join("docs")
        .join("plugins.md");
    let docs_content = std::fs::read_to_string(&docs_path).unwrap_or_else(|err| {
        panic!(
            "could not read docs/plugins.md at {}: {err}",
            docs_path.display()
        )
    });
    let docs_content = docs_content.replace("\r\n", "\n");

    // 1. Must contain "## Activities" section after "## Web Apps and Custom Channels"
    let channels_pos = docs_content
        .find("## Web Apps and Custom Channels")
        .expect("docs/plugins.md missing '## Web Apps and Custom Channels'");
    let activities_pos = docs_content
        .find("## Activities")
        .expect("docs/plugins.md missing '## Activities' section");
    assert!(
        activities_pos > channels_pos,
        "'## Activities' section must appear after '## Web Apps and Custom Channels'"
    );

    // 2. ui.register_activity and register_activities permission
    assert!(
        docs_content.contains("ui.register_activity"),
        "docs/plugins.md missing ui.register_activity"
    );
    assert!(
        docs_content.contains("register_activities"),
        "docs/plugins.md missing register_activities"
    );

    // 3. START_ACTIVITIES member permission
    assert!(
        docs_content.contains("START_ACTIVITIES"),
        "docs/plugins.md missing START_ACTIVITIES"
    );

    // 4. activity.finish
    assert!(
        docs_content.contains("activity.finish"),
        "docs/plugins.md missing activity.finish"
    );

    // 5. activity_start and activity_end events
    assert!(
        docs_content.contains("activity_start"),
        "docs/plugins.md missing activity_start event"
    );
    assert!(
        docs_content.contains("activity_end"),
        "docs/plugins.md missing activity_end event"
    );

    // 6. Every activity_end reason
    for reason in &[
        "ended",
        "plugin",
        "call_empty",
        "plugin_stopping",
        "unavailable",
    ] {
        assert!(
            docs_content.contains(&format!("\"{reason}\""))
                || docs_content.contains(&format!("`{reason}`")),
            "docs/plugins.md missing activity_end reason '{reason}'"
        );
    }

    // 7. Place and selectors
    assert!(
        docs_content.contains("session_id"),
        "docs/plugins.md missing session_id"
    );
    assert!(
        docs_content.contains("ui.send_place"),
        "docs/plugins.md missing ui.send_place"
    );

    // 8. Who has an activity open: the server script's events, not a client API.
    for needed in ["view_open", "view_close", "viewers"] {
        assert!(
            docs_content.contains(needed),
            "docs/plugins.md missing {needed} for an activity's viewers"
        );
    }

    // 9. Limits
    assert!(
        docs_content.contains("20") && docs_content.contains("Activities per plugin"),
        "docs/plugins.md missing 20 activities per plugin limit"
    );
    assert!(
        docs_content.contains("4") && docs_content.contains("Activity sessions"),
        "docs/plugins.md missing 4 activity sessions limit"
    );

    // 10. Paint example
    assert!(
        docs_content.contains("examples/plugins/paint")
            || docs_content.contains("examples/plugins/paint/"),
        "docs/plugins.md missing paint example reference"
    );
}

/// The names of the client scripts web apps replaced (the blocks, `app`, the
/// client entry point). The docs describe a plugin's page as a web app, so
/// none of these may remain; `decisions.md` is the history and is not read.
#[test]
fn no_docs_mention_removed_client_lua() {
    const REMOVED: &[&str] = &[
        "client/main.luau",
        "client = \"client",
        "Client Scripts and Custom Channels",
        "Block Catalog",
        "BlockNode",
        "ui.column",
        "ui.row(",
        "ui.stack",
        "ui.text(",
        "ui.text_input",
        "ui.button",
        "ui.canvas",
        "ui.modal",
        "ui.image(",
        "ui.list(",
        "app.set(",
        "app.send(",
        "app.on(",
        "app.listen",
        "app.modal",
        "app.state",
        "app.call",
        "app.breakpoint",
        "app.platform",
        "app.viewer",
        "call_members_change",
        "speaking_change",
        "function render(",
        "function init(ctx",
        "image_picker",
        "file_picker",
        "on_frame",
    ];
    let docs = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../docs");
    let mut found = Vec::new();
    for entry in std::fs::read_dir(&docs).unwrap() {
        let path = entry.unwrap().path();
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        if path.extension().is_none_or(|ext| ext != "md") || name == "decisions.md" {
            continue;
        }
        let text = std::fs::read_to_string(&path)
            .unwrap()
            .replace("\r\n", "\n");
        for removed in REMOVED {
            if text.contains(removed) {
                found.push(format!("{name}: {removed}"));
            }
        }
    }
    assert!(
        found.is_empty(),
        "docs still mention removed client names: {found:#?}"
    );
}
