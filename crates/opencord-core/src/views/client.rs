//! Plugin views over the network (web apps design §6–§8): asking whether
//! the viewer agreed to a plugin's screen, opening its view on the
//! server, serving the page its files with the content policy, and
//! carrying messages between the page and the server script. One service
//! per client, shared by every server's connection.
//!
//! - **Opening:** `GetPluginWebApp` first (an older server that doesn't
//!   know it means "needs an update"; `api` 1 likewise, above 2 "too old",
//!   no `web.entry` "no screen"); then, only once the viewer agreed on
//!   this device, `OpenView`. The phone sends nothing and gets the one
//!   `too_old` batch.
//! - **The policy** is the same for every page (`web::policy::CONTENT_POLICY`).
//! - **Routing:** `ViewMessage` → `{"t":"event",…}`; `ViewClosed` →
//!   `{"t":"state","state":"closed",…}`, then the view ends;
//!   `ViewScriptsUpdate` → the new file hashes, then
//!   `{"t":"state","state":"reload"}`; the page's `send` →
//!   `SendViewEvent`; its `error` → `ReportViewError`, one per view every
//!   `VIEW_ERROR_REPORT_EVERY`.
//! - **Connection:** a new session opens every view again on the server
//!   under the same core id. An activity's view whose session is gone
//!   then ends `activity_ended`; one refused for not being in the call
//!   waits while the core rejoins it ([`REJOIN_GRACE`]), else ends
//!   `left_call`.
//!
//! Maps and when their entries leave:
//! - `views` (core id → view) and `by_server` ((server, server view id) →
//!   core id): through [`Shared::remove`], on `close`, on `ViewClosed`,
//!   when reopening fails, and when the app removes the server
//!   (`close_server`). A new session drops the `by_server` entries of its
//!   server and adds the new ids.
//! - `expected` (views the server opened that `open` hasn't claimed yet,
//!   with what arrived for them): when claimed, when the open fails after
//!   the server's answer, and on every new session or lost connection of
//!   their server; at most [`MAX_EXPECTED`] at once.
//! - `opening` (each server's `OpenView`s waiting for their answer): until
//!   the answer, or the request failing.
//! - `picked` (tokens for files the viewer picked): after [`PICKED_FOR`],
//!   and when their view goes ([`Shared::remove`]);
//!   at most [`MAX_PICKED`].
//! - `channel_plugins`, `session_plugins`, `avatars`, `server_names`
//!   (what the server's events say): replaced by each `Ready`, changed by
//!   the channel, session and member events, and dropped on
//!   `close_server`.
//! - `plugin_names` (each plugin's name from its last `GetPluginWebApp`):
//!   on `close_server`; one per plugin asked about.
//! - `assets` and the image files: see [`files`].

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};
use std::time::{Duration, Instant};

use futures_util::future::BoxFuture;
use opencord_plugins::limits::{VIEW_ERROR_REPORT_EVERY, VIEW_ERROR_REPORT_MAX_CHARS};
use opencord_plugins::view::{Batch, CloseReason, Patch};
use opencord_proto::v1 as proto;
use proto::request::Kind as Request;
use proto::response::Result as Response;
use sha2::{Digest, Sha256};
use tokio::runtime::Handle;
use tokio::sync::mpsc;

use super::ViewPlatform;
use super::web::agreements::{Agreements, Names};
use super::web::bridge::{self, PageMessage};
use super::web::notes::{self, Notes};
use super::web::origin;
use crate::api::types::{
    AgreementState, CoreError, CoreEventPayload, ErrorCode, PickedFile, PluginSetting,
    UploadedFile, ViewOpen, WebAppInfo, WebAppResponse, WebStorage,
};
use crate::http::HttpResponse;

#[path = "client_files.rs"]
mod files;
#[path = "web/serve.rs"]
mod serve;
use files::Known;

/// The plugin API of web apps; `api` 1 plugins need an update.
const WEB_API: u32 = 2;
/// Events and error reports waiting to leave one view, in order.
const OUTGOING_QUEUE: usize = 256;
/// Views the server opened that no `open` has claimed yet.
const MAX_EXPECTED: usize = 16;
/// What one unclaimed view keeps of what arrived for it.
const MAX_EARLY: usize = 64;
/// How long an activity's view opening again on a new session waits for
/// this device to get back into its call (the core rejoins it then, at most
/// five tries a second or more apart), and how often it asks meanwhile.
const REJOIN_GRACE: Duration = Duration::from_secs(15);
const REOPEN_RETRY: Duration = Duration::from_millis(250);
/// How long a picked file's token works.
const PICKED_FOR: Duration = Duration::from_secs(10 * 60);
/// Picked files' tokens at once, every view together.
const MAX_PICKED: usize = 256;
/// The error an older server (before web apps) answers a request it
/// doesn't know with: it reads it as an empty one.
const UNKNOWN_REQUEST: &str = "the request is empty";

pub use crate::api::types::ViewOutput;

/// How the service reaches a server: its connection's requests, its HTTP
/// routes with this device's media token, and the client's media.
pub(crate) trait ViewTransport: Send + Sync {
    fn request(&self, key: &str, kind: Request) -> BoxFuture<'static, Result<Response, CoreError>>;
    /// `GET path`, reading at most `limit` bytes of the answer.
    fn get(
        &self,
        key: &str,
        path: String,
        limit: usize,
    ) -> BoxFuture<'static, Result<HttpResponse, CoreError>>;
    /// The profile picture named `hash`, through the avatar cache.
    fn avatar(&self, key: &str, hash: &str) -> BoxFuture<'static, Result<Vec<u8>, CoreError>>;
    /// An attachment's original for a page of the plugin `plugin_id`, held
    /// in memory only.
    fn attachment(
        &self,
        key: &str,
        plugin_id: &str,
        attachment_id: i64,
    ) -> BoxFuture<'static, Result<Vec<u8>, CoreError>>;
    /// Uploads the file at `path` for the server's view `server_view`; the
    /// name the server kept and its size.
    fn upload(
        &self,
        key: &str,
        server_view: i64,
        path: String,
    ) -> BoxFuture<'static, Result<(String, u64), CoreError>>;
    /// This device is in, or getting back into, the call `channel_id` on
    /// `key`.
    fn in_call(&self, _key: &str, _channel_id: i64) -> bool {
        false
    }
}

