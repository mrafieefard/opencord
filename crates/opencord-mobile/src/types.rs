//! What crosses to JavaScript (design §5.3). Ids are decimal strings; times
//! are milliseconds since the Unix epoch and sizes, durations and positions
//! are `f64`; volumes are `f32`, 0.0–2.0.

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct IdentityInfo {
    pub public_key_hex: String,
    /// Short form like `ABCD-EFGH-IJKL-MNOP`.
    pub fingerprint: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewIdentity {
    /// Keep in secure storage; it is the identity.
    pub secret: Vec<u8>,
    pub info: IdentityInfo,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OwnAvatarRecord {
    pub hash: Option<String>,
    pub file: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerEntry {
    /// `host:port`; names the server in every other call.
    pub key: String,
    pub name: String,
    pub host: String,
    pub port: u16,
    pub user_id: Option<String>,
    /// The pinned certificate fingerprint (lowercase hex), if any.
    pub fingerprint: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum AddServerResult {
    Added {
        server: ServerEntry,
    },
    /// The certificate is neither pinned nor from a public authority: ask,
    /// then `server_trust` and add again.
    NeedsTrust {
        address: String,
        fingerprint: String,
    },
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct InviteRecord {
    pub code: String,
    pub link: String,
    pub web_link: Option<String>,
    pub domain_id: Option<String>,
    pub created_by: Option<String>,
    pub created_at_ms: f64,
    pub max_uses: Option<u32>,
    pub uses: u32,
    pub expires_at_ms: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FailureKind {
    /// Not a member, a bad invite or claim token, or banned before joining.
    Rejected,
    Kicked,
    Banned,
    /// The certificate no longer matches the pinned fingerprint.
    FingerprintChanged,
    /// The server speaks another protocol version.
    Incompatible,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ConnectionRecord {
    Connecting,
    Connected,
    Reconnecting {
        attempt: u32,
        retry_in_ms: u32,
    },
    /// No more retries; the user has to act.
    Failed {
        reason: FailureKind,
        message: String,
        expected_fingerprint: Option<String>,
        presented_fingerprint: Option<String>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UserRecord {
    pub id: String,
    pub display_name: String,
    /// For `avatar_file`; `None` without a picture.
    pub avatar_hash: Option<String>,
    pub fingerprint: String,
    pub public_key_hex: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MemberRecord {
    pub user: UserRecord,
    pub nickname: Option<String>,
    pub role_ids: Vec<String>,
    pub joined_at_ms: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ChannelKind {
    Text,
    Voice,
    Category,
    /// A channel of a type a plugin registered (plugins design §14).
    Plugin,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChannelRecord {
    pub id: String,
    pub kind: ChannelKind,
    pub name: String,
    pub topic: Option<String>,
    /// The category it sits in.
    pub parent_id: Option<String>,
    pub position: i32,
    /// What roles and members may do here, beside what their roles say.
    pub overwrites: Vec<OverwriteRecord>,
    /// Voice: bits per second, before the server's cap.
    pub bitrate: u32,
    /// Voice: 0 for no limit.
    pub user_limit: u32,
    /// Voice: has a chat of its own.
    pub text_in_voice: bool,
    /// Plugin channels only.
    pub plugin: Option<PluginChannelRecord>,
}

/// Permission bits as JavaScript holds them: the core's `i64` (the
/// protocol's `u64` flags, bit for bit) as a decimal string, so
/// `ADMINISTRATOR` (bit 63) alone is `"-9223372036854775808"`. Only
/// `permission_names`, `permission_set` and `permission_set_with` read or
/// make one; JavaScript compares them as strings and never does arithmetic
/// on them (a JavaScript number keeps 53 bits).
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PermissionSet {
    pub bits: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OverwriteTarget {
    Role,
    Member,
}

/// One role's or member's permissions in one channel: `allow` grants,
/// `deny` takes away, and a bit in neither is inherited.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OverwriteRecord {
    pub target_kind: OverwriteTarget,
    pub target_id: String,
    pub allow: PermissionSet,
    pub deny: PermissionSet,
}

/// What a plugin channel is: the plugin, the type it registered, and
/// whether it can be opened now.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginChannelRecord {
    pub plugin_id: String,
    pub type_key: String,
    pub state: PluginChannelState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PluginChannelState {
    Available,
    /// Its plugin isn't running, or isn't installed.
    PluginStopped,
    /// Its plugin runs but no longer registers this type.
    TypeGone,
}

/// A channel type a running plugin registered (§14.2).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginChannelTypeRecord {
    pub plugin_id: String,
    pub type_key: String,
    pub name: String,
    pub description: String,
    /// A path under the plugin's `assets/`, or empty.
    pub icon: String,
    pub plugin_name: String,
}

/// An activity a running plugin registered (§15.1).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginActivityRecord {
    pub plugin_id: String,
    pub activity_key: String,
    pub name: String,
    pub description: String,
    /// A path under the plugin's `assets/`, or empty.
    pub icon: String,
    pub plugin_name: String,
}

/// One activity running in one call (§15.2).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ActivitySessionRecord {
    pub id: String,
    /// The voice channel.
    pub channel_id: String,
    pub plugin_id: String,
    pub activity_key: String,
    pub name: String,
    pub icon: String,
    pub plugin_name: String,
    pub starter_id: String,
    pub started_at_ms: i64,
    /// Who has it open, ascending.
    pub viewer_ids: Vec<String>,
}

/// Why an activity session ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ActivityEndReason {
    Ended,
    Plugin,
    CallEmpty,
    PluginStopped,
    Unavailable,
}

/// What this user may do in a channel, from its permission bits.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChannelAccess {
    pub channel_id: String,
    pub view: bool,
    pub read_history: bool,
    pub send: bool,
    pub attach: bool,
    pub connect: bool,
    pub speak: bool,
    pub manage_messages: bool,
    pub music_add: bool,
    pub music_control: bool,
    pub music_manage_queue: bool,
    pub music_manage: bool,
    pub use_soundboard: bool,
    pub use_external_sounds: bool,
    pub send_voice_messages: bool,
    pub start_activities: bool,
    pub manage_channel: bool,
    /// Voice moderation in this channel, with its overwrites: who may
    /// server-mute, server-deafen, move or hold priority speaker here.
    pub mute_members: bool,
    pub deafen_members: bool,
    pub move_members: bool,
    pub priority_speaker: bool,
}

/// What this user or a role may do across a server, from its permission bits.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerAccess {
    pub manage_server: bool,
    pub manage_channels: bool,
    pub manage_roles: bool,
    pub kick_members: bool,
    pub ban_members: bool,
    pub create_invite: bool,
    pub manage_nicknames: bool,
    pub change_nickname: bool,
    pub manage_messages: bool,
    pub mention_everyone: bool,
    pub manage_plugins: bool,
    pub manage_soundboard: bool,
    pub music_manage: bool,
    pub mute_members: bool,
    pub deafen_members: bool,
    pub move_members: bool,
    pub priority_speaker: bool,
    pub video: bool,
    pub screenshare: bool,
    pub administrator: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RoleRecord {
    pub id: String,
    pub name: String,
    pub color: u32,
    pub position: i32,
    pub hoist: bool,
    pub mentionable: bool,
    pub max_upload_bytes: Option<f64>,
    pub plugin_id: Option<String>,
    pub access: ServerAccess,
    /// Every bit the role holds, those `access` doesn't name too: what a
    /// role page edits and sends back.
    pub permissions: PermissionSet,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PresenceStatus {
    Online,
    Idle,
    Dnd,
    Offline,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PresenceRecord {
    pub user_id: String,
    pub status: PresenceStatus,
}

/// Everything a `Ready` says about a server; it replaces what came before.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ServerSnapshot {
    pub server_key: String,
    pub self_user: UserRecord,
    pub name: String,
    pub description: String,
    pub owner_id: Option<String>,
    pub icon_hash: Option<String>,
    /// Anyone with the address may join, without an invite.
    pub open_join: bool,
    pub everyone_role_id: String,
    pub channels: Vec<ChannelRecord>,
    pub access: Vec<ChannelAccess>,
    pub roles: Vec<RoleRecord>,
    pub presences: Vec<PresenceRecord>,
    pub server_access: ServerAccess,
    pub members: Vec<MemberRecord>,
    pub voice_states: Vec<VoiceStateRecord>,
    /// Screen shares already running when this device connected.
    pub streams: Vec<ScreenStreamRecord>,
    pub voice_enabled: bool,
    pub soundboard: SoundboardSettingsRecord,
    pub soundboard_sounds: Vec<SoundboardSoundRecord>,
    /// The longest voice message this server takes.
    pub voice_message_max_seconds: u32,
    pub voice_settings: VoiceSettingsRecord,
    pub upload_settings: UploadSettingsRecord,
    pub private_settings: PrivateSettingsRecord,
    pub plugin_users: Vec<PluginUserRecord>,
    pub commands: CommandListRecord,
    pub plugin_channel_types: Vec<PluginChannelTypeRecord>,
    pub plugin_activities: Vec<PluginActivityRecord>,
    pub activity_sessions: Vec<ActivitySessionRecord>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ScreenShareResolution {
    P480,
    P720,
    P1080,
    P1440,
    /// As the screen is, uncapped.
    Source,
}

/// The server's voice and video settings, every one of the core's.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VoiceSettingsRecord {
    pub screen_share_max_resolution: ScreenShareResolution,
    pub screen_share_max_fps: u32,
    pub max_stream_viewers: u32,
    pub camera_allowed: bool,
    pub max_camera_participants: u32,
    /// Bits per second.
    pub max_voice_bitrate: u32,
    /// `None`: no AFK channel.
    pub afk_channel_id: Option<String>,
    pub afk_timeout_s: u32,
    pub soundboard_enabled: bool,
    pub allow_default_sounds: bool,
    pub allow_external_sounds: bool,
    pub sound_cooldown_s: u32,
    pub max_sounds: u32,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct UploadSettingsRecord {
    /// Lowercase, without the dot; may hold inner dots ("tar.gz").
    pub blocked_extensions: Vec<String>,
    pub voice_message_max_seconds: u32,
    /// The server's ceiling: the owner's limit and the most any role allows.
    pub max_file_bytes: f64,
    pub max_attachments: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct PrivateSettingsRecord {
    /// The server relays private messages.
    pub enabled: bool,
    /// Only between two members who are each other's friends.
    pub friends_only: bool,
    /// False when the server's config file turns them off: the owner then
    /// can't turn them on.
    pub allowed_by_config: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginUserRecord {
    pub user_id: String,
    pub plugin_id: String,
    pub name: String,
    pub avatar_hash: Option<String>,
}

// Plugin management (phone P6): what Manage plugins sees and changes.

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PluginState {
    Starting,
    Running,
    Stopped,
    /// It stopped by itself; `status_reason` says why.
    Crashed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PluginSignature {
    Unsigned,
    Signed,
    /// Pushed with a dev token.
    Dev,
}

/// Whether the key the package was signed with is the one its GitHub
/// account publishes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum GithubCheck {
    /// No GitHub account named, or not signed.
    Unspecified,
    Verified,
    /// GitHub publishes a different key.
    Mismatch,
    /// GitHub couldn't be asked.
    Failed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PluginConfigKind {
    Text,
    /// Never sent back by the server: its value arrives empty, with
    /// `has_value` saying whether one is stored.
    Secret,
    Number,
    Boolean,
    Choice,
    /// The value is a role's id.
    Role,
    /// The value is a channel's id.
    Channel,
    /// The value is a member's id.
    User,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PluginLogLevel {
    Info,
    Warn,
    Error,
    /// Something done to the plugin (started, stopped, config saved).
    Action,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginPermissionGrantRecord {
    pub name: String,
    pub granted: bool,
    /// False for one the plugin can't be given on this server.
    pub grantable: bool,
}

/// A setting the plugin's manifest declares.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginConfigFieldRecord {
    pub key: String,
    pub label: String,
    pub kind: PluginConfigKind,
    /// A `Choice` field's options.
    pub choices: Vec<String>,
    pub required: bool,
}

/// A setting's value, as text whatever its kind. A `Secret`'s comes from
/// the server empty; sent empty, the stored secret is kept. `Debug` never
/// prints `value`: the record can't tell which values are secrets.
#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginConfigValueRecord {
    pub key: String,
    pub value: String,
    pub has_value: bool,
}

impl std::fmt::Debug for PluginConfigValueRecord {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("PluginConfigValueRecord")
            .field("key", &self.key)
            .field("value", &"<hidden>")
            .field("has_value", &self.has_value)
            .finish()
    }
}

/// An installed plugin, or the one a review would install.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PluginRecord {
    pub id: String,
    pub name: String,
    pub version: String,
    pub author: String,
    pub description: String,
    /// `owner/repository`, or empty.
    pub github: String,
    /// The licence text, or empty.
    pub license: String,
    pub signature: PluginSignature,
    pub key_fingerprint: String,
    pub github_check: GithubCheck,
    pub state: PluginState,
    /// Why it crashed or stopped, or empty.
    pub status_reason: String,
    pub permissions: Vec<PluginPermissionGrantRecord>,
    pub domains: Vec<String>,
    pub config_fields: Vec<PluginConfigFieldRecord>,
    pub config: Vec<PluginConfigValueRecord>,
    /// The plugin's own member.
    pub user_id: String,
    /// The plugin's own role.
    pub role_id: String,
    pub installed_at_ms: f64,
    pub updated_at_ms: f64,
    /// Thousandths of one core.
    pub cpu_permille: u32,
    pub memory_bytes: f64,
    pub database_bytes: f64,
    pub files_bytes: f64,
}

/// An uploaded package waiting for Install or discard.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PluginReviewRecord {
    pub review_id: String,
    pub plugin: PluginRecord,
    /// The version installed now, when this one updates it.
    pub installed: Option<PluginRecord>,
    /// Permissions the installed version doesn't have.
    pub new_permissions: Vec<String>,
    /// Install needs `accept_license`.
    pub license_needs_acceptance: bool,
    pub expires_at_ms: f64,
    pub dev: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PluginLogLineRecord {
    /// The line's position in the log; hand it back as `before` to fetch
    /// older lines.
    pub seq: f64,
    pub at_ms: f64,
    pub level: PluginLogLevel,
    pub text: String,
}

/// The server's soundboard settings (Phase 2 plan §11.2), from its voice
/// settings.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SoundboardSettingsRecord {
    pub enabled: bool,
    pub allow_default_sounds: bool,
    pub allow_external_sounds: bool,
    pub cooldown_ms: u32,
}

/// One of a server's soundboard sounds, played as `server:<sha256>` there
/// and as `external:<sha256>` on another server.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SoundboardSoundRecord {
    pub id: String,
    pub name: String,
    pub emoji: Option<String>,
    /// 0–100 %.
    pub volume: u32,
    /// Lowercase hex.
    pub sha256: String,
    pub size_bytes: u32,
    pub duration_ms: u32,
    pub uploader_id: Option<String>,
    pub created_at_ms: f64,
}

/// A sound every client has, played as `default:<id>`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DefaultSoundRecord {
    pub id: String,
    pub name: String,
    pub emoji: String,
    pub duration_ms: u32,
}

/// Someone in a voice channel played a sound: their ring shows for its
/// length.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SoundEffectRecord {
    pub channel_id: String,
    pub user_id: String,
    /// `server:<sha256>`, `external:<sha256>` or `default:<id>`.
    pub sound_ref: String,
    pub name: String,
    pub emoji: Option<String>,
    pub started_at_ms: f64,
    pub duration_ms: u32,
}

/// Another server's sound, played here as an external one: it is uploaded
/// here first if needed.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ExternalSoundRecord {
    pub server_key: String,
    pub sound: SoundboardSoundRecord,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MessageRecord {
    pub id: String,
    pub channel_id: String,
    pub author_id: String,
    pub content: String,
    pub created_at_ms: f64,
    pub edited_at_ms: Option<f64>,
    /// The sender's nonce, on the echo of this device's own send.
    pub nonce: Option<String>,
    /// The command that made this message, for command replies.
    pub interaction: Option<MessageInteractionRecord>,
    pub attachments: Vec<AttachmentRecord>,
}

/// Who ran the command a message answers, and where its reply stands.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MessageInteractionRecord {
    pub user_id: String,
    pub command: String,
    pub state: CommandRunStateRecord,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CommandRunStateRecord {
    Answered,
    /// The plugin asked for more time; the reply will replace this.
    Thinking,
    /// It never came.
    NoAnswer,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CommandOptionKindRecord {
    Text,
    Integer,
    Boolean,
    Choice,
    User,
    Channel,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CommandChoiceRecord {
    pub name: String,
    pub value: String,
    /// A track's artwork, for `/play`; empty otherwise.
    pub artwork_id: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CommandOptionRecord {
    pub name: String,
    pub description: String,
    pub kind: CommandOptionKindRecord,
    pub required: bool,
    pub autocomplete: bool,
    pub choices: Vec<CommandChoiceRecord>,
    /// For integers; both 0 for no bounds.
    pub min: f64,
    pub max: f64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CommandRecord {
    pub name: String,
    pub description: String,
    pub options: Vec<CommandOptionRecord>,
    /// "music", or `plugin:<id>`.
    pub feature: String,
    /// Empty for Opencord's commands, `plugin:<id>` for a plugin's.
    pub source: String,
    pub permission_summary: String,
    pub aliases: Vec<String>,
    /// Which music permissions it needs, as `ChannelAccess` names them.
    pub needs: Vec<String>,
    pub enabled: bool,
    /// Empty: every channel.
    pub channel_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CommandListRecord {
    pub commands: Vec<CommandRecord>,
    pub results_public: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CommandOptionValueRecord {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CommandOutcomeRecord {
    pub message_id: Option<String>,
    pub ephemeral: bool,
}

/// A reply only this device sees. A later one with the same nonce replaces
/// it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EphemeralNoteRecord {
    pub channel_id: String,
    pub nonce: String,
    pub content: String,
    pub state: CommandRunStateRecord,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AttachmentKind {
    File,
    Image,
    Video,
    Audio,
    VoiceMessage,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AttachmentRecord {
    pub id: String,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: f64,
    pub kind: AttachmentKind,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub duration_ms: Option<u32>,
    /// A voice message's levels, 0–255 each (128 of them); empty otherwise.
    /// As numbers, not bytes, for JavaScript's arrays.
    pub waveform: Vec<u16>,
    pub has_thumbnail: bool,
    pub thumbnail_width: Option<u32>,
    pub thumbnail_height: Option<u32>,
    /// A GIF or WebP with more than one frame.
    pub animated: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AttachmentVariant {
    Original,
    Thumbnail,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VoiceStateRecord {
    pub user_id: String,
    /// `None`: not in voice any more.
    pub channel_id: Option<String>,
    pub this_device: bool,
    pub self_mute: bool,
    pub self_deaf: bool,
    pub server_mute: bool,
    pub server_deaf: bool,
}

/// How this device's voice connection did over the last second. Losses
/// are percentages (0–100); bitrates are bits per second.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoiceStatsRecord {
    pub ping_ms: Option<u32>,
    pub jitter_ms: Option<f32>,
    pub loss_in_percent: Option<f32>,
    pub loss_out_percent: Option<f32>,
    pub bitrate_in: f64,
    pub bitrate_out: f64,
    /// The voice node's host and port.
    pub voice_node: String,
}

/// A member blocked from music.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicBlockRecord {
    pub user_id: String,
    pub reason: String,
    pub blocked_by: String,
    pub created_at_ms: f64,
}

/// Where this device's voice connection is.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum VoiceLinkState {
    AwaitingEndpoint,
    Authenticating,
    RtcConnecting,
    Connected,
    Reconnecting,
    /// Media doesn't get through; UDP may be blocked.
    NoRoute,
    Disconnected {
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpeakingChangeRecord {
    pub user_id: String,
    pub speaking: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum UploadPhaseRecord {
    /// Reading it, and checking it against what the server has.
    Preparing,
    Uploading,
    /// The server checks it.
    Processing,
    /// Every file is in; the message goes out.
    Sending,
    Done,
    Failed {
        message: String,
    },
    Cancelled,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct OutgoingFileRecord {
    pub path: String,
    /// Empty uses the path's file name.
    pub filename: String,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicTrackRecord {
    pub title: String,
    pub artist: String,
    pub duration_ms: f64,
    pub is_stream: bool,
    pub is_seekable: bool,
    pub source: String,
    /// "YouTube", "SoundCloud", "Local"…
    pub source_display_name: String,
    pub uri: String,
    pub artwork_id: String,
    /// An uploaded song's id; `None` for Lavalink's tracks.
    pub local_song_id: Option<String>,
    pub removable: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicQueueItemRecord {
    pub item_id: String,
    pub track: MusicTrackRecord,
    pub requester_id: String,
    pub added_at_ms: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MusicPlayState {
    Idle,
    Loading,
    Playing,
    Paused,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MusicRepeat {
    Off,
    Queue,
    Track,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MusicPlacement {
    /// At the end, or before `before_item_id`.
    End,
    Next,
    /// Replaces what plays.
    Now,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MusicAction {
    Pause,
    Resume,
    Next,
    Previous,
    Seek,
    Stop,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicSessionRecord {
    pub channel_id: String,
    /// Grows with every change; an older one is stale.
    pub version: f64,
    pub state: MusicPlayState,
    pub now_playing: Option<MusicQueueItemRecord>,
    pub queue: Vec<MusicQueueItemRecord>,
    pub history: Vec<MusicQueueItemRecord>,
    /// Where playback was at `anchor_ms`.
    pub position_ms: f64,
    /// On this device's clock.
    pub anchor_ms: f64,
    pub repeat: MusicRepeat,
    pub shuffle: bool,
    pub waiting_for_node: bool,
    pub paused_empty: bool,
    pub skip_votes: Vec<String>,
    pub skip_votes_needed: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MusicNowPlayingRecord {
    pub channel_id: String,
    pub title: String,
    pub artist: String,
    pub artwork_id: String,
    pub playing: bool,
    /// Nothing plays any more.
    pub ended: bool,
    pub source_display_name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MusicSettingsRecord {
    /// Music is on in the server's configuration file.
    pub supported: bool,
    pub enabled: bool,
    /// Supported and enabled: members see music.
    pub configured: bool,
    /// A Lavalink node is added: search reaches its sources.
    pub has_nodes: bool,
    /// The server takes uploaded songs.
    pub local_songs: bool,
    pub available_sources: Vec<String>,
    pub default_source: String,
    pub allow_links: bool,
    pub vote_skip: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicSearchResultRecord {
    pub result_id: String,
    pub track: MusicTrackRecord,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MusicPlaylistRecord {
    pub name: String,
    pub result_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicSearchResultsRecord {
    pub results: Vec<MusicSearchResultRecord>,
    pub playlist: Option<MusicPlaylistRecord>,
}

/// A voice message recorded on this device, ready to send or hear first.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct VoiceDraftRecord {
    pub draft_id: f64,
    pub duration_ms: u32,
    /// 0–255 each, as an attachment's.
    pub waveform: Vec<u16>,
}

/// What a voice player plays: a voice message on a server, or a draft here.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum PlaybackItemRecord {
    Attachment {
        server_key: String,
        attachment_id: String,
    },
    Draft {
        draft_id: f64,
    },
}

/// The audio choices the phone offers (P1). Everything else the core's
/// `AudioSettings` holds stays at its default: the phone runs every call on
/// those today.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PhoneAudioSettings {
    pub noise_suppression: NoiseSuppression,
    /// Microphone gain, 0–2 (200 %).
    pub input_volume: f32,
    /// Everything heard, 0–2 (200 %).
    pub output_volume: f32,
}

/// Noise suppression on the microphone: `Standard` is RNNoise, `High`
/// DeepFilterNet (heavier; the core falls back to `Standard` when the phone
/// can't keep up).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum NoiseSuppression {
    Off,
    Standard,
    High,
}

/// A voice event's sound, played on this device only.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum VoiceCueKind {
    Join,
    Leave,
    UserJoin,
    UserLeave,
    Mute,
    Unmute,
    Deafen,
    Undeafen,
    StreamStart,
    StreamStop,
}

/// A batch for the renderer of one plugin view: the core's id for the view
/// and the batch as JSON (the plugins plans' "view wire format").
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ViewOutputRecord {
    pub view_id: String,
    pub json: String,
}

/// What to change about the server itself; a field left out stays as it is.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct ServerChangesRecord {
    pub name: Option<String>,
    pub description: Option<String>,
    pub open_join: Option<bool>,
}

/// What to change about a channel; a field left out stays as it is.
/// `parent_id` `"0"` moves the channel out of its category
/// (`requests.proto`); a category's own id moves it under that category.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct ChannelChangesRecord {
    pub name: Option<String>,
    pub topic: Option<String>,
    pub parent_id: Option<String>,
    /// Bits per second.
    pub bitrate: Option<u32>,
    pub user_limit: Option<u32>,
    pub text_in_voice: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChannelPositionRecord {
    pub channel_id: String,
    pub position: i32,
}

/// What to change about a role; a field left out stays as it is.
/// `permissions` is the whole set, built with `permission_set_with` from the
/// set the page read, so bits the page doesn't show survive.
#[derive(Debug, Clone, Default, PartialEq, uniffi::Record)]
pub struct RoleChangesRecord {
    pub name: Option<String>,
    pub color: Option<u32>,
    pub permissions: Option<PermissionSet>,
    pub hoist: Option<bool>,
    pub mentionable: Option<bool>,
    /// Bytes; `0` removes the role's own limit.
    pub max_upload_bytes: Option<f64>,
}

/// What to change about the voice settings; a field left out stays as it
/// is. `afk_channel_id` `"0"` clears the AFK channel.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct VoiceSettingsChangesRecord {
    pub screen_share_max_resolution: Option<ScreenShareResolution>,
    pub screen_share_max_fps: Option<u32>,
    pub max_stream_viewers: Option<u32>,
    pub camera_allowed: Option<bool>,
    pub max_camera_participants: Option<u32>,
    pub max_voice_bitrate: Option<u32>,
    pub afk_channel_id: Option<String>,
    pub afk_timeout_s: Option<u32>,
    pub soundboard_enabled: Option<bool>,
    pub allow_default_sounds: Option<bool>,
    pub allow_external_sounds: Option<bool>,
    pub sound_cooldown_s: Option<u32>,
    pub max_sounds: Option<u32>,
}

/// A command switched on or off on the Commands page. `source` is empty
/// for Opencord's commands and `plugin:<id>` for a plugin's.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CommandSettingsChangesRecord {
    pub source: String,
    pub name: String,
    pub enabled: Option<bool>,
}

/// What to change about a sound; a field left out stays. An empty `emoji`
/// clears it.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct SoundboardSoundChangesRecord {
    pub name: Option<String>,
    pub emoji: Option<String>,
    /// 0–100 %.
    pub volume: Option<u32>,
}

/// A file opened for the trim editor; closed with `soundboard_close_draft`.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SoundDraftRecord {
    pub draft_id: f64,
    pub duration_ms: f64,
    /// The loudest sample of each equal slice of the file, 0–1.
    pub waveform: Vec<f32>,
}

/// The window of a draft to preview or upload, and how.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SoundSelectionRecord {
    pub draft_id: f64,
    pub start_ms: u32,
    /// At most the server's limit (5 seconds).
    pub length_ms: u32,
    pub normalize: bool,
    /// 0–100 %.
    pub volume: u32,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BanRecord {
    pub user: UserRecord,
    pub reason: Option<String>,
    /// `None` when the banner is gone.
    pub banned_by: Option<String>,
    pub created_at_ms: f64,
}

/// What a video track shows: someone's camera or their shared screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum VideoTrackKindRecord {
    Camera,
    Screen,
}

/// A tile showing a track, in physical pixels; a track not named is not
/// received (a hidden tile wants 0 by 0).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VideoWantRecord {
    pub track_id: String,
    pub width: u32,
    pub height: u32,
}

/// What this phone can do with video.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VideoSupportRecord {
    pub receive: bool,
    pub camera: bool,
    pub screen: bool,
    pub screen_reason: Option<String>,
    /// A screen share can send the screen's sound (Android 10 and up; not
    /// iOS yet): offer the sound switch only then.
    pub screen_sound: bool,
}

/// This device's camera, just turned on.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CameraStartedRecord {
    /// Its track. Nobody's tile shows it on this phone: the core announces
    /// no track for its own camera.
    pub track_id: String,
    /// Always `None` on a phone: its own camera has no view id. The preview
    /// is the `CameraPreview` native view, drawn by the camera's sender.
    pub view_id: Option<String>,
    pub width: u32,
    pub height: u32,
}

/// What this phone's screen share asks the server for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ScreenShareRequestRecord {
    /// The phone sends 720p at most, whatever this says.
    pub resolution: ScreenShareResolution,
    /// 15, 30 or 60; the phone sends 30 at most.
    pub fps: u32,
    /// The screen's sound too, where `VideoSupportRecord.screen_sound`.
    pub has_audio: bool,
}

/// This phone's screen share, live.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ScreenShareStartedRecord {
    /// `stream:<channel_id>:<user_id>`.
    pub stream_key: String,
    /// Its track. The phone draws no preview of its own share.
    pub track_id: String,
    /// The screen's size as captured.
    pub width: u32,
    pub height: u32,
}

/// A screen share in progress in a call this user can see.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ScreenStreamRecord {
    /// `stream:<channel_id>:<user_id>`.
    pub stream_key: String,
    pub channel_id: String,
    pub user_id: String,
    pub fps: u32,
    pub has_audio: bool,
    pub viewer_count: u32,
}
