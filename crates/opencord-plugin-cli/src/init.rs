use std::fs;
use std::path::Path;

use opencord_plugins::manifest::valid_id;

const OPENCORD_D_TS: &str = include_str!("../../../crates/opencord-plugins/web/opencord.d.ts");
const OPENCORD_D_LUAU: &str = include_str!("../../../crates/opencord-plugins/api/opencord.d.luau");

const LUAURC: &str = r#"{
  "languageMode": "strict",
  "lint": {
    "*": true
  },
  "types": [
    "opencord.d.luau"
  ]
}
"#;

const VSCODE_SETTINGS: &str = r#"{
  "luau-lsp.types.definitionFiles": [
    "opencord.d.luau"
  ]
}
"#;

const GITIGNORE: &str = r#"*.zip
.DS_Store
signing.key
"#;

const SERVER_MAIN: &str = r#"local count = 0

opencord.on("start", function()
  log.info("started")
  ui.register_channel_type("counter", {
    name = "Counter",
    description = "A counting channel",
  })
end)

ui.on("clicked", function(view, _data)
  count += 1
  view:send("count", count)
end)
"#;

const INDEX_HTML: &str = r#"<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>Counter</title>
    <link rel="stylesheet" href="style.css" />
  </head>
  <body>
    <main>
      <p>Clicks: <strong id="count">0</strong></p>
      <button id="click" type="button">Click</button>
    </main>
    <script src="app.js"></script>
  </body>
</html>
"#;

const APP_JS: &str = r#"/// <reference path="../opencord.d.ts" />
// @ts-check

const count = /** @type {HTMLElement} */ (document.getElementById("count"));
const button = /** @type {HTMLButtonElement} */ (document.getElementById("click"));

button.addEventListener("click", () => opencord.send("clicked"));

opencord.on("count", (n) => {
  count.textContent = String(n);
});
"#;

const STYLE_CSS: &str = r#"body {
  margin: 0;
  background: var(--opencord-bg, #fff);
  color: var(--opencord-text, #111);
  font-family: var(--opencord-font, system-ui, sans-serif);
}

main {
  padding: 12px;
}

button {
  padding: 6px 14px;
  border: 0;
  border-radius: var(--opencord-radius, 6px);
  background: var(--opencord-accent, #5865f2);
  color: var(--opencord-on-accent, #fff);
  font: inherit;
  cursor: pointer;
}
"#;

pub fn init(id: &str, parent_dir: &Path) -> Result<(), String> {
    if !valid_id(id) {
        return Err(format!(
            "invalid id '{id}': must be 3 to 40 lowercase letters, digits, and hyphens"
        ));
    }

    let plugin_dir = parent_dir.join(id);
    if plugin_dir.exists() {
        return Err(format!(
            "directory '{}' already exists",
            plugin_dir.display()
        ));
    }

    for dir in ["server", "web", ".vscode"] {
        let path = plugin_dir.join(dir);
        fs::create_dir_all(&path)
            .map_err(|e| format!("failed to create directory '{}': {e}", path.display()))?;
    }

    let manifest_content = format!(
        r#"return {{
  id = "{id}",
  name = "{id}",
  version = "0.1.0",
  author = "Your Name",
  description = "A plugin for Opencord.",
  license = "MIT",
  api = 2,
  permissions = {{ "create_channel_types" }},
  server = {{ "server/main.luau" }},
  web = {{
    entry = "web/index.html",
    -- Websites the page may reach, once an admin approves them:
    -- domains = {{ "api.example.com" }},
  }},
}}
"#
    );

    let files: [(&str, &str); 8] = [
        ("manifest.lua", &manifest_content),
        ("server/main.luau", SERVER_MAIN),
        ("web/index.html", INDEX_HTML),
        ("web/app.js", APP_JS),
        ("web/style.css", STYLE_CSS),
        ("opencord.d.ts", OPENCORD_D_TS),
        ("opencord.d.luau", OPENCORD_D_LUAU),
        (".luaurc", LUAURC),
    ];
    for (path, content) in files {
        fs::write(plugin_dir.join(path), content)
            .map_err(|e| format!("failed to write {path}: {e}"))?;
    }
    fs::write(plugin_dir.join(".vscode/settings.json"), VSCODE_SETTINGS)
        .map_err(|e| format!("failed to write .vscode/settings.json: {e}"))?;
    fs::write(plugin_dir.join(".gitignore"), GITIGNORE)
        .map_err(|e| format!("failed to write .gitignore: {e}"))?;

    println!("Created plugin '{}' in {}", id, plugin_dir.display());
    Ok(())
}