#[derive(Clone)]
pub(crate) struct Views {
    shared: Arc<Shared>,
}

struct Shared {
    runtime: Handle,
    transport: Arc<dyn ViewTransport>,
    /// `<data>/cache/plugins`: package files by their SHA-256.
    cache_dir: PathBuf,
    /// `<data>/plugins`: the settings file and the uploads' folder.
    plugins_dir: PathBuf,
    outputs: Mutex<Option<mpsc::UnboundedSender<ViewOutput>>>,
    state: Mutex<State>,
    next_id: AtomicU64,
    /// Cached files' hashes checked this run.
    verified: Mutex<HashSet<String>>,
    /// This run's image files, under `<data>/cache/plugin-images`.
    images_dir: PathBuf,
    /// Their names, oldest first.
    images: Mutex<VecDeque<String>>,
    /// What this device's views say they're on.
    platform: Mutex<ViewPlatform>,
    agreements: Agreements,
    /// The pages' notes, under `<data>/plugins/notes`.
    notes: Arc<Notes>,
}

#[derive(Default)]
struct State {
    views: HashMap<String, Open>,
    by_server: HashMap<(String, i64), String>,
    expected: HashMap<(String, i64), Vec<Early>>,
    /// (server, plugin) → asset path → its hash and size.
    assets: HashMap<(String, String), HashMap<String, Known>>,
    /// Each server's `OpenView`s waiting for their answer.
    opening: HashMap<String, usize>,
    picked: HashMap<String, Picked>,
    channel_plugins: HashMap<(String, i64), String>,
    session_plugins: HashMap<(String, i64), String>,
    avatars: HashMap<(String, i64), String>,
    server_names: HashMap<String, String>,
    plugin_names: HashMap<(String, String), String>,
}

/// Where a view is open on its server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum At {
    /// A plugin channel.
    Channel(i64),
    /// An activity session in the call `channel_id`.
    Activity {
        session_id: i64,
        channel_id: i64,
        activity_key: String,
    },
}

impl At {
    fn wire(&self) -> proto::view_place::Kind {
        match self {
            Self::Channel(channel_id) => proto::view_place::Kind::ChannelId(*channel_id),
            Self::Activity { session_id, .. } => {
                proto::view_place::Kind::ActivitySessionId(*session_id)
            }
        }
    }
}

struct Open {
    key: String,
    at: At,
    plugin_id: String,
    /// `None` while it's being opened again on a new session.
    server_id: Option<i64>,
    /// The new sessions it was opened again on, counted.
    attempt: u64,
    /// The origin's host, also the storage's name.
    host: String,
    /// Its package's `web/` files by path, with their hashes.
    files: BTreeMap<String, Known>,
    outgoing: mpsc::Sender<Outgoing>,
    last_report: Option<Instant>,
    /// Turns for `/_opencord/` files on their way to the page.
    fetches: Arc<tokio::sync::Semaphore>,
    /// The `sessionStorage` pairs its page gets back, as JSON, until the
    /// page has fetched them once.
    session: Option<String>,
}

/// A file the viewer picked for a page.
struct Picked {
    view_id: String,
    path: PathBuf,
    at: Instant,
}

/// What arrived for a view before `open` claimed it.
enum Early {
    Message { name: String, data_json: String },
    Closed(CloseReason),
}

enum Outgoing {
    Event { name: String, data_json: String },
    Error(String),
}

/// `GetPluginWebApp`'s answer.
enum Asked {
    App(proto::PluginWebApp),
    /// A server from before web apps.
    OlderServer,
}

impl Views {
    pub(crate) fn new(runtime: Handle, data_dir: &Path, transport: Arc<dyn ViewTransport>) -> Self {
        let images_dir = files::images_dir(&runtime, data_dir);
        let plugins_dir = data_dir.join("plugins");
        let notes = Arc::new(Notes::new(&plugins_dir));
        let pruned = notes.clone();
        runtime.spawn_blocking(move || pruned.prune());
        Self {
            shared: Arc::new(Shared {
                runtime,
                transport,
                cache_dir: data_dir.join("cache").join("plugins"),
                agreements: Agreements::new(&plugins_dir),
                notes,
                plugins_dir,
                outputs: Mutex::new(None),
                state: Mutex::new(State::default()),
                next_id: AtomicU64::new(1),
                verified: Mutex::default(),
                images_dir,
                images: Mutex::default(),
                platform: Mutex::default(),
            }),
        }
    }

    /// What views opened from now on run on: the phone's facade sets
    /// `Phone` once at start.
    pub(crate) fn set_platform(&self, platform: ViewPlatform) {
        *lock(&self.shared.platform) = platform;
    }

    pub(crate) fn platform(&self) -> ViewPlatform {
        self.shared.platform()
    }

    /// Every view's messages for the app from now on; an earlier receiver
    /// hears nothing more. A view's first messages can arrive before `open`
    /// returns its id, so the receiver keeps what it gets for ids it
    /// doesn't know yet.
    pub(crate) fn outputs(&self) -> mpsc::UnboundedReceiver<ViewOutput> {
        let (sender, receiver) = mpsc::unbounded_channel();
        *lock(&self.shared.outputs) = Some(sender);
        receiver
    }

