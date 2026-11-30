//! Running a server (P4): the server's own settings, its channels and
//! their permissions, roles, members, bans and the soundboard's sounds.
//! One export per `Client` call. A field left out of a `*ChangesRecord`
//! stays as it is. The server decides who may do what; a refusal comes
//! back as the error, and the change itself arrives as an event.

use crate::MobileError;
use crate::convert;
use crate::ids::parse_id;
use crate::mobile::{mobile, on_runtime};
use crate::types::{
    BanRecord, ChannelChangesRecord, ChannelKind, ChannelPositionRecord, ChannelRecord,
    CommandListRecord, CommandSettingsChangesRecord, OverwriteRecord, OverwriteTarget,
    PermissionSet, RoleChangesRecord, RoleRecord, ServerChangesRecord, SoundDraftRecord,
    SoundSelectionRecord, SoundboardSoundChangesRecord, SoundboardSoundRecord,
    VoiceSettingsChangesRecord,
};

#[uniffi::export]
pub async fn update_server(
    server_key: String,
    changes: ServerChangesRecord,
) -> Result<(), MobileError> {
    let changes = convert::core_server_changes(changes);
    on_runtime(move |client| async move {
        client.update_server(&server_key, changes).await?;
        Ok(())
    })
    .await
}

/// The server's icon, made from the picture at `source`, or none.
#[uniffi::export]
pub async fn set_server_icon(
    server_key: String,
    source: Option<String>,
) -> Result<(), MobileError> {
    on_runtime(move |client| async move {
        client.set_server_icon(&server_key, source).await?;
        Ok(())
    })
    .await
}

/// A text or voice channel, or a category. `parent_id` is a category's id.
#[uniffi::export]
pub async fn create_channel(
    server_key: String,
    kind: ChannelKind,
    name: String,
    topic: Option<String>,
    parent_id: Option<String>,
) -> Result<ChannelRecord, MobileError> {
    let kind = convert::core_creatable_kind(kind)?;
    let parent_id = parent_id.as_deref().map(parse_id).transpose()?;
    on_runtime(move |client| async move {
        let channel = client
            .create_channel(&server_key, kind, name, topic, parent_id)
            .await?;
        convert::channel(channel).ok_or_else(|| MobileError::InvalidInput {
            message: "the server made a kind of channel this app doesn't know".to_owned(),
        })
    })
    .await
}

#[uniffi::export]
pub async fn update_channel(
    server_key: String,
    channel_id: String,
    changes: ChannelChangesRecord,
) -> Result<(), MobileError> {
    let channel_id = parse_id(&channel_id)?;
    let changes = convert::core_channel_changes(changes)?;
    on_runtime(move |client| async move {
        client
            .update_channel(&server_key, channel_id, changes)
            .await?;
        Ok(())
    })
    .await
}

#[uniffi::export]
pub async fn delete_channel(server_key: String, channel_id: String) -> Result<(), MobileError> {
    let channel_id = parse_id(&channel_id)?;
    on_runtime(
        move |client| async move { Ok(client.delete_channel(&server_key, channel_id).await?) },
    )
    .await
}

/// New positions for the channels listed. Moving one under another category
/// is an `update_channel` with its `parent_id`, not a position.
#[uniffi::export]
pub async fn reorder_channels(
    server_key: String,
    positions: Vec<ChannelPositionRecord>,
) -> Result<(), MobileError> {
    let positions = convert::core_channel_positions(positions)?;
    on_runtime(
        move |client| async move { Ok(client.reorder_channels(&server_key, positions).await?) },
    )
    .await
}

#[uniffi::export]
pub async fn set_channel_overwrite(
    server_key: String,
    channel_id: String,
    overwrite: OverwriteRecord,
) -> Result<(), MobileError> {
    let channel_id = parse_id(&channel_id)?;
    let overwrite = convert::core_overwrite(overwrite)?;
    on_runtime(move |client| async move {
        client
            .set_channel_overwrite(&server_key, channel_id, overwrite)
            .await?;
        Ok(())
    })
    .await
}

