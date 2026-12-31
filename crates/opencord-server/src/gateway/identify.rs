//! Authenticating new sessions and resuming old ones.

use std::net::IpAddr;
use std::sync::Arc;
use std::time::Instant;

use opencord_common::auth::{self, Nonce};
use opencord_common::validation;
use opencord_proto::v1 as proto;
use proto::envelope::Payload;

use super::frames;
use super::session::{ACTIVITIES, CloseCode, Connection, PLUGIN_CHANNELS, Session};
use crate::bootstrap::hash_claim_token;
use crate::db::invites;
use crate::db::meta::ServerMeta;
use crate::db::users::{self, UserRow};
use crate::db::{bans, members};
use crate::error::ApiError;
use crate::guild::{Channel, Member, User};
use crate::random;
use crate::state::{AppState, Audience, now_ms};
use crate::voice::media_token;

/// Why an `Identify` was refused, and how to close the connection.
#[derive(Debug)]
pub struct Rejection {
    pub error: ApiError,
    pub close: CloseCode,
}

impl Rejection {
    fn unauthorized(message: impl Into<String>) -> Self {
        Self {
            error: ApiError::unauthorized(message),
            close: CloseCode::AUTHENTICATION_FAILED,
        }
    }
}

impl From<ApiError> for Rejection {
    fn from(error: ApiError) -> Self {
        Self {
            error,
            close: CloseCode::AUTHENTICATION_FAILED,
        }
    }
}

impl From<sqlx::Error> for Rejection {
    fn from(error: sqlx::Error) -> Self {
        ApiError::from(error).into()
    }
}

/// Verifies the signature, admits or creates the member, and opens a
/// session. `Ready` is queued on the connection before anything else.
pub async fn identify(
    state: &Arc<AppState>,
    identify: proto::Identify,
    nonce: &Nonce,
    ip: IpAddr,
    connection: &Connection,
) -> Result<Arc<Session>, Rejection> {
    state
        .rate_limits
        .check_identify(ip)
        .map_err(|wait| Rejection {
            error: ApiError::rate_limited(wait),
            close: CloseCode::RATE_LIMITED,
        })?;
    if identify.protocol_version != opencord_common::PROTOCOL_VERSION {
        return Err(ApiError::invalid_argument(format!(
            "protocol version {} is not supported; this server speaks {}",
            identify.protocol_version,
            opencord_common::PROTOCOL_VERSION
        ))
        .into());
    }
    let server_id = state.guild().meta.server_id;
    let now = now_ms();
    let check = |signature: &[u8], certificate| {
        auth::verify(
            &identify.public_key,
            signature,
            &auth::Challenge {
                server_id,
                certificate,
                nonce: *nonce,
                timestamp_ms: identify.timestamp_ms,
            },
            u64::try_from(now).unwrap_or_default(),
        )
    };
    let mut verified = check(&identify.signature, state.fingerprint);
    // Bound to a name an authority vouched for: one this server answers to.
    if matches!(verified, Err(auth::AuthError::InvalidSignature)) && !identify.host.is_empty() {
        let host = identify.host.trim_end_matches('.').to_ascii_lowercase();
        let names = state
            .domains
            .bindable_names(&state.config().server.public_host, now);
        if names.contains(&host) {
            verified = check(&identify.host_signature, auth::host_binding(&host));
        }
    }
    verified.map_err(|error| Rejection::unauthorized(error.to_string()))?;

    let _writes = state.write_lock().await;
    let joined = admit(state, &identify, now).await?;
    if joined.newly_joined {
        let member = state
            .guild()
            .members
            .get(&joined.user_id)
            .map(Member::to_proto);
        state.broadcast(
            proto::event::Kind::MemberJoin(proto::MemberJoin {
                member: member.clone(),
            }),
            Audience::Everyone,
        );
        let mut table = serde_json::Map::new();
        if let Some(m) = &member {
            table.insert("member".to_owned(), crate::plugins::events::member_table(m));
        }
        if let Some(code) = &joined.invite_code {
            table.insert(
                "invite_code".to_owned(),
                serde_json::Value::String(code.clone()),
            );
        }
        crate::plugins::events::emit(
            state,
            "member_join",
            crate::plugins::permissions::PluginPermission::ReadMembers,
            None,
            serde_json::Value::Object(table),
        );
    }
    if joined.claimed {
        let server = Some(state.guild().server_info());
        state.broadcast(
            proto::event::Kind::ServerUpdate(proto::ServerUpdate { server }),
            Audience::Everyone,
        );
    }
    Ok(open_session(
        state,
        joined.user_id,
        identify.features,
        connection,
    ))
}