    /// What the server's events say about the plugin channels and
    /// sessions, the members' pictures and the server's name.
    pub(crate) fn observe(&self, key: &str, payload: &CoreEventPayload) {
        let mut state = self.shared.lock();
        let key = key.to_owned();
        match payload {
            CoreEventPayload::Ready(snapshot) => {
                state
                    .channel_plugins
                    .retain(|(server, _), _| *server != key);
                state
                    .session_plugins
                    .retain(|(server, _), _| *server != key);
                state.avatars.retain(|(server, _), _| *server != key);
                for channel in &snapshot.channels {
                    if let Some(plugin_id) = &channel.plugin_id {
                        state
                            .channel_plugins
                            .insert((key.clone(), channel.id), plugin_id.clone());
                    }
                }
                for session in &snapshot.activity_sessions {
                    state
                        .session_plugins
                        .insert((key.clone(), session.id), session.plugin_id.clone());
                }
                for member in &snapshot.members {
                    if let Some(hash) = &member.user.avatar_hash {
                        state
                            .avatars
                            .insert((key.clone(), member.user.id), hash.clone());
                    }
                }
                state.server_names.insert(key, snapshot.server.name.clone());
            }
            CoreEventPayload::ChannelCreate(channel) | CoreEventPayload::ChannelUpdate(channel) => {
                match &channel.plugin_id {
                    Some(plugin_id) => {
                        state
                            .channel_plugins
                            .insert((key, channel.id), plugin_id.clone());
                    }
                    None => {
                        state.channel_plugins.remove(&(key, channel.id));
                    }
                }
            }
            CoreEventPayload::ChannelDelete { channel_id } => {
                state.channel_plugins.remove(&(key, *channel_id));
            }
            CoreEventPayload::ActivitySessionCreate(session)
            | CoreEventPayload::ActivitySessionUpdate(session) => {
                state
                    .session_plugins
                    .insert((key, session.id), session.plugin_id.clone());
            }
            CoreEventPayload::ActivitySessionDelete { session_id, .. } => {
                state.session_plugins.remove(&(key, *session_id));
            }
            CoreEventPayload::MemberJoin(member) | CoreEventPayload::MemberUpdate(member) => {
                match &member.user.avatar_hash {
                    Some(hash) => {
                        state.avatars.insert((key, member.user.id), hash.clone());
                    }
                    None => {
                        state.avatars.remove(&(key, member.user.id));
                    }
                }
            }
            CoreEventPayload::MemberLeave { user_id } => {
                state.avatars.remove(&(key, *user_id));
            }
            _ => {}
        }
    }

    /// Opens a view of a plugin channel or an activity session, or says
    /// why it can't open here. A web view's messages arrive on
    /// [`Self::outputs`].
    pub(crate) async fn open(&self, key: &str, at: At) -> Result<ViewOpen, CoreError> {
        let shared = &self.shared;
        let server = crate::log::alias::server(key);
        if shared.platform() == ViewPlatform::Phone {
            let id = shared.new_id();
            shared.emit_alone(&id, Patch::TooOld);
            return Ok(ViewOpen::TooOld { view_id: id });
        }
        let began = Instant::now();
        let plugin_id = shared.plugin_of(key, &at)?;
        let app = match shared.web_app(key, &plugin_id).await? {
            Asked::App(app) => app,
            Asked::OlderServer => {
                tracing::info!(%server, "a server from before web apps: a view needs an update");
                return Ok(ViewOpen::NeedsUpdate {
                    view_id: shared.new_id(),
                });
            }
        };
        if let Some(answer) = shared.not_shown(&app) {
            tracing::info!(%server, api = app.api, "a plugin view can't be shown here");
            return Ok(answer);
        }
        if !shared.agreements.agreed(key, &plugin_id)? {
            return Ok(ViewOpen::NeedsAgreement {
                info: info_of(&app),
            });
        }
        let opened = shared.open_on_server(key, &at).await?;
        if opened.plugin_id != plugin_id || opened.api != WEB_API {
            shared.abandon(key, opened.view_id);
            tracing::warn!(%server, api = opened.api, "the server opened another plugin or api than it named");
            return Ok(ViewOpen::NeedsUpdate {
                view_id: shared.new_id(),
            });
        }
        let host = origin::storage_id(&plugin_id, key);
        let Some(entry_url) = origin::entry_url(&host, &opened.entry) else {
            shared.abandon(key, opened.view_id);
            return Err(CoreError::InvalidInput {
                message: "the plugin's page isn't under web/".to_owned(),
            });
        };
        shared.remember_assets(key, &plugin_id, &opened.files);
        let names = shared.names(key, &plugin_id);
        if let Err(error) = shared
            .agreements
            .record_storage(&host, key, &plugin_id, names)
        {
            // Only the storage settings' list: the page still opens, and
            // the next open records it again.
            tracing::warn!(%server, ?error, "a plugin's storage couldn't be recorded");
        }
        let id = shared.new_id();
        let (outgoing, queue) = mpsc::channel(OUTGOING_QUEUE);
        let view = Open {
            key: key.to_owned(),
            at,
            plugin_id: plugin_id.clone(),
            server_id: None,
            attempt: 0,
            host: host.clone(),
            files: web_files(&opened.files),
            outgoing,
            last_report: None,
            fetches: Arc::new(tokio::sync::Semaphore::new(serve::PAGE_FETCHES)),
            session: None,
        };
        shared.lock().views.insert(id.clone(), view);
        shared
            .runtime
            .spawn(Shared::send_out(Arc::downgrade(shared), id.clone(), queue));
        shared.claim(&id, key, opened.view_id);
        tracing::info!(%server, view = %id, after_ms = began.elapsed().as_millis() as u64, "web view opened");
        Ok(ViewOpen::Web {
            view_id: id,
            storage_id: host.clone(),
            origin: origin::origin(&host),
            entry_url,
            show_errors: opened.show_errors,
            dev: opened.dev,
        })
    }

    /// Whether this device agreed to `plugin_id`'s screen, for starting
    /// an activity. A server from before web apps, or a plugin this app
    /// can't show, runs nothing here.
    pub(crate) async fn agreement(
        &self,
        key: &str,
        plugin_id: &str,
    ) -> Result<AgreementState, CoreError> {
        check_id(plugin_id).map_err(invalid)?;
        let app = match self.shared.web_app(key, plugin_id).await? {
            Asked::App(app) => app,
            Asked::OlderServer => return Ok(AgreementState::Covered),
        };
        if self.shared.not_shown(&app).is_some() || self.shared.agreements.agreed(key, plugin_id)? {
            return Ok(AgreementState::Covered);
        }
        Ok(AgreementState::NeedsAgreement {
            info: info_of(&app),
        })
    }

