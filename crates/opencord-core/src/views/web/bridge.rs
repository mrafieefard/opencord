//! The page's side of the bridge (web apps design §8): the script put
//! first on every page, and the page's messages the core handles itself.

use opencord_plugins::limits::{VIEW_ERROR_REPORT_MAX_CHARS, VIEW_EVENT_MAX_BYTES};
use serde_json::{Map, Value};

use super::notes::SESSION_MAX_BYTES;
use crate::api::types::CoreError;

/// `crates/opencord-plugins/web/bridge.js`: a function of the start
/// settings.
pub(crate) const BRIDGE: &str = include_str!("../../../../opencord-plugins/web/bridge.js");

/// The theme variables a page may get, each with its `--opencord-` name.
const THEME_VARS: &[&str] = &[
    "--opencord-bg",
    "--opencord-surface",
    "--opencord-surface-raised",
    "--opencord-text",
    "--opencord-text-muted",
    "--opencord-accent",
    "--opencord-on-accent",
    "--opencord-border",
    "--opencord-danger",
    "--opencord-success",
    "--opencord-warning",
    "--opencord-radius",
    "--opencord-font",
];
/// A theme variable's value, in characters.
const THEME_VALUE_MAX_CHARS: usize = 200;
/// An event name from a page, in characters (the server checks it again).
const EVENT_NAME_MAX_CHARS: usize = 64;

/// The bridge script for a page, and the `sessionStorage` pairs it fetches
/// once.
pub(crate) struct Start {
    pub(crate) script: String,
    /// `[[key, value], …]` as JSON; `None` when there's nothing to give
    /// back.
    pub(crate) session: Option<String>,
}

/// The bridge with the app's start settings: only `theme` (its mode and
/// the known `--opencord-*` variables), `fileInputs` and, when `session`
/// holds pairs, `"restoreSession": true` are kept, so nothing from other
/// people, and none of the pairs, is in it. Written as JSON with `<`, `>`,
/// `&`, U+2028 and U+2029 escaped.
pub(crate) fn init_script(start_json: &str) -> Result<Start, CoreError> {
    let start: Value = serde_json::from_str(start_json)
        .map_err(|error| invalid(format!("the start settings aren't JSON: {error}")))?;
    let theme = start
        .get("theme")
        .ok_or_else(|| invalid("the start settings need a theme"))?;
    let mode = match theme.get("mode").and_then(Value::as_str) {
        Some(mode @ ("dark" | "light")) => mode,
        _ => return Err(invalid("the theme's mode is dark or light")),
    };
    let mut vars = Map::new();
    if let Some(given) = theme.get("vars").and_then(Value::as_object) {
        for name in THEME_VARS {
            if let Some(value) = given.get(*name).and_then(Value::as_str) {
                let value: String = value.chars().take(THEME_VALUE_MAX_CHARS).collect();
                vars.insert((*name).to_owned(), Value::String(value));
            }
        }
    }
    let file_inputs = match start.get("fileInputs").and_then(Value::as_str) {
        Some(kind @ ("engine" | "bridge")) => kind,
        _ => return Err(invalid("fileInputs is engine or bridge")),
    };
    let session = session_of(&start)?;
    let mut settings = serde_json::json!({
        "theme": { "mode": mode, "vars": vars },
        "fileInputs": file_inputs,
    });
    if session.is_some() {
        settings["restoreSession"] = Value::Bool(true);
    }
    let json = escaped(&settings.to_string());
    Ok(Start {
        script: format!("{}({json});\n", BRIDGE.trim_end()),
        session,
    })
}

/// The start settings' `session`: a JSON string of `[key, value]` text
/// pairs, at most [`SESSION_MAX_BYTES`], written again as JSON. None, or
/// no pairs, is `None`.
fn session_of(start: &Value) -> Result<Option<String>, CoreError> {
    let text = match start.get("session") {
        None | Some(Value::Null) => return Ok(None),
        Some(Value::String(text)) => text,
        Some(_) => return Err(invalid("the session is a JSON string")),
    };
    if text.len() > SESSION_MAX_BYTES {
        return Err(invalid(format!(
            "the session is over {SESSION_MAX_BYTES} bytes"
        )));
    }
    let pairs: Vec<(String, String)> = serde_json::from_str(text)
        .map_err(|_| invalid("the session is a list of [key, value] texts"))?;
    if pairs.is_empty() {
        return Ok(None);
    }
    serde_json::to_string(&pairs)
        .map(Some)
        .map_err(|error| invalid(error.to_string()))
}

