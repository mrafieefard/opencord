//! The core's types as the records in `types.rs`.

use opencord_common::permissions::Permissions;
use opencord_core::api::types as core;

use crate::ids::id;
use crate::private_types::*;
use crate::types::*;

fn opt_id(value: Option<i64>) -> Option<String> {
    value.map(id)
}

/// Milliseconds, sizes and positions: exact up to 2^53.
fn number(value: i64) -> f64 {
    value as f64
}

fn unsigned(value: u64) -> f64 {
    value as f64
}

pub(crate) fn server_entry(server: core::Server) -> ServerEntry {
    ServerEntry {
        key: server.key,
        name: server.name,
        host: server.host,
        port: server.port,
        user_id: opt_id(server.user_id),
        fingerprint: server.fingerprint,
    }
}

pub(crate) fn add_result(outcome: core::AddServerOutcome) -> AddServerResult {
    match outcome {
        core::AddServerOutcome::Added(server) => AddServerResult::Added {
            server: server_entry(server),
        },
        core::AddServerOutcome::NeedsTrust {
            address,
            fingerprint,
        } => AddServerResult::NeedsTrust {
            address,
            fingerprint,
        },
    }
}

impl From<core::FailureReason> for FailureKind {
    fn from(reason: core::FailureReason) -> Self {
        match reason {
            core::FailureReason::Rejected => Self::Rejected,
            core::FailureReason::Kicked => Self::Kicked,
            core::FailureReason::Banned => Self::Banned,
            core::FailureReason::FingerprintChanged => Self::FingerprintChanged,
            core::FailureReason::Incompatible => Self::Incompatible,
        }
    }
}

pub(crate) fn connection(state: core::ConnectionState) -> ConnectionRecord {
    match state {
        core::ConnectionState::Connecting => ConnectionRecord::Connecting,
        core::ConnectionState::Connected => ConnectionRecord::Connected,
        core::ConnectionState::Reconnecting {
            attempt,
            retry_in_ms,
        } => ConnectionRecord::Reconnecting {
            attempt,
            retry_in_ms,
        },
        core::ConnectionState::Failed {
            reason,
            message,
            expected_fingerprint,
            presented_fingerprint,
        } => ConnectionRecord::Failed {
            reason: reason.into(),
            message,
            expected_fingerprint,
            presented_fingerprint,
        },
    }
}

pub(crate) fn user(user: core::User) -> UserRecord {
    UserRecord {
        id: id(user.id),
        display_name: user.display_name,
        avatar_hash: user.avatar_hash,
        fingerprint: user.fingerprint,
        public_key_hex: user.public_key_hex,
    }
}

pub(crate) fn member(member: core::Member) -> MemberRecord {
    MemberRecord {
        user: user(member.user),
        nickname: member.nickname,
        role_ids: member.role_ids.into_iter().map(id).collect(),
        joined_at_ms: number(member.joined_at_ms),
    }
}

/// Every channel the phone can show; `Option` for kinds it may not know
/// yet.
pub(crate) fn channel(channel: core::Channel) -> Option<ChannelRecord> {
    let plugin = match (channel.plugin_id, channel.type_key) {
        (Some(plugin_id), Some(type_key)) => Some(PluginChannelRecord {
            plugin_id,
            type_key,
            state: plugin_channel_state(
                channel
                    .plugin_state
                    .unwrap_or(core::PluginChannelState::PluginStopped),
            ),
        }),
        _ => None,
    };
    Some(ChannelRecord {
        id: id(channel.id),
        kind: match channel.kind {
            core::ChannelKind::Text => ChannelKind::Text,
            core::ChannelKind::Voice => ChannelKind::Voice,
            core::ChannelKind::Category => ChannelKind::Category,
            core::ChannelKind::Plugin => ChannelKind::Plugin,
        },
        name: channel.name,
        topic: channel.topic,
        parent_id: channel_id_or_none(channel.parent_id),
        position: channel.position,
        overwrites: channel.overwrites.into_iter().map(overwrite).collect(),
        bitrate: channel.bitrate,
        user_limit: channel.user_limit,
        text_in_voice: channel.text_in_voice,
        plugin,
    })
}

/// A channel id where 0 means none, as the protocol's `parent_id` and
/// `afk_channel_id` do in a change (`requests.proto`): a 0 that ever
/// arrives reads as no category, or no AFK channel, never as a channel "0".
fn channel_id_or_none(value: Option<i64>) -> Option<String> {
    value.filter(|&channel_id| channel_id != 0).map(id)
}

fn overwrite(overwrite: core::PermissionOverwrite) -> OverwriteRecord {
    OverwriteRecord {
        target_kind: match overwrite.target_kind {
            core::OverwriteTargetKind::Role => OverwriteTarget::Role,
            core::OverwriteTargetKind::Member => OverwriteTarget::Member,
        },
        target_id: id(overwrite.target_id),
        allow: permission_set_of(overwrite.allow),
        deny: permission_set_of(overwrite.deny),
    }
}

/// The core's bits as JavaScript holds them: every bit, known or not. Never
/// through `permissions()`, which drops the bits this build doesn't know.
pub(crate) fn permission_set_of(bits: i64) -> PermissionSet {
    PermissionSet {
        bits: bits.to_string(),
    }
}

/// A set back from JavaScript, exactly as `permission_set_of` writes one:
/// an optional `-` and digits, in range, nothing else (no `+`, spaces or
/// leading zeros).
pub(crate) fn permission_bits(set: &PermissionSet) -> Result<i64, crate::MobileError> {
    let text = set.bits.as_str();
    let digits = text.strip_prefix('-').unwrap_or(text);
    let bits = if digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        None
    } else {
        text.parse::<i64>().ok()
    };
    // Written back the same, or it isn't one: "01" and "-0" are refused.
    match bits {
        Some(bits) if bits.to_string() == text => Ok(bits),
        _ => Err(crate::MobileError::InvalidInput {
            message: format!("not a permission set: {text:?}"),
        }),
    }
}

fn plugin_channel_state(state: core::PluginChannelState) -> PluginChannelState {
    match state {
        core::PluginChannelState::Available => PluginChannelState::Available,
        core::PluginChannelState::PluginStopped => PluginChannelState::PluginStopped,
        core::PluginChannelState::TypeGone => PluginChannelState::TypeGone,
    }
}

pub(crate) fn plugin_channel_type(kind: core::PluginChannelType) -> PluginChannelTypeRecord {
    PluginChannelTypeRecord {
        plugin_id: kind.plugin_id,
        type_key: kind.type_key,
        name: kind.name,
        description: kind.description,
        icon: kind.icon,
        plugin_name: kind.plugin_name,
    }
}

pub(crate) fn plugin_activity(activity: core::PluginActivity) -> PluginActivityRecord {
    PluginActivityRecord {
        plugin_id: activity.plugin_id,
        activity_key: activity.activity_key,
        name: activity.name,
        description: activity.description,
        icon: activity.icon,
        plugin_name: activity.plugin_name,
    }
}

pub(crate) fn activity_session(session: core::ActivitySession) -> ActivitySessionRecord {
    ActivitySessionRecord {
        id: id(session.id),
        channel_id: id(session.channel_id),
        plugin_id: session.plugin_id,
        activity_key: session.activity_key,
        name: session.name,
        icon: session.icon,
        plugin_name: session.plugin_name,
        starter_id: id(session.starter_id),
        started_at_ms: session.started_at_ms,
        viewer_ids: session.viewer_ids.into_iter().map(id).collect(),
    }
}

pub(crate) fn activity_end_reason(reason: core::ActivityEndReason) -> ActivityEndReason {
    match reason {
        core::ActivityEndReason::Ended => ActivityEndReason::Ended,
        core::ActivityEndReason::Plugin => ActivityEndReason::Plugin,
        core::ActivityEndReason::CallEmpty => ActivityEndReason::CallEmpty,
        core::ActivityEndReason::PluginStopped => ActivityEndReason::PluginStopped,
        core::ActivityEndReason::Unavailable => ActivityEndReason::Unavailable,
    }
}

/// Permission bits as the core's API carries them (an `i64` holding the
/// `u64` flags).
fn permissions(bits: i64) -> Permissions {
    Permissions::from_bits_truncate(u64::from_ne_bytes(bits.to_ne_bytes()))
}

pub(crate) fn access(channel_id: i64, bits: i64) -> ChannelAccess {
    let granted = permissions(bits);
    let admin = granted.contains(Permissions::ADMINISTRATOR);
    let has = |flag: Permissions| admin || granted.contains(flag);
    ChannelAccess {
        channel_id: id(channel_id),
        view: has(Permissions::VIEW_CHANNEL),
        read_history: has(Permissions::READ_HISTORY),
        send: has(Permissions::SEND_MESSAGES),
        attach: has(Permissions::ATTACH_FILES),
        connect: has(Permissions::CONNECT),
        speak: has(Permissions::SPEAK),
        manage_messages: has(Permissions::MANAGE_MESSAGES),
        music_add: has(Permissions::MUSIC_ADD),
        music_control: has(Permissions::MUSIC_CONTROL),
        music_manage_queue: has(Permissions::MUSIC_MANAGE_QUEUE),
        music_manage: has(Permissions::MUSIC_MANAGE),
        use_soundboard: has(Permissions::USE_SOUNDBOARD),
        use_external_sounds: has(Permissions::USE_EXTERNAL_SOUNDS),
        send_voice_messages: has(Permissions::SEND_VOICE_MESSAGES),
        start_activities: has(Permissions::START_ACTIVITIES),
        manage_channel: has(Permissions::MANAGE_CHANNELS),
        mute_members: has(Permissions::MUTE_MEMBERS),
        deafen_members: has(Permissions::DEAFEN_MEMBERS),
        move_members: has(Permissions::MOVE_MEMBERS),
        priority_speaker: has(Permissions::PRIORITY_SPEAKER),
    }
}

pub(crate) fn access_list(channels: Vec<core::ChannelPermissions>) -> Vec<ChannelAccess> {
    channels
        .into_iter()
        .map(|entry| access(entry.channel_id, entry.permissions))
        .collect()
}

pub(crate) fn server_access(bits: i64) -> ServerAccess {
    let granted = permissions(bits);
    let admin = granted.contains(Permissions::ADMINISTRATOR);
    let has = |flag: Permissions| admin || granted.contains(flag);
    ServerAccess {
        manage_server: has(Permissions::MANAGE_SERVER),
        manage_channels: has(Permissions::MANAGE_CHANNELS),
        manage_roles: has(Permissions::MANAGE_ROLES),
        kick_members: has(Permissions::KICK_MEMBERS),
        ban_members: has(Permissions::BAN_MEMBERS),
        create_invite: has(Permissions::CREATE_INVITE),
        manage_nicknames: has(Permissions::MANAGE_NICKNAMES),
        change_nickname: has(Permissions::CHANGE_NICKNAME),
        manage_messages: has(Permissions::MANAGE_MESSAGES),
        mention_everyone: has(Permissions::MENTION_EVERYONE),
        manage_plugins: has(Permissions::MANAGE_PLUGINS),
        manage_soundboard: has(Permissions::MANAGE_SOUNDBOARD),
        music_manage: has(Permissions::MUSIC_MANAGE),
        mute_members: has(Permissions::MUTE_MEMBERS),
        deafen_members: has(Permissions::DEAFEN_MEMBERS),
        move_members: has(Permissions::MOVE_MEMBERS),
        priority_speaker: has(Permissions::PRIORITY_SPEAKER),
        video: has(Permissions::VIDEO),
        screenshare: has(Permissions::SCREENSHARE),
        administrator: granted.contains(Permissions::ADMINISTRATOR),
    }
}

pub(crate) fn role(r: core::Role) -> RoleRecord {
    RoleRecord {
        id: id(r.id),
        name: r.name,
        color: r.color,
        position: r.position,
        hoist: r.hoist,
        mentionable: r.mentionable,
        max_upload_bytes: r.max_upload_bytes.map(unsigned),
        plugin_id: r.plugin_id,
        access: server_access(r.permissions),
        permissions: permission_set_of(r.permissions),
    }
}

pub(crate) fn presence_status(s: core::PresenceStatus) -> PresenceStatus {
    match s {
        core::PresenceStatus::Online => PresenceStatus::Online,
        core::PresenceStatus::Idle => PresenceStatus::Idle,
        core::PresenceStatus::Dnd => PresenceStatus::Dnd,
        core::PresenceStatus::Offline => PresenceStatus::Offline,
    }
}

pub(crate) fn presence_status_to_core(s: PresenceStatus) -> core::PresenceStatus {
    match s {
        PresenceStatus::Online => core::PresenceStatus::Online,
        PresenceStatus::Idle => core::PresenceStatus::Idle,
        PresenceStatus::Dnd => core::PresenceStatus::Dnd,
        PresenceStatus::Offline => core::PresenceStatus::Offline,
    }
}

pub(crate) fn presence(p: core::Presence) -> PresenceRecord {
    PresenceRecord {
        user_id: id(p.user_id),
        status: presence_status(p.status),
    }
}