pub fn resume(
    state: &Arc<AppState>,
    resume: &proto::Resume,
    connection: &Connection,
) -> Result<Arc<Session>, ApiError> {
    let session = state
        .sessions
        .get(&resume.session_id)
        .ok_or_else(ApiError::invalid_session)?;
    session
        .resume(
            &resume.resume_token,
            resume.last_seq,
            connection.clone(),
            Instant::now(),
        )
        .map_err(|_| ApiError::invalid_session())?;
    Ok(session)
}

struct Joined {
    user_id: i64,
    newly_joined: bool,
    claimed: bool,
    invite_code: Option<String>,
}

/// Decides whether the key may join, and records the membership.
async fn admit(
    state: &AppState,
    identify: &proto::Identify,
    now: i64,
) -> Result<Joined, Rejection> {
    // Reads, then writes: the claim token is checked and used up in one
    // transaction, even against `reset-claim-token` from another process.
    let mut tx = crate::db::begin_read_write(&state.db).await?;
    let existing = users::find_by_public_key(&mut tx, &identify.public_key).await?;
    if let Some(user) = &existing
        && bans::is_banned(&mut tx, user.id).await?
    {
        return Err(Rejection::unauthorized("you are banned from this server"));
    }
    let is_member = {
        let guild = state.guild();
        existing
            .as_ref()
            .is_some_and(|user| guild.members.contains_key(&user.id))
    };
    // Loaded from the database rather than the cache: `reset-claim-token`
    // changes the claim token from another process while the server runs.
    let meta = ServerMeta::load(&mut tx)
        .await
        .map_err(ApiError::from)?
        .ok_or_else(ApiError::internal)?;

    let claimed = match &identify.claim_token {
        Some(token) if meta.claim_token_hash == Some(hash_claim_token(token)) => true,
        Some(_) => {
            return Err(Rejection::unauthorized(
                "the claim token is invalid or has already been used",
            ));
        }
        None => false,
    };
    let invite = match (&identify.invite_code, is_member || claimed) {
        (_, true) => None,
        (Some(code), false) => Some(
            invites::find(&mut tx, code)
                .await?
                .filter(|invite| invite.is_usable(now))
                // An invite for a domain no longer active is no longer valid.
                .filter(|invite| {
                    invite
                        .domain_id
                        .is_none_or(|id| state.domains.get(id).is_some_and(|d| d.active))
                })
                .ok_or_else(|| Rejection::unauthorized("the invite is invalid or has expired"))?,
        ),
        (None, false) if meta.open_join => None,
        (None, false) => {
            return Err(Rejection::unauthorized(
                "you are not a member of this server; join with an invite",
            ));
        }
    };

    let user = match existing {
        Some(user) => user,
        None => {
            let user = UserRow {
                id: state.ids.next_id(),
                public_key: identify.public_key.clone(),
                display_name: validation::display_name(&identify.display_name)
                    .map_err(ApiError::from)?,
                avatar_hash: None,
            };
            users::insert(&mut tx, &user, now).await?;
            user
        }
    };
    let invite_code = invite.as_ref().map(|inv| inv.code.clone());
    if let Some(invite) = &invite {
        invites::increment_uses(&mut tx, &invite.code).await?;
    }
    if !is_member {
        members::insert(&mut tx, user.id, now).await?;
    }
    let claimed_meta = claimed.then_some(ServerMeta {
        owner_id: Some(user.id),
        claim_token_hash: None,
        ..meta
    });
    if let Some(meta) = &claimed_meta {
        meta.save(&mut tx).await?;
    }
    tx.commit().await?;

    let mut guild = state.guild_mut();
    if !is_member {
        guild.members.insert(
            user.id,
            Member {
                user: User {
                    id: user.id,
                    public_key: user.public_key,
                    display_name: user.display_name,
                    avatar_hash: user.avatar_hash,
                },
                nickname: None,
                role_ids: Vec::new(),
                joined_at: now,
            },
        );
    }
    if let Some(meta) = claimed_meta {
        guild.meta = meta;
    }
    Ok(Joined {
        user_id: user.id,
        newly_joined: !is_member,
        claimed,
        invite_code,
    })
}