#[uniffi::export]
pub async fn delete_channel_overwrite(
    server_key: String,
    channel_id: String,
    target_kind: OverwriteTarget,
    target_id: String,
) -> Result<(), MobileError> {
    let channel_id = parse_id(&channel_id)?;
    let target_id = parse_id(&target_id)?;
    let target_kind = convert::core_overwrite_target(target_kind);
    on_runtime(move |client| async move {
        client
            .delete_channel_overwrite(&server_key, channel_id, target_kind, target_id)
            .await?;
        Ok(())
    })
    .await
}

/// `max_upload_bytes` is a whole number of bytes, or none for no limit of
/// its own.
#[uniffi::export]
pub async fn create_role(
    server_key: String,
    name: String,
    color: u32,
    permissions: PermissionSet,
    hoist: bool,
    mentionable: bool,
    max_upload_bytes: Option<f64>,
) -> Result<RoleRecord, MobileError> {
    let permissions = convert::permission_bits(&permissions)?;
    let max_upload_bytes = convert::core_max_upload(max_upload_bytes)?;
    on_runtime(move |client| async move {
        let role = client
            .create_role(
                &server_key,
                name,
                color,
                permissions,
                hoist,
                mentionable,
                max_upload_bytes,
            )
            .await?;
        Ok(convert::role(role))
    })
    .await
}

#[uniffi::export]
pub async fn update_role(
    server_key: String,
    role_id: String,
    changes: RoleChangesRecord,
) -> Result<(), MobileError> {
    let role_id = parse_id(&role_id)?;
    let changes = convert::core_role_changes(changes)?;
    on_runtime(move |client| async move {
        client.update_role(&server_key, role_id, changes).await?;
        Ok(())
    })
    .await
}

#[uniffi::export]
pub async fn delete_role(server_key: String, role_id: String) -> Result<(), MobileError> {
    let role_id = parse_id(&role_id)?;
    on_runtime(move |client| async move { Ok(client.delete_role(&server_key, role_id).await?) })
        .await
}

/// The roles listed, lowest first, swap among the positions they hold.
#[uniffi::export]
pub async fn reorder_roles(server_key: String, role_ids: Vec<String>) -> Result<(), MobileError> {
    let role_ids = role_ids
        .iter()
        .map(|role_id| parse_id(role_id))
        .collect::<Result<Vec<_>, _>>()?;
    on_runtime(move |client| async move { Ok(client.reorder_roles(&server_key, role_ids).await?) })
        .await
}

#[uniffi::export]
pub async fn add_member_role(
    server_key: String,
    user_id: String,
    role_id: String,
) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    let role_id = parse_id(&role_id)?;
    on_runtime(move |client| async move {
        client
            .add_member_role(&server_key, user_id, role_id)
            .await?;
        Ok(())
    })
    .await
}

#[uniffi::export]
pub async fn remove_member_role(
    server_key: String,
    user_id: String,
    role_id: String,
) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    let role_id = parse_id(&role_id)?;
    on_runtime(move |client| async move {
        client
            .remove_member_role(&server_key, user_id, role_id)
            .await?;
        Ok(())
    })
    .await
}

#[uniffi::export]
pub async fn kick_member(
    server_key: String,
    user_id: String,
    reason: Option<String>,
) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    on_runtime(
        move |client| async move { Ok(client.kick_member(&server_key, user_id, reason).await?) },
    )
    .await
}

#[uniffi::export]
pub async fn ban_member(
    server_key: String,
    user_id: String,
    reason: Option<String>,
) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    on_runtime(
        move |client| async move { Ok(client.ban_member(&server_key, user_id, reason).await?) },
    )
    .await
}

#[uniffi::export]
pub async fn unban_member(server_key: String, user_id: String) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    on_runtime(move |client| async move { Ok(client.unban_member(&server_key, user_id).await?) })
        .await
}

#[uniffi::export]
pub async fn fetch_bans(server_key: String) -> Result<Vec<BanRecord>, MobileError> {
    on_runtime(move |client| async move {
        let bans = client.fetch_bans(&server_key).await?;
        Ok(bans.into_iter().map(convert::ban).collect())
    })
    .await
}