pub(crate) fn snapshot(server_key: String, ready: core::ReadySnapshot) -> ServerSnapshot {
    ServerSnapshot {
        server_key,
        self_user: user(ready.self_user),
        name: ready.server.name,
        description: ready.server.description,
        owner_id: opt_id(ready.server.owner_id),
        icon_hash: ready.server.icon_hash,
        open_join: ready.server.open_join,
        everyone_role_id: id(ready.server.everyone_role_id),
        channels: ready.channels.into_iter().filter_map(channel).collect(),
        access: access_list(ready.channel_permissions),
        roles: ready.roles.into_iter().map(role).collect(),
        presences: ready.presences.into_iter().map(presence).collect(),
        server_access: server_access(ready.server_permissions),
        members: ready.members.into_iter().map(member).collect(),
        voice_states: ready.voice_states.into_iter().map(voice_state).collect(),
        streams: ready.streams.into_iter().map(screen_stream).collect(),
        voice_enabled: ready.voice_enabled,
        soundboard: soundboard_settings(&ready.voice_settings),
        soundboard_sounds: ready
            .soundboard_sounds
            .into_iter()
            .map(soundboard_sound)
            .collect(),
        voice_message_max_seconds: ready.upload_settings.voice_message_max_seconds,
        voice_settings: voice_settings(ready.voice_settings),
        upload_settings: upload_settings(ready.upload_settings),
        private_settings: private_settings(ready.private_settings),
        plugin_users: ready.plugin_users.into_iter().map(plugin_user).collect(),
        commands: command_list(ready.commands),
        plugin_channel_types: ready
            .plugin_channel_types
            .into_iter()
            .map(plugin_channel_type)
            .collect(),
        plugin_activities: ready
            .plugin_activities
            .into_iter()
            .map(plugin_activity)
            .collect(),
        activity_sessions: ready
            .activity_sessions
            .into_iter()
            .map(activity_session)
            .collect(),
    }
}

pub(crate) fn command_run_state(state: core::CommandRunState) -> CommandRunStateRecord {
    match state {
        core::CommandRunState::Answered => CommandRunStateRecord::Answered,
        core::CommandRunState::Thinking => CommandRunStateRecord::Thinking,
        core::CommandRunState::NoAnswer => CommandRunStateRecord::NoAnswer,
    }
}

pub(crate) fn command_choice(choice: core::CommandChoice) -> CommandChoiceRecord {
    CommandChoiceRecord {
        name: choice.name,
        value: choice.value,
        artwork_id: choice.artwork_id,
    }
}

fn command_option(option: core::CommandOptionSpec) -> CommandOptionRecord {
    CommandOptionRecord {
        name: option.name,
        description: option.description,
        kind: match option.kind {
            core::CommandOptionKind::Text => CommandOptionKindRecord::Text,
            core::CommandOptionKind::Integer => CommandOptionKindRecord::Integer,
            core::CommandOptionKind::Boolean => CommandOptionKindRecord::Boolean,
            core::CommandOptionKind::Choice => CommandOptionKindRecord::Choice,
            core::CommandOptionKind::User => CommandOptionKindRecord::User,
            core::CommandOptionKind::Channel => CommandOptionKindRecord::Channel,
        },
        required: option.required,
        autocomplete: option.autocomplete,
        choices: option.choices.into_iter().map(command_choice).collect(),
        min: number(option.min),
        max: number(option.max),
    }
}

/// The music permissions a command needs, named as in `ChannelAccess`.
fn command_needs(bits: i64) -> Vec<String> {
    let bits = Permissions::from_bits_truncate(bits as u64);
    [
        (Permissions::MUSIC_ADD, "musicAdd"),
        (Permissions::MUSIC_CONTROL, "musicControl"),
        (Permissions::MUSIC_MANAGE_QUEUE, "musicManageQueue"),
        (Permissions::MUSIC_MANAGE, "musicManage"),
    ]
    .into_iter()
    .filter(|(permission, _)| bits.contains(*permission))
    .map(|(_, name)| name.to_owned())
    .collect()
}

fn command(spec: core::CommandSpec) -> CommandRecord {
    let source = if spec.feature.starts_with("plugin:") {
        spec.feature.clone()
    } else {
        String::new()
    };
    CommandRecord {
        needs: command_needs(spec.permissions),
        name: spec.name,
        description: spec.description,
        options: spec.options.into_iter().map(command_option).collect(),
        feature: spec.feature,
        source,
        permission_summary: spec.permission_summary,
        aliases: spec.aliases,
        enabled: spec.enabled,
        channel_ids: spec.channel_ids.into_iter().map(id).collect(),
    }
}

pub(crate) fn command_list(list: core::CommandList) -> CommandListRecord {
    CommandListRecord {
        commands: list.commands.into_iter().map(command).collect(),
        results_public: list.results_public,
    }
}

pub(crate) fn ephemeral_note(message: core::EphemeralMessage) -> EphemeralNoteRecord {
    EphemeralNoteRecord {
        channel_id: id(message.channel_id),
        nonce: message.nonce,
        content: message.content,
        state: command_run_state(message.state),
    }
}

pub(crate) fn plugin_user(u: core::PluginUser) -> PluginUserRecord {
    PluginUserRecord {
        user_id: id(u.user_id),
        plugin_id: u.plugin_id,
        name: u.name,
        avatar_hash: if u.avatar_hash.is_empty() {
            None
        } else {
            Some(u.avatar_hash)
        },
    }
}

pub(crate) fn voice_draft(draft: core::VoiceDraft) -> VoiceDraftRecord {
    VoiceDraftRecord {
        draft_id: unsigned(draft.draft_id),
        duration_ms: draft.duration_ms,
        waveform: draft.waveform.into_iter().map(u16::from).collect(),
    }
}

pub(crate) fn playback_item(item: core::PlaybackItem) -> PlaybackItemRecord {
    match item {
        core::PlaybackItem::Attachment {
            server_key,
            attachment_id,
        } => PlaybackItemRecord::Attachment {
            server_key,
            attachment_id: id(attachment_id),
        },
        core::PlaybackItem::Draft { draft_id } => PlaybackItemRecord::Draft {
            draft_id: unsigned(draft_id),
        },
    }
}

/// A draft's id back from JavaScript: a whole number, not negative.
pub(crate) fn draft_id(value: f64) -> Result<u64, crate::MobileError> {
    if value.is_finite() && value >= 0.0 && value.fract() == 0.0 && value <= 9_007_199_254_740_991.0
    {
        Ok(value as u64)
    } else {
        Err(crate::MobileError::InvalidInput {
            message: format!("not a voice draft: {value}"),
        })
    }
}

pub(crate) fn core_playback_item(
    item: PlaybackItemRecord,
) -> Result<core::PlaybackItem, crate::MobileError> {
    Ok(match item {
        PlaybackItemRecord::Attachment {
            server_key,
            attachment_id,
        } => core::PlaybackItem::Attachment {
            server_key,
            attachment_id: crate::parse_id(&attachment_id)?,
        },
        PlaybackItemRecord::Draft { draft_id: value } => core::PlaybackItem::Draft {
            draft_id: draft_id(value)?,
        },
    })
}

pub(crate) fn soundboard_settings(settings: &core::VoiceSettings) -> SoundboardSettingsRecord {
    SoundboardSettingsRecord {
        enabled: settings.soundboard_enabled,
        allow_default_sounds: settings.allow_default_sounds,
        allow_external_sounds: settings.allow_external_sounds,
        cooldown_ms: settings.sound_cooldown_s.saturating_mul(1000),
    }
}

pub(crate) fn voice_settings(settings: core::VoiceSettings) -> VoiceSettingsRecord {
    VoiceSettingsRecord {
        screen_share_max_resolution: match settings.screen_share_max_resolution {
            core::ScreenShareResolution::P480 => ScreenShareResolution::P480,
            core::ScreenShareResolution::P720 => ScreenShareResolution::P720,
            core::ScreenShareResolution::P1080 => ScreenShareResolution::P1080,
            core::ScreenShareResolution::P1440 => ScreenShareResolution::P1440,
            core::ScreenShareResolution::Source => ScreenShareResolution::Source,
        },
        screen_share_max_fps: settings.screen_share_max_fps,
        max_stream_viewers: settings.max_stream_viewers,
        camera_allowed: settings.camera_allowed,
        max_camera_participants: settings.max_camera_participants,
        max_voice_bitrate: settings.max_voice_bitrate,
        afk_channel_id: channel_id_or_none(settings.afk_channel_id),
        afk_timeout_s: settings.afk_timeout_s,
        soundboard_enabled: settings.soundboard_enabled,
        allow_default_sounds: settings.allow_default_sounds,
        allow_external_sounds: settings.allow_external_sounds,
        sound_cooldown_s: settings.sound_cooldown_s,
        max_sounds: settings.max_sounds,
    }
}

pub(crate) fn upload_settings(settings: core::UploadSettings) -> UploadSettingsRecord {
    UploadSettingsRecord {
        blocked_extensions: settings.blocked_extensions,
        voice_message_max_seconds: settings.voice_message_max_seconds,
        max_file_bytes: unsigned(settings.max_file_bytes),
        max_attachments: settings.max_attachments,
    }
}

pub(crate) fn private_settings(settings: core::PrivateSettings) -> PrivateSettingsRecord {
    PrivateSettingsRecord {
        enabled: settings.enabled,
        friends_only: settings.friends_only,
        allowed_by_config: settings.allowed_by_config,
    }
}

pub(crate) fn soundboard_sound(sound: core::SoundboardSound) -> SoundboardSoundRecord {
    SoundboardSoundRecord {
        id: id(sound.id),
        name: sound.name,
        emoji: sound.emoji,
        volume: sound.volume,
        sha256: sound.sha256,
        size_bytes: sound.size_bytes,
        duration_ms: sound.duration_ms,
        uploader_id: opt_id(sound.uploader_id),
        created_at_ms: number(sound.created_at_ms),
    }
}

/// Back to the core's, for playing another server's sound here.
pub(crate) fn core_soundboard_sound(
    sound: SoundboardSoundRecord,
) -> Result<core::SoundboardSound, crate::MobileError> {
    Ok(core::SoundboardSound {
        id: crate::parse_id(&sound.id)?,
        name: sound.name,
        emoji: sound.emoji,
        volume: sound.volume,
        sha256: sound.sha256,
        size_bytes: sound.size_bytes,
        duration_ms: sound.duration_ms,
        uploader_id: sound
            .uploader_id
            .as_deref()
            .map(crate::parse_id)
            .transpose()?,
        created_at_ms: sound.created_at_ms as i64,
    })
}

pub(crate) fn sound_effect(effect: core::SoundEffect) -> SoundEffectRecord {
    SoundEffectRecord {
        channel_id: id(effect.channel_id),
        user_id: id(effect.user_id),
        sound_ref: effect.sound_ref,
        name: effect.name,
        emoji: effect.emoji,
        started_at_ms: number(effect.started_at_ms),
        duration_ms: effect.duration_ms,
    }
}

pub(crate) fn message(message: core::Message) -> MessageRecord {
    MessageRecord {
        id: id(message.id),
        channel_id: id(message.channel_id),
        author_id: id(message.author_id),
        content: message.content,
        created_at_ms: number(message.created_at_ms),
        edited_at_ms: message.edited_at_ms.map(number),
        nonce: message.nonce,
        interaction: message.command.map(|command| MessageInteractionRecord {
            user_id: id(message.command_user_id.unwrap_or(message.author_id)),
            command,
            state: command_run_state(message.command_state),
        }),
        attachments: message.attachments.into_iter().map(attachment).collect(),
    }
}

fn attachment(attachment: core::Attachment) -> AttachmentRecord {
    AttachmentRecord {
        id: id(attachment.id),
        filename: attachment.filename,
        content_type: attachment.content_type,
        size_bytes: unsigned(attachment.size_bytes),
        kind: match attachment.kind {
            core::AttachmentKind::File => AttachmentKind::File,
            core::AttachmentKind::Image => AttachmentKind::Image,
            core::AttachmentKind::Video => AttachmentKind::Video,
            core::AttachmentKind::Audio => AttachmentKind::Audio,
            core::AttachmentKind::VoiceMessage => AttachmentKind::VoiceMessage,
        },
        width: attachment.width,
        height: attachment.height,
        duration_ms: attachment.duration_ms,
        waveform: attachment.waveform.into_iter().map(u16::from).collect(),
        has_thumbnail: attachment.has_thumbnail,
        thumbnail_width: attachment.thumbnail_width,
        thumbnail_height: attachment.thumbnail_height,
        animated: attachment.animated,
    }
}

pub(crate) fn variant(variant: AttachmentVariant) -> core::AttachmentVariant {
    match variant {
        AttachmentVariant::Original => core::AttachmentVariant::Original,
        AttachmentVariant::Thumbnail => core::AttachmentVariant::Thumbnail,
    }
}

pub(crate) fn voice_state(state: core::VoiceState) -> VoiceStateRecord {
    VoiceStateRecord {
        user_id: id(state.user_id),
        channel_id: opt_id(state.channel_id),
        this_device: state.this_device,
        self_mute: state.self_mute,
        self_deaf: state.self_deaf,
        server_mute: state.server_mute,
        server_deaf: state.server_deaf,
    }
}