    /// Agrees to `plugin_id`'s screen on `key`.
    pub(crate) fn agree(&self, key: &str, plugin_id: &str) -> Result<(), CoreError> {
        check_id(plugin_id).map_err(invalid)?;
        let names = self.shared.names(key, plugin_id);
        self.shared.agreements.agree(key, plugin_id, names)
    }

    pub(crate) fn plugin_settings(&self) -> Result<Vec<PluginSetting>, CoreError> {
        self.shared.agreements.plugin_settings()
    }

    /// Forgets the agreement to `plugin_id`'s screen on `key`; its dialog
    /// setting stays. The app closes its open views.
    pub(crate) fn forget(&self, key: &str, plugin_id: &str) -> Result<(), CoreError> {
        self.shared.agreements.forget(key, plugin_id)
    }

    pub(crate) fn set_dialogs_allowed(
        &self,
        key: &str,
        plugin_id: &str,
        allowed: bool,
    ) -> Result<(), CoreError> {
        check_id(plugin_id).map_err(invalid)?;
        let names = self.shared.names(key, plugin_id);
        self.shared
            .agreements
            .set_dialogs_allowed(key, plugin_id, allowed, names)
    }

    pub(crate) fn storages(&self) -> Result<Vec<WebStorage>, CoreError> {
        self.shared.agreements.storages()
    }

    /// Forgets a storage's record and its pages' notes; the app has
    /// emptied the storage.
    pub(crate) fn forget_storage(&self, storage_id: &str) -> Result<(), CoreError> {
        // The notes first: a storage id that names no storage is refused
        // there, and the record stays while a note does.
        self.shared.notes.forget_storage(storage_id)?;
        self.shared.agreements.forget_storage(storage_id)
    }

    /// Keeps `note` for the place `channel:<id>` of the open web view
    /// `view_id`, with its web files' hash; the place's older note goes.
    pub(crate) fn save_note(
        &self,
        view_id: &str,
        place: &str,
        note: &str,
    ) -> Result<(), CoreError> {
        let (storage_id, files) = self.shared.noted(view_id, place)?;
        self.shared.notes.save(&storage_id, place, &files, note)
    }

    /// The note kept for the place of the open web view `view_id`, if it
    /// was made with the same web files in the last 30 days; one that
    /// wasn't is deleted.
    pub(crate) fn load_note(
        &self,
        view_id: &str,
        place: &str,
    ) -> Result<Option<String>, CoreError> {
        let (storage_id, files) = self.shared.noted(view_id, place)?;
        self.shared.notes.load(&storage_id, place, &files)
    }

    /// Deletes the note kept for `place` in the storage `storage_id`.
    pub(crate) fn drop_note(&self, storage_id: &str, place: &str) -> Result<(), CoreError> {
        self.shared.notes.forget(storage_id, place)
    }

    /// The bridge script for `view_id`'s page, with the app's start
    /// settings. Their `session`, if any, is kept for the page to fetch
    /// once, never put in the script.
    pub(crate) fn init_script(&self, view_id: &str, start_json: &str) -> Result<String, CoreError> {
        let start = bridge::init_script(start_json)?;
        let mut state = self.shared.lock();
        let view = state
            .views
            .get_mut(view_id)
            .ok_or_else(|| invalid("that view isn't open"))?;
        view.session = start.session;
        Ok(start.script)
    }

    /// A message from the page, as the bridge wrote it; one for a closed
    /// view, or one the core doesn't take, is dropped.
    pub(crate) fn input(&self, view_id: &str, json: &str) {
        let message = match bridge::read_message(json) {
            Ok(message) => message,
            Err(why) => {
                tracing::debug!(view = %view_id, why, "a page message was refused");
                return;
            }
        };
        let mut state = self.shared.lock();
        let Some(view) = state.views.get_mut(view_id) else {
            tracing::debug!(view = %view_id, "a page message for a closed view");
            return;
        };
        let item = match message {
            PageMessage::Send { name, data_json } => Outgoing::Event { name, data_json },
            PageMessage::Error(text) => {
                let now = Instant::now();
                if view
                    .last_report
                    .is_some_and(|at| now.duration_since(at) < VIEW_ERROR_REPORT_EVERY)
                {
                    tracing::debug!(view = %view_id, "a page error dropped: one went out recently");
                    return;
                }
                view.last_report = Some(now);
                Outgoing::Error(text)
            }
        };
        if view.outgoing.try_send(item).is_err() {
            tracing::warn!(view = %view_id, "a view's outgoing queue is full; a message was dropped");
        }
    }

    /// Hands the page `view_id` a file the viewer picked: a token that
    /// serves it to that view, at `/_opencord/picked/<token>`, until it's
    /// [`PICKED_FOR`] old.
    pub(crate) fn pick(&self, view_id: &str, path: &str) -> Result<PickedFile, CoreError> {
        let path = PathBuf::from(path);
        let metadata = std::fs::metadata(&path).map_err(|error| CoreError::Storage {
            message: error.to_string(),
        })?;
        if !metadata.is_file() {
            return Err(invalid("only a file can be picked"));
        }
        let name = path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_default();
        let token = random_token()?;
        let mut state = self.shared.lock();
        if !state.views.contains_key(view_id) {
            return Err(invalid("that view isn't open"));
        }
        let now = Instant::now();
        state
            .picked
            .retain(|_, picked| now.duration_since(picked.at) < PICKED_FOR);
        if state.picked.len() >= MAX_PICKED {
            return Err(invalid(format!(
                "at most {MAX_PICKED} picked files wait to be read"
            )));
        }
        state.picked.insert(
            token.clone(),
            Picked {
                view_id: view_id.to_owned(),
                path,
                at: now,
            },
        );
        let content_type = match super::web::policy::content_type(&name) {
            super::web::policy::OCTET_STREAM => String::new(),
            known => known.split(';').next().unwrap_or_default().to_owned(),
        };
        Ok(PickedFile {
            token,
            name,
            content_type,
            size: metadata.len(),
        })
    }

