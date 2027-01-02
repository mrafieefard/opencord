//! The client: an identity, the saved servers, and one connection task per
//! server. Every event from every server arrives on one channel.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError, RwLock, Weak};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use futures_util::future::BoxFuture;
use opencord_common::address::{
    AddressError, DEFAULT_PORT, Fingerprint, InviteLink, OwnerLink, ServerAddress,
    format_fingerprint, is_link, parse_fingerprint,
};
use opencord_proto::v1 as proto;
use prost::Message as _;
use proto::request::Kind as Request;
use proto::response::Result as Response;
use tokio::runtime::Handle;
use tokio::sync::{broadcast, mpsc, oneshot};

use crate::api::types::{
    ActivitySession, AddServerOutcome, AgreementState, AttachmentVariant, AudioSettings, Ban,
    CameraStarted, Channel, ChannelChanges, ChannelKind, ChannelPosition, CoreError, CoreEvent,
    CoreEventPayload, CreatedPluginDevToken, ErrorCode, HotkeyBinding, HotkeySupport, IdentityInfo,
    Invite, KeyWords, MediaEvent, MediaHandle, Member, Message, OutgoingFile, OverwriteTargetKind,
    OwnDevice, PermissionOverwrite, PickedFile, PlaybackItem, Plugin, PluginConfigValue,
    PluginDevToken, PluginLogLine, PluginReview, PluginSetting, PresenceStatus,
    PrivacySettingsData, PrivateContact, PrivateEvent, PrivateMessage, PrivateOpened,
    PrivateSettings, Role, RoleChanges, S3Config, ScreenProblem, ScreenShareRequest,
    ScreenShareStarted, ScreenStream, Server, ServerChanges, ServerInfo, SharedServer, SoundDraft,
    SoundSelection, SoundboardSound, SoundboardSoundChanges, StorageInfo, StorageTestResult,
    StorageTestTarget, StreamSourceKind, UploadSettings, UploadedFile, User, VideoWant, ViewOpen,
    VoiceCue, VoiceDraft, VoiceFocus, VoiceSettings, VoiceSettingsChanges, VoiceState,
    WebAppResponse, WebStorage,
};
use crate::artwork::ArtworkCache;
use crate::attachments::cache::{self, MediaCache};
use crate::attachments::download::{self, Downloads};
use crate::attachments::transfer::Transfers;
use crate::attachments::upload::{self, Uploads};
use crate::avatars::Avatars;
use crate::connection::{
    self, Clocks, Command, Connection, Context, Credentials, Established, HandshakeError,
    MediaTokens, Route, Routes,
};
use crate::convert;
use crate::http::{HttpResponse, MediaHttp};
use crate::identity::Identity;
use crate::media::{self, Media, MediaNotice, MediaOptions};
use crate::music_listening::MusicListening;
use crate::now_playing::{NowPlaying, Player};
use crate::private::actions;
use crate::private::outbox::{self, SendOptions};
use crate::private::own_devices;
use crate::private::service::{PrivateService, Transport, parse_hex};
use crate::private::trust;
use crate::soundboard::Soundboard;
use crate::store::{SavedServer, Store, StoreError};
use crate::views::client::{ViewTransport, Views};
use crate::voice::VoiceServer;
use crate::voice_message::player::VoicePlayer;
use crate::voice_message::recorder::{TapEngine, VoiceRecorder};
use opencord_media::hotkeys::Hotkeys;
use proto::private_payload::Body as PayloadBody;

/// Voice server updates kept for a slow listener.
mod calls;

use calls::{Call, MAX_FOCUS_CALLS, Voice};

const VOICE_SERVER_BACKLOG: usize = 16;
/// A rejoin told to slow down tries this many times in all, waiting at
/// least [`REJOIN_WAIT`] between tries.
const REJOIN_TRIES: u32 = 5;
const REJOIN_WAIT: Duration = Duration::from_secs(1);
/// Sending this device's mute, deafen and camera again, after an update
/// that didn't reach the server: first after this long, doubling...
const SELF_SYNC_MIN: Duration = Duration::from_secs(1);
/// ...up to this.
const SELF_SYNC_MAX: Duration = Duration::from_secs(15);
/// How often this device's idle time is looked at while in voice, and how
/// often the server hears it again while away (§12, AFK moves).
const IDLE_CHECK_EVERY: Duration = Duration::from_secs(5);
const IDLE_REPEAT_EVERY: Duration = Duration::from_secs(60);
/// How often the wall clock is compared with a timer, and how far it must
/// run ahead to mean the computer slept (§12: rejoin after sleep).
const WAKE_CHECK_EVERY: Duration = Duration::from_secs(2);
const SLEEP_GAP: Duration = Duration::from_secs(5);

#[derive(Clone)]
pub struct Client {
    inner: Arc<Inner>,
}

struct Inner {
    runtime: Handle,
    /// Where connection tasks send events; the client looks at each before
    /// passing it on.
    events: mpsc::UnboundedSender<CoreEvent>,
    /// Events for the app.
    outward: mpsc::UnboundedSender<CoreEvent>,
    voice_servers: broadcast::Sender<VoiceServer>,
    store: Arc<Mutex<Store>>,
    credentials: RwLock<Option<Credentials>>,
    connections: Mutex<HashMap<String, Connection>>,
    voice: Mutex<Voice>,
    /// Voice media, once the app turned it on.
    media: OnceLock<Media>,
    /// The system's global hotkeys, once the app asked for some.
    hotkeys: tokio::sync::Mutex<Option<Hotkeys>>,
    /// Each server's media token, kept by its connection.
    media_tokens: MediaTokens,
    /// How each server was last reached.
    routes: Routes,
    soundboard: Arc<Soundboard>,
    artwork: Arc<ArtworkCache>,
    avatars: Arc<Avatars>,
    clocks: Clocks,
    /// How this person hears music, kept for media that starts later.
    music_listening: Mutex<MusicListening>,
    data_dir: PathBuf,
    transfers: Transfers,
    uploads: Arc<Uploads>,
    downloads: Downloads,
    /// Attachments kept on this device, once the app gave the cache's key.
    media_cache: RwLock<Option<Arc<MediaCache>>>,
    voice_recorder: VoiceRecorder,
    now_playing: Arc<NowPlaying>,
    voice_player: Arc<VoicePlayer>,
    media_player: Arc<crate::media_player::CoreMediaPlayer>,
    private: PrivateService,
    views: Views,
    /// What `Identify` lists in `features`; the desktop adds
    /// `"plugin_channels"` before connecting.
    features: RwLock<Vec<String>>,
}

/// `Identify.features` until the app says otherwise.
const DEFAULT_FEATURES: &[&str] = &["plugin_users"];
/// At most this many features, each 1 to 32 of `[a-z_]`.
const MAX_FEATURES: usize = 8;

/// The plugin views' way to the client, held weakly.
impl ViewTransport for ClientTransport {
    fn request(&self, key: &str, kind: Request) -> BoxFuture<'static, Result<Response, CoreError>> {
        Transport::request(self, key, kind)
    }

    fn get(
        &self,
        key: &str,
        path: String,
        limit: usize,
    ) -> BoxFuture<'static, Result<HttpResponse, CoreError>> {
        let client = self.0.upgrade().map(|inner| Client { inner });
        let key = key.to_owned();
        Box::pin(async move {
            let client = client.ok_or(CoreError::NotConnected)?;
            let media = MediaHttp::new(
                Arc::clone(&client.inner.routes),
                Arc::clone(&client.inner.media_tokens),
            );
            media.request(&client, &key, "GET", &path, &[], limit).await
        })
    }

    fn avatar(&self, key: &str, hash: &str) -> BoxFuture<'static, Result<Vec<u8>, CoreError>> {
        let client = self.0.upgrade().map(|inner| Client { inner });
        let (key, hash) = (key.to_owned(), hash.to_owned());
        Box::pin(async move {
            let client = client.ok_or(CoreError::NotConnected)?;
            let path = client.avatar_path(&key, &hash).await?;
            tokio::fs::read(&path)
                .await
                .map_err(|error| CoreError::Storage {
                    message: error.to_string(),
                })
        })
    }

    fn attachment(
        &self,
        key: &str,
        plugin_id: &str,
        attachment_id: i64,
    ) -> BoxFuture<'static, Result<Vec<u8>, CoreError>> {
        let client = self.0.upgrade().map(|inner| Client { inner });
        let (key, plugin_id) = (key.to_owned(), plugin_id.to_owned());
        Box::pin(async move {
            let client = client.ok_or(CoreError::NotConnected)?;
            client
                .attachment_for_page(&key, &plugin_id, attachment_id)
                .await
        })
    }

    fn upload(
        &self,
        key: &str,
        server_view: i64,
        path: String,
    ) -> BoxFuture<'static, Result<(String, u64), CoreError>> {
        let client = self.0.upgrade().map(|inner| Client { inner });
        let key = key.to_owned();
        Box::pin(async move {
            let client = client.ok_or(CoreError::NotConnected)?;
            crate::attachments::view_upload::upload(&client, &key, server_view, path).await
        })
    }

    fn in_call(&self, key: &str, channel_id: i64) -> bool {
        let Some(inner) = self.0.upgrade() else {
            return false;
        };
        let client = Client { inner };
        client.lock_voice().in_call(key, channel_id)
    }
}

/// The private messages service's way to the client, held weakly.
struct ClientTransport(Weak<Inner>);

impl Transport for ClientTransport {
    fn request(
        &self,
        server_key: &str,
        kind: Request,
    ) -> BoxFuture<'static, Result<Response, CoreError>> {
        let client = self.0.upgrade().map(|inner| Client { inner });
        let key = server_key.to_owned();
        Box::pin(async move {
            match client {
                Some(client) => client.request(&key, kind).await,
                None => Err(CoreError::NotConnected),
            }
        })
    }

    fn server_key_for(&self, server_id: &str) -> Option<String> {
        let inner = self.0.upgrade()?;
        Client { inner }
            .lock_store()
            .server_with_id(server_id)
            .map(|saved| saved.key.clone())
    }

    fn server_id_of(&self, server_key: &str) -> Option<String> {
        let inner = self.0.upgrade()?;
        Client { inner }
            .lock_store()
            .server(server_key)
            .and_then(|saved| saved.server_id.clone())
    }

    fn server_name(&self, server_key: &str) -> Option<String> {
        let inner = self.0.upgrade()?;
        Client { inner }
            .lock_store()
            .server(server_key)
            .map(|saved| saved.name.clone())
    }

    fn identity(&self) -> Option<Identity> {
        let inner = self.0.upgrade()?;
        Client { inner }
            .credentials()
            .map(|credentials| credentials.identity)
    }
}

/// The app's id, as its desktop file names it; the system's portals ask for
/// it.
const APP_ID: &str = "dev.opencord.opencord";

impl From<StoreError> for CoreError {
    fn from(error: StoreError) -> Self {
        Self::Storage {
            message: error.to_string(),
        }
    }
}

impl Client {
    /// Opens the local store in `data_dir`. Connection tasks run on
    /// `runtime`; their events arrive on the returned receiver.
    pub fn new(
        data_dir: &Path,
        runtime: Handle,
    ) -> Result<(Self, mpsc::UnboundedReceiver<CoreEvent>), CoreError> {
        let store = Arc::new(Mutex::new(Store::open(data_dir)?));
        let (events, mut incoming) = mpsc::unbounded_channel();
        let (outward, receiver) = mpsc::unbounded_channel();
        let media_tokens = MediaTokens::default();
        let routes = Routes::default();
        let soundboard = Arc::new(Soundboard::new(
            runtime.clone(),
            data_dir,
            Arc::clone(&routes),
            Arc::clone(&media_tokens),
        ));
        let artwork = Arc::new(ArtworkCache::new(
            data_dir,
            MediaHttp::new(Arc::clone(&routes), Arc::clone(&media_tokens)),
        ));
        let avatars = Arc::new(Avatars::new(
            data_dir,
            MediaHttp::new(Arc::clone(&routes), Arc::clone(&media_tokens)),
        ));
        let client = Self {
            inner: Arc::new_cyclic(|weak| Inner {
                runtime: runtime.clone(),
                events,
                outward: outward.clone(),
                voice_servers: broadcast::channel(VOICE_SERVER_BACKLOG).0,
                store,
                credentials: RwLock::new(None),
                connections: Mutex::new(HashMap::new()),
                voice: Mutex::new(Voice::default()),
                media: OnceLock::new(),
                hotkeys: tokio::sync::Mutex::new(None),
                media_tokens: Arc::clone(&media_tokens),
                routes: Arc::clone(&routes),
                soundboard,
                artwork,
                avatars,
                clocks: Clocks::default(),
                music_listening: Mutex::default(),
                data_dir: data_dir.to_owned(),
                transfers: Transfers::new(Arc::clone(&routes), Arc::clone(&media_tokens)),
                uploads: Arc::default(),
                downloads: Downloads::default(),
                media_cache: RwLock::new(None),
                voice_recorder: VoiceRecorder::default(),
                now_playing: Arc::default(),
                voice_player: Arc::default(),
                media_player: Arc::default(),
                private: PrivateService::new(
                    runtime.clone(),
                    data_dir.to_owned(),
                    Arc::new(ClientTransport(weak.clone())),
                ),
                views: Views::new(
                    runtime.clone(),
                    data_dir,
                    Arc::new(ClientTransport(weak.clone())),
                ),
                features: RwLock::new(DEFAULT_FEATURES.iter().map(|f| (*f).to_owned()).collect()),
            }),
        };
        client.spawn_wake_watch();
        let watcher: Weak<Inner> = Arc::downgrade(&client.inner);
        runtime.spawn(async move {
            while let Some(event) = incoming.recv().await {
                if let Some(inner) = watcher.upgrade() {
                    Self { inner }.observe(&event);
                }
                if outward.send(event).is_err() {
                    return;
                }
            }
        });
        Ok((client, receiver))
    }

    /// The identity and display name used for every server.
    pub fn set_identity(&self, identity: Identity, display_name: String) {
        *self
            .inner
            .credentials
            .write()
            .unwrap_or_else(PoisonError::into_inner) = Some(Credentials {
            identity,
            display_name,
            features: Vec::new(),
        });
    }

    /// What `Identify` lists in `features` from the next connection on;
    /// `["plugin_users"]` until called. The desktop adds
    /// `"plugin_channels"`; the phone's facade never calls this, so phones
    /// get no plugin channels before milestone 4.
    /// What this device's plugin views say they're on (§11.4): the phone's
    /// facade sets `Phone` at start; the desktop keeps `Desktop`.
    pub fn set_view_platform(&self, platform: crate::views::ViewPlatform) {
        self.inner.views.set_platform(platform);
    }

    pub fn view_platform(&self) -> crate::views::ViewPlatform {
        self.inner.views.platform()
    }

    pub fn set_plugin_features(&self, features: Vec<String>) -> Result<(), CoreError> {
        let valid = |feature: &String| {
            (1..=32).contains(&feature.len())
                && feature.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
        };
        if features.len() > MAX_FEATURES || !features.iter().all(valid) {
            return Err(invalid_input(format!(
                "at most {MAX_FEATURES} features, each 1 to 32 of a-z and _"
            )));
        }
        *self
            .inner
            .features
            .write()
            .unwrap_or_else(PoisonError::into_inner) = features;
        Ok(())
    }