pub(crate) fn voice_link(state: core::VoiceConnectionState) -> VoiceLinkState {
    match state {
        core::VoiceConnectionState::AwaitingEndpoint => VoiceLinkState::AwaitingEndpoint,
        core::VoiceConnectionState::Authenticating => VoiceLinkState::Authenticating,
        core::VoiceConnectionState::RtcConnecting => VoiceLinkState::RtcConnecting,
        core::VoiceConnectionState::Connected => VoiceLinkState::Connected,
        core::VoiceConnectionState::Reconnecting => VoiceLinkState::Reconnecting,
        core::VoiceConnectionState::NoRoute => VoiceLinkState::NoRoute,
        core::VoiceConnectionState::Disconnected { reason } => {
            VoiceLinkState::Disconnected { reason }
        }
    }
}

pub(crate) fn speaking(change: core::SpeakingChange) -> SpeakingChangeRecord {
    SpeakingChangeRecord {
        user_id: id(change.user_id),
        speaking: change.speaking,
    }
}

pub(crate) fn upload_phase(phase: core::UploadPhase) -> UploadPhaseRecord {
    match phase {
        core::UploadPhase::Preparing => UploadPhaseRecord::Preparing,
        core::UploadPhase::Uploading => UploadPhaseRecord::Uploading,
        core::UploadPhase::Processing => UploadPhaseRecord::Processing,
        core::UploadPhase::Sending => UploadPhaseRecord::Sending,
        core::UploadPhase::Done => UploadPhaseRecord::Done,
        core::UploadPhase::Failed { message } => UploadPhaseRecord::Failed { message },
        core::UploadPhase::Cancelled => UploadPhaseRecord::Cancelled,
    }
}

pub(crate) fn outgoing_file(file: OutgoingFileRecord) -> core::OutgoingFile {
    core::OutgoingFile {
        path: Some(file.path),
        bytes: None,
        filename: file.filename,
        staged_id: None,
    }
}

fn track(track: core::MusicTrack) -> MusicTrackRecord {
    MusicTrackRecord {
        title: track.title,
        artist: track.artist,
        duration_ms: unsigned(track.duration_ms),
        is_stream: track.is_stream,
        is_seekable: track.is_seekable,
        source: track.source,
        source_display_name: track.source_display_name,
        uri: track.uri,
        artwork_id: track.artwork_id,
        local_song_id: (track.local_song_id != 0).then(|| id(track.local_song_id)),
        removable: track.removable,
    }
}

fn queue_item(item: core::MusicQueueItem) -> MusicQueueItemRecord {
    MusicQueueItemRecord {
        item_id: item.item_id,
        track: track(item.track),
        requester_id: id(item.requester_id),
        added_at_ms: number(item.added_at_ms),
    }
}

pub(crate) fn repeat(repeat: core::MusicRepeat) -> MusicRepeat {
    match repeat {
        core::MusicRepeat::Off => MusicRepeat::Off,
        core::MusicRepeat::Queue => MusicRepeat::Queue,
        core::MusicRepeat::Track => MusicRepeat::Track,
    }
}

pub(crate) fn core_repeat(repeat: MusicRepeat) -> core::MusicRepeat {
    match repeat {
        MusicRepeat::Off => core::MusicRepeat::Off,
        MusicRepeat::Queue => core::MusicRepeat::Queue,
        MusicRepeat::Track => core::MusicRepeat::Track,
    }
}

pub(crate) fn placement(placement: MusicPlacement) -> core::MusicPlacement {
    match placement {
        MusicPlacement::End => core::MusicPlacement::End,
        MusicPlacement::Next => core::MusicPlacement::Next,
        MusicPlacement::Now => core::MusicPlacement::Now,
    }
}

pub(crate) fn action(action: MusicAction) -> core::MusicAction {
    match action {
        MusicAction::Pause => core::MusicAction::Pause,
        MusicAction::Resume => core::MusicAction::Resume,
        MusicAction::Next => core::MusicAction::Next,
        MusicAction::Previous => core::MusicAction::Previous,
        MusicAction::Seek => core::MusicAction::Seek,
        MusicAction::Stop => core::MusicAction::Stop,
    }
}

/// The phone's three audio choices on top of the core's defaults, which
/// every phone call ran on before P1: nothing else about a call's audio
/// changes. Volumes are held to 0–2; one that isn't a number is 1.0.
pub(crate) fn core_audio_settings(settings: PhoneAudioSettings) -> core::AudioSettings {
    core::AudioSettings {
        noise_suppression: core_noise_suppression(settings.noise_suppression),
        input_volume: volume(settings.input_volume),
        output_volume: volume(settings.output_volume),
        ..core::AudioSettings::default()
    }
}

fn volume(value: f32) -> f32 {
    if value.is_finite() {
        value.clamp(0.0, 2.0)
    } else {
        1.0
    }
}

pub(crate) fn core_noise_suppression(mode: NoiseSuppression) -> core::NoiseSuppressionMode {
    match mode {
        NoiseSuppression::Off => core::NoiseSuppressionMode::Off,
        NoiseSuppression::Standard => core::NoiseSuppressionMode::Standard,
        NoiseSuppression::High => core::NoiseSuppressionMode::High,
    }
}

pub(crate) fn core_cue(cue: VoiceCueKind) -> core::VoiceCue {
    match cue {
        VoiceCueKind::Join => core::VoiceCue::Join,
        VoiceCueKind::Leave => core::VoiceCue::Leave,
        VoiceCueKind::UserJoin => core::VoiceCue::UserJoin,
        VoiceCueKind::UserLeave => core::VoiceCue::UserLeave,
        VoiceCueKind::Mute => core::VoiceCue::Mute,
        VoiceCueKind::Unmute => core::VoiceCue::Unmute,
        VoiceCueKind::Deafen => core::VoiceCue::Deafen,
        VoiceCueKind::Undeafen => core::VoiceCue::Undeafen,
        VoiceCueKind::StreamStart => core::VoiceCue::StreamStart,
        VoiceCueKind::StreamStop => core::VoiceCue::StreamStop,
    }
}

pub(crate) fn session(session: core::MusicSession) -> MusicSessionRecord {
    MusicSessionRecord {
        channel_id: id(session.channel_id),
        version: unsigned(session.version),
        state: match session.state {
            core::MusicPlayState::Idle => MusicPlayState::Idle,
            core::MusicPlayState::Loading => MusicPlayState::Loading,
            core::MusicPlayState::Playing => MusicPlayState::Playing,
            core::MusicPlayState::Paused => MusicPlayState::Paused,
        },
        now_playing: session.now_playing.map(queue_item),
        queue: session.queue.into_iter().map(queue_item).collect(),
        history: session.history.into_iter().map(queue_item).collect(),
        position_ms: unsigned(session.position_ms),
        anchor_ms: number(session.anchor_ms),
        repeat: repeat(session.repeat),
        shuffle: session.shuffle,
        waiting_for_node: session.waiting_for_node,
        paused_empty: session.paused_empty,
        skip_votes: session.skip_votes.into_iter().map(id).collect(),
        skip_votes_needed: session.skip_votes_needed,
    }
}

pub(crate) fn now_playing(now: core::MusicNowPlaying) -> MusicNowPlayingRecord {
    MusicNowPlayingRecord {
        channel_id: id(now.channel_id),
        title: now.title,
        artist: now.artist,
        artwork_id: now.artwork_id,
        playing: now.playing,
        ended: now.ended,
        source_display_name: now.source_display_name,
    }
}

pub(crate) fn music_settings(settings: core::MusicSettings) -> MusicSettingsRecord {
    MusicSettingsRecord {
        supported: settings.supported,
        enabled: settings.enabled,
        configured: settings.configured,
        has_nodes: settings.has_nodes,
        local_songs: settings.local_songs,
        available_sources: settings.available_sources,
        default_source: settings.default_source,
        allow_links: settings.allow_links,
        vote_skip: settings.vote_skip,
    }
}

pub(crate) fn search_results(results: core::MusicSearchResults) -> MusicSearchResultsRecord {
    MusicSearchResultsRecord {
        results: results
            .results
            .into_iter()
            .map(|result| MusicSearchResultRecord {
                result_id: result.result_id,
                track: track(result.track),
            })
            .collect(),
        playlist: results.playlist.map(|playlist| MusicPlaylistRecord {
            name: playlist.name,
            result_ids: playlist.result_ids,
        }),
    }
}

pub(crate) fn invite(invite: core::Invite) -> InviteRecord {
    InviteRecord {
        code: invite.code,
        link: invite.link,
        web_link: invite.web_link,
        domain_id: opt_id(invite.domain_id),
        created_by: opt_id(invite.created_by),
        created_at_ms: number(invite.created_at_ms),
        max_uses: invite.max_uses,
        uses: invite.uses,
        expires_at_ms: invite.expires_at_ms.map(number),
    }
}

// Private messages (phone P3). Each enum maps variant for variant, by name,
// both ways.

macro_rules! same_variants {
    ($name:ident { $($variant:ident),+ $(,)? }) => {
        impl From<core::$name> for $name {
            fn from(value: core::$name) -> Self {
                match value {
                    $(core::$name::$variant => Self::$variant,)+
                }
            }
        }

        impl From<$name> for core::$name {
            fn from(value: $name) -> Self {
                match value {
                    $($name::$variant => Self::$variant,)+
                }
            }
        }
    };
}

same_variants!(FriendStatus {
    None,
    Outgoing,
    Incoming,
    Friends
});
same_variants!(ConversationStatus {
    None,
    Request,
    Accepted
});
same_variants!(PrivateVerification {
    Unverified,
    Verified,
    Mismatch
});
same_variants!(PrivateMessageKind {
    Text,
    Divider,
    Moved,
    Undecryptable,
    KeysChanged,
    NewDevice,
    UnacceptedKeys
});
same_variants!(PrivateSendState {
    Received,
    Sending,
    Sent,
    Failed
});
same_variants!(OwnDeviceState { Other, Offering });

same_variants!(PluginState {
    Starting,
    Running,
    Stopped,
    Crashed
});
same_variants!(PluginSignature {
    Unsigned,
    Signed,
    Dev
});
same_variants!(GithubCheck {
    Unspecified,
    Verified,
    Mismatch,
    Failed
});
same_variants!(PluginConfigKind {
    Text,
    Secret,
    Number,
    Boolean,
    Choice,
    Role,
    Channel,
    User
});
same_variants!(PluginLogLevel {
    Info,
    Warn,
    Error,
    Action
});

pub(crate) fn plugin(plugin: core::Plugin) -> PluginRecord {
    PluginRecord {
        id: plugin.id,
        name: plugin.name,
        version: plugin.version,
        author: plugin.author,
        description: plugin.description,
        github: plugin.github,
        license: plugin.license,
        signature: plugin.signature.into(),
        key_fingerprint: plugin.key_fingerprint,
        github_check: plugin.github_check.into(),
        state: plugin.state.into(),
        status_reason: plugin.status_reason,
        permissions: plugin
            .permissions
            .into_iter()
            .map(|grant| PluginPermissionGrantRecord {
                name: grant.name,
                granted: grant.granted,
                grantable: grant.grantable,
            })
            .collect(),
        domains: plugin.domains,
        config_fields: plugin
            .config_fields
            .into_iter()
            .map(|field| PluginConfigFieldRecord {
                key: field.key,
                label: field.label,
                kind: field.kind.into(),
                choices: field.choices,
                required: field.required,
            })
            .collect(),
        config: plugin
            .config
            .into_iter()
            .map(|value| PluginConfigValueRecord {
                key: value.key,
                value: value.value,
                has_value: value.has_value,
            })
            .collect(),
        user_id: id(plugin.user_id),
        role_id: id(plugin.role_id),
        installed_at_ms: number(plugin.installed_at_ms),
        updated_at_ms: number(plugin.updated_at_ms),
        cpu_permille: plugin.cpu_permille,
        memory_bytes: unsigned(plugin.memory_bytes),
        database_bytes: unsigned(plugin.database_bytes),
        files_bytes: unsigned(plugin.files_bytes),
    }
}

pub(crate) fn plugin_review(review: core::PluginReview) -> PluginReviewRecord {
    PluginReviewRecord {
        review_id: review.review_id,
        plugin: plugin(review.plugin),
        installed: review.installed.map(plugin),
        new_permissions: review.new_permissions,
        license_needs_acceptance: review.license_needs_acceptance,
        expires_at_ms: number(review.expires_at_ms),
        dev: review.dev,
    }
}

pub(crate) fn plugin_log_line(line: core::PluginLogLine) -> PluginLogLineRecord {
    PluginLogLineRecord {
        seq: unsigned(line.seq),
        at_ms: number(line.at_ms),
        level: line.level.into(),
        text: line.text,
    }
}

pub(crate) fn core_plugin_config_value(value: PluginConfigValueRecord) -> core::PluginConfigValue {
    core::PluginConfigValue {
        key: value.key,
        value: value.value,
        has_value: value.has_value,
    }
}