    /// Uploads the file at `path` for the page `view_id`; the server script
    /// hears `file_uploaded`. A temporary file of the bridge's (under
    /// `<data>/plugins/uploads/`) is deleted afterwards, whatever happened.
    pub(crate) async fn upload(
        &self,
        view_id: &str,
        path: String,
    ) -> Result<UploadedFile, CoreError> {
        let place = {
            let state = self.shared.lock();
            state
                .views
                .get(view_id)
                .map(|view| (view.key.clone(), view.server_id))
        };
        let temporary = Path::new(&path).starts_with(self.shared.plugins_dir.join("uploads"));
        let result = match place {
            None => Err(invalid("that view isn't open")),
            Some((_, None)) => Err(CoreError::NotConnected),
            Some((key, Some(server_view))) => {
                self.shared
                    .transport
                    .upload(&key, server_view, path.clone())
                    .await
            }
        };
        if temporary && let Err(error) = tokio::fs::remove_file(&path).await {
            tracing::warn!(view = %view_id, kind = ?error.kind(), "an upload's temporary file couldn't be removed");
        }
        let (name, size) = result.inspect_err(|error| {
            tracing::info!(view = %view_id, ?error, "a view's upload failed");
        })?;
        Ok(UploadedFile { name, size })
    }

    /// Answers what the page `view_id` asked for: see [`serve`].
    pub(crate) async fn fetch(
        &self,
        view_id: &str,
        url: &str,
    ) -> Result<WebAppResponse, CoreError> {
        serve::fetch(&self.shared, view_id, url).await
    }

    /// Closes a view: the server hears it, and nothing more arrives for it.
    pub(crate) fn close(&self, view_id: &str) {
        let Some(view) = self.shared.remove(view_id) else {
            return;
        };
        if let Some(server_id) = view.server_id {
            self.shared.close_on_server(&view.key, server_id);
        }
    }

    /// The app removed the server: its views end without a word to it.
    pub(crate) fn close_server(&self, key: &str) {
        let ids: Vec<String> = {
            let mut state = self.shared.lock();
            state.assets.retain(|(server, _), _| server != key);
            state.expected.retain(|(server, _), _| server != key);
            state.channel_plugins.retain(|(server, _), _| server != key);
            state.session_plugins.retain(|(server, _), _| server != key);
            state.avatars.retain(|(server, _), _| server != key);
            state.plugin_names.retain(|(server, _), _| server != key);
            state.server_names.remove(key);
            state
                .views
                .iter()
                .filter(|(_, view)| view.key == key)
                .map(|(id, _)| id.clone())
                .collect()
        };
        for id in ids {
            self.shared.remove(&id);
        }
    }

    /// The server answered `OpenView`: what arrives for that view before
    /// `open` claims it is kept. Called by the connection, in order with
    /// its events.
    pub(crate) fn expect(&self, key: &str, server_id: i64) {
        let mut state = self.shared.lock();
        let at = (key.to_owned(), server_id);
        if state.expected.contains_key(&at) {
            // Something came for it before the answer: keep it.
            return;
        }
        if state.expected.len() >= MAX_EXPECTED {
            tracing::warn!(
                view = server_id,
                "too many views opening at once; one won't hear what came early"
            );
            return;
        }
        state.expected.insert(at, Vec::new());
    }

    pub(crate) fn on_message(&self, key: &str, message: proto::ViewMessage) {
        let mut state = self.shared.lock();
        let at = (key.to_owned(), message.view_id);
        if let Some(early) = state.early_for(&at) {
            if early.len() < MAX_EARLY {
                early.push(Early::Message {
                    name: message.name,
                    data_json: message.data_json,
                });
            }
            return;
        }
        let id = state.by_server.get(&at).cloned();
        drop(state);
        match id {
            Some(id) => self
                .shared
                .emit(&id, bridge::event_json(&message.name, &message.data_json)),
            None => tracing::debug!(
                view = message.view_id,
                "a message for a view that isn't open"
            ),
        }
    }

    pub(crate) fn on_closed(&self, key: &str, closed: proto::ViewClosed) {
        let reason = close_reason(closed.reason);
        let mut state = self.shared.lock();
        let at = (key.to_owned(), closed.view_id);
        if let Some(early) = state.early_for(&at) {
            early.push(Early::Closed(reason));
            return;
        }
        let id = state.by_server.get(&at).cloned();
        drop(state);
        let Some(id) = id else { return };
        if self.shared.remove(&id).is_some() {
            tracing::info!(view = closed.view_id, ?reason, "the server closed a view");
            self.shared.emit(&id, closed_json(reason));
        }
    }

    /// New files for a plugin's open views on `key` (an update or a dev
    /// push): each page reloads, served the new files with its old policy.
    pub(crate) fn on_scripts(&self, key: &str, update: proto::ViewScriptsUpdate) {
        self.shared
            .remember_assets(key, &update.plugin_id, &update.files);
        let files = web_files(&update.files);
        let ids: Vec<String> = {
            let mut state = self.shared.lock();
            state
                .views
                .iter_mut()
                .filter(|(_, view)| view.key == key && view.plugin_id == update.plugin_id)
                .map(|(id, view)| {
                    view.files = files.clone();
                    id.clone()
                })
                .collect()
        };
        for id in ids {
            self.shared.emit(&id, bridge::RELOAD.to_owned());
        }
    }

    /// The connection to `key` dropped: what was waiting to be claimed is
    /// gone with its session.
    pub(crate) fn on_lost(&self, key: &str) {
        self.shared
            .lock()
            .expected
            .retain(|(server, _), _| server != key);
    }

    /// The connection to `key` is up: after a new session (`fresh`) each
    /// view opens again on the server, keeping its page.
    pub(crate) fn on_session(&self, key: &str, fresh: bool) {
        if !fresh {
            return;
        }
        let mut state = self.shared.lock();
        state.expected.retain(|(server, _), _| server != key);
        state.by_server.retain(|(server, _), _| server != key);
        state.assets.retain(|(server, _), _| server != key);
        let mut ids = Vec::new();
        for (id, view) in state.views.iter_mut().filter(|(_, view)| view.key == key) {
            view.server_id = None;
            view.attempt += 1;
            ids.push((id.clone(), view.attempt));
        }
        drop(state);
        for (id, attempt) in ids {
            let shared = self.shared.clone();
            self.shared
                .runtime
                .spawn(async move { shared.reopen(id, attempt).await });
        }
    }
}