    /// Every plugin view's batches from now on; an earlier receiver hears
    /// nothing more. A view's first batches can come before
    /// [`Self::view_open`] returns its id: keep what arrives for ids not
    /// known yet.
    pub fn view_outputs(&self) -> mpsc::UnboundedReceiver<crate::views::client::ViewOutput> {
        self.inner.views.outputs()
    }

    /// Opens the plugin channel `channel_id` on server `key`, or says why
    /// it can't open here. No `OpenView` is sent before this device agreed
    /// to the plugin's websites.
    pub async fn view_open(&self, key: &str, channel_id: i64) -> Result<ViewOpen, CoreError> {
        let at = crate::views::client::At::Channel(channel_id);
        self.inner.views.open(key, at).await
    }

    /// Opens the activity session `session_id`, running in the call
    /// `channel_id`, on server `key`; as [`Self::view_open`]. The server
    /// refuses it unless this device is in that call.
    pub async fn view_open_activity(
        &self,
        key: &str,
        session_id: i64,
        channel_id: i64,
        activity_key: &str,
    ) -> Result<ViewOpen, CoreError> {
        let at = crate::views::client::At::Activity {
            session_id,
            channel_id,
            activity_key: activity_key.to_owned(),
        };
        self.inner.views.open(key, at).await
    }

    /// Starts a plugin's activity in the call `channel_id`, which this
    /// device is in; the running session if it already runs there.
    pub async fn start_activity(
        &self,
        key: &str,
        channel_id: i64,
        plugin_id: String,
        activity_key: String,
    ) -> Result<ActivitySession, CoreError> {
        let request = Request::StartActivity(proto::StartActivity {
            channel_id,
            plugin_id,
            activity_key,
        });
        match self.request(key, request).await? {
            Response::ActivitySession(session) => {
                let session = convert::activity_session(session);
                // The session's create event goes through the event task,
                // which can run after this answer: the starter opens the
                // view at once, so the views learn the session here too.
                self.inner.views.observe(
                    key,
                    &CoreEventPayload::ActivitySessionCreate(session.clone()),
                );
                Ok(session)
            }
            other => Err(unexpected(&other)),
        }
    }

    /// Ends an activity session for everyone in its call: its starter, or
    /// a member who may manage the channel.
    pub async fn end_activity(&self, key: &str, session_id: i64) -> Result<(), CoreError> {
        let request = Request::EndActivity(proto::EndActivity { session_id });
        expect_ack(self.request(key, request).await?)
    }

    /// A message from the view's page, as the bridge wrote it.
    pub fn view_input(&self, view_id: &str, json: &str) {
        self.inner.views.input(view_id, json);
    }

    /// Closes the view; nothing more arrives for it.
    pub fn view_close(&self, view_id: &str) {
        self.inner.views.close(view_id);
    }

    /// The cached file of a plugin's asset under `assets/`; an empty
    /// `sha256` takes the hash its views were given, or learns it.
    pub async fn plugin_asset_file(
        &self,
        key: &str,
        plugin_id: &str,
        path: &str,
        sha256: &str,
    ) -> Result<String, CoreError> {
        self.inner
            .views
            .asset_file(key, plugin_id, path, sha256)
            .await
    }

    /// A file holding the image an `image` block's source names (its
    /// source and `version`, as JSON). An `attachment` is refused: it comes
    /// from `attachment_bytes`, through the encrypted cache.
    pub async fn plugin_image_file(
        &self,
        key: &str,
        plugin_id: &str,
        source_json: &str,
    ) -> Result<String, CoreError> {
        self.inner
            .views
            .image_file(key, plugin_id, source_json)
            .await
    }

    /// Uploads the file at `path` for the view's page; the server script
    /// hears `file_uploaded`. A temporary file of the bridge's, under
    /// `<data>/plugins/uploads/`, is deleted afterwards.
    pub async fn view_upload(
        &self,
        view_id: &str,
        path: String,
    ) -> Result<UploadedFile, CoreError> {
        self.inner.views.upload(view_id, path).await
    }

    /// Answers what a view's page asked for.
    pub async fn web_app_fetch(
        &self,
        view_id: &str,
        url: &str,
    ) -> Result<WebAppResponse, CoreError> {
        self.inner.views.fetch(view_id, url).await
    }

    /// The bridge script for a view's page, with the app's start settings.
    pub fn web_app_init_script(
        &self,
        view_id: &str,
        start_json: &str,
    ) -> Result<String, CoreError> {
        self.inner.views.init_script(view_id, start_json)
    }

    /// Hands a view's page a file the viewer picked.
    pub fn web_app_pick(&self, view_id: &str, path: &str) -> Result<PickedFile, CoreError> {
        self.inner.views.pick(view_id, path)
    }

    /// Whether this device agreed to a plugin's websites on `key`.
    pub async fn web_app_agreement(
        &self,
        key: &str,
        plugin_id: &str,
    ) -> Result<AgreementState, CoreError> {
        self.inner.views.agreement(key, plugin_id).await
    }

    /// Agrees to the plugin's screen, as the viewer was told of it.
    pub fn web_app_agree(&self, key: &str, plugin_id: &str) -> Result<(), CoreError> {
        self.inner.views.agree(key, plugin_id)
    }

    pub fn web_app_plugin_settings(&self) -> Result<Vec<PluginSetting>, CoreError> {
        self.inner.views.plugin_settings()
    }

    pub fn web_app_forget(&self, key: &str, plugin_id: &str) -> Result<(), CoreError> {
        self.inner.views.forget(key, plugin_id)
    }

    pub fn web_app_set_dialogs_allowed(
        &self,
        key: &str,
        plugin_id: &str,
        allowed: bool,
    ) -> Result<(), CoreError> {
        self.inner
            .views
            .set_dialogs_allowed(key, plugin_id, allowed)
    }

    pub fn web_app_storages(&self) -> Result<Vec<WebStorage>, CoreError> {
        self.inner.views.storages()
    }

    pub fn web_app_forget_storage(&self, storage_id: &str) -> Result<(), CoreError> {
        self.inner.views.forget_storage(storage_id)
    }

    /// Keeps a note of an open web view's page, for its channel.
    pub fn web_app_save_note(
        &self,
        view_id: &str,
        place: &str,
        note: &str,
    ) -> Result<(), CoreError> {
        self.inner.views.save_note(view_id, place, note)
    }

    /// The note kept for an open web view's channel, if it still fits.
    pub fn web_app_load_note(
        &self,
        view_id: &str,
        place: &str,
    ) -> Result<Option<String>, CoreError> {
        self.inner.views.load_note(view_id, place)
    }

    /// Deletes the note kept for a place of a storage.
    pub fn web_app_drop_note(&self, storage_id: &str, place: &str) -> Result<(), CoreError> {
        self.inner.views.drop_note(storage_id, place)
    }

    pub fn identity_info(&self) -> Option<IdentityInfo> {
        self.credentials().map(|credentials| IdentityInfo {
            public_key_hex: hex::encode(credentials.identity.public_key()),
            fingerprint: credentials.identity.fingerprint(),
        })
    }

    pub fn servers(&self) -> Vec<Server> {
        let store = self.lock_store();
        store
            .servers()
            .iter()
            .map(|saved| server_view(saved, store.pin(&saved.key)))
            .collect()
    }

    /// Starts a connection task for every saved server that has none.
    pub fn connect_saved_servers(&self) {
        let Some(credentials) = self.credentials() else {
            return;
        };
        let saved: Vec<SavedServer> = self.lock_store().servers().to_vec();
        let mut connections = self.lock_connections();
        for server in saved {
            if connections.contains_key(&server.key) {
                continue;
            }
            let Ok(address) = ServerAddress::parse(&server.key) else {
                continue;
            };
            let connection = connection::spawn(
                &self.inner.runtime,
                self.context(server.key.clone(), address, credentials.clone()),
                None,
            );
            connections.insert(server.key, connection);
        }
    }

    /// Adds a server from an invite link or a `host:port` address, with an
    /// optional owner claim token. Unknown self-signed certificates need
    /// the user's trust first (see [`AddServerOutcome::NeedsTrust`]).
    /// Adding a saved server again starts a fresh session, for example to
    /// rejoin with a new invite after a kick, or to claim ownership.
    pub async fn add_server(
        &self,
        link_or_address: &str,
        claim_token: Option<String>,
    ) -> Result<AddServerOutcome, CoreError> {
        let credentials = self.credentials().ok_or(CoreError::NoIdentity)?;
        let target = parse_target(link_or_address)?;
        let key = target.address.to_string();
        let pinned = self.lock_store().pin(&key).or(target.fingerprint);
        let mut opened = match connection::open(&target.address, pinned).await {
            Ok(opened) => opened,
            Err(HandshakeError::Untrusted(presented)) => {
                return Ok(AddServerOutcome::NeedsTrust {
                    address: key,
                    fingerprint: format_fingerprint(&presented),
                });
            }
            Err(error) => return Err(error.into()),
        };
        // A token typed by hand wins over the link's.
        let claim_token = claim_token
            .filter(|token| !token.trim().is_empty())
            .or(target.claim_token);
        let ready =
            connection::identify(&mut opened, &credentials, target.invite_code, claim_token)
                .await?;

        // The same server at another address stays one entry (plan §7.5).
        let server_id = hex::encode(&opened.hello.server_id);
        let known = self.lock_store().server_with_id(&server_id).cloned();
        let (key, address) = match &known {
            Some(known) if known.key != key => (
                known.key.clone(),
                ServerAddress::parse(&known.key).unwrap_or_else(|_| target.address.clone()),
            ),
            _ => (key, target.address.clone()),
        };
        let earlier = self.lock_store().server(&key).cloned();
        let saved = SavedServer {
            key: key.clone(),
            host: address.host.clone(),
            port: address.port,
            name: ready
                .server
                .as_ref()
                .map(|server| server.name.clone())
                .unwrap_or_default(),
            user_id: ready.self_user.as_ref().map(|user| user.id),
            added_at_ms: earlier
                .as_ref()
                .map_or_else(unix_ms, |known| known.added_at_ms),
            server_id: Some(server_id),
            addresses: earlier
                .as_ref()
                .map(|known| known.addresses.clone())
                .unwrap_or_default(),
            ip: earlier.and_then(|known| known.ip),
        };
        // A pin belongs to the address it was made for: an entry reached
        // again by another address keeps its own.
        let pin = pinned
            .map(|_| opened.presented)
            .filter(|_| address == target.address);
        {
            let mut store = self.lock_store();
            if let Some(pin) = &pin {
                store.set_pin(&key, pin)?;
            }
            store.upsert_server(saved.clone())?;
        }
        let pin = pin.or_else(|| self.lock_store().pin(&key));
        self.inner
            .routes
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(key.clone(), Route::of(&opened, &target.address));
        let previous = self.lock_connections().remove(&key);
        if let Some(previous) = previous {
            stop(previous).await;
        }
        // The map is held while the task starts, as when connecting the
        // saved servers: the task begins with `Ready`, which registers this
        // device for private messages through the map, and must find the
        // connection there.
        let mut connections = self.lock_connections();
        let connection = connection::spawn(
            &self.inner.runtime,
            self.context(key.clone(), address, credentials),
            Some(Established::identified(opened, ready)),
        );
        connections.insert(key, connection);
        drop(connections);
        Ok(AddServerOutcome::Added(server_view(&saved, pin)))
    }

    /// Pins a certificate fingerprint (hex) for `host:port`.
    pub fn trust_fingerprint(&self, address: &str, fingerprint: &str) -> Result<(), CoreError> {
        let address = parse_address(address)?;
        let fingerprint = parse_fingerprint(fingerprint).map_err(invalid_input)?;
        self.lock_store()
            .set_pin(&address.to_string(), &fingerprint)?;
        Ok(())
    }

    /// Every pinned `(host:port, fingerprint)`.
    pub fn trusted_fingerprints(&self) -> Vec<(String, String)> {
        self.lock_store()
            .pins()
            .into_iter()
            .map(|(key, fingerprint)| (key, format_fingerprint(&fingerprint)))
            .collect()
    }

    /// Disconnects and forgets the server and its pinned certificate.
    pub async fn remove_server(&self, key: &str) -> Result<(), CoreError> {
        self.inner.private.before_remove(key).await;
        self.inner.views.close_server(key);
        let connection = self.lock_connections().remove(key);
        if let Some(connection) = connection {
            stop(connection).await;
        }
        let mut store = self.lock_store();
        if !store.remove_server(key)? {
            return Err(CoreError::UnknownServer);
        }
        store.remove_pin(key)?;
        Ok(())
    }

    pub fn setting(&self, key: &str) -> Option<String> {
        self.lock_store().setting(key).map(str::to_owned)
    }

    pub fn set_setting(&self, key: &str, value: Option<String>) -> Result<(), CoreError> {
        Ok(self.lock_store().set_setting(key, value)?)
    }

    /// Disconnects from every server.
    pub async fn shutdown(&self) {
        let connections: Vec<Connection> =
            self.lock_connections().drain().map(|(_, c)| c).collect();
        for connection in connections {
            stop(connection).await;
        }
    }

    /// Opens private messages for the identity with the keychain's master
    /// key, and registers this device on every server ready for them.
    pub async fn private_open(&self, key: [u8; 32]) -> Result<PrivateOpened, CoreError> {
        self.inner.private.open(key).await
    }

    /// Private events from now on; an earlier receiver hears nothing more.
    pub fn private_events(&self) -> mpsc::UnboundedReceiver<PrivateEvent> {
        self.inner.private.events()
    }

    pub async fn private_contacts(&self) -> Result<Vec<PrivateContact>, CoreError> {
        self.inner.private.contacts().await
    }

    /// The conversation with `peer` (hex), newest first, before the message
    /// `before` (hex); at most 100.
    pub async fn private_messages(
        &self,
        peer: &str,
        before: Option<String>,
        limit: u32,
    ) -> Result<Vec<PrivateMessage>, CoreError> {
        self.inner.private.messages(peer, before, limit).await
    }

    /// Sends a text to `peer` (hex) through the conversation's relay. It
    /// comes back sent, or still sending when the connection ended first;
    /// a refusal marks it failed and is returned.
    pub async fn private_send(
        &self,
        peer: &str,
        content: String,
    ) -> Result<PrivateMessage, CoreError> {
        let peer = parse_hex::<32>(peer, "that person isn't valid")?;
        let body = PayloadBody::Text(proto::PrivateText { content });
        outbox::send(&self.inner.private, peer, body, SendOptions::default())
            .await?
            .ok_or_else(|| CoreError::Storage {
                message: "a sent text has no stored message".to_owned(),
            })
    }

    /// Replaces the text of one's own sent message, once the server
    /// accepted the edit.
    pub async fn private_edit(
        &self,
        peer: &str,
        message_id: &str,
        content: String,
    ) -> Result<(), CoreError> {
        let peer = parse_hex::<32>(peer, "that person isn't valid")?;
        let message_id = parse_hex::<16>(message_id, "that message isn't valid")?;
        outbox::edit(&self.inner.private, peer, message_id, content).await
    }

    /// Deletes one's own message for everyone, once the server accepted it.
    pub async fn private_delete(&self, peer: &str, message_id: &str) -> Result<(), CoreError> {
        let peer = parse_hex::<32>(peer, "that person isn't valid")?;
        let message_id = parse_hex::<16>(message_id, "that message isn't valid")?;
        outbox::delete(&self.inner.private, peer, message_id).await
    }

    /// Sends a failed or unsent text again.
    pub async fn private_retry(&self, message_id: &str) -> Result<(), CoreError> {
        let message_id = parse_hex::<16>(message_id, "that message isn't valid")?;
        outbox::retry(&self.inner.private, message_id).await
    }