/// A log line's `seq` back from JavaScript, as `draft_id` checks a draft's:
/// a whole number from 0 to 2^53 - 1, or `InvalidInput`.
pub(crate) fn plugin_log_seq(before: Option<f64>) -> Result<Option<u64>, crate::MobileError> {
    before
        .map(|value| {
            if value.is_finite()
                && value >= 0.0
                && value.fract() == 0.0
                && value <= 9_007_199_254_740_991.0
            {
                Ok(value as u64)
            } else {
                Err(crate::MobileError::InvalidInput {
                    message: format!("not a log position: {value}"),
                })
            }
        })
        .transpose()
}

pub(crate) fn private_opened(opened: core::PrivateOpened) -> PrivateOpenedRecord {
    PrivateOpenedRecord {
        started_fresh: opened.started_fresh,
        keys_reset: opened.keys_reset,
    }
}

pub(crate) fn private_contact(contact: core::PrivateContact) -> PrivateContactRecord {
    PrivateContactRecord {
        peer: contact.peer,
        name: contact.name,
        friend: contact.friend.into(),
        request_spam: contact.request_spam,
        blocked: contact.blocked,
        conversation: contact.conversation.into(),
        relay_server_key: contact.relay_server_key,
        last_activity_ms: contact.last_activity_ms.map(number),
        unread: contact.unread,
        muted: contact.muted,
        hidden: contact.hidden,
        preview: contact.preview,
        verification: contact.verification.into(),
        new_keys: contact.new_keys,
        reachable: contact.reachable,
    }
}

pub(crate) fn private_message(message: core::PrivateMessage) -> PrivateMessageRecord {
    PrivateMessageRecord {
        id: message.id,
        peer: message.peer,
        outgoing: message.outgoing,
        kind: message.kind.into(),
        content: message.content,
        server_key: message.server_key,
        sent_at_ms: number(message.sent_at_ms),
        edited_at_ms: message.edited_at_ms.map(number),
        state: message.state.into(),
    }
}

pub(crate) fn key_words(words: core::KeyWords) -> KeyWordsRecord {
    KeyWordsRecord {
        words: words.words,
        keys: words.keys,
    }
}

pub(crate) fn own_device(device: core::OwnDevice) -> OwnDeviceRecord {
    OwnDeviceRecord {
        device_id: device.device_id,
        state: device.state.into(),
    }
}

pub(crate) fn own_devices(devices: Vec<core::OwnDevice>, has_chats: bool) -> OwnDevicesRecord {
    OwnDevicesRecord {
        devices: devices.into_iter().map(own_device).collect(),
        has_chats,
    }
}

pub(crate) fn shared_server(server: core::SharedServer) -> SharedServerRecord {
    SharedServerRecord {
        server_key: server.server_key,
        name: server.name,
        connected: server.connected,
        private_messages: server.private_messages,
        friends_only: server.friends_only,
        peer_user_id: id(server.peer_user_id),
    }
}

pub(crate) fn privacy_settings(settings: core::PrivacySettingsData) -> PrivacySettingsRecord {
    PrivacySettingsRecord {
        allow_friend_requests: settings.allow_friend_requests,
        allow_message_requests: settings.allow_message_requests,
    }
}

pub(crate) fn core_privacy_settings(settings: PrivacySettingsRecord) -> core::PrivacySettingsData {
    core::PrivacySettingsData {
        allow_friend_requests: settings.allow_friend_requests,
        allow_message_requests: settings.allow_message_requests,
    }
}

// ---- Admin calls (P4 Task 2): what JavaScript sends, in the core's types ----

/// A size from JavaScript: a whole number of bytes, not negative.
fn whole_number(value: f64, what: &str) -> Result<u64, crate::MobileError> {
    if value.is_finite() && value >= 0.0 && value.fract() == 0.0 && value <= 9_007_199_254_740_991.0
    {
        Ok(value as u64)
    } else {
        Err(crate::MobileError::InvalidInput {
            message: format!("not a {what}: {value}"),
        })
    }
}

pub(crate) fn core_server_changes(changes: ServerChangesRecord) -> core::ServerChanges {
    core::ServerChanges {
        name: changes.name,
        description: changes.description,
        open_join: changes.open_join,
    }
}

/// A channel kind the phone may create; plugin channels are another call.
pub(crate) fn core_creatable_kind(
    kind: ChannelKind,
) -> Result<core::ChannelKind, crate::MobileError> {
    match kind {
        ChannelKind::Text => Ok(core::ChannelKind::Text),
        ChannelKind::Voice => Ok(core::ChannelKind::Voice),
        ChannelKind::Category => Ok(core::ChannelKind::Category),
        ChannelKind::Plugin => Err(crate::MobileError::InvalidInput {
            message: "plugin channels aren't made here".to_owned(),
        }),
    }
}

pub(crate) fn core_channel_changes(
    changes: ChannelChangesRecord,
) -> Result<core::ChannelChanges, crate::MobileError> {
    Ok(core::ChannelChanges {
        name: changes.name,
        topic: changes.topic,
        // "0" is 0: out of every category.
        parent_id: changes
            .parent_id
            .as_deref()
            .map(crate::parse_id)
            .transpose()?,
        bitrate: changes.bitrate,
        user_limit: changes.user_limit,
        text_in_voice: changes.text_in_voice,
    })
}

pub(crate) fn core_channel_positions(
    positions: Vec<ChannelPositionRecord>,
) -> Result<Vec<core::ChannelPosition>, crate::MobileError> {
    positions
        .into_iter()
        .map(|position| {
            Ok(core::ChannelPosition {
                channel_id: crate::parse_id(&position.channel_id)?,
                position: position.position,
            })
        })
        .collect()
}

pub(crate) fn core_overwrite_target(target: OverwriteTarget) -> core::OverwriteTargetKind {
    match target {
        OverwriteTarget::Role => core::OverwriteTargetKind::Role,
        OverwriteTarget::Member => core::OverwriteTargetKind::Member,
    }
}

pub(crate) fn core_overwrite(
    overwrite: OverwriteRecord,
) -> Result<core::PermissionOverwrite, crate::MobileError> {
    Ok(core::PermissionOverwrite {
        target_kind: core_overwrite_target(overwrite.target_kind),
        target_id: crate::parse_id(&overwrite.target_id)?,
        allow: permission_bits(&overwrite.allow)?,
        deny: permission_bits(&overwrite.deny)?,
    })
}

pub(crate) fn core_role_changes(
    changes: RoleChangesRecord,
) -> Result<core::RoleChanges, crate::MobileError> {
    Ok(core::RoleChanges {
        name: changes.name,
        color: changes.color,
        permissions: changes
            .permissions
            .as_ref()
            .map(permission_bits)
            .transpose()?,
        hoist: changes.hoist,
        mentionable: changes.mentionable,
        max_upload_bytes: changes
            .max_upload_bytes
            .map(|bytes| whole_number(bytes, "size in bytes"))
            .transpose()?,
    })
}

/// A size limit for a new role: bytes, or none.
pub(crate) fn core_max_upload(bytes: Option<f64>) -> Result<Option<u64>, crate::MobileError> {
    bytes
        .map(|bytes| whole_number(bytes, "size in bytes"))
        .transpose()
}

pub(crate) fn core_resolution(resolution: ScreenShareResolution) -> core::ScreenShareResolution {
    match resolution {
        ScreenShareResolution::P480 => core::ScreenShareResolution::P480,
        ScreenShareResolution::P720 => core::ScreenShareResolution::P720,
        ScreenShareResolution::P1080 => core::ScreenShareResolution::P1080,
        ScreenShareResolution::P1440 => core::ScreenShareResolution::P1440,
        ScreenShareResolution::Source => core::ScreenShareResolution::Source,
    }
}

pub(crate) fn core_voice_changes(
    changes: VoiceSettingsChangesRecord,
) -> Result<core::VoiceSettingsChanges, crate::MobileError> {
    Ok(core::VoiceSettingsChanges {
        screen_share_max_resolution: changes.screen_share_max_resolution.map(core_resolution),
        screen_share_max_fps: changes.screen_share_max_fps,
        max_stream_viewers: changes.max_stream_viewers,
        camera_allowed: changes.camera_allowed,
        max_camera_participants: changes.max_camera_participants,
        max_voice_bitrate: changes.max_voice_bitrate,
        // "0" is 0: no AFK channel.
        afk_channel_id: changes
            .afk_channel_id
            .as_deref()
            .map(crate::parse_id)
            .transpose()?,
        afk_timeout_s: changes.afk_timeout_s,
        soundboard_enabled: changes.soundboard_enabled,
        allow_default_sounds: changes.allow_default_sounds,
        allow_external_sounds: changes.allow_external_sounds,
        sound_cooldown_s: changes.sound_cooldown_s,
        max_sounds: changes.max_sounds,
    })
}

pub(crate) fn core_command_changes(
    changes: CommandSettingsChangesRecord,
) -> core::CommandSettingsChanges {
    core::CommandSettingsChanges {
        source: changes.source,
        name: changes.name,
        enabled: changes.enabled,
        // The Commands page of the phone changes the switch only.
        channel_ids: None,
        results_public: None,
    }
}

pub(crate) fn core_sound_changes(
    changes: SoundboardSoundChangesRecord,
) -> core::SoundboardSoundChanges {
    core::SoundboardSoundChanges {
        name: changes.name,
        emoji: changes.emoji,
        volume: changes.volume,
    }
}

pub(crate) fn sound_draft(draft: core::SoundDraft) -> SoundDraftRecord {
    SoundDraftRecord {
        draft_id: unsigned(draft.draft_id),
        duration_ms: f64::from(draft.duration_ms),
        waveform: draft.waveform,
    }
}

pub(crate) fn core_sound_selection(
    selection: SoundSelectionRecord,
) -> Result<core::SoundSelection, crate::MobileError> {
    Ok(core::SoundSelection {
        draft_id: draft_id(selection.draft_id)?,
        start_ms: selection.start_ms,
        length_ms: selection.length_ms,
        normalize: selection.normalize,
        volume: selection.volume,
    })
}

pub(crate) fn voice_stats(stats: core::VoiceStats) -> VoiceStatsRecord {
    VoiceStatsRecord {
        ping_ms: stats.ping_ms,
        jitter_ms: stats.jitter_ms,
        loss_in_percent: stats.loss_in_percent,
        loss_out_percent: stats.loss_out_percent,
        bitrate_in: unsigned(stats.bitrate_in),
        bitrate_out: unsigned(stats.bitrate_out),
        voice_node: stats.voice_node,
    }
}

pub(crate) fn music_block(block: core::MusicBlock) -> MusicBlockRecord {
    MusicBlockRecord {
        user_id: id(block.user_id),
        reason: block.reason,
        blocked_by: id(block.blocked_by),
        created_at_ms: number(block.created_at_ms),
    }
}