fn open_session(
    state: &AppState,
    user_id: i64,
    features: Vec<String>,
    connection: &Connection,
) -> Arc<Session> {
    let session_id = hex::encode(random::bytes::<16>());
    let resume_token = random::bytes::<32>();
    let session = Arc::new(
        Session::new(
            session_id.clone(),
            user_id,
            &resume_token,
            connection.clone(),
        )
        .with_features(features),
    );
    let was_online = state.sessions.has_user(user_id);
    let ready = ready(state, &session, session_id, resume_token.to_vec());
    if connection
        .outbound
        .try_send(frames::encode(Payload::Ready(Box::new(ready))))
        .is_err()
    {
        connection.closer.close(CloseCode::TOO_SLOW);
    }
    state.sessions.insert(Arc::clone(&session));
    if !was_online {
        state.broadcast_presence(user_id);
    }
    session
}

fn ready(
    state: &AppState,
    session: &Session,
    session_id: String,
    resume_token: Vec<u8>,
) -> proto::Ready {
    let user_id = session.user_id;
    let server_addresses = state.domains.addresses(state);
    state.domains.mark_announced(&server_addresses);
    let mut presences = state.presences();
    if !presences.iter().any(|presence| presence.user_id == user_id) {
        let status = state.presence.chosen(user_id);
        if status != proto::PresenceStatus::Offline {
            presences.push(proto::Presence {
                user_id,
                status: status as i32,
            });
        }
    }
    let guild = state.guild();
    let visible = guild.visible_channel_ids(user_id);
    // What this app is told about: an older one never hears of plugin
    // channels (design 2026-11-07 §14).
    let shown: Vec<&Channel> = guild
        .channels
        .values()
        .filter(|channel| visible.contains(&channel.id) && session.sees_kind(channel.kind))
        .collect();
    let (voice_states, streams) = {
        let voice = state.voice();
        (
            voice.visible_to(&guild, user_id),
            voice.streams.visible_to(&guild, user_id),
        )
    };
    proto::Ready {
        session_id,
        resume_token,
        self_user: guild
            .members
            .get(&user_id)
            .map(|member| member.user.to_proto()),
        server: Some(guild.server_info()),
        channels: shown
            .iter()
            .map(|channel| channel.to_proto(&state.plugins.channel_types))
            .collect(),
        roles: guild.roles.values().map(|role| role.to_proto()).collect(),
        members: guild.members.values().map(Member::to_proto).collect(),
        presences,
        server_permissions: guild.base_permissions(user_id).bits(),
        channel_permissions: shown
            .iter()
            .map(|channel| {
                (
                    channel.id,
                    guild.channel_permissions(user_id, channel.id).bits(),
                )
            })
            .collect(),
        voice_enabled: state.config().voice.enabled,
        voice_states,
        streams,
        soundboard_sounds: guild
            .sounds
            .values()
            .map(|sound| sound.to_proto())
            .collect(),
        voice_settings: Some(guild.voice_settings.to_proto()),
        media_token: Some(media_token::issue(
            &state.voice_key,
            user_id,
            &guild.meta.server_id,
            now_ms(),
        )),
        server_addresses: Some(server_addresses),
        server_time_ms: now_ms(),
        commands: Some(crate::commands::available(state)),
        upload_settings: Some(
            guild
                .upload_settings
                .to_proto(state.attachments.max_file_bytes()),
        ),
        // Apps from before chat keys see private messages as off.
        private_messages: false,
        private_messages_v2: state.private.enabled(),
        private_settings: Some(state.private.settings_proto()),
        plugin_users: crate::plugins::identity::plugin_users_proto(&guild),
        plugin_channel_types: if session.has_feature(PLUGIN_CHANNELS) {
            state.plugins.channel_types.list()
        } else {
            Vec::new()
        },
        plugin_activities: if session.has_feature(ACTIVITIES) {
            state.plugins.activities.list()
        } else {
            Vec::new()
        },
        activity_sessions: if session.has_feature(ACTIVITIES) {
            state
                .plugins
                .activities
                .visible_to(&guild, &state.plugins.views, user_id)
        } else {
            Vec::new()
        },
        hosting_settings: true,
    }
}