    pub async fn friend_request_send(
        &self,
        server_key: &str,
        user_id: i64,
    ) -> Result<(), CoreError> {
        actions::friend_request_send(&self.inner.private, server_key, user_id).await
    }

    pub async fn friend_request_answer(&self, peer: &str, accept: bool) -> Result<(), CoreError> {
        actions::friend_request_answer(&self.inner.private, peer, accept).await
    }

    pub async fn friend_request_cancel(&self, peer: &str) -> Result<(), CoreError> {
        actions::friend_request_cancel(&self.inner.private, peer).await
    }

    pub async fn friend_remove(&self, peer: &str) -> Result<(), CoreError> {
        actions::friend_remove(&self.inner.private, peer).await
    }

    pub async fn message_request_accept(&self, peer: &str) -> Result<(), CoreError> {
        actions::message_request_accept(&self.inner.private, peer).await
    }

    pub async fn message_request_ignore(&self, peer: &str) -> Result<(), CoreError> {
        actions::message_request_ignore(&self.inner.private, peer).await
    }

    pub async fn private_block(&self, peer: &str) -> Result<(), CoreError> {
        actions::private_block(&self.inner.private, peer).await
    }

    pub async fn private_unblock(&self, peer: &str) -> Result<(), CoreError> {
        actions::private_unblock(&self.inner.private, peer).await
    }

    pub async fn privacy_settings(&self) -> Result<PrivacySettingsData, CoreError> {
        actions::privacy_settings(&self.inner.private).await
    }

    pub async fn set_privacy_settings(
        &self,
        settings: PrivacySettingsData,
    ) -> Result<(), CoreError> {
        actions::set_privacy_settings(&self.inner.private, settings).await
    }

    pub async fn private_open_conversation(
        &self,
        server_key: &str,
        user_id: i64,
    ) -> Result<PrivateContact, CoreError> {
        actions::private_open_conversation(&self.inner.private, server_key, user_id).await
    }

    pub fn private_shared_servers(&self, peer: &str) -> Vec<SharedServer> {
        let order: Vec<String> = self
            .lock_store()
            .servers()
            .iter()
            .map(|s| s.key.clone())
            .collect();
        actions::private_shared_servers(&self.inner.private, &order, peer)
    }

    pub async fn private_move(&self, peer: &str, server_key: &str) -> Result<(), CoreError> {
        actions::private_move(&self.inner.private, peer, server_key).await
    }

    pub async fn private_move_too(&self, peer: &str, message_id: &str) -> Result<(), CoreError> {
        actions::private_move_too(&self.inner.private, peer, message_id).await
    }

    pub async fn private_typing(&self, peer: &str) -> Result<(), CoreError> {
        actions::private_typing(&self.inner.private, peer).await
    }

    pub async fn private_mark_read(&self, peer: &str) -> Result<(), CoreError> {
        actions::private_mark_read(&self.inner.private, peer).await
    }

    pub async fn private_set_muted(&self, peer: &str, muted: bool) -> Result<(), CoreError> {
        actions::private_set_muted(&self.inner.private, peer, muted).await
    }

    pub async fn private_hide(&self, peer: &str) -> Result<(), CoreError> {
        actions::private_hide(&self.inner.private, peer).await
    }

    /// This person's other devices with chat keys of their own, and whether
    /// this device has chats (design 2026-11-01 §7.1).
    pub async fn private_own_devices(&self) -> Result<(Vec<OwnDevice>, bool), CoreError> {
        own_devices::own_devices(&self.inner.private).await
    }

    /// The 16 words this device and `device_id` both show, and the keys
    /// they were made from.
    pub async fn private_pairing_words(&self, device_id: &str) -> Result<KeyWords, CoreError> {
        own_devices::pairing_words(&self.inner.private, device_id).await
    }

    /// They match, here: `device_id` is given this device's chat key, only
    /// while listed with `keys` (as `private_pairing_words` gave them).
    pub async fn private_approve_device(
        &self,
        device_id: &str,
        keys: &str,
    ) -> Result<(), CoreError> {
        own_devices::approve(&self.inner.private, device_id, keys).await
    }

    /// They match or They don't match, for the chat key `device_id` offered,
    /// on the words made from `keys`.
    pub async fn private_accept_keys_from(
        &self,
        device_id: &str,
        matched: bool,
        keys: &str,
    ) -> Result<(), CoreError> {
        own_devices::accept(&self.inner.private, device_id, matched, keys).await
    }

    /// The 16 words for the chat with `peer`, and the keys they were made
    /// from; with `new_keys`, for the other chat key their devices offer
    /// (design 2026-11-01 §9).
    pub async fn private_words(&self, peer: &str, new_keys: bool) -> Result<KeyWords, CoreError> {
        trust::chat_words(&self.inner.private, peer, new_keys).await
    }

    /// They match (`matched`) or They don't match, for the chat with
    /// `peer`, on the words made from `keys` (as `private_words` gave
    /// them); on the new keys, a match pins them.
    pub async fn private_verify(
        &self,
        peer: &str,
        new_keys: bool,
        matched: bool,
        keys: &str,
    ) -> Result<(), CoreError> {
        trust::verify(&self.inner.private, peer, new_keys, matched, keys).await
    }

    /// Use new keys anyway: `peer`'s other chat key is pinned, unverified.
    pub async fn private_accept_new_keys(&self, peer: &str) -> Result<(), CoreError> {
        trust::accept_new_keys(&self.inner.private, peer).await
    }

    /// Not mine: `device_id` is hidden here and never sent anything.
    pub async fn private_reject_device(&self, device_id: &str) -> Result<(), CoreError> {
        own_devices::reject(&self.inner.private, device_id).await
    }

    pub async fn send_message(
        &self,
        key: &str,
        channel_id: i64,
        content: String,
        nonce: String,
    ) -> Result<Message, CoreError> {
        self.send_reply(key, channel_id, content, nonce, None).await
    }

    /// [`Self::send_message`] as an answer to `reply_to_id`, if there is one.
    pub async fn send_reply(
        &self,
        key: &str,
        channel_id: i64,
        content: String,
        nonce: String,
        reply_to_id: Option<i64>,
    ) -> Result<Message, CoreError> {
        self.send_message_with_ids(key, channel_id, content, nonce, Vec::new(), reply_to_id)
            .await
    }

    pub(crate) async fn send_message_with_ids(
        &self,
        key: &str,
        channel_id: i64,
        content: String,
        nonce: String,
        attachment_ids: Vec<i64>,
        reply_to_id: Option<i64>,
    ) -> Result<Message, CoreError> {
        let request = Request::SendMessage(proto::SendMessage {
            channel_id,
            content,
            nonce,
            attachment_ids,
            reply_to_id,
        });
        expect_message(self.request(key, request).await?)
    }

    /// Uploads the files, then sends the message with them.
    /// `UploadProgress` events follow each file.
    pub async fn send_message_with_files(
        &self,
        key: &str,
        channel_id: i64,
        content: String,
        nonce: String,
        files: Vec<OutgoingFile>,
    ) -> Result<Message, CoreError> {
        self.send_reply_with_files(key, channel_id, content, nonce, files, None)
            .await
    }

    /// [`Self::send_message_with_files`] as an answer to `reply_to_id`, if
    /// there is one.
    pub async fn send_reply_with_files(
        &self,
        key: &str,
        channel_id: i64,
        content: String,
        nonce: String,
        files: Vec<OutgoingFile>,
        reply_to_id: Option<i64>,
    ) -> Result<Message, CoreError> {
        upload::send(
            self,
            key,
            channel_id,
            content,
            nonce,
            files,
            proto::AttachmentKind::File,
            reply_to_id,
        )
        .await
    }

    /// Uploads a file the composer staged, as soon as it is attached.
    /// `StagedUploadProgress` events follow it; returns when it is ready,
    /// failed, or was discarded.
    pub async fn stage_upload(
        &self,
        key: &str,
        channel_id: i64,
        staged_id: String,
        file: OutgoingFile,
    ) -> Result<(), CoreError> {
        crate::attachments::staged::stage(self, key, channel_id, staged_id, file).await
    }

    /// The staged file was removed: its upload stops, or is cancelled on
    /// the server once finished.
    pub async fn discard_staged_upload(&self, key: &str, staged_id: &str) {
        crate::attachments::staged::discard(self, key, staged_id).await;
    }

    /// Records a voice message from the microphone, or from the call's
    /// audio engine if in a voice call.
    pub fn voice_record_start(&self, max_seconds: u32) -> Result<(), CoreError> {
        let media = self.media().ok_or(CoreError::NotInitialized)?;
        let engine = media.call_engine().map(|e| e as Arc<dyn TapEngine>);
        let settings = media.audio_settings();
        let events = Some(media.events().clone());
        self.inner
            .voice_recorder
            .start(engine, settings, events, max_seconds)
    }

    pub fn voice_record_stop(&self) -> Result<VoiceDraft, CoreError> {
        self.inner.voice_recorder.stop()
    }

    pub fn voice_record_cancel(&self) {
        self.inner.voice_recorder.cancel();
    }

    pub fn voice_draft_discard(&self, draft_id: u64) {
        self.inner.voice_recorder.discard(draft_id);
    }

    pub async fn send_voice_message(
        &self,
        key: &str,
        channel_id: i64,
        nonce: String,
        draft_id: u64,
    ) -> Result<Message, CoreError> {
        let ogg_bytes = {
            let (bytes, _) = self
                .inner
                .voice_recorder
                .get_draft(draft_id)
                .ok_or_else(|| CoreError::InvalidInput {
                    message: format!("voice draft {draft_id} not found"),
                })?;
            bytes
        };
        let file = OutgoingFile {
            path: None,
            bytes: Some(ogg_bytes),
            filename: "voice-message.ogg".to_owned(),
            staged_id: None,
        };
        let message = upload::send(
            self,
            key,
            channel_id,
            String::new(),
            nonce,
            vec![file],
            proto::AttachmentKind::VoiceMessage,
            None,
        )
        .await?;
        self.inner.voice_recorder.discard(draft_id);
        Ok(message)
    }

    pub async fn voice_play(
        &self,
        item: PlaybackItem,
        position_ms: u32,
        speed: f32,
    ) -> Result<(), CoreError> {
        let bytes = match &item {
            PlaybackItem::Draft { draft_id } => {
                let (bytes, _) =
                    self.inner
                        .voice_recorder
                        .get_draft(*draft_id)
                        .ok_or_else(|| CoreError::InvalidInput {
                            message: format!("voice draft {draft_id} not found"),
                        })?;
                bytes
            }
            PlaybackItem::Attachment {
                server_key,
                attachment_id,
            } => {
                self.attachment_bytes(server_key, *attachment_id, AttachmentVariant::Original)
                    .await?
            }
        };

        let media = self.media().ok_or(CoreError::NotInitialized)?;
        let engine = media.call_engine();
        let settings = media.audio_settings();
        let events = media.events().clone();
        let open_devices = media.options().open_devices;

        self.inner.voice_player.play(
            item,
            bytes,
            position_ms,
            speed,
            engine,
            settings,
            events,
            open_devices,
            &self.inner.now_playing,
        )
    }

    pub fn voice_pause(&self) {
        self.inner.voice_player.pause();
    }

    pub fn voice_resume(&self) {
        self.inner.voice_player.resume();
    }

    pub fn voice_seek(&self, position_ms: u32) {
        self.inner.voice_player.seek(position_ms);
    }

    pub fn voice_set_speed(&self, speed: f32) -> Result<(), CoreError> {
        self.inner.voice_player.set_speed(speed)
    }

    pub fn voice_stop(&self) {
        self.inner.voice_player.stop();
        self.inner.now_playing.clear(Player::Voice);
    }

    pub async fn media_open(
        &self,
        server_key: String,
        attachment_id: i64,
    ) -> Result<MediaHandle, CoreError> {
        self.inner
            .media_player
            .open(self, server_key, attachment_id)
            .await
    }

    pub fn media_play(&self) {
        self.inner.media_player.play(&self.inner.now_playing);
    }

    pub fn media_pause(&self) {
        self.inner.media_player.pause();
    }

    pub fn media_seek(&self, position_ms: u32) {
        self.inner.media_player.seek(position_ms);
    }

    pub fn media_set_volume(&self, volume: f32, muted: bool) {
        self.inner.media_player.set_volume(volume, muted);
    }

    pub fn media_set_speed(&self, speed: f32) {
        self.inner.media_player.set_speed(speed);
    }

    pub fn media_close(&self) {
        self.inner.media_player.close(&self.inner.now_playing);
    }

    /// Stops a `send_message_with_files` that is still uploading; it
    /// returns `Cancelled`.
    pub fn cancel_send(&self, key: &str, nonce: &str) {
        self.inner.uploads.cancel(key, nonce);
    }

    pub async fn edit_message(
        &self,
        key: &str,
        message_id: i64,
        content: String,
    ) -> Result<Message, CoreError> {
        let request = Request::EditMessage(proto::EditMessage {
            message_id,
            content,
        });
        expect_message(self.request(key, request).await?)
    }

    pub async fn delete_message(&self, key: &str, message_id: i64) -> Result<(), CoreError> {
        let request = Request::DeleteMessage(proto::DeleteMessage { message_id });
        expect_ack(self.request(key, request).await?)
    }

    /// Adds the emoji to the message, or takes it back when this user
    /// already used it.
    pub async fn toggle_reaction(
        &self,
        key: &str,
        message_id: i64,
        emoji: String,
    ) -> Result<(), CoreError> {
        let request = Request::ToggleReaction(proto::ToggleReaction { message_id, emoji });
        expect_ack(self.request(key, request).await?)
    }

    /// Pins the message, or lets it go. Needs Manage Messages.
    pub async fn pin_message(
        &self,
        key: &str,
        message_id: i64,
        pinned: bool,
    ) -> Result<(), CoreError> {
        let request = Request::PinMessage(proto::PinMessage { message_id, pinned });
        expect_ack(self.request(key, request).await?)
    }

    /// A channel's pinned messages, the latest pin first.
    pub async fn fetch_pins(&self, key: &str, channel_id: i64) -> Result<Vec<Message>, CoreError> {
        let request = Request::FetchPins(proto::FetchPins { channel_id });
        match self.request(key, request).await? {
            Response::Messages(list) => {
                Ok(list.messages.into_iter().map(convert::message).collect())
            }
            other => Err(unexpected(&other)),
        }
    }

    /// Newest first.
    pub async fn fetch_messages(
        &self,
        key: &str,
        channel_id: i64,
        before: Option<i64>,
        limit: u32,
    ) -> Result<Vec<Message>, CoreError> {
        let request = Request::FetchMessages(proto::FetchMessages {
            channel_id,
            before,
            limit,
        });
        match self.request(key, request).await? {
            Response::Messages(list) => {
                Ok(list.messages.into_iter().map(convert::message).collect())
            }
            other => Err(unexpected(&other)),
        }
    }