impl State {
    /// Where what arrives for the server's view `at` waits, if it's a view
    /// being opened: one the server answered for, or, while an `OpenView`
    /// of that server is on its way, one not known yet.
    fn early_for(&mut self, at: &(String, i64)) -> Option<&mut Vec<Early>> {
        let unknown = !self.expected.contains_key(at) && !self.by_server.contains_key(at);
        let opening = self.opening.get(&at.0).is_some_and(|n| *n > 0);
        if unknown && opening && self.expected.len() < MAX_EXPECTED {
            self.expected.insert(at.clone(), Vec::new());
        }
        self.expected.get_mut(at)
    }
}

/// An `OpenView` on its way to `key`, counted in `State::opening` until
/// dropped.
struct Opening<'a> {
    shared: &'a Shared,
    key: String,
}

impl<'a> Opening<'a> {
    fn new(shared: &'a Shared, key: &str) -> Self {
        *shared.lock().opening.entry(key.to_owned()).or_default() += 1;
        Self {
            shared,
            key: key.to_owned(),
        }
    }
}

impl Drop for Opening<'_> {
    fn drop(&mut self) {
        let mut state = self.shared.lock();
        if let Some(count) = state.opening.get_mut(&self.key) {
            *count = count.saturating_sub(1);
            if *count == 0 {
                state.opening.remove(&self.key);
            }
        }
    }
}

