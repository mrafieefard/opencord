//! Plugin views for the Flutter app (web apps plan Task 4): opening a
//! plugin's web app, the agreement to its websites, answering its page,
//! and the messages between the page and the server script.

use flutter_rust_bridge::frb;

use super::client::{client, on_runtime, runtime};
use super::types::{
    ActivitySession, AgreementState, Channel, CoreError, PickedFile, PluginSetting, UploadedFile,
    ViewOpen, ViewOutput, WebAppResponse, WebStorage,
};
use crate::frb_generated::StreamSink;

/// Every plugin view's messages for the app: `{"t":"event",…}` for the
/// page, `{"t":"state",…}` for the app. Opening it again replaces the
/// earlier stream; nothing is kept while none is open. A view's first
/// messages can come before `view_open` returns its id.
pub fn view_output_stream(sink: StreamSink<ViewOutput>) -> Result<(), CoreError> {
    let client = client()?;
    let runtime = runtime()?;
    let mut outputs = client.view_outputs();
    runtime.spawn(async move {
        while let Some(output) = outputs.recv().await {
            if sink.add(output).is_err() {
                break;
            }
        }
    });
    Ok(())
}

/// What `Identify` lists in `features` from the next connection on;
/// `["plugin_users"]` until called. The desktop adds `"plugin_channels"`
/// before connecting.
#[frb(sync)]
pub fn set_plugin_features(features: Vec<String>) -> Result<(), CoreError> {
    client()?.set_plugin_features(features)
}

/// Opens the plugin channel `channel_id`, or says why it can't open here.
/// No `OpenView` is sent before this device agreed to the plugin's
/// websites.
pub async fn view_open(server_key: String, channel_id: i64) -> Result<ViewOpen, CoreError> {
    on_runtime(move |client| async move { client.view_open(&server_key, channel_id).await }).await
}

/// Opens the activity session `session_id`, running in the call
/// `channel_id`; as `view_open`. The server refuses it unless this device
/// is in that call.
pub async fn view_open_activity(
    server_key: String,
    session_id: i64,
    channel_id: i64,
    activity_key: String,
) -> Result<ViewOpen, CoreError> {
    on_runtime(move |client| async move {
        client
            .view_open_activity(&server_key, session_id, channel_id, &activity_key)
            .await
    })
    .await
}

/// Starts a plugin's activity in the call `channel_id`, which this device
/// is in; the running session if it already runs there.
pub async fn start_activity(
    server_key: String,
    channel_id: i64,
    plugin_id: String,
    activity_key: String,
) -> Result<ActivitySession, CoreError> {
    on_runtime(move |client| async move {
        client
            .start_activity(&server_key, channel_id, plugin_id, activity_key)
            .await
    })
    .await
}

/// Ends an activity session for everyone in its call: its starter, or a
/// member who may manage the channel.
pub async fn end_activity(server_key: String, session_id: i64) -> Result<(), CoreError> {
    on_runtime(move |client| async move { client.end_activity(&server_key, session_id).await })
        .await
}

/// A message from the view's page, as the bridge wrote it: only `send`
/// and `error` are the core's; anything else is refused.
#[frb(sync)]
pub fn view_input(view_id: String, json: String) -> Result<(), CoreError> {
    client()?.view_input(&view_id, &json);
    Ok(())
}

/// Closes the view; nothing more arrives for it.
#[frb(sync)]
pub fn view_close(view_id: String) -> Result<(), CoreError> {
    client()?.view_close(&view_id);
    Ok(())
}

/// Answers what the view's page asked for (`opencord-plugin://<host>/…`):
/// a package file or a picked file as a file to stream, Opencord's media as
/// bytes, each with the content policy; 404 for anything else. An unknown
/// view is an error.
pub async fn web_app_fetch(view_id: String, url: String) -> Result<WebAppResponse, CoreError> {
    on_runtime(move |client| async move { client.web_app_fetch(&view_id, &url).await }).await
}

/// The bridge script for the view's page, with the app's start settings
/// (`{"theme": {"mode", "vars"}, "fileInputs": "engine"|"bridge"}`).
#[frb(sync)]
pub fn web_app_init_script(view_id: String, start_json: String) -> Result<String, CoreError> {
    client()?.web_app_init_script(&view_id, &start_json)
}