    pub async fn start_typing(&self, key: &str, channel_id: i64) -> Result<(), CoreError> {
        let request = Request::StartTyping(proto::StartTyping { channel_id });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn create_channel(
        &self,
        key: &str,
        kind: ChannelKind,
        name: String,
        topic: Option<String>,
        parent_id: Option<i64>,
    ) -> Result<Channel, CoreError> {
        let request = Request::CreateChannel(proto::CreateChannel {
            kind: convert::channel_kind_to_proto(kind) as i32,
            name,
            topic,
            parent_id,
            plugin_id: None,
            type_key: None,
        });
        expect_channel(self.request(key, request).await?)
    }

    /// A channel of the type `type_key` a plugin running on the server
    /// registered (§14.2).
    pub async fn create_plugin_channel(
        &self,
        key: &str,
        plugin_id: String,
        type_key: String,
        name: String,
        topic: Option<String>,
        parent_id: Option<i64>,
    ) -> Result<Channel, CoreError> {
        let request = Request::CreateChannel(proto::CreateChannel {
            kind: proto::ChannelKind::Plugin as i32,
            name,
            topic,
            parent_id,
            plugin_id: Some(plugin_id),
            type_key: Some(type_key),
        });
        expect_channel(self.request(key, request).await?)
    }

    pub async fn update_channel(
        &self,
        key: &str,
        channel_id: i64,
        changes: ChannelChanges,
    ) -> Result<Channel, CoreError> {
        let request = Request::UpdateChannel(proto::UpdateChannel {
            channel_id,
            name: changes.name,
            topic: changes.topic,
            parent_id: changes.parent_id,
            bitrate: changes.bitrate,
            user_limit: changes.user_limit,
            text_in_voice: changes.text_in_voice,
            icon: changes.icon,
        });
        expect_channel(self.request(key, request).await?)
    }

    pub async fn delete_channel(&self, key: &str, channel_id: i64) -> Result<(), CoreError> {
        let request = Request::DeleteChannel(proto::DeleteChannel { channel_id });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn reorder_channels(
        &self,
        key: &str,
        positions: Vec<ChannelPosition>,
    ) -> Result<(), CoreError> {
        let request = Request::ReorderChannels(proto::ReorderChannels {
            positions: positions
                .into_iter()
                .map(|position| proto::ChannelPosition {
                    channel_id: position.channel_id,
                    position: position.position,
                })
                .collect(),
        });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn set_channel_overwrite(
        &self,
        key: &str,
        channel_id: i64,
        overwrite: PermissionOverwrite,
    ) -> Result<Channel, CoreError> {
        let request = Request::SetChannelOverwrite(proto::SetChannelOverwrite {
            channel_id,
            overwrite: Some(proto::PermissionOverwrite {
                target_kind: convert::target_kind_to_proto(overwrite.target_kind) as i32,
                target_id: overwrite.target_id,
                allow: convert::bits_from_api(overwrite.allow),
                deny: convert::bits_from_api(overwrite.deny),
            }),
        });
        expect_channel(self.request(key, request).await?)
    }

    pub async fn delete_channel_overwrite(
        &self,
        key: &str,
        channel_id: i64,
        target_kind: OverwriteTargetKind,
        target_id: i64,
    ) -> Result<Channel, CoreError> {
        let request = Request::DeleteChannelOverwrite(proto::DeleteChannelOverwrite {
            channel_id,
            target_kind: convert::target_kind_to_proto(target_kind) as i32,
            target_id,
        });
        expect_channel(self.request(key, request).await?)
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn create_role(
        &self,
        key: &str,
        name: String,
        color: u32,
        permissions: i64,
        hoist: bool,
        mentionable: bool,
        max_upload_bytes: Option<u64>,
    ) -> Result<Role, CoreError> {
        let request = Request::CreateRole(proto::CreateRole {
            name,
            color,
            permissions: convert::bits_from_api(permissions),
            hoist,
            mentionable,
            max_upload_bytes,
        });
        expect_role(self.request(key, request).await?)
    }

    pub async fn update_role(
        &self,
        key: &str,
        role_id: i64,
        changes: RoleChanges,
    ) -> Result<Role, CoreError> {
        let request = Request::UpdateRole(proto::UpdateRole {
            role_id,
            name: changes.name,
            color: changes.color,
            permissions: changes.permissions.map(convert::bits_from_api),
            hoist: changes.hoist,
            mentionable: changes.mentionable,
            max_upload_bytes: changes.max_upload_bytes,
        });
        expect_role(self.request(key, request).await?)
    }

    pub async fn delete_role(&self, key: &str, role_id: i64) -> Result<(), CoreError> {
        let request = Request::DeleteRole(proto::DeleteRole { role_id });
        expect_ack(self.request(key, request).await?)
    }

    /// The listed roles, lowest first, swap among the positions they hold.
    pub async fn reorder_roles(&self, key: &str, role_ids: Vec<i64>) -> Result<(), CoreError> {
        let request = Request::ReorderRoles(proto::ReorderRoles { role_ids });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn add_member_role(
        &self,
        key: &str,
        user_id: i64,
        role_id: i64,
    ) -> Result<Member, CoreError> {
        let request = Request::AddMemberRole(proto::AddMemberRole { user_id, role_id });
        expect_member(self.request(key, request).await?)
    }

    pub async fn remove_member_role(
        &self,
        key: &str,
        user_id: i64,
        role_id: i64,
    ) -> Result<Member, CoreError> {
        let request = Request::RemoveMemberRole(proto::RemoveMemberRole { user_id, role_id });
        expect_member(self.request(key, request).await?)
    }

    pub async fn kick_member(
        &self,
        key: &str,
        user_id: i64,
        reason: Option<String>,
    ) -> Result<(), CoreError> {
        let request = Request::KickMember(proto::KickMember { user_id, reason });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn ban_member(
        &self,
        key: &str,
        user_id: i64,
        reason: Option<String>,
    ) -> Result<(), CoreError> {
        let request = Request::BanMember(proto::BanMember { user_id, reason });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn unban_member(&self, key: &str, user_id: i64) -> Result<(), CoreError> {
        let request = Request::UnbanMember(proto::UnbanMember { user_id });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn fetch_bans(&self, key: &str) -> Result<Vec<Ban>, CoreError> {
        match self
            .request(key, Request::FetchBans(proto::FetchBans {}))
            .await?
        {
            Response::Bans(list) => Ok(list.bans.into_iter().map(convert::ban).collect()),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn upload_plugin_package(
        &self,
        key: &str,
        bytes: Vec<u8>,
    ) -> Result<PluginReview, CoreError> {
        let media = MediaHttp::new(
            Arc::clone(&self.inner.routes),
            Arc::clone(&self.inner.media_tokens),
        );
        let timeout_duration =
            std::time::Duration::from_secs(30 + (bytes.len() as u64) / (256 * 1024));
        let response = media
            .request_with_timeout(
                self,
                key,
                "POST",
                "/plugins/packages",
                &bytes,
                256 * 1024,
                timeout_duration,
            )
            .await?;
        let decoded = proto::Response::decode(response.body.as_slice())
            .map_err(|error| CoreError::Connection {
                message: error.to_string(),
            })?
            .result;
        match decoded {
            Some(Response::PluginReview(review)) => Ok(convert::plugin_review(*review)),
            Some(Response::Error(error)) => Err(convert::error(error)),
            Some(other) => Err(unexpected(&other)),
            None => Err(CoreError::Connection {
                message: format!("the server answered {}", response.status),
            }),
        }
    }

    pub async fn fetch_plugins(&self, key: &str) -> Result<Vec<Plugin>, CoreError> {
        match self
            .request(key, Request::FetchPlugins(proto::FetchPlugins {}))
            .await?
        {
            Response::Plugins(list) => Ok(list.plugins.into_iter().map(convert::plugin).collect()),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn fetch_plugin_reviews(&self, key: &str) -> Result<Vec<PluginReview>, CoreError> {
        match self
            .request(
                key,
                Request::FetchPluginReviews(proto::FetchPluginReviews {}),
            )
            .await?
        {
            Response::PluginReviews(list) => Ok(list
                .reviews
                .into_iter()
                .map(convert::plugin_review)
                .collect()),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn confirm_plugin_review(
        &self,
        key: &str,
        review_id: String,
        granted: Vec<String>,
        config: Vec<PluginConfigValue>,
        accept_license: bool,
    ) -> Result<Plugin, CoreError> {
        let request = Request::ConfirmPluginReview(proto::ConfirmPluginReview {
            review_id,
            granted,
            config: config
                .into_iter()
                .map(|c| proto::PluginConfigValue {
                    key: c.key,
                    value: c.value,
                    has_value: c.has_value,
                })
                .collect(),
            accept_license,
        });
        match self.request(key, request).await? {
            Response::Plugin(plugin) => Ok(convert::plugin(plugin)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn discard_plugin_review(
        &self,
        key: &str,
        review_id: String,
    ) -> Result<(), CoreError> {
        let request = Request::DiscardPluginReview(proto::DiscardPluginReview { review_id });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn set_plugin_permissions(
        &self,
        key: &str,
        plugin_id: String,
        granted: Vec<String>,
    ) -> Result<Plugin, CoreError> {
        let request =
            Request::SetPluginPermissions(proto::SetPluginPermissions { plugin_id, granted });
        match self.request(key, request).await? {
            Response::Plugin(plugin) => Ok(convert::plugin(plugin)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn set_plugin_config(
        &self,
        key: &str,
        plugin_id: String,
        config: Vec<PluginConfigValue>,
    ) -> Result<Plugin, CoreError> {
        let request = Request::SetPluginConfig(proto::SetPluginConfig {
            plugin_id,
            config: config
                .into_iter()
                .map(|c| proto::PluginConfigValue {
                    key: c.key,
                    value: c.value,
                    has_value: c.has_value,
                })
                .collect(),
        });
        match self.request(key, request).await? {
            Response::Plugin(plugin) => Ok(convert::plugin(plugin)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn set_plugin_running(
        &self,
        key: &str,
        plugin_id: String,
        running: bool,
    ) -> Result<Plugin, CoreError> {
        let request = Request::SetPluginRunning(proto::SetPluginRunning { plugin_id, running });
        match self.request(key, request).await? {
            Response::Plugin(plugin) => Ok(convert::plugin(plugin)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn restart_plugin(&self, key: &str, plugin_id: String) -> Result<Plugin, CoreError> {
        let request = Request::RestartPlugin(proto::RestartPlugin { plugin_id });
        match self.request(key, request).await? {
            Response::Plugin(plugin) => Ok(convert::plugin(plugin)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn uninstall_plugin(
        &self,
        key: &str,
        plugin_id: String,
        delete_data: bool,
    ) -> Result<(), CoreError> {
        let request = Request::UninstallPlugin(proto::UninstallPlugin {
            plugin_id,
            delete_data,
        });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn fetch_plugin_log(
        &self,
        key: &str,
        plugin_id: String,
        before: Option<u64>,
        limit: u32,
    ) -> Result<Vec<PluginLogLine>, CoreError> {
        let request = Request::FetchPluginLog(proto::FetchPluginLog {
            plugin_id,
            before,
            limit,
        });
        match self.request(key, request).await? {
            Response::PluginLog(log) => Ok(log
                .lines
                .into_iter()
                .map(convert::plugin_log_line)
                .collect()),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn watch_plugin_log(
        &self,
        key: &str,
        plugin_id: String,
        watch: bool,
    ) -> Result<(), CoreError> {
        let request = Request::WatchPluginLog(proto::WatchPluginLog { plugin_id, watch });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn create_plugin_dev_token(
        &self,
        key: &str,
        plugin_id: String,
        days: u32,
    ) -> Result<CreatedPluginDevToken, CoreError> {
        let request =
            Request::CreatePluginDevToken(proto::CreatePluginDevToken { plugin_id, days });
        match self.request(key, request).await? {
            Response::CreatedPluginDevToken(token) => Ok(convert::created_plugin_dev_token(token)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn revoke_plugin_dev_token(&self, key: &str, token_id: i64) -> Result<(), CoreError> {
        let request = Request::RevokePluginDevToken(proto::RevokePluginDevToken { token_id });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn fetch_plugin_dev_tokens(
        &self,
        key: &str,
    ) -> Result<Vec<PluginDevToken>, CoreError> {
        let request = Request::FetchPluginDevTokens(proto::FetchPluginDevTokens {});
        match self.request(key, request).await? {
            Response::PluginDevTokens(list) => Ok(list
                .tokens
                .into_iter()
                .map(convert::plugin_dev_token)
                .collect()),
            other => Err(unexpected(&other)),
        }
    }

    /// `None` or empty clears the nickname.
    pub async fn update_nickname(
        &self,
        key: &str,
        user_id: i64,
        nickname: Option<String>,
    ) -> Result<Member, CoreError> {
        let request = Request::UpdateNickname(proto::UpdateNickname { user_id, nickname });
        expect_member(self.request(key, request).await?)
    }

    pub async fn update_profile(&self, key: &str, display_name: String) -> Result<User, CoreError> {
        let request = Request::UpdateProfile(proto::UpdateProfile { display_name });
        match self.request(key, request).await? {
            Response::User(user) => Ok(convert::user(user)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn update_presence(
        &self,
        key: &str,
        status: PresenceStatus,
    ) -> Result<(), CoreError> {
        let request = Request::UpdatePresence(proto::UpdatePresence {
            status: convert::presence_status_to_proto(status) as i32,
        });
        expect_ack(self.request(key, request).await?)
    }

    /// An invite, through `domain_id`'s domain, or the primary one when
    /// there is one.
    pub async fn create_invite(
        &self,
        key: &str,
        max_uses: Option<u32>,
        expires_in_s: Option<u32>,
        domain_id: Option<i64>,
    ) -> Result<Invite, CoreError> {
        let request = Request::CreateInvite(proto::CreateInvite {
            max_uses,
            expires_in_s,
            domain_id,
        });
        match self.request(key, request).await? {
            Response::Invite(invite) => Ok(self.invite_view(key, invite)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn fetch_invites(&self, key: &str) -> Result<Vec<Invite>, CoreError> {
        match self
            .request(key, Request::FetchInvites(proto::FetchInvites {}))
            .await?
        {
            Response::Invites(list) => Ok(list
                .invites
                .into_iter()
                .map(|invite| self.invite_view(key, invite))
                .collect()),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn revoke_invite(&self, key: &str, code: String) -> Result<(), CoreError> {
        let request = Request::RevokeInvite(proto::RevokeInvite { code });
        expect_ack(self.request(key, request).await?)
    }

    pub async fn update_server(
        &self,
        key: &str,
        changes: ServerChanges,
    ) -> Result<ServerInfo, CoreError> {
        let request = Request::UpdateServer(proto::UpdateServer {
            name: changes.name,
            description: changes.description,
            open_join: changes.open_join,
        });
        match self.request(key, request).await? {
            Response::Server(info) => Ok(convert::server_info(info)),
            other => Err(unexpected(&other)),
        }
    }

    /// Tries a server again now: skips the wait before the next attempt,
    /// or starts over after a failure.
    pub async fn retry_now(&self, key: &str) -> Result<(), CoreError> {
        let commands = self
            .lock_connections()
            .get(key)
            .map(|connection| connection.commands.clone());
        let Some(commands) = commands else {
            return Err(if self.lock_store().server(key).is_some() {
                CoreError::NotConnected
            } else {
                CoreError::UnknownServer
            });
        };
        commands
            .send(Command::RetryNow)
            .await
            .map_err(|_| CoreError::NotConnected)
    }

    /// Where to connect for voice, each time a server says so: after a
    /// join, a move or a voice node failing over.
    pub fn voice_servers(&self) -> broadcast::Receiver<VoiceServer> {
        self.inner.voice_servers.subscribe()
    }

    /// Runs voice media for this device: connects to voice nodes and plays
    /// and captures audio. Without it, joining voice changes only the
    /// voice state, as for the voicebot, which brings its own media. The
    /// first call decides; later calls return `None`.
    pub fn enable_media(
        &self,
        options: MediaOptions,
    ) -> Option<mpsc::UnboundedReceiver<MediaEvent>> {
        let (events, receiver) = mpsc::unbounded_channel();
        let (notices, mut notices_received) = mpsc::unbounded_channel();
        let media = Media::new(self.inner.runtime.clone(), options, events, notices);
        media.set_music_listening(
            *self
                .inner
                .music_listening
                .lock()
                .unwrap_or_else(PoisonError::into_inner),
        );
        self.inner.media.set(media).ok()?;
        let mut servers = self.inner.voice_servers.subscribe();
        let watcher = Arc::downgrade(&self.inner);
        self.inner.runtime.spawn(async move {
            loop {
                match servers.recv().await {
                    Ok(server) => {
                        let Some(inner) = watcher.upgrade() else {
                            return;
                        };
                        let client = Self { inner };
                        if let Some(media) = client.inner.media.get() {
                            media.on_voice_server(&client, server);
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => {}
                    Err(broadcast::error::RecvError::Closed) => return,
                }
            }
        });
        let watcher = Arc::downgrade(&self.inner);
        self.inner.runtime.spawn(async move {
            while let Some(notice) = notices_received.recv().await {
                let Some(inner) = watcher.upgrade() else {
                    return;
                };
                Self { inner }.on_media_notice(notice);
            }
        });
        self.sync_media();
        self.spawn_idle_reports();
        Some(receiver)
    }

    /// What voice media says the servers or the app should hear.
    fn on_media_notice(&self, notice: MediaNotice) {
        match notice {
            MediaNotice::PauseChanged {
                server_key,
                camera,
                screen,
            } => {
                let changed = self.lock_voice().set_paused(&server_key, camera, screen);
                if changed {
                    self.send_self_flags(&server_key);
                }
            }
            MediaNotice::CameraOff { server_key } => self.set_voice_video_in(&server_key, false),
            MediaNotice::TalkKeyNeedsRelease {
                server_key,
                channel_id,
            } => {
                tracing::info!(target: "opencord_core::voice", server = %crate::log::alias::server(&server_key), channel = %crate::log::alias::channel(channel_id), "the talk key needs a fresh press");
                self.emit(
                    &server_key,
                    CoreEventPayload::TalkKeyNeedsRelease { channel_id },
                );
            }
        }
    }

    /// Notices the computer waking up: the wall clock runs on while it
    /// sleeps, but a timer here does not. Then every connection is checked
    /// at once instead of at its next heartbeat, so the call comes back in
    /// seconds (Phase 2 §12).
    fn spawn_wake_watch(&self) {
        let watcher = Arc::downgrade(&self.inner);
        self.inner.runtime.spawn(async move {
            let mut before = SystemTime::now();
            loop {
                tokio::time::sleep(WAKE_CHECK_EVERY).await;
                let now = SystemTime::now();
                let woke = slept(before, now, WAKE_CHECK_EVERY);
                before = now;
                let Some(inner) = watcher.upgrade() else {
                    return;
                };
                if woke {
                    tracing::info!("the computer woke up; checking the connections");
                    Self { inner }.check_connections().await;
                }
            }
        });
    }

    /// Checks every server connection now: a heartbeat answered within a
    /// few seconds, or a reconnect.
    pub async fn check_connections(&self) {
        let commands: Vec<mpsc::Sender<Command>> = self
            .lock_connections()
            .values()
            .map(|connection| connection.commands.clone())
            .collect();
        for commands in commands {
            let _ = commands.send(Command::Probe).await;
        }
    }

    /// While in voice, tells each server with a call when this device has
    /// been idle past [`opencord_media::idle::THRESHOLD`] and when it is in
    /// use again, so it can move the user to the AFK channel (§12).
    fn spawn_idle_reports(&self) {
        let watcher = Arc::downgrade(&self.inner);
        self.inner.runtime.spawn(async move {
            let mut every = tokio::time::interval(IDLE_CHECK_EVERY);
            // What each server with a call was told last.
            let mut sent: HashMap<String, IdleReport> = HashMap::new();
            loop {
                every.tick().await;
                let Some(inner) = watcher.upgrade() else {
                    return;
                };
                let client = Self { inner };
                let targets: Vec<(String, i64)> = client
                    .lock_voice()
                    .calls
                    .iter()
                    .map(|(key, call)| (key.clone(), call.channel_id))
                    .collect();
                sent.retain(|key, _| targets.iter().any(|(target, _)| target == key));
                if targets.is_empty() {
                    continue;
                }
                let Some(idle) = opencord_media::idle::idle_time().await else {
                    continue;
                };
                for target in targets {
                    let Some(input_idle_ms) = idle_report(sent.get(&target.0), &target, idle)
                    else {
                        continue;
                    };
                    let request =
                        Request::UpdateVoiceActivity(proto::UpdateVoiceActivity { input_idle_ms });
                    if client.request(&target.0, request).await.is_ok() {
                        sent.insert(
                            target.0.clone(),
                            IdleReport {
                                target,
                                away: input_idle_ms.is_some(),
                                at: std::time::Instant::now(),
                            },
                        );
                    }
                }
            }
        });
    }

    /// Audio devices, volumes and input mode, for voice media.
    pub fn apply_audio_settings(&self, settings: AudioSettings) {
        if let Some(media) = self.inner.media.get() {
            media.apply_settings(settings);
        }
    }

    /// Push-to-talk's key went down or up.
    pub fn set_push_to_talk(&self, held: bool) {
        if let Some(media) = self.inner.media.get() {
            media.set_push_to_talk(held);
        }
    }

    /// Binds global hotkeys (plan §7.13), replacing the ones bound before;
    /// none unbinds them. Push-to-talk and the priority key act on voice
    /// media directly; the toggles come back as
    /// `MediaEvent::HotkeyPressed`. Says whether they work while Opencord
    /// is in the background.
    pub async fn set_hotkeys(
        &self,
        bindings: &[HotkeyBinding],
    ) -> Result<HotkeySupport, CoreError> {
        let bindings = media::hotkey_bindings(bindings)?;
        let mut hotkeys = self.inner.hotkeys.lock().await;
        let hotkeys = hotkeys.get_or_insert_with(|| {
            let (events, mut received) = mpsc::unbounded_channel();
            let watcher = Arc::downgrade(&self.inner);
            self.inner.runtime.spawn(async move {
                while let Some(event) = received.recv().await {
                    let Some(inner) = watcher.upgrade() else {
                        return;
                    };
                    if let Some(media) = inner.media.get() {
                        media.on_hotkey(event);
                    }
                }
            });
            Hotkeys::new(APP_ID, events)
        });
        Ok(media::hotkey_support_from(hotkeys.set(&bindings).await))
    }

    /// The priority speaker key went down or up.
    pub fn set_priority_speaker(&self, held: bool) {
        if let Some(media) = self.inner.media.get() {
            media.set_priority_speaker(held);
        }
    }

    /// Report the microphone's level while a meter shows it.
    pub fn set_level_meter(&self, on: bool) {
        if let Some(media) = self.inner.media.get() {
            media.set_level_meter(on);
        }
    }

    /// Hear what would be sent, Opus and all.
    pub fn set_mic_test(&self, on: bool) {
        if let Some(media) = self.inner.media.get() {
            media.set_mic_test(on);
        }
    }

    /// How loud `user_id` on `key` sounds to this device, 0–2.
    pub fn set_user_volume(&self, key: &str, user_id: i64, volume: f32) {
        if let Some(media) = self.inner.media.get() {
            media.set_user_volume(key, user_id, volume);
        }
    }

    /// Silences `user_id` on `key` for this device only.
    pub fn set_user_local_mute(&self, key: &str, user_id: i64, muted: bool) {
        if let Some(media) = self.inner.media.get() {
            media.set_user_local_mute(key, user_id, muted);
        }
    }

    /// Asks for a fresh voice server update, after a voice connection
    /// failed for good.
    pub async fn refresh_voice_server(&self, key: &str) {
        let request = Request::RefreshVoiceServer(proto::RefreshVoiceServer {});
        // Not in voice there any more, or not connected: news of that
        // reaches voice media through the voice state.
        let _ = self.request(key, request).await;
    }

    /// Tells voice media where this device's voice is now: every call,
    /// which are heard and which one gets the microphone.
    fn sync_media(&self) {
        let Some(media) = self.inner.media.get() else {
            return;
        };
        let focus = self.lock_voice().media_focus();
        media.on_focus(self, focus);
    }

    /// Joins a voice channel, leaving every other call first, on any
    /// server; the focus goes back to the one call (the phone apps' way).
    pub async fn voice_join(&self, key: &str, channel_id: i64) -> Result<VoiceState, CoreError> {
        let elsewhere: Vec<String> = self
            .lock_voice()
            .calls
            .keys()
            .filter(|target_key| *target_key != key)
            .cloned()
            .collect();
        {
            let mut voice = self.lock_voice();
            for other in &elsewhere {
                voice.remove(other);
            }
            voice.focus = None;
        }
        self.sync_media();
        for other in elsewhere {
            if let Err(error) = self.request(&other, leave_voice()).await {
                // Not connected there: its voice state goes with the
                // session.
                tracing::debug!(target: "opencord_core::voice", server = %crate::log::alias::server(&other), %error, "leaving a call on the way to another");
            }
        }
        let joining = {
            let voice = self.lock_voice();
            let (mute, deaf) = (voice.mute, voice.deaf);
            let video = voice.calls.get(key).is_some_and(|call| call.video);
            Call {
                video,
                ..Call::joined(channel_id, mute, deaf)
            }
        };
        self.join_call(key, joining).await
    }

    /// Joins a voice channel on `key` with these self flags, keeping the
    /// calls on other servers (voice tabs). A call there already moves,
    /// keeping its camera. The microphone stays where it was, and the new
    /// call isn't heard, until a focus names it.
    pub async fn voice_join_call(
        &self,
        key: &str,
        channel_id: i64,
        muted: bool,
        deafened: bool,
    ) -> Result<VoiceState, CoreError> {
        let joining = {
            let mut voice = self.lock_voice();
            voice.keep_focus_for_join();
            match voice.calls.get(key) {
                Some(call) => Call {
                    channel_id,
                    mute: muted,
                    deaf: deafened,
                    ..call.clone()
                },
                None => Call::joined(channel_id, muted, deafened),
            }
        };
        self.join_call(key, joining).await
    }

    /// Asks `key`'s server for `joining`'s channel and flags; once it says
    /// yes, the call is this device's.
    async fn join_call(&self, key: &str, joining: Call) -> Result<VoiceState, CoreError> {
        let channel_id = joining.channel_id;
        let channel = crate::log::alias::channel(channel_id);
        tracing::info!(target: "opencord_core::voice", server = %crate::log::alias::server(key), %channel, "voice joining");
        let request = Request::UpdateVoiceState(joining.update());
        let state = expect_voice_state(self.request(key, request).await?)
            .inspect_err(|error| tracing::warn!(target: "opencord_core::voice", %channel, %error, "voice join refused"))?;
        tracing::info!(target: "opencord_core::voice", %channel, "voice joined");
        let (changed_meanwhile, camera_off) = {
            let mut voice = self.lock_voice();
            let call = voice.joined(key, joining);
            let camera_off = call.drop_refused_camera(state.suppress, state.self_video);
            (!call.held_by(&state), camera_off)
        };
        if camera_off {
            self.end_refused_camera(key);
        }
        self.sync_media();
        // Muted or unmuted while joining: the join carried the flags from
        // before.
        if changed_meanwhile {
            self.send_self_flags(key);
        }
        Ok(convert::voice_state(state.clone(), &state.session_id))
    }

    /// Leaves voice on every server.
    pub async fn voice_leave(&self) -> Result<(), CoreError> {
        // Leaving stops the camera (the media session does), so the next
        // join must not say it's on.
        let left: Vec<String> = {
            let mut voice = self.lock_voice();
            let keys: Vec<String> = voice.calls.keys().cloned().collect();
            for key in &keys {
                voice.remove(key);
            }
            voice.focus = None;
            keys
        };
        self.sync_media();
        let mut first_error = None;
        for key in left {
            if let Err(error) = self.request(&key, leave_voice()).await {
                first_error.get_or_insert(error);
            }
        }
        first_error.map_or(Ok(()), Err)
    }

    /// Leaves the call on `key`, keeping the others.
    pub async fn voice_leave_call(&self, key: &str) -> Result<(), CoreError> {
        let left = self.lock_voice().remove(key).is_some();
        self.sync_media();
        if !left {
            return Ok(());
        }
        self.request(key, leave_voice()).await.map(|_| ())
    }

    /// The app's focus (voice tabs, spec §3.5): each call's self flags and
    /// whether it is heard, and the call with the microphone. Each server
    /// hears only its own flags, and a camera or screen share pausing or
    /// going on rides in the same update.
    pub fn voice_set_focus(&self, focus: VoiceFocus) -> Result<(), CoreError> {
        if focus.calls.len() > MAX_FOCUS_CALLS {
            return Err(CoreError::InvalidInput {
                message: format!("a focus names at most {MAX_FOCUS_CALLS} calls"),
            });
        }
        tracing::info!(target: "opencord_core::voice", "voice focus: {}", calls::describe_focus(&focus));
        let mut changed = self.lock_voice().set_focus(focus);
        self.sync_media();
        for key in self.pull_pauses() {
            if !changed.contains(&key) {
                changed.push(key);
            }
        }
        for key in changed {
            self.send_self_flags(&key);
        }
        Ok(())
    }

    /// What media has paused in each call now, after a focus; the servers
    /// whose flags changed.
    fn pull_pauses(&self) -> Vec<String> {
        let Some(media) = self.inner.media.get() else {
            return Vec::new();
        };
        let keys: Vec<String> = self.lock_voice().calls.keys().cloned().collect();
        keys.into_iter()
            .filter(|key| {
                let (camera, screen) = media.video().paused(key);
                self.lock_voice().set_paused(key, camera, screen)
            })
            .collect()
    }

    /// Self mute and deafen. They hold outside voice too, for the next
    /// join; without a focus, the one call's server hears about them in
    /// the background. With one, the focus gives each call its own.
    pub fn set_voice_self(&self, mute: Option<bool>, deaf: Option<bool>) {
        let changed = self.lock_voice().set_self(mute, deaf);
        self.sync_media();
        // Unchanged, nothing to tell: each update counts against the
        // server's voice state limit (10 in 10 s).
        for key in changed {
            self.send_self_flags(&key);
        }
    }

    /// Tells the microphone's call's server whether this device's camera
    /// is on there. Other calls keep their own.
    pub fn set_voice_video(&self, on: bool) {
        let key = self.lock_voice().mic().map(str::to_owned);
        if let Some(key) = key {
            self.set_voice_video_in(&key, on);
        }
    }

    /// Tells `key`'s server whether this device's camera is on there.
    pub(crate) fn set_voice_video_in(&self, key: &str, on: bool) {
        {
            let mut voice = self.lock_voice();
            let Some(call) = voice.calls.get_mut(key) else {
                return;
            };
            if call.video == on {
                return;
            }
            call.video = on;
            if !on {
                call.video_paused = false;
            }
        }
        self.send_self_flags(key);
    }

    /// Sends `key`'s call's self flags to its server, again until the
    /// server holds them (D98). The node forwards a voice only when the
    /// server has it unmuted, so an update refused for coming too often, or
    /// lost with the connection, left everyone unable to hear this device
    /// while it showed unmuted here, until it joined again. Changes while
    /// one is on its way go together in the next. Each server has its own.
    fn send_self_flags(&self, key: &str) {
        {
            let mut voice = self.lock_voice();
            let Some(call) = voice.calls.get_mut(key) else {
                return;
            };
            call.self_dirty = true;
            if call.self_syncing {
                return;
            }
            call.self_syncing = true;
        }
        let client = self.clone();
        let key = key.to_owned();
        self.inner
            .runtime
            .spawn(async move { client.sync_self_flags(&key).await });
    }

    async fn sync_self_flags(&self, key: &str) {
        let mut pause = SELF_SYNC_MIN;
        loop {
            let wanted = {
                let mut voice = self.lock_voice();
                let Some(call) = voice.calls.get_mut(key) else {
                    return;
                };
                if !call.self_dirty {
                    call.self_syncing = false;
                    return;
                }
                call.self_dirty = false;
                call.clone()
            };
            let request = Request::UpdateVoiceState(wanted.update());
            let wait = match self.request(key, request).await {
                Ok(Response::VoiceState(state)) if wanted.held_by(&state) => {
                    pause = SELF_SYNC_MIN;
                    continue;
                }
                // The server refuses the camera here: off, not asked again.
                Ok(Response::VoiceState(state))
                    if self.lock_voice().calls.get_mut(key).is_some_and(|call| {
                        call.drop_refused_camera(state.suppress, state.self_video)
                    }) =>
                {
                    self.end_refused_camera(key);
                    pause = SELF_SYNC_MIN;
                    continue;
                }
                // The server holds something else: once more.
                Ok(_) => pause,
                Err(CoreError::Server {
                    code: ErrorCode::RateLimited,
                    retry_after_ms,
                    ..
                }) => retry_after_ms.map_or(pause, |ms| {
                    Duration::from_millis(u64::from(ms)).max(SELF_SYNC_MIN)
                }),
                // Refused for good (not in voice there any more): the
                // voice state says what happened.
                Err(CoreError::Server { .. }) => {
                    if let Some(call) = self.lock_voice().calls.get_mut(key) {
                        call.self_syncing = false;
                    }
                    return;
                }
                // Not connected, or no answer: when it is back.
                Err(error) => {
                    tracing::debug!(target: "opencord_core::voice", %error, "voice flags not sent; trying again");
                    pause
                }
            };
            match self.lock_voice().calls.get_mut(key) {
                Some(call) => call.self_dirty = true,
                None => return,
            }
            tokio::time::sleep(wait).await;
            pause = (pause * 2).min(SELF_SYNC_MAX);
        }
    }

    /// Stops the camera of `key`'s call, which its server holds off.
    fn end_refused_camera(&self, key: &str) {
        if let Some(media) = self.inner.media.get() {
            let why = "Your camera was turned off: you can only listen here";
            media.video().end_camera_in(key, why);
        }
    }

    /// Video draws into this Flutter engine's textures from now on.
    pub fn video_init(&self, engine_handle: i64) {
        #[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
        if let Some(media) = self.inner.media.get() {
            media
                .video()
                .set_textures(Arc::new(crate::video::flutter::FlutterTextures::new(
                    engine_handle,
                )));
        }
        #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
        let _ = engine_handle;
    }

    /// Turns this device's camera on in its voice channel.
    pub async fn camera_start(
        &self,
        device_id: Option<String>,
    ) -> Result<CameraStarted, CoreError> {
        let media = self.inner.media.get().ok_or(CoreError::NotInitialized)?;
        let started = media.video().start_camera(device_id).await?;
        // The call it started in: the microphone may have moved since.
        if let Some(key) = media.video().camera_call(&started.track_id) {
            self.set_voice_video_in(&key, true);
        }
        Ok(started)
    }

    pub fn camera_stop(&self) {
        if let Some(media) = self.inner.media.get() {
            media.video().stop_camera();
        }
        self.set_voice_video(false);
    }

    /// The camera the user picked: every later start or resume opens it.
    pub fn camera_choose(&self, device_id: Option<String>) {
        if let Some(media) = self.inner.media.get() {
            media.video().choose_camera(device_id);
        }
    }

    /// What stands behind the person in this device's camera from now on.
    pub async fn camera_background(
        &self,
        background: crate::api::types::CameraBackground,
    ) -> Result<(), CoreError> {
        let media = self.inner.media.get().ok_or(CoreError::NotInitialized)?;
        media.video().set_background(background).await
    }

    /// Keeps a copy of a picture to stand behind the person; its path.
    pub fn camera_background_keep(&self, source: &str) -> Result<String, CoreError> {
        crate::video::background::keep(&self.inner.data_dir, Path::new(source))
    }

    /// Goes live: picks the source (the system's picker, or `source_id`
    /// from Opencord's own), creates the stream on the server, then
    /// publishes and sends the screen. Live already, it changes the source
    /// and keeps the stream and its viewers.
    pub async fn screen_share_start(
        &self,
        request: ScreenShareRequest,
        source_id: Option<String>,
    ) -> Result<ScreenShareStarted, CoreError> {
        use crate::video::screen;

        let media = self.inner.media.get().ok_or(CoreError::NotInitialized)?;
        let not_in_voice =
            || screen::screen_error(ScreenProblem::NotInVoice, "not in a voice channel");
        let (server_key, channel_id) = self
            .lock_voice()
            .mic_call()
            .map(|(key, call)| (key, call.channel_id))
            .ok_or_else(not_in_voice)?;
        // Beside another call's share, the system asks again: the token
        // would quietly share the same source here too.
        let token = if media.video().sharing_elsewhere(&server_key) {
            None
        } else {
            self.lock_voice().screen_restore_token.clone()
        };
        let pending = screen::pick(screen::shape(&request), token, source_id).await?;
        if pending.restore_token.is_some() {
            self.lock_voice().screen_restore_token = pending.restore_token.clone();
        }
        let created = self
            .create_stream(&server_key, channel_id, pending.kind, request)
            .await;
        let stream_key = match created {
            Ok(stream) => stream.stream_key,
            Err(error) => {
                drop_pending(pending);
                return Err(error);
            }
        };
        let live = media
            .video()
            .publish_screen(pending, server_key.clone(), stream_key.clone(), request)
            .await;
        match live {
            Ok(live) => {
                // The stream this call's share replaced is over.
                if let Some((server_key, stream_key)) = live.replaced {
                    self.delete_stream(&server_key, &stream_key).await;
                }
                Ok(live.started)
            }
            Err(error) => {
                self.delete_stream(&server_key, &stream_key).await;
                Err(error)
            }
        }
    }

    /// A new quality: the server checks it against its maximum first.
    pub async fn screen_share_update(&self, request: ScreenShareRequest) -> Result<(), CoreError> {
        let media = self.inner.media.get().ok_or(CoreError::NotInitialized)?;
        let Some((server_key, stream_key)) = media.video().screen_share() else {
            return Err(CoreError::InvalidInput {
                message: "not sharing a screen".to_owned(),
            });
        };
        let update = Request::UpdateStream(proto::UpdateStream {
            stream_key,
            resolution: Some(convert::screen_share_resolution_to_proto(request.resolution) as i32),
            fps: Some(request.fps),
            has_audio: Some(request.has_audio),
        });
        match self.request(&server_key, update).await? {
            Response::Stream(_) => {}
            other => return Err(unexpected(&other)),
        }
        media.video().reshape_screen(&server_key, request).await
    }

    pub async fn screen_share_stop(&self) -> Result<(), CoreError> {
        let media = self.inner.media.get().ok_or(CoreError::NotInitialized)?;
        if let Some((server_key, stream_key)) = media.video().stop_screen() {
            self.delete_stream(&server_key, &stream_key).await;
        }
        Ok(())
    }

    /// Goes live on the server (a stream in `channel_id`, where this user
    /// is in voice); the media is the caller's.
    pub async fn create_stream(
        &self,
        server_key: &str,
        channel_id: i64,
        kind: StreamSourceKind,
        request: ScreenShareRequest,
    ) -> Result<ScreenStream, CoreError> {
        let create = Request::CreateStream(proto::CreateStream {
            channel_id,
            source_kind: convert::stream_source_kind_to_proto(kind) as i32,
            resolution: convert::screen_share_resolution_to_proto(request.resolution) as i32,
            fps: request.fps,
            has_audio: request.has_audio,
        });
        match self.request(server_key, create).await? {
            Response::Stream(stream) => Ok(convert::stream(stream)),
            other => Err(unexpected(&other)),
        }
    }

    /// Ends a stream on the server; one already gone is fine.
    pub async fn delete_stream(&self, server_key: &str, stream_key: &str) {
        let request = Request::DeleteStream(proto::DeleteStream {
            stream_key: stream_key.to_owned(),
        });
        if let Err(error) = self.request(server_key, request).await {
            tracing::debug!(%error, "the stream could not be ended on the server");
        }
    }

    /// Starts or stops watching a stream in one of this device's calls:
    /// the one in the stream's channel (`stream:<channel>:<user>`), or the
    /// microphone's.
    pub async fn stream_watch(&self, stream_key: &str, watching: bool) -> Result<(), CoreError> {
        let channel = stream_key
            .split(':')
            .nth(1)
            .and_then(|channel| channel.parse::<i64>().ok());
        let server_key = {
            let voice = self.lock_voice();
            let in_channel = voice
                .calls
                .iter()
                .find(|(_, call)| Some(call.channel_id) == channel)
                .map(|(key, _)| key.clone());
            in_channel.or_else(|| voice.mic().map(str::to_owned))
        };
        let Some(server_key) = server_key else {
            return Err(CoreError::Server {
                code: ErrorCode::VoiceNotConnected,
                message: "not in a voice channel".to_owned(),
                retry_after_ms: None,
            });
        };
        let key = stream_key.to_owned();
        let request = match watching {
            true => Request::WatchStream(proto::WatchStream { stream_key: key }),
            false => Request::UnwatchStream(proto::UnwatchStream { stream_key: key }),
        };
        match self.request(&server_key, request).await? {
            Response::Ack(_) => {}
            other => return Err(unexpected(&other)),
        }
        // `stream:<channel>:<user>`: no longer watched, its sound stops.
        let streamer = stream_key
            .rsplit(':')
            .next()
            .and_then(|user| user.parse::<i64>().ok());
        if let (false, Some(user_id), Some(media)) = (watching, streamer, self.inner.media.get()) {
            media.stop_stream_audio(&server_key, user_id);
        }
        Ok(())
    }

    /// How loud someone's screen share sound is on this device, apart from
    /// their voice (plan §10.5).
    pub fn set_stream_volume(&self, server_key: &str, user_id: i64, volume: f32) {
        if let Some(media) = self.inner.media.get() {
            media.set_stream_volume(server_key, user_id, volume.clamp(0.0, 2.0));
        }
    }

    pub fn set_stream_mute(&self, server_key: &str, user_id: i64, muted: bool) {
        if let Some(media) = self.inner.media.get() {
            media.set_stream_mute(server_key, user_id, muted);
        }
    }

    /// Whose sound this device's window share sends: an app by name (from
    /// [`crate::api::client::screen_audio_apps`]), or none.
    pub fn screen_share_audio_from(&self, app: Option<String>) -> Result<(), CoreError> {
        let media = self.inner.media.get().ok_or(CoreError::NotInitialized)?;
        media.video().share_audio_from(app)
    }

    /// The tiles the app shows video in, and their sizes.
    pub fn video_set_wants(&self, wants: Vec<VideoWant>) {
        if let Some(media) = self.inner.media.get() {
            media.video().set_wants(wants);
        }
    }

    pub async fn server_mute(&self, key: &str, user_id: i64, value: bool) -> Result<(), CoreError> {
        let request = Request::ServerMuteMember(proto::ServerMuteMember { user_id, value });
        expect_voice_state(self.request(key, request).await?).map(|_| ())
    }

    pub async fn server_deafen(
        &self,
        key: &str,
        user_id: i64,
        value: bool,
    ) -> Result<(), CoreError> {
        let request = Request::ServerDeafenMember(proto::ServerDeafenMember { user_id, value });
        expect_voice_state(self.request(key, request).await?).map(|_| ())
    }

    pub async fn move_member(
        &self,
        key: &str,
        user_id: i64,
        channel_id: i64,
    ) -> Result<(), CoreError> {
        let request = Request::MoveMember(proto::MoveMember {
            user_id,
            channel_id,
        });
        expect_voice_state(self.request(key, request).await?).map(|_| ())
    }

    pub async fn disconnect_member(&self, key: &str, user_id: i64) -> Result<(), CoreError> {
        let request = Request::DisconnectMember(proto::DisconnectMember { user_id });
        expect_ack(self.request(key, request).await?)
    }

    /// Plays a sound in `channel_id` for everyone there (plan §11.5). For a
    /// sound from another server, `external` is that server's key and the
    /// sound.
    pub async fn soundboard_play(
        &self,
        key: &str,
        channel_id: i64,
        sound_ref: &str,
        external: Option<(String, SoundboardSound)>,
    ) -> Result<(), CoreError> {
        self.inner
            .soundboard
            .play(self, key, channel_id, sound_ref, external)
            .await
    }

    /// A sound as the mixer would play it: mono samples at 48 kHz, from the
    /// cache or fetched, and its volume in percent. For headless clients
    /// such as the voicebot, which bring their own media.
    pub async fn soundboard_samples(
        &self,
        key: &str,
        sound_ref: &str,
    ) -> Result<(Arc<[f32]>, u32), CoreError> {
        self.inner.soundboard.samples(self, key, sound_ref).await
    }

    /// Plays a sound on this device only.
    pub async fn soundboard_preview(&self, key: &str, sound_ref: &str) -> Result<(), CoreError> {
        self.inner.soundboard.preview(self, key, sound_ref).await
    }

    /// Plays a voice event's sound here only, at `volume` (0–1): in the
    /// call when there is one, else through an engine started for it.
    pub fn play_cue(&self, cue: VoiceCue, volume: f32) {
        let Some(media) = self.media() else {
            return;
        };
        match cue_samples(cue) {
            Ok(samples) => media.preview(samples, volume.clamp(0.0, 1.0)),
            Err(error) => tracing::warn!(%error, ?cue, "a voice cue could not be decoded"),
        }
    }

    /// The soundboard's volume (0–1) and "Mute all soundboards".
    pub fn soundboard_set_listening(&self, volume: f32, muted: bool) {
        self.inner.soundboard.set_listening(volume, muted);
    }

    pub fn soundboard_mute_player(&self, key: &str, user_id: i64, muted: bool) {
        self.inner.soundboard.set_player_muted(key, user_id, muted);
    }

    pub async fn update_soundboard_sound(
        &self,
        key: &str,
        sound_id: i64,
        changes: SoundboardSoundChanges,
    ) -> Result<SoundboardSound, CoreError> {
        let request = Request::UpdateSoundboardSound(proto::UpdateSoundboardSound {
            sound_id,
            name: changes.name,
            emoji: changes.emoji,
            volume: changes.volume,
        });
        match self.request(key, request).await? {
            Response::SoundboardSound(sound) => Ok(convert::soundboard_sound(sound)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn delete_soundboard_sound(&self, key: &str, sound_id: i64) -> Result<(), CoreError> {
        let request = Request::DeleteSoundboardSound(proto::DeleteSoundboardSound { sound_id });
        expect_ack(self.request(key, request).await?)
    }

    /// Opens a file for the trim editor (plan §11.3).
    pub async fn soundboard_open_draft(&self, path: String) -> Result<SoundDraft, CoreError> {
        self.inner.soundboard.open_draft(path).await
    }

    pub async fn soundboard_preview_draft(
        &self,
        selection: SoundSelection,
    ) -> Result<(), CoreError> {
        self.inner.soundboard.preview_draft(self, selection).await
    }

    pub async fn soundboard_upload(
        &self,
        key: &str,
        selection: SoundSelection,
        name: String,
        emoji: Option<String>,
    ) -> Result<SoundboardSound, CoreError> {
        self.inner
            .soundboard
            .upload(self, key, selection, name, emoji)
            .await
    }

    /// Stops the preview playing on this device, if any.
    pub fn soundboard_stop_preview(&self) {
        if let Some(media) = self.media() {
            media.stop_preview();
        }
    }

    pub fn soundboard_close_draft(&self, draft_id: u64) {
        self.inner.soundboard.close_draft(draft_id);
    }

    pub async fn update_voice_settings(
        &self,
        key: &str,
        changes: VoiceSettingsChanges,
    ) -> Result<VoiceSettings, CoreError> {
        let request = Request::UpdateVoiceSettings(convert::voice_settings_changes(changes));
        match self.request(key, request).await? {
            Response::VoiceSettings(settings) => Ok(convert::voice_settings(settings)),
            other => Err(unexpected(&other)),
        }
    }

    /// Follows this device's voice state through the events: moves and
    /// disconnects by moderators, losing the channel, another device taking
    /// over, and getting back in after a fresh session.
    fn observe(&self, event: &CoreEvent) {
        self.inner.soundboard.observe(self, event);
        let key = &event.server_key;
        self.inner.views.observe(key, &event.payload);
        match &event.payload {
            CoreEventPayload::Ready(snapshot) => {
                let self_id = snapshot.self_user.id;
                let rejoin = {
                    let mut voice = self.lock_voice();
                    voice.self_ids.insert(key.clone(), self_id);
                    voice
                        .calls
                        .get(key)
                        .map(|call| call.channel_id)
                        .filter(|channel_id| {
                            !snapshot.voice_states.iter().any(|state| {
                                state.user_id == self_id
                                    && state.this_device
                                    && state.channel_id == Some(*channel_id)
                            })
                        })
                };
                if let Some(channel_id) = rejoin {
                    let client = self.clone();
                    let key = key.clone();
                    self.inner
                        .runtime
                        .spawn(async move { client.rejoin(&key, channel_id).await });
                }
            }
            CoreEventPayload::VoiceStateUpdate(state) => {
                let mut camera_off = false;
                {
                    let mut voice = self.lock_voice();
                    if voice.self_ids.get(key) != Some(&state.user_id) {
                        return;
                    }
                    let here = voice.calls.contains_key(key);
                    if state.this_device {
                        match state.channel_id {
                            Some(channel_id) => {
                                // A call the server put this device in
                                // first, a join still on its way, takes
                                // the flags the server holds.
                                let call = voice.calls.entry(key.clone()).or_insert_with(|| {
                                    Call::joined(channel_id, state.self_mute, state.self_deaf)
                                });
                                camera_off = call.follow(channel_id, state);
                            }
                            None if here => {
                                voice.remove(key);
                            }
                            None => {}
                        }
                    } else if here {
                        voice.remove(key);
                    }
                }
                if camera_off {
                    self.end_refused_camera(key);
                }
                self.sync_media();
            }
            // A plugin started, stopped or changed: its assets may have too.
            CoreEventPayload::PluginChannelTypesUpdate(_)
            | CoreEventPayload::PluginActivitiesUpdate(_) => self.inner.views.forget_assets(key),
            CoreEventPayload::StreamDelete { stream_key, .. } => {
                if let Some(media) = self.inner.media.get() {
                    media.video().screen_ended_by_server(key, stream_key);
                }
            }
            _ => {}
        }
    }

    /// Gets back into `channel_id` after a fresh session. If the server says
    /// no, this device has left, and the app hears so. Told to slow down, it
    /// tries again once the server's wait is over, while it still wants that
    /// channel.
    async fn rejoin(&self, key: &str, channel_id: i64) {
        let mut tries = 0;
        let (code, message) = loop {
            let Some(request) = self.voice_update(key) else {
                return;
            };
            let Err(CoreError::Server {
                code,
                message,
                retry_after_ms,
            }) = self.request(key, request).await
            else {
                return;
            };
            tries += 1;
            if code != ErrorCode::RateLimited || tries == REJOIN_TRIES {
                break (code, message);
            }
            let wait = retry_after_ms.map_or(REJOIN_WAIT, |ms| {
                Duration::from_millis(u64::from(ms)).max(REJOIN_WAIT)
            });
            tokio::time::sleep(wait).await;
            if !self.lock_voice().in_call(key, channel_id) {
                return;
            }
        };
        if matches!(code, ErrorCode::RateLimited | ErrorCode::Internal) {
            return;
        }
        let self_id = {
            let mut voice = self.lock_voice();
            if !voice.in_call(key, channel_id) {
                return;
            }
            voice.remove(key);
            voice.self_ids.get(key).copied()
        };
        self.sync_media();
        let _ = self.inner.outward.send(CoreEvent {
            server_key: key.to_owned(),
            payload: CoreEventPayload::VoiceRejoinFailed {
                channel_id,
                message,
            },
        });
        if let Some(user_id) = self_id {
            let _ = self.inner.outward.send(CoreEvent {
                server_key: key.to_owned(),
                payload: CoreEventPayload::VoiceStateUpdate(VoiceState {
                    user_id,
                    channel_id: None,
                    this_device: true,
                    self_mute: false,
                    self_deaf: false,
                    server_mute: false,
                    server_deaf: false,
                    suppress: false,
                    self_video: false,
                    self_stream: false,
                    self_video_paused: false,
                    self_stream_paused: false,
                }),
            });
        }
    }

    /// The update asking `key`'s server for this device's call there and
    /// its flags.
    fn voice_update(&self, key: &str) -> Option<Request> {
        let voice = self.lock_voice();
        let call = voice.calls.get(key)?;
        Some(Request::UpdateVoiceState(call.update()))
    }

    fn lock_voice(&self) -> MutexGuard<'_, Voice> {
        self.inner
            .voice
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) async fn request(&self, key: &str, kind: Request) -> Result<Response, CoreError> {
        let commands = self
            .lock_connections()
            .get(key)
            .map(|connection| connection.commands.clone());
        let Some(commands) = commands else {
            return Err(if self.lock_store().server(key).is_some() {
                CoreError::NotConnected
            } else {
                CoreError::UnknownServer
            });
        };
        let (reply, response) = oneshot::channel();
        commands
            .send(Command::Request { kind, reply })
            .await
            .map_err(|_| CoreError::NotConnected)?;
        match response.await.map_err(|_| CoreError::NotConnected)?? {
            Response::Error(error) => Err(convert::error(error)),
            response => Ok(response),
        }
    }

    /// An invite's links: through its domain when it has one (no
    /// fingerprint when an authority vouches for the domain), else through
    /// the address the server was added with (plan §7.6).
    fn invite_view(&self, key: &str, invite: proto::Invite) -> Invite {
        let pin = self.lock_store().pin(key);
        let (link, web_link) = match &invite.address {
            Some(domain) => {
                let port = u16::try_from(domain.port).unwrap_or(DEFAULT_PORT);
                let link = InviteLink {
                    address: ServerAddress {
                        host: domain.host.clone(),
                        port,
                    },
                    code: invite.code.clone(),
                    fingerprint: pin.filter(|_| !domain.trusted_certificate),
                };
                let web = match port {
                    443 => format!("https://{}/invite/{}", domain.host, invite.code),
                    port => format!("https://{}:{port}/invite/{}", domain.host, invite.code),
                };
                (link.to_string(), Some(web))
            }
            None => {
                let link = ServerAddress::parse(key)
                    .map(|address| {
                        InviteLink {
                            address,
                            code: invite.code.clone(),
                            fingerprint: pin,
                        }
                        .to_string()
                    })
                    .unwrap_or_default();
                (link, None)
            }
        };
        convert::invite(invite, link, web_link)
    }

    fn context(&self, key: String, address: ServerAddress, credentials: Credentials) -> Context {
        Context {
            key,
            address,
            credentials,
            store: Arc::clone(&self.inner.store),
            events: self.inner.events.clone(),
            voice_servers: self.inner.voice_servers.clone(),
            media_tokens: Arc::clone(&self.inner.media_tokens),
            routes: Arc::clone(&self.inner.routes),
            clocks: Arc::clone(&self.inner.clocks),
            uploads: Arc::clone(&self.inner.uploads),
            private: self.inner.private.clone(),
            views: self.inner.views.clone(),
        }
    }

    /// This person's music volume (0–2), mute and "Lower music while people
    /// talk", for every server (Phase 3 plan §19.8). Kept on this device.
    pub fn music_set_listening(&self, volume: f32, muted: bool, duck: bool) {
        let listening = MusicListening::clamped(volume, muted, duck);
        *self
            .inner
            .music_listening
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = listening;
        if let Some(media) = self.media() {
            media.set_music_listening(listening);
        }
    }

    /// The server's clock minus this device's, in ms; 0 until known.
    pub(crate) fn server_clock_offset(&self, key: &str) -> i64 {
        self.inner
            .clocks
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(key)
            .map_or(0, crate::server_clock::ServerClock::offset_ms)
    }

    fn credentials(&self) -> Option<Credentials> {
        let mut credentials = self
            .inner
            .credentials
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()?;
        credentials.features = self
            .inner
            .features
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        Some(credentials)
    }

    fn lock_store(&self) -> MutexGuard<'_, Store> {
        self.inner
            .store
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn lock_connections(&self) -> MutexGuard<'_, HashMap<String, Connection>> {
        self.inner
            .connections
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }
}

struct Target {
    address: ServerAddress,
    invite_code: Option<String>,
    fingerprint: Option<Fingerprint>,
    claim_token: Option<String>,
}

/// An invite link, an owner link, a bare `opencord://` or `opencords://`
/// link, or `host[:port]`.
fn parse_target(input: &str) -> Result<Target, CoreError> {
    let input = input.trim();
    if is_link(input) {
        if let Some(link) = OwnerLink::parse(input).map_err(invalid_input)? {
            return Ok(Target {
                address: link.address,
                invite_code: None,
                fingerprint: link.fingerprint,
                claim_token: Some(link.claim_token),
            });
        }
        match InviteLink::parse(input) {
            Ok(link) => Ok(Target {
                address: link.address,
                invite_code: Some(link.code),
                fingerprint: link.fingerprint,
                claim_token: None,
            }),
            Err(AddressError::NotAnInvite) => Ok(Target {
                address: ServerAddress::parse_link(input).map_err(invalid_input)?,
                invite_code: None,
                fingerprint: None,
                claim_token: None,
            }),
            Err(error) => Err(invalid_input(error)),
        }
    } else {
        Ok(Target {
            address: parse_address(input)?,
            invite_code: None,
            fingerprint: None,
            claim_token: None,
        })
    }
}

fn parse_address(input: &str) -> Result<ServerAddress, CoreError> {
    ServerAddress::parse(input).map_err(invalid_input)
}

fn invalid_input(error: impl std::fmt::Display) -> CoreError {
    CoreError::InvalidInput {
        message: error.to_string(),
    }
}

/// Who this device is on a server, for its plugin views: ids as decimal
/// strings, the name members see.
fn server_view(saved: &SavedServer, pin: Option<Fingerprint>) -> Server {
    Server {
        key: saved.key.clone(),
        name: saved.name.clone(),
        host: saved.host.clone(),
        port: saved.port,
        user_id: saved.user_id,
        fingerprint: pin.as_ref().map(format_fingerprint),
        addresses: saved
            .addresses
            .iter()
            .map(|address| {
                ServerAddress {
                    host: address.host.clone(),
                    port: address.port,
                }
                .to_string()
            })
            .collect(),
    }
}

async fn stop(connection: Connection) {
    let _ = connection.commands.send(Command::Shutdown).await;
    let _ = connection.task.await;
}

fn leave_voice() -> Request {
    Request::UpdateVoiceState(proto::UpdateVoiceState::default())
}

fn expect_voice_state(response: Response) -> Result<proto::VoiceState, CoreError> {
    match response {
        Response::VoiceState(state) => Ok(state),
        other => Err(unexpected(&other)),
    }
}

impl Client {
    /// Voice media, once the app turned it on.
    pub(crate) fn media(&self) -> Option<&Media> {
        self.inner.media.get()
    }

    pub(crate) fn soundboard(&self) -> Arc<Soundboard> {
        Arc::clone(&self.inner.soundboard)
    }

    /// Makes this person's profile picture from the file at `source`, or
    /// removes it; its hash. Kept here; `upload_avatar` sends it.
    pub fn set_own_avatar(&self, source: Option<&str>) -> Result<Option<String>, CoreError> {
        self.inner.avatars.set_own(source)
    }

    pub fn own_avatar_file(&self) -> Option<String> {
        self.inner.avatars.own_file()
    }

    pub fn own_avatar_hash(&self) -> Option<String> {
        self.inner.avatars.own_hash()
    }

    /// Sends this person's picture, or that there is none, to the server
    /// at `key`.
    pub async fn upload_avatar(&self, key: &str) -> Result<User, CoreError> {
        self.inner.avatars.upload_own(self, key).await
    }

    /// The icon of the server at `key`, made from the file at `source`,
    /// or none. Manage server.
    pub async fn set_server_icon(
        &self,
        key: &str,
        source: Option<String>,
    ) -> Result<ServerInfo, CoreError> {
        self.inner.avatars.set_icon(self, key, source).await
    }

    /// The file of the profile picture or server icon named `hash`.
    pub async fn avatar_path(&self, key: &str, hash: &str) -> Result<String, CoreError> {
        self.inner.avatars.get(self, key, hash).await
    }

    pub(crate) fn artwork(&self) -> Arc<ArtworkCache> {
        Arc::clone(&self.inner.artwork)
    }

    /// Owner or MANAGE_SERVER. `None` leaves a setting as it is.
    pub async fn update_upload_settings(
        &self,
        key: &str,
        blocked_extensions: Option<Vec<String>>,
    ) -> Result<UploadSettings, CoreError> {
        let request = Request::UpdateUploadSettings(proto::UpdateUploadSettings {
            blocked_extensions: blocked_extensions
                .map(|extensions| proto::BlockedExtensions { extensions }),
        });
        match self.request(key, request).await? {
            Response::UploadSettings(settings) => Ok(convert::upload_settings(settings)),
            other => Err(unexpected(&other)),
        }
    }

    /// MANAGE_SERVER. `None` leaves a setting as it is.
    pub async fn update_private_settings(
        &self,
        key: &str,
        enabled: Option<bool>,
        friends_only: Option<bool>,
    ) -> Result<PrivateSettings, CoreError> {
        let request = Request::UpdatePrivateSettings(proto::UpdatePrivateSettings {
            enabled,
            friends_only,
        });
        match self.request(key, request).await? {
            Response::PrivateSettings(settings) => Ok(convert::private_settings(settings)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn storage_get(&self, key: &str) -> Result<StorageInfo, CoreError> {
        expect_storage(
            self.request(key, Request::GetStorage(proto::GetStorage {}))
                .await?,
        )
    }

    pub async fn storage_add(
        &self,
        key: &str,
        name: String,
        s3: S3Config,
    ) -> Result<StorageInfo, CoreError> {
        let request = Request::AddStorage(proto::AddStorage {
            name,
            s3: Some(convert::s3_config_to_proto(s3)),
        });
        expect_storage(self.request(key, request).await?)
    }

    pub async fn storage_update(
        &self,
        key: &str,
        storage_id: i64,
        name: Option<String>,
        s3: Option<S3Config>,
    ) -> Result<StorageInfo, CoreError> {
        let request = Request::UpdateStorage(proto::UpdateStorage {
            storage_id,
            name,
            s3: s3.map(convert::s3_config_to_proto),
        });
        expect_storage(self.request(key, request).await?)
    }

    pub async fn storage_test(
        &self,
        key: &str,
        target: StorageTestTarget,
    ) -> Result<StorageTestResult, CoreError> {
        let (target, keys_from) = match target {
            StorageTestTarget::Existing { storage_id } => {
                (proto::test_storage::Target::StorageId(storage_id), None)
            }
            StorageTestTarget::Config { s3 } => (
                proto::test_storage::Target::S3(convert::s3_config_to_proto(s3)),
                None,
            ),
            StorageTestTarget::Edited { storage_id, s3 } => (
                proto::test_storage::Target::S3(convert::s3_config_to_proto(s3)),
                Some(storage_id),
            ),
        };
        let request = Request::TestStorage(proto::TestStorage {
            target: Some(target),
            keys_from,
        });
        match self.request(key, request).await? {
            Response::StorageTest(test) => Ok(convert::storage_test(test)),
            other => Err(unexpected(&other)),
        }
    }

    pub async fn storage_activate(
        &self,
        key: &str,
        storage_id: i64,
    ) -> Result<StorageInfo, CoreError> {
        let request = Request::ActivateStorage(proto::ActivateStorage { storage_id });
        expect_storage(self.request(key, request).await?)
    }

    pub async fn storage_remove(
        &self,
        key: &str,
        storage_id: i64,
    ) -> Result<StorageInfo, CoreError> {
        let request = Request::RemoveStorage(proto::RemoveStorage { storage_id });
        expect_storage(self.request(key, request).await?)
    }

    pub async fn storage_move_start(&self, key: &str) -> Result<StorageInfo, CoreError> {
        let request = Request::StartStorageMove(proto::StartStorageMove {});
        expect_storage(self.request(key, request).await?)
    }

    pub async fn storage_move_stop(&self, key: &str) -> Result<StorageInfo, CoreError> {
        let request = Request::StopStorageMove(proto::StopStorageMove {});
        expect_storage(self.request(key, request).await?)
    }

    pub(crate) fn transfers(&self) -> &Transfers {
        &self.inner.transfers
    }

    pub(crate) fn uploads(&self) -> Arc<Uploads> {
        Arc::clone(&self.inner.uploads)
    }

    pub(crate) fn downloads(&self) -> &Downloads {
        &self.inner.downloads
    }

    /// An event of this client's own, for the app.
    pub(crate) fn emit(&self, key: &str, payload: CoreEventPayload) {
        let event = CoreEvent {
            server_key: key.to_owned(),
            payload,
        };
        if self.inner.outward.send(event).is_err() {
            tracing::debug!("an event was dropped: the app stopped listening");
        }
    }

    /// Saves the attachment at `path`; `DownloadProgress` events follow it.
    pub async fn download_attachment(
        &self,
        key: &str,
        attachment_id: i64,
        path: String,
    ) -> Result<(), CoreError> {
        download::save(self, key, attachment_id, path).await
    }

    /// Stops a `download_attachment`; it returns `Cancelled`.
    pub fn cancel_download(&self, key: &str, attachment_id: i64) {
        self.inner.downloads.cancel(key, attachment_id);
    }

    /// Test hook: the next `count` answers to upload pieces are dropped, as
    /// if the network lost them after the server took the piece.
    #[doc(hidden)]
    pub fn lose_upload_answers(&self, count: u32) {
        self.inner.uploads.lose_answers(count);
    }

    /// Test hook: the server at `key` will refuse this device's media token
    /// until it is renewed.
    #[doc(hidden)]
    pub fn spoil_media_token(&self, key: &str) {
        self.inner
            .media_tokens
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(key.to_owned(), "spoiled".to_owned());
    }

    pub(crate) fn media_cache(&self) -> Option<Arc<MediaCache>> {
        self.inner
            .media_cache
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// A thumbnail, or an original of at most 64 MiB, through the cache.
    pub async fn attachment_bytes(
        &self,
        key: &str,
        attachment_id: i64,
        variant: AttachmentVariant,
    ) -> Result<Vec<u8>, CoreError> {
        download::bytes(self, key, attachment_id, variant).await
    }

    /// An attachment's original for the page of the plugin `plugin_id`,
    /// which the server answers only if the plugin may read it.
    pub async fn attachment_for_page(
        &self,
        key: &str,
        plugin_id: &str,
        attachment_id: i64,
    ) -> Result<Vec<u8>, CoreError> {
        download::for_page(self, key, plugin_id, attachment_id).await
    }

    /// Turns the attachment cache on, sealed with this 32-byte key.
    pub fn media_cache_init(&self, key: &[u8]) -> Result<(), CoreError> {
        let key: [u8; 32] = key.try_into().map_err(|_| CoreError::InvalidInput {
            message: "the media cache's key must be 32 bytes".to_owned(),
        })?;
        let cache = MediaCache::open(
            self.inner.data_dir.join(cache::DIR),
            opencord_common::blob::BlobKey::from_bytes(key),
            cache::LIMIT,
        )
        .map_err(|error| CoreError::Storage {
            message: error.to_string(),
        })?;
        *self
            .inner
            .media_cache
            .write()
            .unwrap_or_else(PoisonError::into_inner) = Some(Arc::new(cache));
        Ok(())
    }

    pub async fn media_cache_size(&self) -> Result<u64, CoreError> {
        download::cache_size(self.media_cache()).await
    }

    pub async fn media_cache_clear(&self) -> Result<(), CoreError> {
        download::cache_clear(self.media_cache()).await
    }

    /// A request answered with an ack.
    pub(crate) async fn ack(&self, key: &str, kind: Request) -> Result<(), CoreError> {
        expect_ack(self.request(key, kind).await?)
    }
}

fn expect_ack(response: Response) -> Result<(), CoreError> {
    match response {
        Response::Ack(_) => Ok(()),
        other => Err(unexpected(&other)),
    }
}

fn expect_message(response: Response) -> Result<Message, CoreError> {
    match response {
        Response::Message(message) => Ok(convert::message(message)),
        other => Err(unexpected(&other)),
    }
}

fn expect_channel(response: Response) -> Result<Channel, CoreError> {
    match response {
        Response::Channel(channel) => Ok(convert::channel(channel)),
        other => Err(unexpected(&other)),
    }
}

fn expect_storage(response: Response) -> Result<StorageInfo, CoreError> {
    match response {
        Response::Storage(storage) => Ok(convert::storage(storage)),
        other => Err(unexpected(&other)),
    }
}

fn expect_role(response: Response) -> Result<Role, CoreError> {
    match response {
        Response::Role(role) => Ok(convert::role(role)),
        other => Err(unexpected(&other)),
    }
}

fn expect_member(response: Response) -> Result<Member, CoreError> {
    match response {
        Response::Member(member) => Ok(convert::member(member)),
        other => Err(unexpected(&other)),
    }
}

/// A picked screen that will not go live: its capture stops off the async
/// runtime.
fn drop_pending(pending: crate::video::screen::Pending) {
    std::thread::spawn(move || drop(pending));
}

/// Names only the response's kind: its fields can hold keys, ciphertext
/// and names, which never go into an error or a log.
pub(crate) fn unexpected(response: &Response) -> CoreError {
    let debug = format!("{response:?}");
    let kind = debug.split(['(', ' ', '{']).next().unwrap_or_default();
    CoreError::Connection {
        message: format!("the server sent an unexpected response: {kind}"),
    }
}

fn unix_ms() -> i64 {
    let since_epoch = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    i64::try_from(since_epoch.as_millis()).unwrap_or(i64::MAX)
}

/// Whether the wall clock ran well past `expected` between `before` and
/// `now`: the computer slept. A clock set back is not sleep.
fn slept(before: SystemTime, now: SystemTime, expected: Duration) -> bool {
    now.duration_since(before)
        .is_ok_and(|elapsed| elapsed > expected + SLEEP_GAP)
}

/// What the server last heard about this device's idle time.
struct IdleReport {
    target: (String, i64),
    away: bool,
    at: std::time::Instant,
}

/// What to tell the server, if anything, with `idle` measured now in
/// `target`: `Some(Some(ms))` away, `Some(None)` back, `None` nothing new.
fn idle_report(
    sent: Option<&IdleReport>,
    target: &(String, i64),
    idle: Duration,
) -> Option<Option<u64>> {
    let away = idle >= opencord_media::idle::THRESHOLD;
    let due = match sent {
        None => away,
        Some(sent) => {
            sent.target != *target
                || sent.away != away
                || (away && sent.at.elapsed() >= IDLE_REPEAT_EVERY)
        }
    };
    due.then(|| away.then(|| u64::try_from(idle.as_millis()).unwrap_or(u64::MAX)))
}

/// A cue's samples, decoded once.
fn cue_samples(cue: VoiceCue) -> Result<Arc<[f32]>, opencord_media::soundboard::SoundError> {
    use opencord_media::soundboard::cues::Cue;

    static DECODED: OnceLock<Mutex<HashMap<VoiceCue, Arc<[f32]>>>> = OnceLock::new();
    let decoded = DECODED.get_or_init(Mutex::default);
    if let Some(samples) = decoded
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .get(&cue)
    {
        return Ok(Arc::clone(samples));
    }
    let file = match cue {
        VoiceCue::Join => Cue::Join,
        VoiceCue::Leave => Cue::Leave,
        VoiceCue::UserJoin => Cue::UserJoin,
        VoiceCue::UserLeave => Cue::UserLeave,
        VoiceCue::Mute => Cue::Mute,
        VoiceCue::Unmute => Cue::Unmute,
        VoiceCue::Deafen => Cue::Deafen,
        VoiceCue::Undeafen => Cue::Undeafen,
        VoiceCue::StreamStart => Cue::StreamStart,
        VoiceCue::StreamStop => Cue::StreamStop,
    }
    .file();
    let samples: Arc<[f32]> = Arc::from(opencord_media::soundboard::decode_mono(file)?);
    decoded
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .insert(cue, Arc::clone(&samples));
    Ok(samples)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_unexpected_response_names_only_its_kind() {
        let response = Response::PendingEvents(proto::PendingEvents {
            events: vec![proto::PendingEvent {
                id: 1,
                created_at_ms: 2,
                kind: Some(proto::pending_event::Kind::PrivateMessage(
                    proto::PrivateMessage {
                        sender: Some(proto::User {
                            id: 3,
                            public_key: vec![7; 32],
                            display_name: "Zebulon Quartz".to_owned(),
                            avatar_hash: String::new(),
                        }),
                        sender_device_id: vec![8; 16],
                        olm_type: 1,
                        body: vec![9; 64],
                        sent_at_ms: 4,
                    },
                )),
            }],
            more: false,
        });

        assert_eq!(
            unexpected(&response).to_string(),
            "could not connect: the server sent an unexpected response: PendingEvents"
        );
    }

    #[test]
    fn targets_are_invite_links_or_addresses() {
        let link = parse_target(&format!(
            "opencord://chat.example.com:7711/invite/abc#fp={}",
            "ab".repeat(32)
        ))
        .unwrap();
        let address = parse_target(" chat.example.com ").unwrap();

        assert_eq!(link.address.to_string(), "chat.example.com:7711");
        assert_eq!(link.invite_code.as_deref(), Some("abc"));
        assert_eq!(link.fingerprint, Some([0xab; 32]));
        assert_eq!(address.address.to_string(), "chat.example.com:7710");
        assert_eq!(address.invite_code, None);
        assert!(matches!(
            parse_target("opencord://host/join/x"),
            Err(CoreError::InvalidInput { .. })
        ));
    }

    #[test]
    fn an_owner_link_carries_the_claim_token_and_fingerprint() {
        let target = parse_target(&format!(
            "opencord://chat.example.com?claim=abc123#fp={}",
            "ab".repeat(32)
        ))
        .unwrap();

        assert_eq!(target.address.to_string(), "chat.example.com:7710");
        assert_eq!(target.claim_token.as_deref(), Some("abc123"));
        assert_eq!(target.fingerprint, Some([0xab; 32]));
        assert_eq!(target.invite_code, None);
    }

    #[test]
    fn bare_links_name_a_server_on_their_schemes_port() {
        let plain = parse_target("opencord://chat.example.com").unwrap();
        let secure = parse_target("opencords://chat.example.com/").unwrap();
        let invite = parse_target("opencords://chat.example.com/invite/abc").unwrap();

        assert_eq!(plain.address.to_string(), "chat.example.com:7710");
        assert_eq!(plain.invite_code, None);
        assert_eq!(secure.address.to_string(), "chat.example.com:443");
        assert_eq!(secure.invite_code, None);
        assert_eq!(invite.address.to_string(), "chat.example.com:443");
        assert_eq!(invite.invite_code.as_deref(), Some("abc"));
    }

    #[test]
    fn every_voice_cue_decodes_once_and_is_kept() {
        for cue in [
            VoiceCue::Join,
            VoiceCue::Leave,
            VoiceCue::UserJoin,
            VoiceCue::UserLeave,
            VoiceCue::Mute,
            VoiceCue::Unmute,
            VoiceCue::Deafen,
            VoiceCue::Undeafen,
            VoiceCue::StreamStart,
            VoiceCue::StreamStop,
        ] {
            let first = cue_samples(cue).unwrap();
            assert!(first.len() > 48_000 / 20, "{cue:?} is too short");
            assert!(Arc::ptr_eq(&first, &cue_samples(cue).unwrap()));
        }
    }

    #[test]
    fn the_server_hears_of_idle_time_once_it_crosses_a_minute_and_when_it_ends() {
        let general = ("server".to_owned(), 1);
        let minute = opencord_media::idle::THRESHOLD;
        let report = |away, target: &(String, i64)| IdleReport {
            target: target.clone(),
            away,
            at: std::time::Instant::now(),
        };

        // In use, and nothing said yet: nothing to say.
        assert_eq!(idle_report(None, &general, Duration::ZERO), None);
        assert_eq!(
            idle_report(None, &general, minute),
            Some(Some(60_000)),
            "away"
        );
        let away = report(true, &general);
        assert_eq!(idle_report(Some(&away), &general, minute * 2), None);
        assert_eq!(
            idle_report(Some(&away), &general, Duration::ZERO),
            Some(None),
            "back"
        );
        // Moved elsewhere while away: the new channel hears it too.
        let other = ("server".to_owned(), 2);
        assert_eq!(idle_report(Some(&away), &other, minute), Some(Some(60_000)));
        let back = report(false, &general);
        assert_eq!(idle_report(Some(&back), &general, Duration::ZERO), None);
    }

    #[test]
    fn a_wall_clock_far_ahead_of_the_timer_means_the_computer_slept() {
        let before = SystemTime::UNIX_EPOCH + Duration::from_secs(1_000_000);
        let every = Duration::from_secs(2);

        assert!(!slept(before, before + every, every));
        assert!(!slept(before, before + Duration::from_secs(6), every));
        assert!(slept(before, before + Duration::from_secs(90), every));
        // Set back: not sleep.
        assert!(!slept(before, before - Duration::from_secs(90), every));
    }
}