impl Shared {
    fn lock(&self) -> MutexGuard<'_, State> {
        lock(&self.state)
    }

    fn platform(&self) -> ViewPlatform {
        *lock(&self.platform)
    }

    fn new_id(&self) -> String {
        self.next_id.fetch_add(1, Ordering::Relaxed).to_string()
    }

    /// The plugin of a channel or a session, from the server's events.
    fn plugin_of(&self, key: &str, at: &At) -> Result<String, CoreError> {
        let state = self.lock();
        let found = match at {
            At::Channel(channel_id) => state.channel_plugins.get(&(key.to_owned(), *channel_id)),
            At::Activity { session_id, .. } => {
                state.session_plugins.get(&(key.to_owned(), *session_id))
            }
        };
        let plugin_id = found
            .cloned()
            .ok_or_else(|| invalid("that isn't a plugin channel or activity on this server"))?;
        check_id(&plugin_id).map_err(invalid)?;
        Ok(plugin_id)
    }

    /// `GetPluginWebApp`, remembering the plugin's name.
    async fn web_app(&self, key: &str, plugin_id: &str) -> Result<Asked, CoreError> {
        let request = Request::GetPluginWebApp(proto::GetPluginWebApp {
            plugin_id: plugin_id.to_owned(),
        });
        match self.transport.request(key, request).await {
            Ok(Response::PluginWebApp(app)) if app.plugin_id == plugin_id => {
                self.lock()
                    .plugin_names
                    .insert((key.to_owned(), plugin_id.to_owned()), app.name.clone());
                Ok(Asked::App(app))
            }
            Ok(_) => Err(CoreError::Connection {
                message: "the server sent an unexpected response".to_owned(),
            }),
            Err(CoreError::Server { code, message, .. })
                if code == ErrorCode::InvalidArgument && message == UNKNOWN_REQUEST =>
            {
                Ok(Asked::OlderServer)
            }
            Err(error) => Err(error),
        }
    }

    /// Why `app` isn't shown on this device, if it isn't.
    fn not_shown(&self, app: &proto::PluginWebApp) -> Option<ViewOpen> {
        if app.api < WEB_API {
            Some(ViewOpen::NeedsUpdate {
                view_id: self.new_id(),
            })
        } else if app.api > WEB_API {
            Some(ViewOpen::TooOld {
                view_id: self.new_id(),
            })
        } else if app.entry.is_empty() {
            Some(ViewOpen::NoScreen {
                view_id: self.new_id(),
            })
        } else {
            None
        }
    }

    /// The names a settings row shows; empty when not known yet.
    fn names(&self, key: &str, plugin_id: &str) -> Names {
        let state = self.lock();
        Names {
            plugin_name: state
                .plugin_names
                .get(&(key.to_owned(), plugin_id.to_owned()))
                .cloned()
                .unwrap_or_default(),
            server_name: state.server_names.get(key).cloned().unwrap_or_default(),
        }
    }

    async fn open_on_server(&self, key: &str, at: &At) -> Result<proto::ViewOpened, CoreError> {
        let request = Request::OpenView(proto::OpenView {
            place: Some(proto::ViewPlace {
                kind: Some(at.wire()),
            }),
            platform: self.platform().as_str().to_owned(),
        });
        let _opening = Opening::new(self, key);
        match self.transport.request(key, request).await? {
            Response::ViewOpened(opened) => Ok(opened),
            _ => Err(CoreError::Connection {
                message: "the server sent an unexpected response".to_owned(),
            }),
        }
    }

    /// A view opened on the server that won't be shown here.
    fn abandon(&self, key: &str, server_id: i64) {
        self.lock().expected.remove(&(key.to_owned(), server_id));
        self.close_on_server(key, server_id);
    }

    fn close_on_server(&self, key: &str, server_id: i64) {
        let transport = self.transport.clone();
        let request = Request::CloseView(proto::CloseView { view_id: server_id });
        let key = key.to_owned();
        self.runtime.spawn(async move {
            if let Err(error) = transport.request(&key, request).await {
                // The server closes it with the session anyway.
                tracing::debug!(
                    view = server_id,
                    ?error,
                    "a view couldn't be closed on the server"
                );
            }
        });
    }

    /// Ties the server's view to the core's, and hands the page what came
    /// before. False when the view closed meanwhile.
    fn claim(&self, id: &str, key: &str, server_id: i64) -> bool {
        let mut state = self.lock();
        let early = state
            .expected
            .remove(&(key.to_owned(), server_id))
            .unwrap_or_default();
        let Some(view) = state.views.get_mut(id) else {
            drop(state);
            self.close_on_server(key, server_id);
            return false;
        };
        view.server_id = Some(server_id);
        state
            .by_server
            .insert((key.to_owned(), server_id), id.to_owned());
        drop(state);
        let mut closed = None;
        for item in early {
            match item {
                Early::Message { name, data_json } => {
                    self.emit(id, bridge::event_json(&name, &data_json));
                }
                Early::Closed(reason) => closed = Some(reason),
            }
        }
        if let Some(reason) = closed
            && self.remove(id).is_some()
        {
            self.emit(id, closed_json(reason));
            return false;
        }
        true
    }

    /// The storage and web files' hash a note of `view_id`'s page for
    /// `place` is kept under: the view must be open, and `place` its
    /// channel. An activity's view keeps no note.
    fn noted(&self, view_id: &str, place: &str) -> Result<(String, String), CoreError> {
        let channel = notes::channel_of(place)?;
        let state = self.lock();
        let view = state
            .views
            .get(view_id)
            .ok_or_else(|| invalid("that view isn't open"))?;
        if view.at != At::Channel(channel) {
            return Err(invalid("a note's place is its view's channel"));
        }
        let mut lines = Sha256::new();
        for (path, known) in &view.files {
            lines.update(format!("{path}\t{}\n", known.sha256));
        }
        Ok((view.host.clone(), hex::encode(lines.finalize())))
    }

    /// Where every view's life ends: its maps' entries and its picked
    /// files' tokens go.
    fn remove(&self, id: &str) -> Option<Open> {
        let mut state = self.lock();
        let view = state.views.remove(id)?;
        if let Some(server_id) = view.server_id {
            state.by_server.remove(&(view.key.clone(), server_id));
        }
        state.picked.retain(|_, picked| picked.view_id != id);
        Some(view)
    }

    /// Opens `id` again on a new session (its `attempt`). Refused, the view
    /// ends: for an activity with `activity_ended` or `left_call`, else
    /// `unavailable`. While this device is getting back into the call, a
    /// refusal for not being in it is tried again. Cut off again, it waits
    /// for the next session.
    async fn reopen(self: Arc<Self>, id: String, attempt: u64) {
        let Some((key, at)) = self
            .lock()
            .views
            .get(&id)
            .map(|view| (view.key.clone(), view.at.clone()))
        else {
            return;
        };
        let began = Instant::now();
        let opened = loop {
            let error = match self.open_on_server(&key, &at).await {
                Ok(opened) => break opened,
                Err(CoreError::NotConnected | CoreError::Timeout) => return,
                Err(error) => error,
            };
            let reason = match (&at, &error) {
                (At::Activity { .. }, CoreError::Server { code, .. })
                    if *code == ErrorCode::NotFound =>
                {
                    CloseReason::ActivityEnded
                }
                (At::Activity { channel_id, .. }, CoreError::Server { code, .. })
                    if *code == ErrorCode::Forbidden =>
                {
                    let rejoining =
                        self.transport.in_call(&key, *channel_id) && began.elapsed() < REJOIN_GRACE;
                    if rejoining {
                        tokio::time::sleep(REOPEN_RETRY).await;
                        let current = self.lock().views.get(&id).map(|view| view.attempt);
                        if current != Some(attempt) {
                            // Closed, or a newer session opens it.
                            return;
                        }
                        continue;
                    }
                    CloseReason::LeftCall
                }
                _ => CloseReason::Unavailable,
            };
            tracing::info!(view = %id, ?error, "a view couldn't be opened again");
            if self.remove(&id).is_some() {
                self.emit(&id, closed_json(reason));
            }
            return;
        };
        let same_plugin = self
            .lock()
            .views
            .get(&id)
            .is_some_and(|view| view.plugin_id == opened.plugin_id);
        if !same_plugin || opened.api != WEB_API {
            self.abandon(&key, opened.view_id);
            if self.remove(&id).is_some() {
                self.emit(&id, closed_json(CloseReason::Unavailable));
            }
            return;
        }
        self.remember_assets(&key, &opened.plugin_id, &opened.files);
        let files = web_files(&opened.files);
        let reload = {
            let mut state = self.lock();
            match state.views.get_mut(&id) {
                Some(view) => {
                    let changed = view.files != files;
                    view.files = files;
                    changed
                }
                None => false,
            }
        };
        if self.claim(&id, &key, opened.view_id) {
            if reload {
                self.emit(&id, bridge::RELOAD.to_owned());
            }
            tracing::info!(view = %id, "view opened again on a new session");
        }
    }

    /// One file of the plugin's package by its hash: the cached copy, or
    /// the server's through the assets route, then cached.
    async fn file(
        &self,
        key: &str,
        plugin_id: &str,
        file: &proto::PluginFileRef,
    ) -> Result<Vec<u8>, String> {
        check_path(&file.path)?;
        let sha256 = &file.sha256;
        if sha256.len() != 64
            || !sha256
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        {
            return Err(format!("{} has no valid hash", file.path));
        }
        let cached = self.cache_dir.join(sha256);
        match tokio::fs::read(&cached).await {
            Ok(bytes) if hash_of(bytes.clone()).await == *sha256 => return Ok(bytes),
            Ok(_) => {
                tracing::warn!("a cached plugin file didn't match its hash; fetching it again")
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => {
                tracing::warn!(kind = ?error.kind(), "a cached plugin file couldn't be read; fetching it again")
            }
        }
        let path = format!("/plugins/{plugin_id}/assets/{}?v={sha256}", file.path);
        let limit = usize::try_from(file.size_bytes)
            .unwrap_or(usize::MAX)
            .saturating_add(1);
        let response = self
            .transport
            .get(key, path, limit)
            .await
            .map_err(|error| format!("{} couldn't be fetched: {error}", file.path))?;
        if response.status != 200 {
            return Err(format!(
                "{} couldn't be fetched (HTTP {})",
                file.path, response.status
            ));
        }
        if hash_of(response.body.clone()).await != *sha256 {
            return Err(format!("{} doesn't match its hash", file.path));
        }
        if let Err(error) = write_aside(&cached, &response.body).await {
            // Only a cache: the next open fetches it again.
            tracing::warn!(kind = ?error.kind(), "a plugin file couldn't be cached");
        }
        Ok(response.body)
    }

    fn emit(&self, view_id: &str, json: String) {
        let outputs = lock(&self.outputs);
        if let Some(sender) = outputs.as_ref()
            && sender
                .send(ViewOutput {
                    view_id: view_id.to_owned(),
                    json,
                })
                .is_err()
        {
            tracing::debug!("view output with nobody listening");
        }
    }

    /// The only batch of a phone's view, which never runs: the phone's
    /// renderer shows "too old" for it until web apps reach the phone.
    fn emit_alone(&self, id: &str, op: Patch) {
        let batch = Batch {
            view: id.to_owned(),
            seq: 1,
            ops: vec![op],
        };
        match serde_json::to_string(&batch) {
            Ok(json) => self.emit(id, json),
            Err(error) => tracing::error!(view = %id, %error, "a view's batch couldn't be written"),
        }
    }

    fn server_view(&self, id: &str) -> Option<(String, i64)> {
        let state = self.lock();
        let view = state.views.get(id)?;
        Some((view.key.clone(), view.server_id?))
    }

    /// Sends a view's events and reports in order, while it lives.
    async fn send_out(shared: Weak<Shared>, id: String, mut queue: mpsc::Receiver<Outgoing>) {
        while let Some(item) = queue.recv().await {
            let Some(shared) = shared.upgrade() else {
                return;
            };
            let Some((key, server_id)) = shared.server_view(&id) else {
                tracing::debug!(view = %id, "a view's event dropped while it isn't open on the server");
                continue;
            };
            let request = match item {
                Outgoing::Event { name, data_json } => {
                    Request::SendViewEvent(proto::SendViewEvent {
                        view_id: server_id,
                        name,
                        data_json,
                    })
                }
                Outgoing::Error(text) => Request::ReportViewError(proto::ReportViewError {
                    view_id: server_id,
                    text: text.chars().take(VIEW_ERROR_REPORT_MAX_CHARS).collect(),
                }),
            };
            if let Err(error) = shared.transport.request(&key, request).await {
                tracing::info!(view = %id, ?error, "a view's message was refused");
            }
        }
    }
}