/// JSON safe inside a `<script>` and on old engines: `<`, `>`, `&`, U+2028
/// and U+2029 as `\u` escapes (all of them only ever inside strings).
fn escaped(json: &str) -> String {
    let mut out = String::with_capacity(json.len());
    for c in json.chars() {
        match c {
            '<' => out.push_str("\\u003c"),
            '>' => out.push_str("\\u003e"),
            '&' => out.push_str("\\u0026"),
            '\u{2028}' => out.push_str("\\u2028"),
            '\u{2029}' => out.push_str("\\u2029"),
            c => out.push(c),
        }
    }
    out
}

/// A page message the core handles.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum PageMessage {
    /// `opencord.send(name, data)`: `data` as JSON, at most
    /// `VIEW_EVENT_MAX_BYTES`.
    Send { name: String, data_json: String },
    /// An uncaught error or rejected promise, as one text.
    Error(String),
}

/// Reads a page message: `send` or `error`, checked; anything else is
/// refused with why.
pub(crate) fn read_message(json: &str) -> Result<PageMessage, String> {
    let value: Value = serde_json::from_str(json).map_err(|_| "not JSON".to_owned())?;
    let Value::Object(fields) = value else {
        return Err("not an object".to_owned());
    };
    match fields.get("t").and_then(Value::as_str) {
        Some("send") => {
            let name = fields
                .get("name")
                .and_then(Value::as_str)
                .filter(|name| !name.is_empty() && name.chars().count() <= EVENT_NAME_MAX_CHARS)
                .ok_or("a send without a valid name")?;
            let data = fields.get("data").cloned().unwrap_or(Value::Null);
            let data_json = data.to_string();
            if data_json.len() > VIEW_EVENT_MAX_BYTES {
                return Err(format!("an event over {VIEW_EVENT_MAX_BYTES} bytes"));
            }
            Ok(PageMessage::Send {
                name: name.to_owned(),
                data_json,
            })
        }
        Some("error") => {
            let text = |key: &str| fields.get(key).and_then(Value::as_str).unwrap_or_default();
            let message = text("message");
            let stack = text("stack");
            let joined = if stack.is_empty() {
                message.to_owned()
            } else {
                format!("{message}\n{stack}")
            };
            Ok(PageMessage::Error(
                joined.chars().take(VIEW_ERROR_REPORT_MAX_CHARS).collect(),
            ))
        }
        Some(_) => Err("a message the core doesn't take".to_owned()),
        None => Err("a message without its kind".to_owned()),
    }
}

/// A server view event for the page: `{"t":"event","name":…,"data":…}`;
/// data that isn't JSON goes as `null`.
pub(crate) fn event_json(name: &str, data_json: &str) -> String {
    let data: Value = serde_json::from_str(data_json).unwrap_or_else(|_| {
        tracing::debug!("a view event's data isn't JSON; the page gets null");
        Value::Null
    });
    // Written by hand: `serde_json` sorts an object's keys, and the page's
    // messages lead with `t`.
    format!(
        r#"{{"t":"event","name":{},"data":{data}}}"#,
        Value::from(name)
    )
}

/// `{"t":"state","state":"reload"}`.
pub(crate) const RELOAD: &str = r#"{"t":"state","state":"reload"}"#;

/// `{"t":"state","state":"closed","reason":…}`.
pub(crate) fn closed_json(reason: &str) -> String {
    format!(
        r#"{{"t":"state","state":"closed","reason":{}}}"#,
        Value::from(reason)
    )
}

fn invalid(message: impl Into<String>) -> CoreError {
    CoreError::InvalidInput {
        message: message.into(),
    }
}