#[uniffi::export]
pub async fn update_voice_settings(
    server_key: String,
    changes: VoiceSettingsChangesRecord,
) -> Result<(), MobileError> {
    let changes = convert::core_voice_changes(changes)?;
    on_runtime(move |client| async move {
        client.update_voice_settings(&server_key, changes).await?;
        Ok(())
    })
    .await
}

/// `None` leaves the blocked extensions as they are.
#[uniffi::export]
pub async fn update_upload_settings(
    server_key: String,
    blocked_extensions: Option<Vec<String>>,
) -> Result<(), MobileError> {
    on_runtime(move |client| async move {
        client
            .update_upload_settings(&server_key, blocked_extensions)
            .await?;
        Ok(())
    })
    .await
}

/// `None` leaves a setting as it is.
#[uniffi::export]
pub async fn update_private_settings(
    server_key: String,
    enabled: Option<bool>,
    friends_only: Option<bool>,
) -> Result<(), MobileError> {
    on_runtime(move |client| async move {
        client
            .update_private_settings(&server_key, enabled, friends_only)
            .await?;
        Ok(())
    })
    .await
}

/// Every command, on or off; needs Manage server.
#[uniffi::export]
pub async fn command_settings(server_key: String) -> Result<CommandListRecord, MobileError> {
    on_runtime(move |client| async move {
        Ok(convert::command_list(
            client.command_settings(&server_key).await?,
        ))
    })
    .await
}

#[uniffi::export]
pub async fn update_command_settings(
    server_key: String,
    changes: CommandSettingsChangesRecord,
) -> Result<CommandListRecord, MobileError> {
    let changes = convert::core_command_changes(changes);
    on_runtime(move |client| async move {
        Ok(convert::command_list(
            client.update_command_settings(&server_key, changes).await?,
        ))
    })
    .await
}

#[uniffi::export]
pub async fn update_soundboard_sound(
    server_key: String,
    sound_id: String,
    changes: SoundboardSoundChangesRecord,
) -> Result<SoundboardSoundRecord, MobileError> {
    let sound_id = parse_id(&sound_id)?;
    let changes = convert::core_sound_changes(changes);
    on_runtime(move |client| async move {
        let sound = client
            .update_soundboard_sound(&server_key, sound_id, changes)
            .await?;
        Ok(convert::soundboard_sound(sound))
    })
    .await
}

#[uniffi::export]
pub async fn delete_soundboard_sound(
    server_key: String,
    sound_id: String,
) -> Result<(), MobileError> {
    let sound_id = parse_id(&sound_id)?;
    on_runtime(move |client| async move {
        Ok(client
            .delete_soundboard_sound(&server_key, sound_id)
            .await?)
    })
    .await
}

/// Opens an audio file for the trim editor. The draft stays open until
/// `soundboard_close_draft`, so every way out of the editor closes it.
#[uniffi::export]
pub async fn soundboard_open_draft(path: String) -> Result<SoundDraftRecord, MobileError> {
    on_runtime(move |client| async move {
        Ok(convert::sound_draft(
            client.soundboard_open_draft(path).await?,
        ))
    })
    .await
}

/// Plays the selection on this device only.
#[uniffi::export]
pub async fn soundboard_preview_draft(selection: SoundSelectionRecord) -> Result<(), MobileError> {
    let selection = convert::core_sound_selection(selection)?;
    on_runtime(move |client| async move { Ok(client.soundboard_preview_draft(selection).await?) })
        .await
}

#[uniffi::export]
pub async fn soundboard_upload(
    server_key: String,
    selection: SoundSelectionRecord,
    name: String,
    emoji: Option<String>,
) -> Result<SoundboardSoundRecord, MobileError> {
    let selection = convert::core_sound_selection(selection)?;
    on_runtime(move |client| async move {
        let sound = client
            .soundboard_upload(&server_key, selection, name, emoji)
            .await?;
        Ok(convert::soundboard_sound(sound))
    })
    .await
}

#[uniffi::export]
pub fn soundboard_close_draft(draft_id: f64) -> Result<(), MobileError> {
    mobile()?
        .client()
        .soundboard_close_draft(convert::draft_id(draft_id)?);
    Ok(())
}