/// Hands the view's page a file the viewer picked: served to that page,
/// and forgotten after 10 minutes or when the view closes.
pub fn web_app_pick(view_id: String, path: String) -> Result<PickedFile, CoreError> {
    client()?.web_app_pick(&view_id, &path)
}

/// Whether this device agreed to the plugin's websites, for starting an
/// activity.
pub async fn web_app_agreement(
    server_key: String,
    plugin_id: String,
) -> Result<AgreementState, CoreError> {
    on_runtime(move |client| async move { client.web_app_agreement(&server_key, &plugin_id).await })
        .await
}

/// Agrees to the plugin's screen, as the viewer was told of it.
pub fn web_app_agree(server_key: String, plugin_id: String) -> Result<(), CoreError> {
    client()?.web_app_agree(&server_key, &plugin_id)
}

/// Every plugin this device agreed to, or turned dialogs off for.
pub fn web_app_plugin_settings() -> Result<Vec<PluginSetting>, CoreError> {
    client()?.web_app_plugin_settings()
}

/// Forgets the agreement to a plugin's websites; its dialog setting stays.
pub fn web_app_forget(server_key: String, plugin_id: String) -> Result<(), CoreError> {
    client()?.web_app_forget(&server_key, &plugin_id)
}

pub fn web_app_set_dialogs_allowed(
    server_key: String,
    plugin_id: String,
    allowed: bool,
) -> Result<(), CoreError> {
    client()?.web_app_set_dialogs_allowed(&server_key, &plugin_id, allowed)
}

/// The plugin storages this device has opened.
pub fn web_app_storages() -> Result<Vec<WebStorage>, CoreError> {
    client()?.web_app_storages()
}

/// Forgets a storage's record and its pages' notes, once the app has
/// emptied it.
pub fn web_app_forget_storage(storage_id: String) -> Result<(), CoreError> {
    client()?.web_app_forget_storage(&storage_id)
}

/// Keeps a note of the open web view's page for `place`, its channel as
/// `channel:<id>` (at most 3 MB); the place's older note goes.
pub fn web_app_save_note(view_id: String, place: String, note: String) -> Result<(), CoreError> {
    client()?.web_app_save_note(&view_id, &place, &note)
}

/// The note kept for `place`, the open web view's channel, if it was made
/// with the same web files in the last 30 days; one that wasn't is deleted.
pub fn web_app_load_note(view_id: String, place: String) -> Result<Option<String>, CoreError> {
    client()?.web_app_load_note(&view_id, &place)
}

/// Deletes the note kept for `place` in the storage `storage_id` (Reload).
pub fn web_app_drop_note(storage_id: String, place: String) -> Result<(), CoreError> {
    client()?.web_app_drop_note(&storage_id, &place)
}

/// The cached file of a plugin's asset under `assets/`. An empty `sha256`
/// takes the hash its views were given, or learns it by fetching.
pub async fn plugin_asset_file(
    server_key: String,
    plugin_id: String,
    path: String,
    sha256: String,
) -> Result<String, CoreError> {
    on_runtime(move |client| async move {
        client
            .plugin_asset_file(&server_key, &plugin_id, &path, &sha256)
            .await
    })
    .await
}

/// A file holding the image an `image` block names: its source (`asset`,
/// `file`, `file_token`, `url` or `bytes`) and `version`, as JSON. A new
/// version is a new path. `attachment` is refused: read it with
/// `attachment_bytes`.
pub async fn plugin_image_file(
    server_key: String,
    plugin_id: String,
    source_json: String,
) -> Result<String, CoreError> {
    on_runtime(move |client| async move {
        client
            .plugin_image_file(&server_key, &plugin_id, &source_json)
            .await
    })
    .await
}

/// Uploads the file at `path` for the view's page; the server script hears
/// `file_uploaded`. A temporary file under `<data>/plugins/uploads/` is
/// deleted afterwards.
pub async fn view_upload(view_id: String, path: String) -> Result<UploadedFile, CoreError> {
    on_runtime(move |client| async move { client.view_upload(&view_id, path).await }).await
}

/// A channel of the type `type_key` a plugin running on the server
/// registered.
pub async fn create_plugin_channel(
    server_key: String,
    plugin_id: String,
    type_key: String,
    name: String,
    topic: Option<String>,
    parent_id: Option<i64>,
) -> Result<Channel, CoreError> {
    on_runtime(move |client| async move {
        client
            .create_plugin_channel(&server_key, plugin_id, type_key, name, topic, parent_id)
            .await
    })
    .await
}