/// The `web/` files of `files`, by path, with their hashes and sizes.
fn web_files(files: &[proto::PluginFileRef]) -> BTreeMap<String, Known> {
    files
        .iter()
        .filter(|file| file.path.starts_with("web/"))
        .map(|file| {
            let known = Known {
                sha256: file.sha256.clone(),
                size: file.size_bytes,
            };
            (file.path.clone(), known)
        })
        .collect()
}

fn info_of(app: &proto::PluginWebApp) -> WebAppInfo {
    WebAppInfo {
        plugin_id: app.plugin_id.clone(),
        name: app.name.clone(),
        author: app.author.clone(),
        icon_hash: (!app.icon_hash.is_empty()).then(|| app.icon_hash.clone()),
        verified: app.verified,
    }
}

fn close_reason(reason: i32) -> CloseReason {
    match proto::ViewCloseReason::try_from(reason) {
        Ok(proto::ViewCloseReason::PluginStopped) => CloseReason::PluginStopped,
        Ok(proto::ViewCloseReason::LostAccess) => CloseReason::LostAccess,
        Ok(proto::ViewCloseReason::ChannelDeleted) => CloseReason::ChannelDeleted,
        Ok(proto::ViewCloseReason::ActivityEnded) => CloseReason::ActivityEnded,
        Ok(proto::ViewCloseReason::LeftCall) => CloseReason::LeftCall,
        _ => CloseReason::Unavailable,
    }
}

/// `{"t":"state","state":"closed","reason":…}` with the wire's name for
/// `reason`.
fn closed_json(reason: CloseReason) -> String {
    let name = serde_json::to_value(reason)
        .ok()
        .and_then(|value| value.as_str().map(str::to_owned))
        .unwrap_or_else(|| "unavailable".to_owned());
    bridge::closed_json(&name)
}

/// A one-use token: 16 random bytes as hex.
fn random_token() -> Result<String, CoreError> {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes).map_err(|error| CoreError::Storage {
        message: format!("no randomness for a token: {error}"),
    })?;
    Ok(hex::encode(bytes))
}

/// A plugin id goes into a URL, a host and a folder name.
fn check_id(id: &str) -> Result<(), String> {
    let fine = !id.is_empty()
        && id.len() <= 64
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-');
    fine.then_some(())
        .ok_or_else(|| "the plugin's id isn't valid".to_owned())
}

/// A package path goes into a URL unencoded, so only plain names pass.
fn check_path(path: &str) -> Result<(), String> {
    let plain = path
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-' | b'/'));
    let segments_fine = path
        .split('/')
        .all(|part| !part.is_empty() && part != "." && part != "..");
    (plain && segments_fine && path.len() <= 200)
        .then_some(())
        .ok_or_else(|| format!("{path:?} isn't a path this app loads"))
}

/// Lowercase hex SHA-256, worked out off the runtime's threads.
async fn hash_of(bytes: Vec<u8>) -> String {
    let hashed = tokio::task::spawn_blocking(move || hex::encode(Sha256::digest(&bytes))).await;
    hashed.unwrap_or_default()
}

/// Writes `bytes` next to `path`, then renames it there.
async fn write_aside(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        tokio::fs::create_dir_all(dir).await?;
    }
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let n = NEXT.fetch_add(1, Ordering::Relaxed);
    let aside = path.with_extension(format!("part{}-{n}", std::process::id()));
    tokio::fs::write(&aside, bytes).await?;
    tokio::fs::rename(&aside, path).await
}

fn invalid(message: impl Into<String>) -> CoreError {
    CoreError::InvalidInput {
        message: message.into(),
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}