pub(crate) fn ban(ban: core::Ban) -> BanRecord {
    BanRecord {
        user: user(ban.user),
        reason: ban.reason,
        banned_by: opt_id(ban.banned_by),
        created_at_ms: number(ban.created_at_ms),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plugin_channel(state: core::PluginChannelState) -> core::Channel {
        core::Channel {
            id: 40,
            kind: core::ChannelKind::Plugin,
            name: "help-desk".to_owned(),
            topic: None,
            parent_id: Some(3),
            position: 2,
            overwrites: Vec::new(),
            bitrate: 0,
            user_limit: 0,
            text_in_voice: false,
            plugin_id: Some("tickets".to_owned()),
            type_key: Some("tickets".to_owned()),
            plugin_state: Some(state),
        }
    }

    // Fails if a plugin channel is dropped again, or loses its plugin, type
    // or state on the way to JavaScript.
    #[test]
    fn a_plugin_channel_is_kept_with_its_state() {
        for (core_state, state) in [
            (
                core::PluginChannelState::Available,
                PluginChannelState::Available,
            ),
            (
                core::PluginChannelState::PluginStopped,
                PluginChannelState::PluginStopped,
            ),
            (
                core::PluginChannelState::TypeGone,
                PluginChannelState::TypeGone,
            ),
        ] {
            let record = channel(plugin_channel(core_state)).expect("a plugin channel is kept");
            assert_eq!(record.kind, ChannelKind::Plugin);
            assert_eq!(record.id, "40");
            assert_eq!(record.parent_id.as_deref(), Some("3"));
            assert_eq!(
                record.plugin,
                Some(PluginChannelRecord {
                    plugin_id: "tickets".to_owned(),
                    type_key: "tickets".to_owned(),
                    state,
                })
            );
        }
    }

    // Fails if an ordinary channel gains plugin fields.
    #[test]
    fn a_text_channel_has_no_plugin() {
        let mut text = plugin_channel(core::PluginChannelState::Available);
        text.kind = core::ChannelKind::Text;
        text.plugin_id = None;
        text.type_key = None;
        text.plugin_state = None;
        assert_eq!(channel(text).unwrap().plugin, None);
    }

    // Fails if starting activities or managing the channel doesn't follow
    // its bit (the Activities button and End activity on the phone).
    #[test]
    fn access_names_start_activities_and_manage_channel() {
        let none = access(1, bits(Permissions::VIEW_CHANNEL));
        assert!(!none.start_activities && !none.manage_channel);
        let start = access(1, bits(Permissions::START_ACTIVITIES));
        assert!(start.start_activities && !start.manage_channel);
        let manage = access(1, bits(Permissions::MANAGE_CHANNELS));
        assert!(manage.manage_channel && !manage.start_activities);
        let admin = access(1, bits(Permissions::ADMINISTRATOR));
        assert!(admin.start_activities && admin.manage_channel);
    }

    fn bits(flags: Permissions) -> i64 {
        i64::from_ne_bytes(flags.bits().to_ne_bytes())
    }

    // Fails if ADMINISTRATOR doesn't grant every server-wide permission flag.
    #[test]
    fn administrator_grants_every_server_flag() {
        let access = server_access(bits(Permissions::ADMINISTRATOR));
        assert!(
            access.manage_server
                && access.manage_channels
                && access.manage_roles
                && access.kick_members
                && access.ban_members
                && access.create_invite
                && access.manage_nicknames
                && access.change_nickname
                && access.manage_messages
                && access.mention_everyone
                && access.manage_plugins
                && access.manage_soundboard
                && access.music_manage
                && access.mute_members
                && access.deafen_members
                && access.move_members
                && access.priority_speaker
                && access.video
                && access.screenshare
                && access.administrator
        );
    }

    // Fails if server_access doesn't map permission bits to the right fields, or leaks administrator.
    #[test]
    fn server_access_follows_the_permission_bits() {
        let access = server_access(bits(Permissions::KICK_MEMBERS | Permissions::MANAGE_ROLES));
        assert!(access.kick_members);
        assert!(access.manage_roles);
        assert!(
            !access.manage_server
                && !access.manage_channels
                && !access.ban_members
                && !access.create_invite
                && !access.manage_nicknames
                && !access.change_nickname
                && !access.manage_messages
                && !access.mention_everyone
                && !access.manage_plugins
                && !access.manage_soundboard
                && !access.music_manage
                && !access.mute_members
                && !access.deafen_members
                && !access.move_members
                && !access.priority_speaker
                && !access.video
                && !access.screenshare
                && !access.administrator
        );
    }

    // Fails if a role loses its permissions, id as a string, or server access mapping.
    #[test]
    fn a_role_crosses_with_its_bits() {
        let role = core::Role {
            id: 42,
            name: "Moderator".to_owned(),
            color: 0x5865f2,
            position: 3,
            permissions: bits(Permissions::BAN_MEMBERS),
            hoist: true,
            mentionable: true,
            max_upload_bytes: Some(25_000_000),
            plugin_id: Some("moderation".to_owned()),
        };
        let record = super::role(role);
        assert_eq!(record.id, "42");
        assert_eq!(record.name, "Moderator");
        assert_eq!(record.color, 0x5865f2);
        assert_eq!(record.position, 3);
        assert!(record.hoist);
        assert!(record.mentionable);
        assert_eq!(record.max_upload_bytes, Some(25_000_000.0));
        assert_eq!(record.plugin_id.as_deref(), Some("moderation"));
        assert!(record.access.ban_members);
        assert!(
            !record.access.manage_server
                && !record.access.manage_channels
                && !record.access.manage_roles
                && !record.access.kick_members
                && !record.access.create_invite
                && !record.access.administrator
        );
    }

    fn ready_snapshot() -> core::ReadySnapshot {
        core::ReadySnapshot {
            self_user: core::User {
                id: 1,
                public_key_hex: "01".repeat(32),
                display_name: "Self".to_owned(),
                avatar_hash: None,
                fingerprint: "ABCD-EFGH-IJKL-MNOP".to_owned(),
            },
            server: core::ServerInfo {
                server_id_hex: "02".repeat(16),
                name: "Test Guild".to_owned(),
                description: "Guild desc".to_owned(),
                owner_id: Some(1),
                open_join: false,
                everyone_role_id: 1,
                icon_hash: None,
            },
            channels: Vec::new(),
            roles: vec![
                core::Role {
                    id: 10,
                    name: "Moderator".to_owned(),
                    color: 0x5865f2,
                    position: 1,
                    permissions: bits(Permissions::KICK_MEMBERS),
                    hoist: true,
                    mentionable: true,
                    max_upload_bytes: Some(10_000_000),
                    plugin_id: None,
                },
                core::Role {
                    id: 11,
                    name: "Admin".to_owned(),
                    color: 0,
                    position: 2,
                    permissions: bits(Permissions::ADMINISTRATOR),
                    hoist: false,
                    mentionable: false,
                    max_upload_bytes: None,
                    plugin_id: None,
                },
            ],
            members: Vec::new(),
            presences: vec![core::Presence {
                user_id: 1,
                status: core::PresenceStatus::Online,
            }],
            server_permissions: bits(Permissions::MANAGE_SERVER),
            channel_permissions: Vec::new(),
            voice_enabled: false,
            voice_states: Vec::new(),
            streams: Vec::new(),
            voice_settings: core::VoiceSettings {
                screen_share_max_resolution: core::ScreenShareResolution::P1080,
                screen_share_max_fps: 30,
                max_stream_viewers: 10,
                camera_allowed: true,
                max_camera_participants: 10,
                max_voice_bitrate: 64_000,
                afk_channel_id: None,
                afk_timeout_s: 300,
                soundboard_enabled: true,
                allow_default_sounds: false,
                allow_external_sounds: true,
                sound_cooldown_s: 3,
                max_sounds: 48,
            },
            soundboard_sounds: Vec::new(),
            addresses: core::ServerAddresses {
                primary: None,
                domains: Vec::new(),
                ip: None,
            },
            commands: core::CommandList {
                commands: Vec::new(),
                results_public: false,
            },
            upload_settings: core::UploadSettings {
                blocked_extensions: Vec::new(),
                voice_message_max_seconds: 60,
                max_file_bytes: 10_000_000,
                max_attachments: 10,
            },
            private_messages: false,
            private_settings: core::PrivateSettings {
                enabled: false,
                friends_only: false,
                allowed_by_config: true,
            },
            plugin_users: Vec::new(),
            plugin_channel_types: Vec::new(),
            plugin_activities: Vec::new(),
            activity_sessions: Vec::new(),
        }
    }

    // Fails if a screen share already running when the phone connects is lost from the snapshot.
    #[test]
    fn the_snapshot_carries_the_screen_shares_already_running() {
        let mut ready = ready_snapshot();
        ready.streams = vec![core::ScreenStream {
            stream_key: "stream:5:7".to_owned(),
            channel_id: 5,
            user_id: 7,
            source_kind: core::StreamSourceKind::Screen,
            resolution: core::ScreenShareResolution::P720,
            fps: 30,
            has_audio: true,
            viewer_count: 2,
        }];

        let snapshot = snapshot("srv".to_owned(), ready);
        assert_eq!(snapshot.streams.len(), 1);
        assert_eq!(snapshot.streams[0].stream_key, "stream:5:7");
        assert_eq!(snapshot.streams[0].channel_id, "5");
        assert_eq!(snapshot.streams[0].user_id, "7");
        assert_eq!(snapshot.streams[0].viewer_count, 2);
    }

    // Fails if ReadySnapshot drops roles, presences, or server_access when converting to ServerSnapshot.
    #[test]
    fn the_snapshot_carries_roles_presences_and_server_access() {
        let ready = ready_snapshot();

        let snapshot = snapshot("srv".to_owned(), ready);
        assert_eq!(snapshot.roles.len(), 2);
        assert_eq!(snapshot.roles[0].id, "10");
        assert_eq!(snapshot.roles[1].id, "11");
        assert_eq!(snapshot.presences.len(), 1);
        assert_eq!(snapshot.presences[0].user_id, "1");
        assert_eq!(snapshot.presences[0].status, PresenceStatus::Online);
        assert!(snapshot.server_access.manage_server);
        assert!(!snapshot.server_access.administrator);
    }

    #[test]
    fn access_follows_the_permission_bits() {
        let view = access(1, bits(Permissions::VIEW_CHANNEL));
        assert!(view.view);
        assert!(!view.read_history && !view.send && !view.connect && !view.music_add);

        let chat = access(
            1,
            bits(
                Permissions::VIEW_CHANNEL
                    | Permissions::READ_HISTORY
                    | Permissions::SEND_MESSAGES
                    | Permissions::ATTACH_FILES,
            ),
        );
        assert!(chat.view && chat.read_history && chat.send && chat.attach);
        assert!(!chat.connect && !chat.manage_messages);

        let music = access(
            1,
            bits(
                Permissions::MUSIC_ADD
                    | Permissions::MUSIC_CONTROL
                    | Permissions::MUSIC_MANAGE_QUEUE
                    | Permissions::MUSIC_MANAGE,
            ),
        );
        assert!(
            music.music_add
                && music.music_control
                && music.music_manage_queue
                && music.music_manage
        );
        assert!(!music.view);

        let admin = access(7, bits(Permissions::ADMINISTRATOR));
        assert_eq!(admin.channel_id, "7");
        assert!(
            admin.view
                && admin.read_history
                && admin.send
                && admin.attach
                && admin.connect
                && admin.speak
                && admin.manage_messages
                && admin.music_add
                && admin.music_control
                && admin.music_manage_queue
                && admin.music_manage
                && admin.use_soundboard
                && admin.use_external_sounds
        );

        let sounds = access(1, bits(Permissions::USE_SOUNDBOARD));
        assert!(sounds.use_soundboard && !sounds.use_external_sounds);
    }

    #[test]
    fn a_sound_crosses_and_comes_back_whole() {
        let sound = core::SoundboardSound {
            id: 9_007_199_254_740_993,
            name: "Airhorn".to_owned(),
            emoji: Some("📯".to_owned()),
            volume: 80,
            sha256: "ab".repeat(32),
            size_bytes: 12_345,
            duration_ms: 1_500,
            uploader_id: Some(42),
            created_at_ms: 1_761_500_000_123,
        };
        let record = soundboard_sound(sound.clone());
        assert_eq!(record.id, "9007199254740993");
        assert_eq!(record.uploader_id.as_deref(), Some("42"));
        assert_eq!(core_soundboard_sound(record).unwrap(), sound);
    }

    #[test]
    fn a_playback_item_crosses_and_comes_back() {
        let attachment = core::PlaybackItem::Attachment {
            server_key: "s".to_owned(),
            attachment_id: 9_007_199_254_740_993,
        };
        assert_eq!(
            core_playback_item(playback_item(attachment.clone())).unwrap(),
            attachment
        );
        let draft = core::PlaybackItem::Draft { draft_id: 7 };
        assert_eq!(
            core_playback_item(playback_item(draft.clone())).unwrap(),
            draft
        );
    }

    #[test]
    fn a_draft_id_is_a_whole_number() {
        assert_eq!(draft_id(3.0).unwrap(), 3);
        for bad in [-1.0, 1.5, f64::NAN, f64::INFINITY] {
            assert!(draft_id(bad).is_err(), "{bad} was taken");
        }
    }

    #[test]
    fn the_cooldown_crosses_in_milliseconds() {
        let settings = core::VoiceSettings {
            screen_share_max_resolution: core::ScreenShareResolution::P1080,
            screen_share_max_fps: 30,
            max_stream_viewers: 10,
            camera_allowed: true,
            max_camera_participants: 10,
            max_voice_bitrate: 64_000,
            afk_channel_id: None,
            afk_timeout_s: 300,
            soundboard_enabled: true,
            allow_default_sounds: false,
            allow_external_sounds: true,
            sound_cooldown_s: 3,
            max_sounds: 48,
        };
        assert_eq!(
            soundboard_settings(&settings),
            SoundboardSettingsRecord {
                enabled: true,
                allow_default_sounds: false,
                allow_external_sounds: true,
                cooldown_ms: 3_000,
            }
        );
    }

    fn core_track(local_song_id: i64) -> core::MusicTrack {
        core::MusicTrack {
            title: "t".to_owned(),
            artist: "a".to_owned(),
            duration_ms: 1000,
            is_stream: false,
            is_seekable: true,
            source: "local".to_owned(),
            source_display_name: "Local".to_owned(),
            uri: String::new(),
            artwork_id: String::new(),
            local_song_id,
            removable: false,
        }
    }

    fn spec(feature: &str, permissions: i64) -> core::CommandSpec {
        core::CommandSpec {
            name: "roll".to_owned(),
            description: "d".to_owned(),
            options: vec![core::CommandOptionSpec {
                name: "sides".to_owned(),
                description: "o".to_owned(),
                kind: core::CommandOptionKind::Integer,
                required: true,
                autocomplete: true,
                choices: vec![core::CommandChoice {
                    name: "six".to_owned(),
                    value: "6".to_owned(),
                    artwork_id: String::new(),
                }],
                min: 2,
                max: 100,
            }],
            feature: feature.to_owned(),
            permission_summary: "Anyone".to_owned(),
            aliases: vec!["r".to_owned()],
            permissions,
            enabled: true,
            channel_ids: vec![7],
        }
    }

    #[test]
    fn a_commands_list_crosses_with_its_source_and_needs() {
        let bits = (Permissions::MUSIC_CONTROL | Permissions::SEND_MESSAGES).bits() as i64;

        let list = command_list(core::CommandList {
            commands: vec![spec("plugin:dice", 0), spec("music", bits)],
            results_public: false,
        });

        assert!(!list.results_public);
        assert_eq!(list.commands[0].source, "plugin:dice");
        assert_eq!(list.commands[0].needs, Vec::<String>::new());
        assert_eq!(list.commands[1].source, "");
        assert_eq!(list.commands[1].needs, ["musicControl"]);
        assert_eq!(list.commands[0].channel_ids, ["7"]);
        let option = &list.commands[0].options[0];
        assert_eq!(option.kind, CommandOptionKindRecord::Integer);
        assert_eq!((option.min, option.max), (2.0, 100.0));
        assert_eq!(option.choices[0].value, "6");
    }

    #[test]
    fn an_ephemeral_keeps_its_nonce_and_state() {
        let note = ephemeral_note(core::EphemeralMessage {
            channel_id: 9,
            nonce: "n".to_owned(),
            content: "thinking".to_owned(),
            state: core::CommandRunState::Thinking,
        });

        assert_eq!(note.channel_id, "9");
        assert_eq!(note.nonce, "n");
        assert_eq!(note.state, CommandRunStateRecord::Thinking);
    }

    #[test]
    fn a_commands_message_says_who_ran_it_and_its_state() {
        let converted = message(core::Message {
            id: 1,
            channel_id: 2,
            author_id: 3,
            content: "x".to_owned(),
            created_at_ms: 0,
            edited_at_ms: None,
            nonce: None,
            command: Some("roll".to_owned()),
            command_user_id: Some(4),
            command_state: core::CommandRunState::NoAnswer,
            attachments: Vec::new(),
        });

        assert_eq!(
            converted.interaction,
            Some(MessageInteractionRecord {
                user_id: "4".to_owned(),
                command: "roll".to_owned(),
                state: CommandRunStateRecord::NoAnswer,
            })
        );
    }

    #[test]
    fn numbers_and_ids_cross_as_planned() {
        let converted = message(core::Message {
            id: i64::MAX,
            channel_id: 10,
            author_id: 1001,
            content: "hi".to_owned(),
            created_at_ms: 1_761_500_000_123,
            edited_at_ms: None,
            nonce: Some("n".to_owned()),
            command: None,
            command_user_id: None,
            command_state: core::CommandRunState::Answered,
            attachments: vec![core::Attachment {
                id: 5,
                filename: "big.bin".to_owned(),
                content_type: "application/octet-stream".to_owned(),
                size_bytes: 3_000_000_000,
                kind: core::AttachmentKind::File,
                width: None,
                height: None,
                duration_ms: None,
                waveform: Vec::new(),
                has_thumbnail: false,
                thumbnail_width: None,
                thumbnail_height: None,
                animated: false,
            }],
        });
        assert_eq!(converted.id, "9223372036854775807");
        assert_eq!(converted.channel_id, "10");
        assert_eq!(converted.created_at_ms, 1_761_500_000_123.0);
        assert_eq!(converted.attachments[0].size_bytes, 3e9);

        assert_eq!(track(core_track(0)).local_song_id, None);
        assert_eq!(track(core_track(7)).local_song_id, Some("7".to_owned()));

        let core_member = core::Member {
            user: core::User {
                id: 42,
                public_key_hex: "PK".to_owned(),
                display_name: "Alice".to_owned(),
                avatar_hash: None,
                fingerprint: "FP".to_owned(),
            },
            nickname: Some("Ali".to_owned()),
            role_ids: vec![1, 2],
            joined_at_ms: 1_791_374_400_000,
        };
        let converted_member = member(core_member);
        assert_eq!(converted_member.user.id, "42");
        assert_eq!(converted_member.nickname.as_deref(), Some("Ali"));
        assert_eq!(converted_member.role_ids, vec!["1", "2"]);
        assert_eq!(converted_member.joined_at_ms, 1_791_374_400_000.0);
    }

    fn phone_audio(input_volume: f32, output_volume: f32) -> PhoneAudioSettings {
        PhoneAudioSettings {
            noise_suppression: NoiseSuppression::Standard,
            input_volume,
            output_volume,
        }
    }

    // Fails if the phone's untouched choices change anything about a call's
    // audio: every phone call ran on the core's defaults before P1.
    #[test]
    fn untouched_settings_equal_the_core_default() {
        assert_eq!(
            core_audio_settings(phone_audio(1.0, 1.0)),
            core::AudioSettings::default()
        );
    }

    // Fails if a volume past 200 %, below 0 or not a number reaches the
    // call, or if the three choices don't land where they belong.
    #[test]
    fn volumes_clamp() {
        let high = core_audio_settings(phone_audio(5.0, 2.5));
        assert_eq!((high.input_volume, high.output_volume), (2.0, 2.0));
        let low = core_audio_settings(phone_audio(-1.0, -0.1));
        assert_eq!((low.input_volume, low.output_volume), (0.0, 0.0));
        let odd = core_audio_settings(phone_audio(f32::NAN, f32::INFINITY));
        assert_eq!((odd.input_volume, odd.output_volume), (1.0, 1.0));
        let chosen = core_audio_settings(PhoneAudioSettings {
            noise_suppression: NoiseSuppression::High,
            input_volume: 0.5,
            output_volume: 1.5,
        });
        assert_eq!(
            chosen,
            core::AudioSettings {
                noise_suppression: core::NoiseSuppressionMode::High,
                input_volume: 0.5,
                output_volume: 1.5,
                ..core::AudioSettings::default()
            }
        );
        assert_eq!(
            core_noise_suppression(NoiseSuppression::Off),
            core::NoiseSuppressionMode::Off
        );
    }

    // Fails if a sound plays as another one.
    #[test]
    fn every_cue_maps_to_the_core() {
        let pairs = [
            (VoiceCueKind::Join, core::VoiceCue::Join),
            (VoiceCueKind::Leave, core::VoiceCue::Leave),
            (VoiceCueKind::UserJoin, core::VoiceCue::UserJoin),
            (VoiceCueKind::UserLeave, core::VoiceCue::UserLeave),
            (VoiceCueKind::Mute, core::VoiceCue::Mute),
            (VoiceCueKind::Unmute, core::VoiceCue::Unmute),
            (VoiceCueKind::Deafen, core::VoiceCue::Deafen),
            (VoiceCueKind::Undeafen, core::VoiceCue::Undeafen),
            (VoiceCueKind::StreamStart, core::VoiceCue::StreamStart),
            (VoiceCueKind::StreamStop, core::VoiceCue::StreamStop),
        ];
        for (phone, expected) in pairs {
            assert_eq!(core_cue(phone), expected, "{phone:?}");
        }
    }

    // Fails if `invite` drops the link or does not map the fields.
    #[test]
    fn an_invite_crosses_with_its_link() {
        let record = invite(core::Invite {
            code: "AbC123xyz".to_string(),
            link: "opencord://chat.example.org:7711/invite/AbC123xyz#fp=abcdef".to_string(),
            web_link: Some("https://chat.example.org/invite/AbC123xyz".to_string()),
            domain_id: Some(42),
            created_by: Some(101),
            created_at_ms: 1_700_000_000_123,
            max_uses: Some(5),
            uses: 1,
            expires_at_ms: Some(1_700_100_000_456),
        });
        assert_eq!(record.code, "AbC123xyz");
        assert_eq!(
            record.link,
            "opencord://chat.example.org:7711/invite/AbC123xyz#fp=abcdef"
        );
        assert_eq!(
            record.web_link.as_deref(),
            Some("https://chat.example.org/invite/AbC123xyz")
        );
        assert_eq!(record.domain_id.as_deref(), Some("42"));
        assert_eq!(record.created_by.as_deref(), Some("101"));
        assert_eq!(record.created_at_ms, 1_700_000_000_123.0);
        assert_eq!(record.max_uses, Some(5));
        assert_eq!(record.uses, 1);
        assert_eq!(record.expires_at_ms, Some(1_700_100_000_456.0));
    }

    // Fails if `domain_id` or `created_by` are not converted to decimal strings.
    #[test]
    fn ids_in_an_invite_are_strings() {
        let record = invite(core::Invite {
            code: "code".to_string(),
            link: "link".to_string(),
            web_link: None,
            domain_id: Some(9_000_000_000_000_000_001),
            created_by: Some(9_000_000_000_000_000_002),
            created_at_ms: 0,
            max_uses: None,
            uses: 0,
            expires_at_ms: None,
        });
        assert_eq!(record.domain_id.as_deref(), Some("9000000000000000001"));
        assert_eq!(record.created_by.as_deref(), Some("9000000000000000002"));
    }

    fn round_trips<C, M>(pairs: &[(C, M)])
    where
        C: Copy + PartialEq + std::fmt::Debug + From<M>,
        M: Copy + PartialEq + std::fmt::Debug + From<C>,
    {
        for &(core_value, mobile_value) in pairs {
            assert_eq!(M::from(core_value), mobile_value);
            assert_eq!(C::from(mobile_value), core_value);
        }
    }

    // Fails if a private enum's variant maps to another variant, either way:
    // a contact shown as verified when it isn't, or a failed send shown as
    // sent.
    #[test]
    fn every_private_enum_round_trips() {
        round_trips(&[
            (core::FriendStatus::None, FriendStatus::None),
            (core::FriendStatus::Outgoing, FriendStatus::Outgoing),
            (core::FriendStatus::Incoming, FriendStatus::Incoming),
            (core::FriendStatus::Friends, FriendStatus::Friends),
        ]);
        round_trips(&[
            (core::ConversationStatus::None, ConversationStatus::None),
            (
                core::ConversationStatus::Request,
                ConversationStatus::Request,
            ),
            (
                core::ConversationStatus::Accepted,
                ConversationStatus::Accepted,
            ),
        ]);
        round_trips(&[
            (
                core::PrivateVerification::Unverified,
                PrivateVerification::Unverified,
            ),
            (
                core::PrivateVerification::Verified,
                PrivateVerification::Verified,
            ),
            (
                core::PrivateVerification::Mismatch,
                PrivateVerification::Mismatch,
            ),
        ]);
        round_trips(&[
            (core::PrivateMessageKind::Text, PrivateMessageKind::Text),
            (
                core::PrivateMessageKind::Divider,
                PrivateMessageKind::Divider,
            ),
            (core::PrivateMessageKind::Moved, PrivateMessageKind::Moved),
            (
                core::PrivateMessageKind::Undecryptable,
                PrivateMessageKind::Undecryptable,
            ),
            (
                core::PrivateMessageKind::KeysChanged,
                PrivateMessageKind::KeysChanged,
            ),
            (
                core::PrivateMessageKind::NewDevice,
                PrivateMessageKind::NewDevice,
            ),
            (
                core::PrivateMessageKind::UnacceptedKeys,
                PrivateMessageKind::UnacceptedKeys,
            ),
        ]);
        round_trips(&[
            (core::PrivateSendState::Received, PrivateSendState::Received),
            (core::PrivateSendState::Sending, PrivateSendState::Sending),
            (core::PrivateSendState::Sent, PrivateSendState::Sent),
            (core::PrivateSendState::Failed, PrivateSendState::Failed),
        ]);
        round_trips(&[
            (core::OwnDeviceState::Other, OwnDeviceState::Other),
            (core::OwnDeviceState::Offering, OwnDeviceState::Offering),
        ]);

        // And inside the records that carry them.
        let contact = private_contact(core::PrivateContact {
            peer: "ab".repeat(32),
            name: Some("Kai".to_owned()),
            friend: core::FriendStatus::Incoming,
            request_spam: true,
            blocked: false,
            conversation: core::ConversationStatus::Request,
            relay_server_key: Some("a.example:7700".to_owned()),
            last_activity_ms: Some(1_700_000_000_123),
            unread: 3,
            muted: true,
            hidden: false,
            preview: Some("hi".to_owned()),
            verification: core::PrivateVerification::Mismatch,
            new_keys: true,
            reachable: false,
        });
        assert_eq!(
            contact,
            PrivateContactRecord {
                peer: "ab".repeat(32),
                name: Some("Kai".to_owned()),
                friend: FriendStatus::Incoming,
                request_spam: true,
                blocked: false,
                conversation: ConversationStatus::Request,
                relay_server_key: Some("a.example:7700".to_owned()),
                last_activity_ms: Some(1_700_000_000_123.0),
                unread: 3,
                muted: true,
                hidden: false,
                preview: Some("hi".to_owned()),
                verification: PrivateVerification::Mismatch,
                new_keys: true,
                reachable: false,
            }
        );
        let message = private_message(core::PrivateMessage {
            id: "0f".repeat(16),
            peer: "ab".repeat(32),
            outgoing: true,
            kind: core::PrivateMessageKind::KeysChanged,
            content: String::new(),
            server_key: None,
            sent_at_ms: 1_700_000_000_456,
            edited_at_ms: Some(1_700_000_000_789),
            state: core::PrivateSendState::Failed,
        });
        assert_eq!(message.kind, PrivateMessageKind::KeysChanged);
        assert_eq!(message.state, PrivateSendState::Failed);
        assert_eq!(message.sent_at_ms, 1_700_000_000_456.0);
        assert_eq!(message.edited_at_ms, Some(1_700_000_000_789.0));
        assert_eq!(message.id, "0f".repeat(16));
        let devices = own_devices(
            vec![core::OwnDevice {
                device_id: "cd".repeat(16),
                state: core::OwnDeviceState::Offering,
            }],
            true,
        );
        assert_eq!(
            devices,
            OwnDevicesRecord {
                devices: vec![OwnDeviceRecord {
                    device_id: "cd".repeat(16),
                    state: OwnDeviceState::Offering,
                }],
                has_chats: true,
            }
        );
        let settings = PrivacySettingsRecord {
            allow_friend_requests: false,
            allow_message_requests: true,
        };
        assert_eq!(privacy_settings(core_privacy_settings(settings)), settings);
    }

    // Fails if a peer's user id crosses as a number, which JavaScript reads
    // as a `bigint` (or loses digits of).
    #[test]
    fn a_shared_server_user_id_is_a_string() {
        let record = shared_server(core::SharedServer {
            server_key: "a.example:7700".to_owned(),
            name: "Home".to_owned(),
            connected: true,
            private_messages: true,
            friends_only: false,
            peer_user_id: 9_000_000_000_000_000_003,
        });
        assert_eq!(record.peer_user_id, "9000000000000000003");
        assert_eq!(record.server_key, "a.example:7700");
        assert!(record.private_messages && !record.friends_only);
    }

    /// `ADMINISTRATOR`, `START_ACTIVITIES` (bit 33), `VIEW_CHANNEL` (bit 0)
    /// and bit 40, which no permission names yet: a cast through `f64`
    /// loses bit 0, one through `i32` or `u32` bits 33, 40 and 63, and
    /// `from_bits_truncate` bit 40.
    const HIGH_BITS: i64 = i64::MIN | 1 << 40 | 1 << 33 | 1;

    // Fails if a role's or an overwrite's bits cross as anything but every
    // bit of the core's `i64` in decimal (through an `f64`, an `i32`, or
    // `Permissions::from_bits_truncate`), or don't come back the same: a
    // saved role would gain or lose ADMINISTRATOR.
    #[test]
    fn bit_63_round_trips_as_a_string() {
        let role = super::role(core::Role {
            id: 1,
            name: "Admin".to_owned(),
            color: 0,
            position: 1,
            permissions: HIGH_BITS,
            hoist: false,
            mentionable: false,
            max_upload_bytes: None,
            plugin_id: None,
        });
        assert_eq!(role.permissions.bits, "-9223370928753213439");
        assert_eq!(permission_bits(&role.permissions).unwrap(), HIGH_BITS);
        assert!(role.access.administrator);
        for bits in [0, 1, i64::MIN, i64::MAX, -1, HIGH_BITS] {
            assert_eq!(permission_bits(&permission_set_of(bits)).unwrap(), bits);
        }
    }

    // Fails if a set that isn't exactly what `permission_set_of` writes is
    // read as some other set instead of refused.
    #[test]
    fn a_bad_permission_set_is_refused() {
        for bad in [
            "",
            "-",
            "+1",
            " 1",
            "1 ",
            "01",
            "-0",
            "1.0",
            "1e3",
            "0x10",
            "9223372036854775808",
            "-9223372036854775809",
        ] {
            let set = PermissionSet {
                bits: bad.to_owned(),
            };
            match permission_bits(&set) {
                Err(crate::MobileError::InvalidInput { message }) => {
                    assert!(message.contains("permission set"), "{bad:?}: {message}");
                }
                other => panic!("{bad:?} gave {other:?}"),
            }
        }
    }

    fn overwrite_of(
        target_kind: core::OverwriteTargetKind,
        target_id: i64,
        allow: i64,
        deny: i64,
    ) -> core::PermissionOverwrite {
        core::PermissionOverwrite {
            target_kind,
            target_id,
            allow,
            deny,
        }
    }

    // Fails if a channel's overwrites, bitrate or voice fields are dropped,
    // an overwrite's target is swapped, or its allow and deny sets are
    // swapped, merged or cut short.
    #[test]
    fn an_overwrite_crosses_with_both_sets() {
        let mut voice = plugin_channel(core::PluginChannelState::Available);
        voice.kind = core::ChannelKind::Voice;
        voice.plugin_id = None;
        voice.type_key = None;
        voice.plugin_state = None;
        voice.bitrate = 96_000;
        voice.user_limit = 5;
        voice.text_in_voice = true;
        voice.overwrites = vec![
            overwrite_of(
                core::OverwriteTargetKind::Role,
                9_000_000_000_000_000_001,
                HIGH_BITS,
                bits(Permissions::SEND_MESSAGES),
            ),
            overwrite_of(
                core::OverwriteTargetKind::Member,
                42,
                0,
                bits(Permissions::VIEW_CHANNEL | Permissions::ADMINISTRATOR),
            ),
        ];
        let record = channel(voice).unwrap();
        assert_eq!((record.bitrate, record.user_limit), (96_000, 5));
        assert!(record.text_in_voice);
        assert_eq!(
            record.overwrites,
            vec![
                OverwriteRecord {
                    target_kind: OverwriteTarget::Role,
                    target_id: "9000000000000000001".to_owned(),
                    allow: PermissionSet {
                        bits: "-9223370928753213439".to_owned()
                    },
                    deny: PermissionSet {
                        bits: "2".to_owned()
                    },
                },
                OverwriteRecord {
                    target_kind: OverwriteTarget::Member,
                    target_id: "42".to_owned(),
                    allow: PermissionSet {
                        bits: "0".to_owned()
                    },
                    deny: PermissionSet {
                        bits: "-9223372036854775807".to_owned()
                    },
                },
            ]
        );
    }

    // Fails if a channel the core gives `parent_id` 0, or an AFK channel 0,
    // reads as sitting in a category or AFK channel "0" instead of none
    // (0 is the protocol's "none" in a change: `requests.proto`).
    // Writing `"0"` back to move a channel out of its category is Task 2's
    // `update_channel`.
    #[test]
    fn parent_zero_leaves_the_category() {
        let mut text = plugin_channel(core::PluginChannelState::Available);
        text.parent_id = Some(0);
        assert_eq!(channel(text.clone()).unwrap().parent_id, None);
        text.parent_id = Some(3);
        assert_eq!(channel(text).unwrap().parent_id.as_deref(), Some("3"));

        let mut settings = voice_settings_fixture();
        settings.afk_channel_id = Some(0);
        assert_eq!(voice_settings(settings).afk_channel_id, None);
    }

    fn voice_settings_fixture() -> core::VoiceSettings {
        core::VoiceSettings {
            screen_share_max_resolution: core::ScreenShareResolution::P1440,
            screen_share_max_fps: 60,
            max_stream_viewers: 25,
            camera_allowed: false,
            max_camera_participants: 8,
            max_voice_bitrate: 128_000,
            afk_channel_id: Some(9_000_000_000_000_000_005),
            afk_timeout_s: 900,
            soundboard_enabled: false,
            allow_default_sounds: true,
            allow_external_sounds: false,
            sound_cooldown_s: 7,
            max_sounds: 99,
        }
    }

    // Fails if a `None` in a record becomes a value in the core's changes
    // (an empty name, `false`, 0): every field left out must stay `None`.
    #[test]
    fn changes_left_out_stay_none() {
        assert_eq!(
            core_server_changes(ServerChangesRecord::default()),
            core::ServerChanges::default()
        );
        assert_eq!(
            core_channel_changes(ChannelChangesRecord::default()).unwrap(),
            core::ChannelChanges::default()
        );
        assert_eq!(
            core_role_changes(RoleChangesRecord::default()).unwrap(),
            core::RoleChanges::default()
        );
        assert_eq!(
            core_voice_changes(VoiceSettingsChangesRecord::default()).unwrap(),
            core::VoiceSettingsChanges::default()
        );
        assert_eq!(
            core_sound_changes(SoundboardSoundChangesRecord::default()),
            core::SoundboardSoundChanges::default()
        );
        let one = core_command_changes(CommandSettingsChangesRecord {
            source: String::new(),
            name: "play".to_owned(),
            enabled: None,
        });
        assert_eq!(one.enabled, None);
        assert_eq!(one.channel_ids, None);
        assert_eq!(one.results_public, None);
        // One field set sets that field only.
        let named = core_channel_changes(ChannelChangesRecord {
            name: Some("general".to_owned()),
            ..Default::default()
        })
        .unwrap();
        assert_eq!(
            named,
            core::ChannelChanges {
                name: Some("general".to_owned()),
                ..Default::default()
            }
        );
    }

    // Fails if "0" stops reaching the core as 0 (the protocol's "no
    // category" and "no AFK channel"), or a bad id is let through.
    #[test]
    fn a_zero_parent_reaches_the_core_as_zero() {
        let moved = core_channel_changes(ChannelChangesRecord {
            parent_id: Some("0".to_owned()),
            ..Default::default()
        })
        .unwrap();
        assert_eq!(moved.parent_id, Some(0));
        let voice = core_voice_changes(VoiceSettingsChangesRecord {
            afk_channel_id: Some("0".to_owned()),
            ..Default::default()
        })
        .unwrap();
        assert_eq!(voice.afk_channel_id, Some(0));
        assert!(
            core_channel_changes(ChannelChangesRecord {
                parent_id: Some("x".to_owned()),
                ..Default::default()
            })
            .is_err()
        );
    }

    // Fails if a role's set is sent as anything but the same bits, or a size
    // that isn't a whole number of bytes is let through.
    #[test]
    fn a_role_change_keeps_its_bits_and_checks_its_size() {
        let high = permission_set_of(i64::MIN | 1 << 40 | 1 << 33 | 1);
        let changes = core_role_changes(RoleChangesRecord {
            permissions: Some(high.clone()),
            max_upload_bytes: Some(0.0),
            ..Default::default()
        })
        .unwrap();
        assert_eq!(changes.permissions, Some(i64::MIN | 1 << 40 | 1 << 33 | 1));
        assert_eq!(changes.max_upload_bytes, Some(0));
        for wrong in [f64::NAN, f64::INFINITY, -1.0, 1.5, 1e300] {
            assert!(
                core_max_upload(Some(wrong)).is_err(),
                "{wrong} was let through"
            );
        }
        assert!(
            core_role_changes(RoleChangesRecord {
                permissions: Some(PermissionSet {
                    bits: "1.0".to_owned()
                }),
                ..Default::default()
            })
            .is_err()
        );
    }

    // Fails if a draft's id changes on the way out and back, or a number
    // that isn't a draft id reaches the core.
    #[test]
    fn a_draft_id_round_trips() {
        let draft = sound_draft(core::SoundDraft {
            draft_id: 9_007_199_254_740_991,
            duration_ms: 4_321,
            waveform: vec![0.25, 1.0],
        });
        assert_eq!(draft.draft_id, 9_007_199_254_740_991.0);
        assert_eq!(draft.duration_ms, 4_321.0);
        assert_eq!(draft.waveform, vec![0.25, 1.0]);
        let selection = core_sound_selection(SoundSelectionRecord {
            draft_id: draft.draft_id,
            start_ms: 100,
            length_ms: 5_000,
            normalize: true,
            volume: 80,
        })
        .unwrap();
        assert_eq!(selection.draft_id, 9_007_199_254_740_991);
        assert_eq!(
            (
                selection.start_ms,
                selection.length_ms,
                selection.normalize,
                selection.volume
            ),
            (100, 5_000, true, 80)
        );
        for wrong in [f64::NAN, -1.0, 0.5, 1e19] {
            assert!(
                core_sound_selection(SoundSelectionRecord {
                    draft_id: wrong,
                    start_ms: 0,
                    length_ms: 1,
                    normalize: false,
                    volume: 100,
                })
                .is_err(),
                "{wrong} was let through"
            );
        }
    }

    // Fails if a ban loses its user, its reason or who banned.
    #[test]
    fn a_ban_crosses_with_its_user_and_reason() {
        let record = ban(core::Ban {
            user: core::User {
                id: 42,
                public_key_hex: "PK".to_owned(),
                display_name: "Alice".to_owned(),
                avatar_hash: None,
                fingerprint: "FP".to_owned(),
            },
            reason: Some("spam".to_owned()),
            banned_by: Some(7),
            created_at_ms: 1_761_500_000_123,
        });
        assert_eq!(record.user.id, "42");
        assert_eq!(record.user.display_name, "Alice");
        assert_eq!(record.reason.as_deref(), Some("spam"));
        assert_eq!(record.banned_by.as_deref(), Some("7"));
        assert_eq!(record.created_at_ms, 1_761_500_000_123.0);
        let gone = ban(core::Ban {
            user: core::User {
                id: 43,
                public_key_hex: "PK".to_owned(),
                display_name: "Bob".to_owned(),
                avatar_hash: None,
                fingerprint: "FP".to_owned(),
            },
            reason: None,
            banned_by: None,
            created_at_ms: 0,
        });
        assert_eq!((gone.reason, gone.banned_by), (None, None));
    }

    // Fails if a plugin channel can be made through `create_channel`, or an
    // overwrite loses a bit of either set.
    #[test]
    fn creating_and_overwriting_cross_as_planned() {
        assert_eq!(
            core_creatable_kind(ChannelKind::Category).unwrap(),
            core::ChannelKind::Category
        );
        assert!(core_creatable_kind(ChannelKind::Plugin).is_err());
        let overwrite = core_overwrite(OverwriteRecord {
            target_kind: OverwriteTarget::Member,
            target_id: "5".to_owned(),
            allow: permission_set_of(i64::MIN | 1),
            deny: permission_set_of(1 << 40),
        })
        .unwrap();
        assert_eq!(overwrite.target_kind, core::OverwriteTargetKind::Member);
        assert_eq!(overwrite.target_id, 5);
        assert_eq!((overwrite.allow, overwrite.deny), (i64::MIN | 1, 1 << 40));
    }

    // Fails if the snapshot drops or mixes up any server setting the admin
    // pages show: open join, the @everyone role, a voice, upload or private
    // message setting.
    #[test]
    fn the_snapshot_carries_every_server_setting() {
        let mut ready = ready_snapshot();
        ready.server.open_join = true;
        ready.server.everyone_role_id = 9_000_000_000_000_000_007;
        ready.voice_settings = voice_settings_fixture();
        ready.upload_settings = core::UploadSettings {
            blocked_extensions: vec!["exe".to_owned(), "tar.gz".to_owned()],
            voice_message_max_seconds: 120,
            max_file_bytes: 9_000_000_000,
            max_attachments: 4,
        };
        ready.private_settings = core::PrivateSettings {
            enabled: true,
            friends_only: true,
            allowed_by_config: false,
        };
        let snapshot = snapshot("srv".to_owned(), ready);
        assert!(snapshot.open_join);
        assert_eq!(snapshot.everyone_role_id, "9000000000000000007");
        assert_eq!(
            snapshot.voice_settings,
            VoiceSettingsRecord {
                screen_share_max_resolution: ScreenShareResolution::P1440,
                screen_share_max_fps: 60,
                max_stream_viewers: 25,
                camera_allowed: false,
                max_camera_participants: 8,
                max_voice_bitrate: 128_000,
                afk_channel_id: Some("9000000000000000005".to_owned()),
                afk_timeout_s: 900,
                soundboard_enabled: false,
                allow_default_sounds: true,
                allow_external_sounds: false,
                sound_cooldown_s: 7,
                max_sounds: 99,
            }
        );
        assert_eq!(
            snapshot.upload_settings,
            UploadSettingsRecord {
                blocked_extensions: vec!["exe".to_owned(), "tar.gz".to_owned()],
                voice_message_max_seconds: 120,
                max_file_bytes: 9e9,
                max_attachments: 4,
            }
        );
        assert_eq!(
            snapshot.private_settings,
            PrivateSettingsRecord {
                enabled: true,
                friends_only: true,
                allowed_by_config: false,
            }
        );
        // The older fields stay for the screens that read them.
        assert_eq!(snapshot.voice_message_max_seconds, 120);
        assert_eq!(snapshot.soundboard.cooldown_ms, 7_000);
    }

    // Fails if a screen-share resolution crosses as another one.
    #[test]
    fn every_resolution_maps() {
        for (core_value, value) in [
            (
                core::ScreenShareResolution::P480,
                ScreenShareResolution::P480,
            ),
            (
                core::ScreenShareResolution::P720,
                ScreenShareResolution::P720,
            ),
            (
                core::ScreenShareResolution::P1080,
                ScreenShareResolution::P1080,
            ),
            (
                core::ScreenShareResolution::P1440,
                ScreenShareResolution::P1440,
            ),
            (
                core::ScreenShareResolution::Source,
                ScreenShareResolution::Source,
            ),
        ] {
            let mut settings = voice_settings_fixture();
            settings.screen_share_max_resolution = core_value;
            assert_eq!(voice_settings(settings).screen_share_max_resolution, value);
        }
    }

    // Fails if a music block's ids or time cross as numbers: a user id
    // past 2^53 would lose digits in JavaScript.
    #[test]
    fn voice_admin_ids_are_strings() {
        let record = music_block(core::MusicBlock {
            user_id: 9_007_199_254_740_993,
            reason: "spam".to_owned(),
            blocked_by: 7,
            created_at_ms: 1_700_000_000_000,
        });
        assert_eq!(record.user_id, "9007199254740993");
        assert_eq!(record.blocked_by, "7");
        assert_eq!(record.created_at_ms, 1_700_000_000_000.0);
        assert_eq!(record.reason, "spam");
    }

    // Fails if a channel's mute, deafen, move or priority speaker
    // permission is left out of what the phone is told, or is read from the
    // server's bits instead of the channel's (an overwrite could differ).
    #[test]
    fn a_channel_carries_the_voice_moderation_permissions() {
        let bits = |flags: Permissions| i64::from_ne_bytes(flags.bits().to_ne_bytes());
        let some = access(
            20,
            bits(Permissions::MOVE_MEMBERS | Permissions::PRIORITY_SPEAKER),
        );
        assert!(some.move_members && some.priority_speaker);
        assert!(!some.mute_members && !some.deafen_members);
        let other = access(
            21,
            bits(Permissions::MUTE_MEMBERS | Permissions::DEAFEN_MEMBERS),
        );
        assert!(other.mute_members && other.deafen_members);
        assert!(!other.move_members && !other.priority_speaker);
        let admin = access(22, bits(Permissions::ADMINISTRATOR));
        assert!(
            admin.mute_members
                && admin.deafen_members
                && admin.move_members
                && admin.priority_speaker
        );
    }

    fn core_plugin(id: &str, state: core::PluginState) -> core::Plugin {
        core::Plugin {
            id: id.to_owned(),
            name: "Tickets".to_owned(),
            version: "1.2.0".to_owned(),
            author: "Kai".to_owned(),
            description: "Support tickets".to_owned(),
            github: "kai/tickets".to_owned(),
            license: "MIT".to_owned(),
            signature: core::PluginSignature::Signed,
            key_fingerprint: "ab:cd".to_owned(),
            github_check: core::GithubCheck::Mismatch,
            state,
            status_reason: "out of memory".to_owned(),
            permissions: vec![core::PluginPermissionGrant {
                name: "messages.send".to_owned(),
                granted: true,
                grantable: false,
            }],
            domains: vec!["api.example.com".to_owned()],
            config_fields: vec![core::PluginConfigField {
                key: "token".to_owned(),
                label: "API token".to_owned(),
                kind: core::PluginConfigKind::Secret,
                choices: Vec::new(),
                required: true,
            }],
            config: vec![core::PluginConfigValue {
                key: "token".to_owned(),
                value: String::new(),
                has_value: true,
            }],
            user_id: 9_007_199_254_740_993,
            role_id: 9_007_199_254_740_995,
            installed_at_ms: 1_700_000_000_000,
            updated_at_ms: 1_700_000_000_500,
            cpu_permille: 125,
            memory_bytes: 64 << 20,
            database_bytes: 4096,
            files_bytes: 8192,
        }
    }

    // Fails if a plugin enum's variant maps to another, either way (a
    // crashed plugin shown as running, an unsigned one as signed, a secret
    // field as text), or if a plugin's ids, times or sizes cross as
    // anything but strings and numbers.
    #[test]
    fn every_plugin_enum_round_trips() {
        round_trips(&[
            (core::PluginState::Starting, PluginState::Starting),
            (core::PluginState::Running, PluginState::Running),
            (core::PluginState::Stopped, PluginState::Stopped),
            (core::PluginState::Crashed, PluginState::Crashed),
        ]);
        round_trips(&[
            (core::PluginSignature::Unsigned, PluginSignature::Unsigned),
            (core::PluginSignature::Signed, PluginSignature::Signed),
            (core::PluginSignature::Dev, PluginSignature::Dev),
        ]);
        round_trips(&[
            (core::GithubCheck::Unspecified, GithubCheck::Unspecified),
            (core::GithubCheck::Verified, GithubCheck::Verified),
            (core::GithubCheck::Mismatch, GithubCheck::Mismatch),
            (core::GithubCheck::Failed, GithubCheck::Failed),
        ]);
        round_trips(&[
            (core::PluginConfigKind::Text, PluginConfigKind::Text),
            (core::PluginConfigKind::Secret, PluginConfigKind::Secret),
            (core::PluginConfigKind::Number, PluginConfigKind::Number),
            (core::PluginConfigKind::Boolean, PluginConfigKind::Boolean),
            (core::PluginConfigKind::Choice, PluginConfigKind::Choice),
            (core::PluginConfigKind::Role, PluginConfigKind::Role),
            (core::PluginConfigKind::Channel, PluginConfigKind::Channel),
            (core::PluginConfigKind::User, PluginConfigKind::User),
        ]);
        round_trips(&[
            (core::PluginLogLevel::Info, PluginLogLevel::Info),
            (core::PluginLogLevel::Warn, PluginLogLevel::Warn),
            (core::PluginLogLevel::Error, PluginLogLevel::Error),
            (core::PluginLogLevel::Action, PluginLogLevel::Action),
        ]);

        // And inside the records that carry them.
        let record = plugin(core_plugin("tickets", core::PluginState::Crashed));
        assert_eq!(record.state, PluginState::Crashed);
        assert_eq!(record.signature, PluginSignature::Signed);
        assert_eq!(record.github_check, GithubCheck::Mismatch);
        assert_eq!(record.config_fields[0].kind, PluginConfigKind::Secret);
        assert_eq!(record.user_id, "9007199254740993");
        assert_eq!(record.role_id, "9007199254740995");
        assert_eq!(record.installed_at_ms, 1_700_000_000_000.0);
        assert_eq!(record.updated_at_ms, 1_700_000_000_500.0);
        assert_eq!(record.memory_bytes, (64u64 << 20) as f64);
        assert_eq!(record.database_bytes, 4096.0);
        assert_eq!(record.files_bytes, 8192.0);
        assert_eq!(record.cpu_permille, 125);
        assert_eq!(
            record.permissions,
            vec![PluginPermissionGrantRecord {
                name: "messages.send".to_owned(),
                granted: true,
                grantable: false,
            }]
        );
        assert_eq!(record.domains, vec!["api.example.com".to_owned()]);
        assert_eq!(record.status_reason, "out of memory");

        let review = plugin_review(core::PluginReview {
            review_id: "r1".to_owned(),
            plugin: core_plugin("tickets", core::PluginState::Stopped),
            installed: Some(core_plugin("tickets", core::PluginState::Running)),
            new_permissions: vec!["http".to_owned()],
            license_needs_acceptance: true,
            expires_at_ms: 1_700_000_900_000,
            dev: false,
        });
        assert_eq!(review.review_id, "r1");
        assert_eq!(review.plugin.state, PluginState::Stopped);
        assert_eq!(
            review.installed.as_ref().map(|p| p.state),
            Some(PluginState::Running)
        );
        assert_eq!(review.new_permissions, vec!["http".to_owned()]);
        assert!(review.license_needs_acceptance);
        assert_eq!(review.expires_at_ms, 1_700_000_900_000.0);
        assert!(!review.dev);

        let line = plugin_log_line(core::PluginLogLine {
            seq: 9_007_199_254_740_991,
            at_ms: 1_700_000_000_000,
            level: core::PluginLogLevel::Warn,
            text: "slow".to_owned(),
        });
        assert_eq!(line.seq, 9_007_199_254_740_991.0);
        assert_eq!(line.at_ms, 1_700_000_000_000.0);
        assert_eq!(line.level, PluginLogLevel::Warn);
        assert_eq!(
            plugin_log_seq(Some(line.seq)),
            Ok(Some(9_007_199_254_740_991))
        );

        let back = core_plugin_config_value(PluginConfigValueRecord {
            key: "token".to_owned(),
            value: "hunter2".to_owned(),
            has_value: true,
        });
        assert_eq!(
            back,
            core::PluginConfigValue {
                key: "token".to_owned(),
                value: "hunter2".to_owned(),
                has_value: true,
            }
        );
    }

    // Fails if a log position past 2^53, negative or fractional is sent on
    // as some other line's.
    #[test]
    fn a_log_position_comes_back_whole() {
        assert_eq!(plugin_log_seq(None), Ok(None));
        assert_eq!(plugin_log_seq(Some(42.0)), Ok(Some(42)));
        assert!(plugin_log_seq(Some(-1.0)).is_err());
        assert!(plugin_log_seq(Some(1.5)).is_err());
        assert!(plugin_log_seq(Some(f64::NAN)).is_err());
        assert!(plugin_log_seq(Some(9_007_199_254_740_992.0)).is_err());
    }

    // Fails if a config value can reach a log line through `Debug`: a
    // secret typed on the phone would be written to the device's logs.
    #[test]
    fn a_config_value_never_reaches_debug() {
        let value = PluginConfigValueRecord {
            key: "token".to_owned(),
            value: "hunter2".to_owned(),
            has_value: true,
        };
        let mut record = plugin(core_plugin("tickets", core::PluginState::Running));
        record.config = vec![value.clone()];
        for text in [format!("{value:?}"), format!("{record:?}")] {
            assert!(!text.contains("hunter2"), "{text}");
            assert!(text.contains("token"), "{text}");
        }
    }
}

pub(crate) fn screen_stream(stream: opencord_core::api::types::ScreenStream) -> ScreenStreamRecord {
    ScreenStreamRecord {
        stream_key: stream.stream_key,
        channel_id: id(stream.channel_id),
        user_id: id(stream.user_id),
        fps: stream.fps,
        has_audio: stream.has_audio,
        viewer_count: stream.viewer_count,
    }
}
