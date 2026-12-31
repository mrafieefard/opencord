# Gateway protocol (v1)

This document is the source of truth for the wire protocol between Opencord clients and servers. The message definitions live in [`proto/opencord/v1/`](../proto/opencord/v1/). Shared rules (permission bits, the resolver, limits, the signed payload) are implemented once in `crates/opencord-common`.

Conventions:
- All ids are 64-bit Snowflakes (`int64`). The 41 bits of milliseconds count from 2026-01-01T00:00:00Z, followed by 10 bits of worker id and 12 bits of sequence. Ids sort by creation time.
- All timestamps are Unix milliseconds.
- String lengths count Unicode scalar values.

## Transport and framing

- One WebSocket connection per client per server, at `wss://host:port/gateway`. The default port is 7710.
- TLS is always on. A server without a configured certificate generates a self-signed one on first start. Clients pin the SHA-256 fingerprint of the server's DER certificate on first use (TOFU), or verify it against an invite link's `#fp=`. Certificates from a public CA validate normally.
- **Binary frames only.** Each frame holds exactly one protobuf `Envelope`. Frames over 1 MiB are rejected.
- `Envelope.seq` is set only on server-to-client `Event` envelopes. It starts at 1 and increases by one per event within a session.
- `Envelope.request_id` is chosen by the client for each `Request` and echoed on the matching `Response`.

Invite links have the form `opencord://host:port/invite/CODE#fp=SHA256HEX`. Without a port, `opencord://` means 7710 and `opencords://` 443, for a server reached through a domain with a public certificate. The connection is TLS either way; only the default port differs. A bare `opencord://host` or `opencords://host` names a server without an invite, and a plain `host` means port 7710. Links the server and the app write leave the port out when the scheme implies it: `opencord://host/invite/CODE` for 7710, `opencords://host/invite/CODE` for 443, and `opencord://host:port/invite/CODE` otherwise. The fingerprint is optional. IPv6 hosts use brackets.

## Handshake

```
Client                                         Server
  |  <------------- Hello -------------------   |  server_id, server_name, nonce (32 B),
  |                                             |  heartbeat_interval_ms, protocol_version
  |  -------------- Identify --------------->   |  public_key, signature, timestamp_ms,
  |                                             |  display_name, invite_code?, claim_token?,
  |                                             |  protocol_version, features?
  |  <------------- Ready -------------------   |  session_id, resume_token, self_user,
  |                                             |  server, channels, roles, members,
  |                                             |  presences, server_permissions,
  |                                             |  channel_permissions, plugin_users?
```

1. The server sends `Hello` right after the upgrade, with a fresh random `nonce`.
2. The client must answer with `Identify` or `Resume` within **10 seconds**, or the server closes the connection (4004).
3. The `Identify` signature is an Ed25519 signature over:

   ```
   "opencord-auth-v1" (16 bytes) || server_id (16 bytes) || certificate (32 bytes) || nonce (32 bytes) || timestamp_ms (u64 big-endian)
   ```

   `certificate` is the SHA-256 fingerprint of the TLS certificate the client verified on this connection, and the server checks it against its own certificate. This binds the signature to the TLS endpoint: a malicious server that passes another server's `Hello` through to its users cannot use their answers there, because they cover its own certificate, not the other server's. One consequence: TLS must end at the Opencord server itself (a proxy can pass TLS through, but must not terminate it).

4. The server rejects the `Identify` with an `Error` and closes the connection (4003) when:
   - the protocol version differs from the server's;
   - the public key or signature is malformed or does not verify;
   - `timestamp_ms` is more than 60 seconds from the server clock;
   - the user is banned;
   - the user is not a member, and there is no valid invite, no valid claim token, and open joining is off.

   Because the nonce is fresh for every connection, only one `Identify` is accepted per connection, and the signature covers the server's certificate, a captured signature cannot be replayed on another connection or server.
5. The user's identity is the public key:
   - **Unknown key with a valid invite**, or with open joining on: the server creates the user (with `display_name`) and the membership, and uses up one invite use.
   - **Valid claim token:** the user becomes the server **owner**, and the token is invalidated.
   - **Existing member:** `display_name` is ignored; use `UpdateProfile` to change it.
6. `Ready` contains only the channels the user can view. `channel_permissions` maps each of those channels to the user's resolved permissions there.
7. `Identify.features` advertises client capabilities, such as `"plugin_users"`, `"plugin_channels"`, and `"activities"`.
8. `Ready.plugin_users` lists all server plugin bot identities (`user_id`, `plugin_id`, `name`, `avatar_hash`, `installed`), allowing clients to resolve messages and actions authored by plugins.

Identify attempts are limited per IP address to 5 per minute by default (the setting `gateway.identify_per_minute`, 1 to 100000, applies at once). Over the limit, the server sends `RATE_LIMITED` and closes the connection (4008).

## Heartbeat

- The client sends `Heartbeat { last_seq }` every `heartbeat_interval_ms` (default 30 000; the setting `gateway.heartbeat_interval_ms`, 1000 to 300000, applies after a restart), and the server answers `HeartbeatAck { server_time_ms }`.
- The server's clock: `HeartbeatAck.server_time_ms` and `Ready.server_time_ms` (Unix ms) let clients work out how far the server's clock is from theirs; music progress needs it. Clients take the sample with the shortest round trip of the last few.
- If two intervals pass without a heartbeat, the server closes the connection (4005). The session stays resumable.
- A client that gets no `HeartbeatAck` before its next heartbeat should treat the connection as dead and reconnect.

## Resume

- The server keeps each session's **last 1 000 events, up to 60 seconds old**. A session stays resumable for 60 seconds after its connection drops.
- To resume, the client opens a new connection and answers `Hello` with `Resume { session_id, resume_token, last_seq }`.
- If every event after `last_seq` is still buffered, the server replays them with their original `seq` values, then sends `Resumed`. If the old connection is still open, it is closed (4009).
- Otherwise the server sends `Error(INVALID_SESSION)` and keeps the connection open. The client then sends `Identify` on the same connection, signing the same `Hello` nonce.
- Responses are not replayed. A request whose response was lost must be retried.

## Requests

Each `Request` gets exactly one `Response`, which is either an `error` or the payload listed below. Channel permissions are resolved with overwrites (see [Permissions](#permissions)). "Base" means server-wide, without overwrites.

| Request | Response | Who may send it |
|---|---|---|
| `SendMessage { channel_id, content, nonce, attachment_ids }` | `message` | `SEND_MESSAGES` in a text channel; with files, see [Attachments](#attachments) |
| `EditMessage { message_id, content }` | `message` | The author, if they can still view the channel |
| `DeleteMessage { message_id }` | `ack` | The author, or `MANAGE_MESSAGES` in the channel |
| `FetchMessages { channel_id, before?, limit }` | `messages`, newest first | `VIEW_CHANNEL` and `READ_HISTORY` in the channel |
| `StartTyping { channel_id }` | `ack` | `SEND_MESSAGES` in the channel |
| `CreateChannel { kind, name, topic?, parent_id? }` | `channel` | Base `MANAGE_CHANNELS` |
| `UpdateChannel { channel_id, name?, topic?, parent_id? }` | `channel` | `MANAGE_CHANNELS` in the channel |
| `DeleteChannel { channel_id }` | `ack` | `MANAGE_CHANNELS` in the channel |
| `ReorderChannels { positions }` | `ack` | Base `MANAGE_CHANNELS` |
| `SetChannelOverwrite { channel_id, overwrite }` | `channel` | `MANAGE_ROLES` in the channel; can only allow or deny permissions the caller has there |
| `DeleteChannelOverwrite { channel_id, target_kind, target_id }` | `channel` | `MANAGE_ROLES` in the channel |
| `CreateRole { name, color, permissions, hoist, mentionable, max_upload_bytes? }` | `role` | Base `MANAGE_ROLES`; can only grant permissions the caller has; see [Attachments](#attachments) for the upload limit |
| `UpdateRole { role_id, … }` | `role` | Base `MANAGE_ROLES`; the role ranks below the caller; can only grant permissions the caller has |
| `DeleteRole { role_id }` | `ack` | Base `MANAGE_ROLES`; the role ranks below the caller; not @everyone |
| `ReorderRoles { role_ids }` | `ack` | Base `MANAGE_ROLES`; every listed role ranks below the caller |
| `AddMemberRole` / `RemoveMemberRole { user_id, role_id }` | `member` | Base `MANAGE_ROLES`; the role ranks below the caller; not @everyone; adding needs every permission the role carries (assigning a role grants them) |
| `KickMember { user_id, reason? }` | `ack` | Base `KICK_MEMBERS`; outranks the target |
| `BanMember { user_id, reason? }` | `ack` | Base `BAN_MEMBERS`; outranks the target if they are a member |
| `UnbanMember { user_id }` | `ack` | Base `BAN_MEMBERS` |
| `FetchBans {}` | `bans` | Base `BAN_MEMBERS` |
| `UpdateNickname { user_id, nickname? }` | `member` | Own nickname: `CHANGE_NICKNAME`. Someone else's: `MANAGE_NICKNAMES` and outranks them |
| `UpdateProfile { display_name }` | `user` | Anyone |
| `UpdatePresence { status }` | `ack` | Anyone; `OFFLINE` appears offline |
| `CreateInvite { max_uses?, expires_in_s? }` | `invite` | Base `CREATE_INVITE` |
| `FetchInvites {}` | `invites` | Base `MANAGE_SERVER` |
| `RevokeInvite { code }` | `ack` | Base `MANAGE_SERVER`, or the invite's creator |
| `UpdateServer { name?, description?, open_join? }` | `server` | Base `MANAGE_SERVER` |
| `UpdateVoiceSettings { … }` | `voice_settings` | Base `MANAGE_SERVER`; see [Voice](#voice) |
| `RefreshMediaToken {}` | `media_token` | Anyone |
| `UpdateVoiceState { channel_id?, self_mute, self_deaf, self_video, self_stream }` | `voice_state` | `CONNECT` to join; see [Voice](#voice) |
| `ServerMuteMember` / `ServerDeafenMember { user_id, value }` | `voice_state` | `MUTE_MEMBERS` / `DEAFEN_MEMBERS` in the target's channel; outranks the target unless it is the caller |
| `MoveMember { user_id, channel_id }` | `voice_state` | `MOVE_MEMBERS` in both channels; outranks the target unless it is the caller; the target can view and connect to the destination |
| `DisconnectMember { user_id }` | `ack` | `MOVE_MEMBERS` in the target's channel; outranks the target unless it is the caller |
| `RefreshVoiceServer {}` | `ack`, then a fresh `VoiceServerUpdate` | The session holding the caller's voice state; otherwise `VOICE_NOT_CONNECTED` |
| `CreateStream { channel_id, source_kind, resolution, fps, has_audio }` | `stream` | A voice state in that channel, `SCREENSHARE` there, a quality within the server's cap; 5 per minute. Going live again replaces the stream and keeps its viewers |
| `UpdateStream { stream_key, resolution?, fps?, has_audio? }` | `stream` | The streamer; within the server's cap |
| `DeleteStream { stream_key }` | `ack` | The streamer |
| `WatchStream` / `UnwatchStream { stream_key }` | `ack` | A voice state in the stream's channel, not one's own stream, room under `max_stream_viewers` (`STREAM_VIEWER_LIMIT`) |
| `PlaySoundboardSound { channel_id, sound_ref, name?, emoji?, volume? }` | `ack` | See [Soundboard](#soundboard) |
| `UpdateSoundboardSound { sound_id, name?, emoji?, volume? }` | `soundboard_sound` | Base `MANAGE_SOUNDBOARD`; an empty emoji clears it |
| `DeleteSoundboardSound { sound_id }` | `ack` | Base `MANAGE_SOUNDBOARD` |
| `WatchNetwork { watch }` | `network_info` | The owner; see [Domains and network](#domains-and-network) |
| `SetPublicAddress { auto_detect, override_ipv4, override_ipv6 }` | `network_info` | The owner |
| `DetectPublicAddress {}` | `network_info` | The owner |
| `UpdateNetworkSettings { main_port?, upnp_enabled?, trusted_proxies?, dns_resolvers?, acme_staging? }` (`local_listener_port` is ignored since D69) | `network_info` | The owner |
| `AddDomain { hostname, kind, public_port? }` | `network_info` | The owner; at most 20 domains |
| `UpdateDomain { domain_id, active?, primary?, public_port?, confirm }` | `network_info` | The owner |
| `DeleteDomain { domain_id }` | `network_info` | The owner |
| `CheckDomain { domain_id }` | `network_info`; the result follows as `NetworkStatus` | The owner; once per 10 s per domain |
| `FetchDomainChecks { domain_id }` | `domain_checks`, newest first, up to 10 | The owner |
| `RequestCertificate { domain_id, email?, agree_terms }` | `network_info`; progress follows as `NetworkStatus` | The owner; a verified own domain or free subdomain; `agree_terms` until an account exists; 5 failures per hour per domain (`ACME_RATE_LIMITED` with `retry_after_ms`) |
| `UploadCertificate { domain_id, chain_pem, key_pem }` | `network_info` | The owner; 64 KB each; not for tunnel or proxy domains |
| `FetchHostingSettings {}` | `hosting_settings` | The owner, or Base `MANAGE_SERVER`; see [Server settings](#server-settings) |
| `UpdateHostingSettings { changes }` | `hosting_settings` (the new state) | The owner, or Base `MANAGE_SERVER` for the settings that aren't the owner's; see [Server settings](#server-settings) |
| `SetDnsProvider { kind, token }` | `network_info` | The owner; `cloudflare`, `duckdns` or `desec`; an empty token disconnects |
| `AddFreeSubdomain { provider, name, token, email?, agree_terms }` | `network_info`; the check and certificate follow as `NetworkStatus` | The owner; `duckdns` or `desec`; `agree_terms` until an ACME account exists |
| `StartTunnel { kind, token, hostname }` | `network_info`; the tunnel's state follows as `NetworkStatus` | The owner; a named tunnel needs its token (empty keeps the saved one) and hostname |
| `StopTunnel {}` | `network_info` | The owner |
| `FetchTunnelLog {}` | `tunnel_log`, cloudflared's last 200 lines, the token hidden | The owner |
| `InstallCloudflared {}` | `network_info`; `tunnel.installing` until done | The owner; Linux |
| `CreateUpload { channel_id, filename, size_bytes, kind, width?, height?, duration_ms? }` | `upload` | See [Attachments](#attachments) |
| `CancelUpload { upload_id }` | `ack` | The uploader, until it is sent |
| `UpdateUploadSettings { blocked_extensions? }` | `upload_settings` | Base `MANAGE_SERVER`. A voice message's longest is 30 minutes everywhere; `UploadSettings.voice_message_max_seconds` says so (1800) |
| `GetStorage {}` | `storage` | The owner |
| `AddStorage { name, s3 }` | `storage` | The owner; the bucket's test must pass |
| `UpdateStorage { storage_id, name?, s3? }` | `storage` | The owner; new bucket settings must pass the test. An empty access key or secret keeps the saved one; a new access key needs its secret |
| `TestStorage { storage_id \| s3, keys_from? }` | `storage_test` | The owner; saves nothing but the storage's last error. With `s3`, `keys_from` names the bucket being edited: the keys `s3` leaves empty are its saved ones, as in `UpdateStorage` |
| `ActivateStorage { storage_id }` | `storage` | The owner; a bucket must pass the test; not while files are moving |
| `RemoveStorage { storage_id }` | `storage` | The owner; not the server's own storage, not the active one, and only once it holds no files and none wait to be deleted |
| `StartStorageMove {}` / `StopStorageMove {}` | `storage` | The owner |
| `RegisterDevice { device, one_time_keys, fallback_key }` | `device_registration` | A session after `Ready` on a server with `private_messages` enabled; once per session |
| `UploadKeys { one_time_keys, fallback_key? }` | `device_registration` | The session's registered device |
| `UnregisterDevice {}` | `ack` | The session's registered device |
| `FetchDevices { user_ids }` | `device_lists` | Any member; 1 or 2 `user_ids` (caller and peer) |
| `ClaimKeys { devices }` | `claimed_keys` | Any member; up to 20 devices |
| `FetchPendingEvents { after_id?, limit? }` | `pending_events` | The session's registered device; `limit` 1–100 (0 means 100) |
| `AckPendingEvents { ids }` | `ack` | The session's registered device; up to 500 ids |
| `SendPrivateMessage { recipient_id, send_id, ciphertexts, slip? }` | `private_message_sent` | A member with a registered device; recipient must be a member; up to 20 ciphertexts, up to 32,768 bytes each; sender's rate limit |
| `StartPrivateTyping { recipient_id, slip? }` | `ack` | A member; recipient must be a member |
| `UpdatePrivacy { allow_friend_requests, allow_message_requests, blocked_user_ids, friend_user_ids }` | `ack` | Any member; up to 10,000 blocked IDs and 10,000 friend IDs; friends are kept only while the server's `friends_only` is on, and clients send them only then |
| `SendFriendRequest { user_id, slip }` | `friend_request_created` | A member with a registered device; target must be a member and not caller; caller's slip required; 10 per minute |
| `AnswerFriendRequest { request_id, accept, slip? }` | `ack` | The target of the pending request; slip required on accept |
| `CancelFriendRequest { request_id }` | `ack` | The creator of the pending request |
| `RemoveFriend { user_id }` | `ack` | Any member |
| `UpdatePrivateSettings { enabled?, friends_only? }` | `private_settings` | Manage server; `enabled: true` is refused with `INVALID_ARGUMENT` when the server's environment turns private messages off (`OPENCORD_PRIVATE_ENABLED=false`) |
| `FetchPlugins {}` | `plugins` | Base `MANAGE_PLUGINS` |
| `FetchPluginReviews {}` | `plugin_reviews` | Base `MANAGE_PLUGINS` |
| `ConfirmPluginReview { review_id, granted, config, accept_license }` | `plugin` | Base `MANAGE_PLUGINS` |
| `DiscardPluginReview { review_id }` | `ack` | Base `MANAGE_PLUGINS` |
| `SetPluginPermissions { plugin_id, granted }` | `plugin` | Base `MANAGE_PLUGINS` |
| `SetPluginConfig { plugin_id, config }` | `plugin` | Base `MANAGE_PLUGINS` |
| `SetPluginRunning { plugin_id, running }` | `plugin` | Base `MANAGE_PLUGINS` |
| `RestartPlugin { plugin_id }` | `plugin` | Base `MANAGE_PLUGINS` |
| `UninstallPlugin { plugin_id, delete_data }` | `ack` | Base `MANAGE_PLUGINS` |
| `FetchPluginLog { plugin_id, before?, limit }` | `plugin_log` | Base `MANAGE_PLUGINS` |
| `WatchPluginLog { plugin_id, watch }` | `ack` | Base `MANAGE_PLUGINS` |
| `CreatePluginDevToken { plugin_id, days }` | `created_plugin_dev_token` | Base `MANAGE_PLUGINS` |
| `RevokePluginDevToken { token_id }` | `ack` | Base `MANAGE_PLUGINS` |
| `FetchPluginDevTokens {}` | `plugin_dev_tokens` | Base `MANAGE_PLUGINS` |
| `OpenView { place, platform }` | `view_opened` | `VIEW_CHANNEL` in an available plugin channel or member in activity's call; session lists `"plugin_channels"` or `"activities"`; at most 4 open views per session |
| `CloseView { view_id }` | `ack` | One's own open view |
| `SendViewEvent { view_id, name, data_json }` | `ack` | One's own open view; 30/s and 128 KiB/s per view; data <= 64 KiB |
| `ReportViewError { view_id, text }` | `ack` | One's own open view; 1 per view per 10 s; at most 2,000 characters |
| `StartActivity { channel_id, plugin_id, activity_key }` | `activity_session` | In voice channel and holds `START_ACTIVITIES`; session lists `"activities"`. At most 4 in a call |
| `EndActivity { session_id }` | `ack` | The starter, `MANAGE_CHANNELS` in session's channel, or the only member with it open |
| `ExecuteCommand { channel_id, name, options, nonce, source }` | `command_result` | `SEND_MESSAGES` in channel and command permissions |
| `AutocompleteCommand { channel_id, name, option, value }` | `command_choices` | `SEND_MESSAGES` in channel; 5 per second |
| `FetchCommandSettings {}` | `command_settings` | Base `MANAGE_SERVER` |
| `UpdateCommandSettings { command_name, enabled?, channel_ids? }` | `command_settings` | Base `MANAGE_SERVER` |

Details:
- **Messages:** the content is trimmed and must be 1–4 000 characters. Only text channels accept messages.
- **Mentions and channel links** are written inside the content as `<@user_id>` and `<#channel_id>`. The server stores the content as plain text; clients render these tokens as names.
- **Message nonce:** echoed on the `message` response and on the `MessageCreate` event, so the sender can match its pending message whichever arrives first.
- **Partial updates:** absent optional fields are left unchanged. An empty topic clears it. `parent_id: 0` moves a channel out of its category.
- **Channel names:** text channel names are normalized to lowercase-kebab (`My Chat!` becomes `my-chat`).
- **Categories:** a channel's parent must be a category, and categories cannot have parents. Deleting a category moves its children to the top level.
- **New roles** are placed directly above @everyone.
- **`ReorderRoles`** rearranges the listed roles among the positions they already hold, so it can never move a role above the caller.
- **Kicks and bans** end all of the target's sessions; those sessions cannot be resumed.
- **Cleanup:** deleting a role removes it from every member and deletes its channel overwrites. Kicking or banning a member deletes their member overwrites.
- **Deleted messages** disappear from history. They are kept in the database, marked as deleted.
- **Rate limits** are per user: 50 requests per 10 s, plus 5 messages per 5 s per channel, 10 `UpdateVoiceState` or `RefreshVoiceServer` per 10 s, 20 `CreateUpload` per minute, 10 `SendFriendRequest` per minute, and 5 `SendPrivateMessage` per 5 s per recipient. Over the limit, the response is `RATE_LIMITED` with `retry_after_ms`.

## Events

Every event goes to every session of the server, with these exceptions:

| Event | Audience |
|---|---|
| `MessageCreate`, `MessageUpdate`, `MessageDelete`, `TypingStart`, `ChannelUpdate` | Sessions that can view the channel |
| `ChannelCreate` | Sessions that can view the new channel, and sessions for whom a permission change made a channel visible |
| `ChannelDelete` | Sessions that could view the deleted channel, and sessions for whom a permission change hid a channel |
| `VoiceStateUpdate` | Sessions that can view the channel joined or left (both, for a move), and the user's own sessions |
| `VoiceServerUpdate` | The one session that joined or was moved |
| `StreamCreate`, `StreamUpdate`, `StreamDelete` | Sessions that can view the stream's channel |
| `StreamViewersUpdate` | The streamer's sessions |
| `VoiceChannelEffect` | Sessions whose user is connected to that voice channel, the player included |
| `NetworkStatus` | The owner's sessions that sent `WatchNetwork { watch: true }`, until they stop or end |
| `ServerAddressesUpdate` | Everyone, when the active domains, the primary or the public address change |
| `ServerNotice` | Whom it concerns: the owner for the network, domains, certificates and voice nodes |
| `UploadReady`, `UploadFailed` | The uploader's sessions |
| `StorageUpdate` | The owner's sessions |
| `PendingEvent` | The session(s) holding that registered device |
| `PrivateTypingStart` | The recipient's active sessions; never stored |
| `PrivateSettingsUpdate` | Every session |
| `PluginUpdate`, `PluginRemove`, `PluginReviewUpdate`, `PluginReviewRemove` | Sessions holding `MANAGE_PLUGINS` |
| `PluginLogAppend` | Sessions watching that plugin's log (`WatchPluginLog`) |
| `PluginUsersUpdate` | Every session |
| `ViewMessage` | The one session whose view is open |
| `ViewClosed` | The one session whose view was closed |
| `ViewScriptsUpdate` | Sessions with an open view of that plugin |
| `PluginChannelTypesUpdate` | Every session supporting `"plugin_channels"` |
| `PluginActivitiesUpdate` | Every session supporting `"activities"` |
| `ActivitySessionCreate` | Sessions supporting `"activities"` that can see the session's channel |
| `ActivitySessionUpdate` | Sessions supporting `"activities"` that can see the session's channel |
| `ActivitySessionDelete` | Sessions supporting `"activities"` that can see the session's channel |
| `CommandsUpdate` | Every session |

Other events:
- `RoleCreate`, `RoleUpdate`, `RoleDelete`, `ServerUpdate` and `PresenceUpdate` behave as their names say.
- `MemberJoin` and `MemberLeave` are sent when a member joins or leaves. `MemberLeave` also covers kicks and bans.
- `MemberUpdate` is sent when a member's roles, nickname or display name change.
- Reordering sends one `ChannelUpdate` or `RoleUpdate` per moved item.
- `SoundboardSoundCreate`, `SoundboardSoundUpdate` and `SoundboardSoundDelete` go to every session: everyone sees the soundboard.
- `UploadSettingsUpdate` goes to every session when the blocked extensions or the voice message length change.
- `PrivateSettingsUpdate` goes to every session when the owner turns private messages, or friends-only, on or off. `Ready.private_settings` carries the same on connect.

When roles, member roles or overwrites change, the server recomputes visibility for every session and sends `ChannelCreate` or `ChannelDelete` accordingly. Clients recompute their own permissions from the roles, member and overwrite events with the shared resolver.

## Errors

| Code | Meaning |
|---|---|
| `UNAUTHORIZED` | The handshake failed: bad signature, stale timestamp, banned, or not a member |
| `FORBIDDEN` | Missing permission or outranked |
| `NOT_FOUND` | The channel, message, role, member or invite does not exist or is not visible |
| `INVALID_ARGUMENT` | Malformed or out-of-range input |
| `RATE_LIMITED` | Too many requests; see `retry_after_ms` |
| `INVALID_SESSION` | A resume failed; send `Identify` |
| `CONFLICT` | The request conflicts with the current state (for example, a limit was reached) |
| `INTERNAL` | A server bug or storage failure |
| `VOICE_CHANNEL_FULL` | The voice channel is at its user limit, or at the server's per-channel cap |
| `VOICE_NOT_CONNECTED` | The target (or the caller) is not in a voice channel |
| `QUALITY_LIMIT` | A stream or track asks for more than the server allows |
| `CAMERA_LIMIT` | The channel's camera limit has been reached |
| `STREAM_VIEWER_LIMIT` | The stream already has as many viewers as the server allows |
| `SOUND_COOLDOWN` | Wait before playing another sound, or too many are playing |
| `SOUND_TOO_LONG`, `SOUND_INVALID` | An uploaded sound is over 5 seconds, or not a valid Ogg Opus file |
| `SOUNDBOARD_FULL` | The server holds as many sounds as it allows |
| `FILE_TOO_LARGE` | The file is over the sender's upload limit |
| `FILE_TYPE_BLOCKED` | The file's extension is blocked on this server |
| `UPLOAD_OFFSET_MISMATCH` | A piece doesn't start where the upload stands |
| `STORAGE_UNAVAILABLE` | The bucket failed its test or can't be reached |
| `STORAGE_FULL` | No room to receive the upload, or the storage is full |
| `VOICE_MESSAGE_INVALID`, `VOICE_MESSAGE_TOO_LONG` | A voice message isn't Ogg Opus, or is over the server's length |
| `FRIEND_REQUESTS_CLOSED` | The target user is not accepting friend requests |
| `MESSAGE_REQUESTS_CLOSED` | The recipient only accepts messages from friends, and no friendship or valid slip exists |
| `UNDELIVERABLE` | The recipient has blocked the caller, or has no registered devices |
| `DEVICE_LIST_CHANGED` | The recipient's or caller's device set changed since the message was encrypted |
| `PRIVATE_MESSAGES_UNAVAILABLE` | Private messages are disabled on this server, or the device is not registered |
| `FRIENDS_ONLY` | The server relays private messages only between friends, and the two don't both list each other |
| `COMMAND_UNKNOWN` | The requested chat command does not exist |
| `COMMAND_DISABLED` | The command is disabled on this server |
| `COMMAND_NOT_ALLOWED_HERE` | The command cannot be used in this channel |
| `COMMAND_INVALID_OPTIONS` | Command options failed validation |
| `PLUGIN_PACKAGE_INVALID` | The plugin package or manifest is corrupt, incomplete or exceeds limits |
| `PLUGIN_SIGNATURE_INVALID` | Plugin signature verification failed |
| `PLUGIN_NOT_SAME_AUTHOR` | An update's key does not match the installed version's key without valid key rotation |
| `PLUGIN_LIMIT` | The server has reached its limit of installed plugins |
| `PLUGIN_UNAVAILABLE` | Plugins are turned off on this server |
| `PERMISSION_DENIED` | Missing required server or plugin permission |

## Close codes

| Code | Meaning | Resumable |
|---|---|---|
| 1001 | Server shutting down | Yes |
| 4000 | Unknown error | Yes |
| 4001 | Invalid frame (not binary, undecodable, or too large) | Yes |
| 4002 | Request sent before the handshake finished | No |
| 4003 | Authentication failed | No |
| 4004 | Handshake timeout | No |
| 4005 | Heartbeat timeout | Yes |
| 4008 | Identify rate limit | No |
| 4009 | Session resumed elsewhere | No |
| 4010 | Kicked | No |
| 4011 | Banned | No |
| 4012 | Too slow to receive events | Yes |

## Permissions

The bits are listed below.

| Bit | Name | Bit | Name |
|---|---|---|---|
| 0 | `VIEW_CHANNEL` | 16 | `CONNECT` |
| 1 | `SEND_MESSAGES` | 17 | `SPEAK` |
| 2 | `READ_HISTORY` | 18 | `VIDEO` (camera) |
| 3 | `MANAGE_MESSAGES` | 19 | `SCREENSHARE` |
| 4 | `MANAGE_CHANNELS` | 20 | `MUTE_MEMBERS` |
| 5 | `MANAGE_ROLES` | 21 | `DEAFEN_MEMBERS` |
| 6 | `KICK_MEMBERS` | 22 | `MOVE_MEMBERS` (also joins full channels) |
| 7 | `BAN_MEMBERS` | 23 | `PRIORITY_SPEAKER` |
| 8 | `CREATE_INVITE` | 24 | `USE_VOICE_ACTIVITY` (without it, push-to-talk is forced; only clients can enforce it) |
| 9 | `MANAGE_SERVER` | 25 | `USE_SOUNDBOARD` |
| 10 | `ATTACH_FILES` | 26 | `USE_EXTERNAL_SOUNDS` |
| 11 | `MENTION_EVERYONE` | 27 | `MANAGE_SOUNDBOARD` |
| 12 | `CHANGE_NICKNAME` | 28 | `MUSIC_ADD` |
| 13 | `MANAGE_NICKNAMES` | 29 | `MUSIC_CONTROL` |
| 14 | `SEND_VOICE_MESSAGES` | 30 | `MUSIC_MANAGE_QUEUE` |
| 15 | `MANAGE_PLUGINS` | 31 | `MUSIC_MANAGE` |
| | | 32 | `MUSIC_ALL_LOCAL_SONGS` (search every uploaded song, not only one's own) |
| | | 33 | `START_ACTIVITIES` (start an activity in a call one is in; on for @everyone) |
| | | 63 | `ADMINISTRATOR` |

Resolution:
1. The owner has every permission.
2. `base = @everyone | every role the member has`.
3. If `base` contains `ADMINISTRATOR`, the member has every permission.
4. Channel overwrites are applied in order, each as `(perms & !deny) | allow`:
   1. the @everyone overwrite;
   2. the overwrites for the member's roles, with their allows and denies combined first;
   3. the member's own overwrite.
5. Without `VIEW_CHANNEL`, the member has no permissions in the channel.

Hierarchy:
- @everyone has position 0 and cannot be deleted. A member's rank is their highest role's position (0 if they have no roles).
- Members can only manage roles below their rank, and only kick, ban or rename members of lower rank. The owner outranks everyone; nobody outranks the owner.
- Nobody can grant or deny a permission they do not have, unless they are an administrator or the owner.

A new server's @everyone has `VIEW_CHANNEL | SEND_MESSAGES | READ_HISTORY | CREATE_INVITE | ATTACH_FILES | SEND_VOICE_MESSAGES | CHANGE_NICKNAME | CONNECT | SPEAK | VIDEO | SCREENSHARE | USE_VOICE_ACTIVITY | USE_SOUNDBOARD | USE_EXTERNAL_SOUNDS | MUSIC_ADD | MUSIC_CONTROL | START_ACTIVITIES`. Servers created before voice existed get `USE_VOICE_ACTIVITY`, `USE_SOUNDBOARD` and `USE_EXTERNAL_SOUNDS` added to @everyone when they upgrade, servers from before activities get `START_ACTIVITIES`, and servers from before attachments get `ATTACH_FILES`, `SEND_VOICE_MESSAGES` and a 50 MB upload limit. The server starts with a `#general` text channel and a `General` voice channel.

## Limits

| Item | Limit |
|---|---|
| Message | 1–4 000 characters, trimmed |
| Display name, nickname | 1–32 characters, no control characters |
| Channel name, role name, server name | 1–100 characters |
| Topic | Up to 1 024 characters |
| Server description | Up to 1 000 characters |
| Kick and ban reason | Up to 512 characters |
| Roles per server, including @everyone | 250 |
| Channels per server | 500 |
| `FetchMessages` limit | 1–100; 0 means 50, larger values are capped |
| Files per message | 10; a voice message is sent alone, without text |
| Uploads not yet sent, per user | 10 |
| File name | 200 characters after cleaning |
| Blocked extensions | 100 entries of 1–20 characters |

## Attachments

Files and voice messages travel over HTTPS beside the gateway, in pieces, then go out with a message. Which storage holds them, and how they're encrypted, is in [attachments.md](attachments.md).

1. **`CreateUpload`** names the channel, the file's name and size, and its kind: `FILE`, `VOICE_MESSAGE` (an Ogg Opus file, sent as `voice-message.ogg`), or `MUSIC` (a song for the music player; see [Uploaded songs](#uploaded-songs)). The server decides `IMAGE`, `VIDEO` and `AUDIO` itself, from the file's first bytes, and for an MP4 from its track list: sound without a picture is `AUDIO` whatever the brand. The sender's app may add what its own probe found, used only for layout: `width`, `height` and `duration_ms` for a video, `duration_ms` for a sound. It is checked in this order:
   - the kind (`INVALID_ARGUMENT`);
   - `VIEW_CHANNEL` and `SEND_MESSAGES` in a channel that takes messages, then `ATTACH_FILES` for a file or `SEND_VOICE_MESSAGES` for a voice message (`FORBIDDEN`);
   - the name is cleaned: only what follows the last `/` or `\` is kept, control characters go, leading spaces and trailing dots and spaces are trimmed, Windows device names (`con`, `nul`, `com1`…) get a leading `_`, an empty name becomes `file`, and a name over 200 characters is cut before its extension. Then a file whose name ends with a blocked extension is refused (`FILE_TYPE_BLOCKED`);
   - the size: a file within the sender's upload limit (`FILE_TOO_LARGE`), a voice message within `1800 × 8 000 + 65 536` bytes (30 minutes) (`VOICE_MESSAGE_TOO_LONG`); only a file may be empty;
   - 20 a minute (`RATE_LIMITED`), and fewer than 10 of the sender's uploads not yet sent (`CONFLICT`);
   - room in the server's upload folder for the file plus 512 MiB (`STORAGE_FULL`).

   The answer is `Upload { upload_id, piece_bytes }`.
2. **Pieces** go to `PUT /media/uploads/{id}` with `Upload-Offset: <bytes received so far>`, each exactly `piece_bytes` (8 MiB) long except the last. `GET /media/uploads/{id}` says how far an upload got, to continue after a dropped connection.
3. **`POST /media/uploads/{id}/finish`** once every byte is in. Its body is empty, or, for a video, the sender's poster: a JPEG of at most 2 MiB, made from the first frame. The answer is 202 while the server processes the file; an upload already past that answers 200 with its state.
4. **Processing** checks the file and stores it: pictures get their size and a thumbnail, voice messages their length and a 128-value waveform. `UploadReady { attachment }` or `UploadFailed { upload_id, error }` goes to the uploader's sessions.
5. **`SendMessage`** with up to 10 `attachment_ids` (content may then be empty) sends them: each must be the sender's, ready, and for that channel (`NOT_FOUND`), and the sender needs `ATTACH_FILES`, or `SEND_VOICE_MESSAGES` for a voice message, which goes alone. Messages carry their `attachments`.

An upload not sent within a day of its last piece or of being ready is deleted, as is a failed one after an hour. `CancelUpload` deletes one sooner. Deleting a message deletes its files.

### Upload limits

A member's upload limit is the largest of @everyone's `max_upload_bytes` and their roles', never above the server's `max_file_bytes` (the setting `uploads.max_file_mb`); the owner's is `max_file_bytes`. In `CreateRole` and `UpdateRole`, `max_upload_bytes` is 1 MiB to `max_file_bytes`, or 0 to clear it (not for @everyone, which always has one). Nobody but the owner can set a limit above their own (`FORBIDDEN`). `Ready` carries `upload_settings`: the blocked extensions, the voice message length, `max_file_bytes`, `max_attachments` and `piece_bytes`.

### File endpoints

These are [media endpoints](#media-endpoints): they need the media token, and answer 401 without a valid one and 403 to someone no longer a member. Answers other than file bytes are an encoded `Response` (`application/x-protobuf`): `upload_status`, or `error`.

| Request | Answers |
|---|---|
| `PUT /media/uploads/{id}` | 200 with the new `UploadStatus`. 409 with the current one when the upload isn't receiving pieces any more or `Upload-Offset` isn't where it stands. 400 for a missing or bad `Upload-Offset`, a piece of the wrong length, or a piece over 8 MiB. 404 for someone else's upload |
| `GET /media/uploads/{id}` | 200 with the `UploadStatus`; 404 for someone else's |
| `POST /media/uploads/{id}/finish` | 202 while processing, 200 when already past that; 400 when bytes are missing or the poster is over 2 MiB; 404 for someone else's |
| `GET /media/attachments/{id}` | The file, as `Content-Disposition: attachment` with its name percent-encoded (RFC 8187), `Cache-Control: private, no-store` and `X-Content-Type-Options: nosniff`. `Range: bytes=` gives 206 with `Content-Range`, or 416 with `Content-Range: bytes */<size>`. 404 unless the file was sent in a message that still exists; 403 without `VIEW_CHANNEL` and `READ_HISTORY` there; 502 when its storage can't be read. With `opencord-plugin: <plugin id>` (set by the app for a plugin's page), also 404 unless that plugin holds `read_messages` and may read that channel |
| `GET /media/attachments/{id}/thumbnail` | The thumbnail, JPEG (PNG when it has transparency), at most 800 pixels a side, under the same rules; 404 when it has none |

Error codes map to statuses: `FILE_TOO_LARGE` 413, `FILE_TYPE_BLOCKED` 415, `UPLOAD_OFFSET_MISMATCH` and `CONFLICT` 409, `STORAGE_UNAVAILABLE` 503, `STORAGE_FULL` 507, `RATE_LIMITED` 429, invalid input and voice message errors 400.

### Storage

Storage is the owner's alone: every storage request answers `FORBIDDEN` to anyone else. `Storage` lists the backends (the server's own, kind `LOCAL`, and S3 buckets), each with its file count and bytes, a running or last move, and the free space where uploads arrive. A bucket's `S3Config` comes back with the access key masked to its last 4 characters and no secret; an `UpdateStorage` with an empty secret keeps the saved one. `TestStorage` writes, reads, uploads in parts and deletes test files, and answers each step. `StorageUpdate` reaches the owner's sessions when anything there changes, and every 2 seconds while files move.

## Voice

Voice follows Discord's design (Phase 2 plan §3). Joining is a request on this gateway; audio and video go to a **voice node** with its own gateway (`proto/opencord/v1/voice.proto`, package `opencord.voice.v1`) and media over ICE + DTLS-SRTP on one UDP port (7711 by default). The voice node runs inside the server (the embedded node, at `/voice`), or on other machines as `opencord-voice-node` (external nodes, see [Voice nodes](#voice-nodes)).

### Voice states

- A voice state says who is in which voice channel, with their self mute, deafen, camera and stream flags, their server mute and deafen, and `suppress` (no `SPEAK` in the channel, or in the AFK channel). States live in server memory only.
- A user has at most one voice state per server, held by one gateway session. Joining from another session takes it over; the old session sees the new `session_id`.
- `UpdateVoiceState` with a `channel_id` joins, moves within the server, or changes the self flags. Without one, it leaves, from whichever session holds the state.
- A client whose voice connection failed for good (a refused or expired token, a resume that did not work) sends `RefreshVoiceServer` for a fresh `VoiceServerUpdate`; changing only the self flags never sends one.
- Joining needs `CONNECT` in a voice channel the user can view, and room: the channel's user limit (skipped with `MOVE_MEMBERS`) and the server's per-channel cap, the setting `voice.max_participants_per_channel` (never skipped). A camera needs `VIDEO`, cameras allowed on the server, and room under the per-channel camera limit; a stream needs `SCREENSHARE`.
- Losing `VIEW_CHANNEL` ends a voice state; losing `CONNECT` does not. Server mute and deafen are remembered per user while the server runs, across leaving and rejoining.
- **Grace period:** a voice state outlives its session's dropped connection by 30 seconds (checked every 5), so a resume keeps the call. A session that ends or expires ends its voice state.
- A voice channel that becomes visible to someone (`ChannelCreate`) is followed by a `VoiceStateUpdate` for each person in it.

### Joining a voice node

After a join or a move, the session gets `VoiceServerUpdate { channel_id, endpoint, certificate_fingerprint, token }`:

- `endpoint` is the voice gateway's `wss://host:port` URL (the path defaults to `/voice`); empty means the server's own voice node, on the same host and port as this gateway, at `/voice`.
- `certificate_fingerprint` is the voice node's certificate, to pin for that connection. It arrives over the already pinned gateway.
- `token` is single use and valid for 60 seconds: the encoded `VoiceTokenClaims` (`proto/opencord/v1/internal.proto`) followed by the server's Ed25519 signature over `"opencord-voice-token-v1" || claims`. It names the user, channel and session, the resolved channel permissions, the channel's limits and the flags. Voice nodes hold the public key and check tokens without a database. Clients treat it as opaque bytes.

The server makes the signing key (`voice-signing.key`) in its data folder on first start.

Everyone in a channel is on the same node. A channel's first participant picks the node with the fewest people (then the fewest channels; ties go to the embedded node), and the channel keeps it until it is empty. When no node is available, joining fails with `CONFLICT`. When a channel's node goes away, everyone in it gets a new `VoiceServerUpdate` for another node; while there is none, they keep their voice state and get one as soon as a node registers. A move also sends a new `VoiceServerUpdate`: the old voice connection is closed and the client connects again.

### Voice gateway

Every WebSocket binary frame carries one `Envelope { seq, payload }`.

1. The node sends `Hello { heartbeat_interval_ms }` (5 000).
2. The client sends `Identify { token, user_id, session_id, channel_id }` within 10 seconds, with the token and ids from `VoiceServerUpdate`, or `Resume` (below).
3. The node answers `Ready { voice_session_id, resume_token, audio_ssrc, ice_ufrag, ice_pwd, candidates, dtls_fingerprint, codecs, limits, participants }`. `participants` lists everyone already in the channel with their audio SSRC. A candidate with an empty `ip` means the host the client reached the voice gateway with.
4. The client sends `TransportInfo { ice_ufrag, ice_pwd, dtls_fingerprint }`, its half of ICE and DTLS, and connects media to the candidate.

After that the client sends `Heartbeat { nonce }` every interval and gets `HeartbeatAck { nonce }`; two intervals without one close the connection (4005). `Speaking { flags }` (microphone 1, soundshare 2, priority 4) is relayed to everyone else in the channel with the speaker's `user_id`; the priority flag is dropped without `PRIORITY_SPEAKER`. `ClientConnect { user_id, audio_ssrc }` and `ClientDisconnect { user_id }` say who joined and left.

**Media** uses str0m's RTP mode without SDP. The node is ICE-lite and the DTLS server; the client controls ICE and is the DTLS client. RTP timestamps follow the sender's capture clock, so pauses show, and a talk spurt's first packet carries the marker bit. After a network change the client sends from a new socket; when a connectivity check nominating the new address arrives signed with the client's ICE password, the node sends there from then on. Audio is Opus, payload type 111, at 48 kHz, with the RFC 6464 audio level header extension. A client sends on media id `a`, and receives each other person on media id `u` followed by their audio SSRC as eight hex digits. The node forwards packets without decoding them: nothing from the server-muted, suppressed or self-muted, nothing to the deafened, and in channels of more than 50 people only the 10 loudest.

**Music** (Phase 3). A channel playing music has a stream of its own, not a participant: `MusicStream { channel_id, ssrc, active }` says it started or ended, and `Ready.music` carries it for whoever joins while it plays. It arrives on media id `u` followed by its SSRC, like a person's audio, as stereo Opus. `MediaSinkWants.music_muted` stops it being sent to this client; the deafened get none either. `docs/music.md` explains where it comes from.

**Resume.** Messages with a `seq` (`ClientConnect`, `ClientDisconnect`, `Speaking`, `MusicStream`) are kept. A client whose connection dropped connects again within 30 seconds and sends `Resume { voice_session_id, resume_token, last_seq }` instead of `Identify`; the node replays what it missed and media goes on meanwhile. After 30 seconds the voice session ends, and the main server ends the voice state.

The node allows 50 messages per 10 seconds per connection. Close codes:

| Code | Meaning | Resumable |
|---|---|---|
| 4001 | Invalid frame or message | Yes |
| 4003 | Authentication failed (bad, used or expired token) | No |
| 4004 | Handshake timeout | No |
| 4005 | Heartbeat timeout | Yes |
| 4006 | Voice session unknown or expired | No |
| 4008 | Rate limited | Yes |
| 4009 | The same user connected again | No |
| 4014 | Disconnected by the main server (left, moved or kicked from voice) | No |
| 4015 | The node is shutting down, or lost the main server; wait for a new `VoiceServerUpdate` | No |

### Settings

`VoiceSettings` (in `Ready` and `VoiceSettingsUpdate`, changed with `UpdateVoiceSettings`):

| Setting | Default | Range |
|---|---|---|
| `screen_share_max_resolution` | 720p | 480p, 720p, 1080p, 1440p, Source |
| `screen_share_max_fps` | 30 | 15, 30, 60 |
| `max_stream_viewers` | 50 | 1–200 |
| `camera_allowed` | on | |
| `max_camera_participants` | 25 | 1–50 |
| `max_voice_bitrate` | 96 000 | 32 000–256 000 bits per second |
| `afk_channel_id` | none | a voice channel; 0 clears it |
| `afk_timeout_s` | 300 | 60, 300, 900, 1 800, 3 600 |
| `soundboard_enabled`, `allow_default_sounds`, `allow_external_sounds` | on | |
| `sound_cooldown_s` | 3 | 0–30 |
| `max_sounds` | 48 | 0–200 |

Deleting the AFK channel clears the setting. Voice channels carry `bitrate` (default 64 000, from 8 000 to `max_voice_bitrate`), `user_limit` (0 is none, at most 99) and `text_in_voice` (default on), changed with `UpdateChannel` on voice channels only.

### Ready

`Ready` also carries `voice_enabled` (whether the server has voice at all), the voice states of every voice channel the user can view, active streams, the soundboard sounds (metadata), the voice settings and a `media_token`.

### Media endpoints

Requests need `Authorization: Bearer <media_token>`: the encoded `MediaTokenClaims` plus the signature over `"opencord-media-token-v1" || claims`, base64url without padding, valid for 24 hours. `RefreshMediaToken` gives a new one. Without a valid token the answer is 401; for someone no longer a member, 403.

- `GET /media/sounds/{sha256}` returns a sound's Ogg Opus file (`data/sounds/<sha256>.opus`, lowercase hex), cacheable forever: files are named by their hash and never change. 400 for a malformed hash, 404 for an unknown sound.
- `POST /media/sounds?name=…&emoji=…&volume=…`, with the Ogg Opus file as the body, adds a sound to this server's soundboard. It needs base `MANAGE_SOUNDBOARD` and room under `max_sounds`; the answer is 201 with the sound.
- `POST /media/external-sounds`, with the file as the body, keeps another server's sound here so this server's listeners can fetch it. It needs `allow_external_sounds`; 10 per minute per user; the answer is 200 with an ack.

- `GET /media/music/artwork/{artwork_id}?size=128|512` returns a track's artwork as JPEG (Phase 3 plan §15.4), cacheable for 7 days. `artwork_id` comes from a `MusicTrack` or `MusicNowPlaying`; it stands for an address Lavalink gave in a result, which the server fetches (https, public hosts, at most 5 MB in 5 s), resizes and encodes again without metadata. 404 for an id the server didn't hand out or another size; 502 when the picture can't be fetched (clients show their placeholder).

- **Profile pictures and the server icon.** `POST /media/avatar` with a picture as the body (PNG, JPEG, GIF or WebP, at most 8 MiB) sets the member's own picture and answers their `User`; `DELETE /media/avatar` removes it. `POST /media/server-icon` and `DELETE /media/server-icon` do the same for the server's icon, need base `MANAGE_SERVER`, and answer the `ServerInfo`. Each is stored as a 256-pixel square PNG (`opencord_common::avatar`: the middle square, decoded within limits), named by its SHA-256 in `data/avatars/<hash>.png`; one that arrives as such a PNG is kept as it is, so an app that makes it first knows its hash. Changes reach everyone as `MemberUpdate` (`User.avatar_hash`) or `ServerUpdate` (`ServerInfo.icon_hash`), empty for none. `GET /media/avatars/{hash}` returns either, cacheable forever; 400 for a malformed hash, 404 for an unknown one. A picture that isn't one answers 400 `INVALID_ARGUMENT`. The app keeps its own picture beside its identity and sends it to every server, as the display name is: a server whose `Ready` shows another `avatar_hash` gets it again.

Both uploads answer with a protobuf `Response` (`application/x-protobuf`), the same envelope as gateway requests: the result, or an `error` with its code and a matching status (400 `SOUND_TOO_LONG`, `SOUND_INVALID` or `INVALID_ARGUMENT`; 403 `FORBIDDEN`; 409 `SOUNDBOARD_FULL`; 429 `RATE_LIMITED`). The body is read up to 256 KB and no further, then parsed: the server trusts nothing the client says about the file.

`GET /info` adds `voice_enabled` and `voice_udp_port` (the embedded node's media port; null without one).

### Soundboard

Sounds play on each listener's device; the server only checks and announces them (Phase 2 plan §11).

- **Files** are Ogg Opus, 48 kHz, one or two channels, at most 256 KB and 5 seconds (20 ms of tolerance). The server reads the whole file: every page checksum, one logical stream, the `OpusHead` header, and the length of every packet. A file whose header claims less time than its packets play is too long.
- **Sound references:** `server:<sha256>` (this server's sound), `external:<sha256>` (another server's, uploaded here first) and `default:<id>` (the sounds every client has: `chime`, `tada`, `air-horn`, `rimshot`, `applause`, `sad-trombone`, `boing`, `crickets`).
- **Names** are 2–32 characters. An **emoji** is one emoji sequence of at most 8 Unicode scalar values. **Volume** is 0–100 %.
- **`PlaySoundboardSound`** is checked in this order: the soundboard is enabled; the caller has a voice state in that channel (`VOICE_NOT_CONNECTED`); they are not deafened, server-muted or suppressed (`FORBIDDEN`; self-muted people may play); `USE_SOUNDBOARD` in the channel; the sound exists (`NOT_FOUND`). An external sound also needs `allow_external_sounds` and `USE_EXTERNAL_SOUNDS` in the channel, and a default sound needs `allow_default_sounds`. Then a per-user cooldown (`sound_cooldown_s`) and at most three sounds playing at once in a channel; both answer `SOUND_COOLDOWN` with `retry_after_ms`. An external sound the server does not have answers `NOT_FOUND`: the client uploads it to `/media/external-sounds` and asks again. Its `name`, `emoji` and `volume` come with the request, since this server cannot know them; they are checked like this server's own and ignored for other sounds.
- **`VoiceChannelEffect`** carries the sound reference, its name, emoji and volume, when it started and how long it plays (`duration_ms`).
- **External sounds** are kept by hash, at most 50 MB, the least recently played going first. A file this server's own sounds use is never removed.

### Voice nodes

A server with `[[voice.external_nodes]]` in `opencord.toml` serves a control channel at `/internal/voice` on its own port; nodes connect to it (`proto/opencord/v1/internal.proto`, package `opencord.internal.v1`, one `ControlEnvelope` per binary frame).

1. The server sends `Challenge { nonce }`, 32 random bytes.
2. Within 10 seconds the node sends `Register { proof, endpoint, certificate_fingerprint, public_address, udp_port }`. `proof` is HMAC-SHA256 of the nonce, keyed with the shared secret from the node's `secret_file` (surrounding whitespace removed, at least 16 bytes). `endpoint` must match a configured node exactly.
3. The server answers `Registered { node_id, voice_signing_public_key, settings }`, or `Error` and close 4003.

Then the server sends `ParticipantUpdate` (flags, moderation and permissions), `DisconnectParticipant` and `ChannelUpdate` (limits) for the node's channels. The node sends `LoadReport` every 5 seconds, with a WebSocket ping, and `ParticipantDisconnected` when someone's voice connection did not come back within the resume window; reports about channels the node does not serve are ignored. Either side treats 15 seconds without hearing from the other as a lost channel.

When the channel closes, the server moves the node's channels elsewhere (see [Joining a voice node](#joining-a-voice-node)). The node ends every call on it (4015) and accepts nobody until it has registered again. A node that registers again replaces its old registration and starts without channels.

### Domains and network

Phase 3 (`network.proto`). The owner's settings page asks for `NetworkInfo` with `WatchNetwork { watch: true }` and gets `NetworkStatus` events with the whole of it after each change, until it sends `watch: false` or the session ends. A new session starts unwatched.

- **Public address.** The server asks `[network] ip_lookup_v4` and `ip_lookup_v6` in `opencord.toml` (ipify by default; IPv6 only when the machine has a global IPv6 address) at start-up and every 6 hours while `auto_detect` is on. An override replaces what was detected; an empty one is none. Overrides must be addresses of their family that the internet can reach (not loopback, unspecified or multicast). When the address in use changes, the owner gets a `ServerNotice` with the key `network.public_address`.
- **Ports.** Each one's state: `LISTENING`, `OFF` (its feature is off), `FREE`, `IN_USE` by another program, or `NOT_PERMITTED` (below 1024 without the capability). With UPnP on, the server maps the main port and the voice and music UDP ports on the router for an hour and renews the mappings every half hour; it removes them when UPnP is turned off and on shutdown. Each port reports `MAPPED` or `FAILED` with the router's reason.
- **Main port.** `main_port` takes effect at the next start. A port that cannot be had then falls back to `bind` under `[server]` in `opencord.toml`, so the owner is never locked out.
- **Local listener.** Plain HTTP on `127.0.0.1` only, serving the same routes as the main port, for tunnels and reverse proxies on the machine. It runs while a tunnel or reverse-proxy domain exists. Behind it, and behind any address in `trusted_proxies`, the client's address is the last `X-Forwarded-For` entry that is not itself a trusted proxy.
- **Domains.** Names are trimmed, lowercased and turned into punycode; IP addresses, single labels and local names (`localhost`, `.local`, `.lan`, ...) are refused (`DOMAIN_INVALID`); a name added twice is `DOMAIN_EXISTS`, a 21st `DOMAIN_LIMIT`. Own domains and free subdomains are checked with DNS: the zone's name servers, found through `dns_resolvers`, are asked directly without recursion, CNAMEs followed (8 at most); one public resolver is asked too, and a different answer is noted as a stale cache. Tunnel and reverse-proxy domains are checked over HTTPS: `https://<domain>/.well-known/opencord/verify` must answer the server's own token. A domain passes when its records include the public address and nothing else. The first domain to pass becomes active and the primary. Only domains that passed once can be active (`DOMAIN_NOT_VERIFIED`); the primary moves before it is turned off or deleted (`CONFLICT`). A domain that fails after passing is marked `DNS_PROBLEM` and stays active; the owner gets a `ServerNotice` keyed `domain.<id>.dns`. Domains are checked at start-up, every 12 hours (plus up to 30 minutes), and when the public address changes; each keeps its last 10 checks.
- **Addresses.** `Ready.server_addresses` and `ServerAddressesUpdate` give the primary, every active domain (the primary first), and the public IPv4 address, each with `trusted_certificate` (checked by a certificate authority rather than the pinned fingerprint) and its `domain_id`. Clients keep them and connect to the domains first, then the address they added the server with, then the IP address. A server reached at another address is the same server when `Hello.server_id` matches.
- **Identify through a domain.** A client that verified a domain by a certificate authority signs the challenge twice: with the certificate it saw, and with `host_binding(host)` in its place (`auth.rs`), sending `host` and `host_signature`. Behind a tunnel or proxy the certificate is the proxy's, which the server never holds; it accepts the second signature for a name it answers to: its configured `public_host`, an active domain, or one turned off less than 7 days ago.
- **Certificates.** Each `Domain` carries a `CertificateStatus`: its state (`NONE`, `REQUESTING` with the `step`, `VALID`, `RENEWAL_FAILED`, `FAILED`, `PROVIDED` by a tunnel or proxy, `EXPIRED`), issuer, expiry, whether it is a test or uploaded one, the last `error` in plain words, and `retry_at_ms` while failures must wait. The server picks the challenge itself: DNS-01 through a connected provider that holds the name, else TLS-ALPN-01 when the main port is the `[acme] tls_alpn_port` (443), else HTTP-01 on `[acme] http_port` (80), opened only while Let's Encrypt checks. The certificate is served by SNI as soon as it is issued; connections by IP or other names keep the self-signed one. A domain's certificate counts as `trusted_certificate` while it is valid, not a test one, and the domain is active or was turned off less than 7 days ago. Renewal is checked hourly and runs when a third of the lifetime is left, or earlier when the CA's renewal information says so; the old certificate is served until the new one is in. The owner gets a `ServerNotice` keyed `certificate.<id>` 7 days before a Let's Encrypt certificate expires and 14 days before an uploaded one does. `NetworkInfo.acme` says whether an account exists with the CA in use (Let's Encrypt, or its staging environment with `acme_staging`), with its email and the agreement's address; `dns_providers` lists the connected providers with only the token's last four characters. Private keys, the ACME account and provider tokens are sealed with `secrets.key` in the data directory and never sent or logged.
- **Free subdomains.** `AddFreeSubdomain` takes a DuckDNS or deSEC name (`name`, or the full `name.duckdns.org` / `name.dedyn.io`); a token given with it connects the provider once the provider accepted the update with it. The server points the name at the public addresses in use, then checks it every 5 seconds for a minute and every 30 seconds after, for 10 minutes at most, until it passes; once verified, it requests the certificate by itself (DNS-01 through the provider). When the public address changes, and before each scheduled check, every free subdomain is pointed at it again.
- **Tunnels.** `NetworkInfo.tunnel` (`TunnelStatus`) gives the state (`OFF`, `STARTING`, `RUNNING` once cloudflared registered a connection, `RESTARTING` after it stopped, `FAILED` when it cannot run), the kind, the hostname and its `domain_id`, the last error, the restarts, the cloudflared version found (empty: none) and `installing`. A quick tunnel's `*.trycloudflare.com` address becomes a `TUNNEL` domain, replacing the previous quick tunnel's; a named tunnel adds its hostname as one when it is not there. Both are checked like other tunnel domains, repeatedly while Cloudflare's DNS catches up. cloudflared runs with `HOME` in the data directory and the named tunnel's token in its environment (not its arguments); it is started again after 1, 2, 4… up to 60 seconds, and the tunnel starts again with the server. The token is stored sealed with `secrets.key`.
- **Invites.** `CreateInvite.domain_id` makes the invite for that active domain; without it, for the primary when there is one. `Invite.address` is its domain. An invite whose domain is turned off or deleted stops working. `GET /invite/<code>` is a small page (no JavaScript) with the server's name, member count, an `opencord://` link for the address the page was opened on (with the fingerprint unless an authority vouches for that domain) and a download link; a dead invite answers 404.

- **Lavalink nodes.** `FetchLavalinkNodes`, `CreateLavalinkNode`, `UpdateLavalinkNode` (settings, password and `draining`, each optional), `DeleteLavalinkNode` and `TestLavalinkNode` need Manage server and answer `LavalinkNodes`: the nodes, the bridge checklist (`LavalinkBridge`), the last 50 node events and the channels playing. Passwords are never returned; at most 20 nodes. With `FetchLavalinkNodes.watch` the session gets `LavalinkNodeStatus` (a node changed, or `removed`) and `LavalinkNodeEvent` until it asks with `watch` false. `TestLavalinkNode` answers `Ack`; its three steps (`REST`, `WEBSOCKET`, `BRIDGE`, each `WAITING`, `RUNNING`, `PASSED`, `FAILED` or `SKIPPED` with a detail in plain words) arrive as `LavalinkTestProgress` to that session only, the last with `done`. When every enabled node is unavailable, members with Manage server get a `ServerNotice` keyed `music.nodes`. `MoveLavalinkPlayers { from_node_id, to_node_id? }` (Manage server) moves a node's channels now and answers `LavalinkNodes`. `LavalinkBridge` also carries the bridge's counters (`LavalinkBridgeStats`: connections, packets, decrypt failures, dropped, jitter) and `node_bridges`, the external voice nodes running a bridge.
- **Music.** Every music request names a voice channel the member can see. `MusicSubscribe { channel_id, subscribe }` answers `MusicSession` and starts (or stops) the session's events for that gateway session; members connected to the channel get them anyway. The events are a whole `MusicSnapshot` when someone joins the channel, and otherwise a `MusicUpdate` per change: `base_version` and `version`, the state, position, modes and votes in full, `now_playing` when another item plays, and for the queue and history the ids removed, then placements in order (an item before another, or at the end; new items whole, others by id). A client applies an update only to the session at `base_version`, ignores one no newer than what it holds, and otherwise asks `FetchMusicSession { channel_id }` (anyone who can see the channel; answers `MusicSession`, subscribes to nothing). The diff and apply are `opencord_proto::music_sync`. A `MusicSession` has a `version` that grows with every change, the state (`IDLE`, `LOADING`, `PLAYING`, `PAUSED`), what plays, the queue, the last 50 played, the position at a server time, repeat and shuffle, whether it waits for a node or for listeners, and `skip_votes` (members who voted to skip) with `skip_votes_needed`. `MusicSearch { channel_id, query, source }` (Add music) answers `MusicSearchResults`: up to 15 results, or a playlist's, each with an opaque `result_id` good for 15 minutes and only for the member who searched. `MusicEnqueue { channel_id, result_ids, before_item_id?, placement, history_item_ids }` (search results, or recently played tracks by their item ids; Add music; a position, `NEXT` or `NOW` need Manage the queue), `MusicPlayback { channel_id, action, position_ms?, expected_item_id? }` (`PAUSE`, `RESUME`, `NEXT`, `PREVIOUS`, `SEEK` need Control playback, `NEXT` on one's own track only Add music, `STOP` Manage music), `MusicVoteSkip { channel_id, expected_item_id }` (connected listeners; callers with Control playback or own-track Add music skip immediately; others add their vote, advancing the track when `skip_votes_needed` is reached), `MusicSetMode`, `MusicQueueMove { item_id, before_item_id? }` and `MusicQueueClear` (Manage the queue) and `MusicQueueRemove` (one's own with Add music, others' with Manage the queue) answer the `MusicSession` after the change. With `expected_item_id`, `NEXT`, `PREVIOUS`, `SEEK` and `MusicVoteSkip` fail with `MUSIC_STALE` when another item plays. Controlling music needs being connected to the channel unless the member holds Manage music. Rate limits: 10 searches, 10 enqueues and 20 other changes per 10 seconds. `MusicNotice` lines go to a channel's subscribers, `MusicNowPlaying` (with the source's name, for the now-playing card) to everyone who can see the channel. `FetchMusicSettings` (anyone) and `UpdateMusicSettings` (Manage music; fields left out stay) answer `MusicSettings`, which also carries the sources a healthy node offers now, `supported`, `configured` (supported and on: clients show music), `has_nodes` (a Lavalink node is added) and `local_songs` (the server takes uploaded songs; servers from before them leave it false, and answer `MusicFindLocal` with `INVALID_ARGUMENT` "the request is empty"); changes, and nodes added or deleted, reach everyone as `MusicSettingsUpdate`. `FetchMusicBlocks` and `MusicBlockMember { user_id, blocked, reason }` (Manage music; blocking needs a higher role) answer `MusicBlocks`. Uploaded songs play without a node: see below. Errors: `MUSIC_NOT_CONFIGURED`, `MUSIC_NODE_UNAVAILABLE`, `MUSIC_NOT_IN_CHANNEL`, `MUSIC_BLOCKED`, `MUSIC_QUEUE_FULL`, `MUSIC_MEMBER_LIMIT`, `MUSIC_TRACK_TOO_LONG`, `MUSIC_STREAMS_NOT_ALLOWED`, `MUSIC_SOURCE_NOT_ALLOWED`, `MUSIC_LINK_NOT_ALLOWED`, `MUSIC_STALE`. Encoded tracks and Lavalink identifiers never reach clients.
- **Commands.** `ExecuteCommand { channel_id, name, options, nonce }` executes a built-in slash command (Phase 3 §17). Public results appear as a message by whoever ran the command (`kind = command_result`, with `interaction { user_id, command }`); "only you" replies and errors are ephemeral, sent to that session only (`EphemeralMessage { channel_id, nonce, content }`). `AutocompleteCommand { channel_id, name, option, value, source }` answers up to 10 choices (rate limited to 5 per second). `source` says whose command it is: empty for Opencord's, `plugin:<id>` for a plugin's. Without one, Opencord's command runs if there is one, then the only plugin with that name; two plugins answer `COMMAND_UNKNOWN` asking to pick. `MessageInteraction.state` and `EphemeralMessage.state` say where a reply stands (`ANSWERED`, `THINKING`, `NO_ANSWER`): a deferred command's message is edited when the reply comes, with no edited mark, and a private one is replaced by the `EphemeralMessage` with the same nonce. `CommandsUpdate` announces the available commands when settings or feature states change. `FetchCommandSettings` and `UpdateCommandSettings` (Manage server) configure disabled commands, allowed channels per command, and whether results are private by default (`results_private`). Errors: `COMMAND_UNKNOWN`, `COMMAND_DISABLED`, `COMMAND_NOT_ALLOWED_HERE`, `COMMAND_INVALID_OPTIONS`.

### Server settings

`hosting.proto`. The settings of the server that its owner changes in the app: what each one is, what it is now and what the member may do. `Ready.hosting_settings` is `true` on a server that has them (older servers leave it false and the app shows no server settings).

- **`FetchHostingSettings {}`** answers `HostingSettings { settings, local_voice }` for the owner or a member with Manage server (otherwise `FORBIDDEN`). `settings` lists only the settings this member may change, in the registry's order: the owner gets all of them, Manage server alone only those that aren't the owner's. Each `HostingSetting` has `key`, `value` (what is saved, or held), `default_value`, `locked_by` (the environment variable that holds it, empty when it can be changed), `restart_needed` (saved, but the running server uses another value), `kind` (`HOSTING_KIND_BOOL`, `INT`, `OPTIONAL_INT` or `TEXT`) and `min` and `max` (0 for `BOOL` and `TEXT`). Values travel as text.
- **`UpdateHostingSettings { changes }`** takes `HostingChange { key, value? }`: a missing `value` is back to the default. Every change is checked first and they are saved together, so one refused change refuses the request. It answers `HostingSettings`, the new state. Refusals: `INVALID_ARGUMENT` (an unknown key, a key twice, more changes than settings, a value over 4096 bytes or outside its limits, or `voice.local` turned on when local voice can't start, with the reason as the message), `FORBIDDEN` (an owner's setting from Manage server alone), `CONFLICT` (the environment holds the key: "... is set by the server's environment (NAME)"). A reset whose default fails to apply is logged, not refused.
- **`LocalVoice { running, problem, music_problem, other_nodes_online }`** is in every answer. `problem` is why local voice didn't start (`UDP port {port} is already in use on the server.`, `The server isn't allowed to use UDP port {port}.` or `Voice couldn't start on UDP port {port}: {error}`); `music_problem` is why the music bridge didn't (the same two sentences, or `Music couldn't start on UDP port {port}: {error}`), empty while the music switch is off; `other_nodes_online` counts external voice nodes online.
- **When a change applies.** The order of a setting is the environment, then the saved value, then the default. Most apply at once; ports, `voice.enabled`, `gateway.heartbeat_interval_ms` and the plugin settings need a restart (`restart_needed`). `voice.local` applies at once: off stops the node and the bridge, on starts them. A voice or music port applies when local voice next starts.
- **`ServerNotice.action`.** A notice may carry `NoticeAction` for a button the app shows and runs: `NOTICE_ACTION_TURN_ON_LOCAL_VOICE` turns on `voice.local`. `NOTICE_ACTION_UNSPECIFIED` is none. The server sends the key `voice.offline` to the owner once, after 30 seconds with no voice node online while voice is on, external nodes are configured and local voice is off (title "No voice node is online", body "Nobody can join a call until one connects.", severity warning); the wait starts again whenever those conditions stop holding, and a node connecting allows the next one.

### Uploaded songs

Songs dropped on the music player (design 2026-10-24) are kept once per server by their SHA-256, and this server plays them itself, without Lavalink. [music.md](music.md#uploaded-songs) explains them for owners.

- **`MusicFindLocal { channel_id, sha256, size_bytes }`** (Add music, connected to the channel or Manage music) answers `MusicLocalMatch { result? }`: when the server has a file of that hash and size, a search result to queue it with `MusicEnqueue`. A caller who also holds `ATTACH_FILES` becomes one of the song's owners. Clients ask before uploading, so a known file is never sent again.
- **`CreateUpload`** with kind `MUSIC` names the voice channel; it needs Add music (connected, or Manage music) and `ATTACH_FILES` there, a filename ending in `.mp3`, `.flac`, `.m4a`, `.aac`, `.ogg`, `.oga` or `.wav` (`INVALID_ARGUMENT`), and the sender's upload limit; it may not be empty. Pieces and finish are as for any upload. Processing decodes the whole file: one that isn't MP3, FLAC, AAC/M4A, Ogg Vorbis or WAV audio, or lasts under a second, fails with `INVALID_ARGUMENT`. A file the server already has is not kept again: the sender becomes an owner of the song there is. `UploadReady` follows either way; the client then asks `MusicFindLocal` again for the result to queue.
- **Tracks.** An uploaded song's `MusicTrack` has `source` `upload`, `source_display_name` `Local` and its `local_song_id`. `MusicSearch` lists uploaded songs after Lavalink's results, at most 10, matching every word in the title, artist or filename: every song for a caller with `MUSIC_ALL_LOCAL_SONGS` in the channel, else the caller's own. With no Lavalink node, search finds uploaded songs only, and a link answers `MUSIC_NODE_UNAVAILABLE`. In search results, `removable` says whether the caller may remove the song.
- **`RemoveLocalSong { song_id }`** answers `ack`. An owner stops owning the song, which is deleted when nobody owns it; an administrator deletes it for everyone. Others get `FORBIDDEN`. Queue items of a deleted song are skipped with the notice "This song was removed from the server".
- **`FetchLocalSongs { query, before_id? }`** (base `ADMINISTRATOR`) answers `LocalSongs`: every song, newest first, 50 at a time.

Playing a song, the server sends 20 ms frames of 48 kHz stereo Opus to the node serving the channel: the embedded node's music input, or an external node as `MusicFrame { channel_id, connection, sequence, timestamp, opus }` over the control channel. Listeners hear them as the channel's music stream, as they hear Lavalink's.

### Voice limits

| Item | Limit |
|---|---|
| `UpdateVoiceState` and `RefreshVoiceServer` | 10 per 10 s per user |
| Voice token | 60 seconds, single use |
| Media token | 24 hours |
| Voice grace period | 30 seconds (up to 35) |
| Voice gateway messages | 50 per 10 s per connection |
| Voice gateway resume window | 30 seconds |
| Voice node registrations | 10 per minute per IP address |
| Voice node shared secret | at least 16 bytes |
| `CreateStream` | 5 per minute per user |
| Sound file | 256 KB, 5 seconds |
| Soundboard sounds | `max_sounds`, 0–200 (48 by default) |
| `/media/external-sounds` | 10 per minute per user |
| Sounds playing at once | 3 per voice channel |

**Music on external voice nodes** (Phase 3). A node whose `Register` has `music` runs an audio bridge at its endpoint. For a channel it serves, the main server sends `ExpectMusicBridge { channel_id, user_id, token, session_id, strict, lavalink_addresses }` before pointing Lavalink at it, and `CancelMusicBridge` when the music stops. The node answers with `MusicBridgeStatus { channel_id, kind, connection, code, address }` (`CONNECTED`, `CLOSED`, `DISCOVERED`, `REFUSED`, `AUDIO`, `SILENT`), which the main server takes only for channels that node serves.

## Private messages

Private messages, friend requests, and offline delivery flow through shared servers when `Ready.private_messages` is `true`. Servers act as untrusted relays: messages are end-to-end encrypted with Olm (`vodozemac`) and stored only while waiting for offline recipient devices.

### Registration and keys

1. After `Ready`, a client sends `RegisterDevice { device, one_time_keys, fallback_key }` once per session to bind the connection to that device.
2. A user may register up to 10 devices (`MAX_DEVICES_PER_USER`). An 11th registration unregisters the device seen longest ago and purges its waiting events.
3. The server stores up to 100 one-time keys (`MAX_STORED_ONE_TIME_KEYS`) per device. When fewer than 20 remain (`ONE_TIME_KEYS_TARGET`), the client uploads more using `UploadKeys`. The signed fallback prekey is rotated by the client every 30 days (`FALLBACK_ROTATION_MS`).
4. `UnregisterDevice` removes the device and its prekeys from the server.

### Pending events and acknowledgements

1. Undelivered events (incoming friend requests, sent copies, answers, cancellations, removals, and encrypted messages) are buffered as `PendingEvent` rows in `private_pending` on the server.
2. Live events reach the active WebSocket session holding the registered device. Offline devices fetch them on reconnect.
3. Events remain on the server until confirmed with `AckPendingEvents { ids }` (up to 500 ids, `MAX_ACK_IDS`).
4. Retention limits from the server's settings (Server settings → Private messages; `private_messages.*`):
   - `max_pending_per_device` (default 5,000, range 100–100,000): when exceeded, the oldest pending events for that device are dropped.
   - `undelivered_days` (default 30, range 1–365): pending events older than this are purged.
   - `device_expiry_days` (default 60, range 7–365): devices unseen for this duration are deleted along with their waiting events.

### Paging

- Clients fetch waiting events with `FetchPendingEvents { after_id, limit }`.
- `limit` ranges from 1 to 100 (0 defaults to 100, `PENDING_PAGE_EVENTS`).
- The server returns events in oldest-first order, capped at 786,432 bytes (`PENDING_PAGE_BYTES`) plus envelope overhead per page. If additional events remain, `PendingEvents.more` is set to `true`.

### Order of checks for messages (`SendPrivateMessage`)

The server verifies, in order:
1. Private messages are enabled on the server: the server's environment doesn't turn them off (`OPENCORD_PRIVATE_ENABLED=false`) and the owner has them on (`PrivateSettings.enabled`).
2. The session has a registered device (otherwise `PRIVATE_MESSAGES_UNAVAILABLE`).
3. The recipient is a member of the server, and is not the caller.
4. The recipient has not blocked the caller (otherwise `UNDELIVERABLE`).
5. Where `friends_only` is on, each lists the other in `friend_user_ids` (otherwise `FRIENDS_ONLY`). Typing gets the same check and is dropped silently.
6. The recipient accepts message requests (`allow_message_requests`), or the caller supplies the recipient's verified permission slip (otherwise `MESSAGE_REQUESTS_CLOSED`).
7. The recipient has registered devices, and the provided ciphertexts cover all registered devices of the recipient and all other registered devices of the caller (otherwise `DEVICE_LIST_CHANGED`).
8. Shape checks: at most 20 ciphertexts (`MAX_CIPHERTEXTS`), each at most 32,768 bytes (`MAX_CIPHERTEXT_BYTES`), and `send_id` is 16 bytes (`SEND_ID_LEN`).
9. Rate limit: at most 5 messages per 5 seconds per recipient (`PRIVATE_MESSAGE_RATE`).
10. Idempotency: a duplicate `send_id` within 24 hours (`RECENT_SEND_TTL_MS`) stores nothing and returns `PrivateMessageSent` with the original timestamp.

### Order of checks for friend requests (`SendFriendRequest`)

The server verifies, in order:
1. Private messages are enabled on the server.
2. The session has a registered device.
3. The target is a member of the server, and is not the caller.
4. The target has not blocked the caller (otherwise `UNDELIVERABLE`).
5. The target accepts friend requests (`allow_friend_requests`, otherwise `FRIEND_REQUESTS_CLOSED`).
6. The target has at least one registered device (otherwise `PRIVATE_MESSAGES_UNAVAILABLE`).
7. The caller's permission slip for the target verifies against the caller's identity key.
8. The caller has fewer than 100 pending outgoing friend requests (`MAX_OUTGOING_FRIEND_REQUESTS`).
9. No request exists between the two users in either direction (otherwise `CONFLICT`).
10. Rate limit: at most 10 requests per minute per user (`FRIEND_REQUEST_RATE`).

### Permission slips

A permission slip is a 64-byte Ed25519 signature by the granter's identity key over `slip_payload` (84 bytes):
```
"opencord-dm-allow-v1" (20 bytes) || granter_public_key (32 bytes) || grantee_public_key (32 bytes)
```
Slips allow the grantee to send messages even if the granter has closed message requests (`allow_message_requests = false`). A slip can only be invalidated by blocking the sender.

### Signing payloads

All cryptographic signatures use Ed25519 (`ed25519_dalek`):
- **Device signature (`device_payload`, 98 bytes):** signed by the user's identity key, producing a 64-byte signature:
  ```
  "opencord-device-v1" (18 bytes) || device_id (16 bytes) || curve25519 (32 bytes) || ed25519 (32 bytes)
  ```
- **Prekey signature (`prekey_payload`, 67 bytes):** signed by the device's Ed25519 key, producing a 64-byte signature:
  ```
  "opencord-prekey-v1" (18 bytes) || device_id (16 bytes) || key (32 bytes) || fallback (1 byte: 1 or 0)
  ```
- **Permission slip signature (`slip_payload`, 84 bytes):** signed by the granter's identity key, producing a 64-byte signature:
  ```
  "opencord-dm-allow-v1" (20 bytes) || granter (32 bytes) || grantee (32 bytes)
  ```

### Payload format

Inside Olm message ciphertexts, the decrypted plaintext is a protobuf `PrivatePayload`:
- `message_id`: 16 random bytes (`MESSAGE_ID_LEN`).
- `sent_at_ms`: int64 (author's local timestamp).
- `recipient_public_key`: 32 bytes (recipient's identity public key).
- `slip`: 64 bytes (optional permission slip from the recipient).
- `body`: one of:
  - `PrivateText`: `content` (string).
  - `PrivateEdit`: `message_id` (16 bytes), `content` (string).
  - `PrivateDelete`: `message_id` (16 bytes).
  - `RelayMoved`: `server_id` (16 bytes), `server_name` (string).
  - `RequestAccepted`: `{}`.
  - `SessionReset`: `{}`.

## Plugins

Opencord plugins provide server-side scripting (bots, custom commands, moderation, web hooks) using Luau. Plugins run in sandboxed virtual machines with isolated SQLite storage and file quotas.

### HTTP Endpoints

| Endpoint | Method | Authentication | Description |
|---|---|---|---|
| `/plugins/packages` | `POST` | Bearer `<media_token>` (`MANAGE_PLUGINS`) | Uploads a plugin zip package (up to `plugins.max_package_mb`). Validates manifest and signature, creates a pending `PluginReview`, and returns a protobuf `Response` containing `PluginReview`. |
| `/plugins/dev/{id}` | `PUT` | Bearer `ocdev_...` (valid dev token for `{id}`) | Pushes an updated package during development. Rate limited to 2 pushes per second. Auto-reloads running plugins if permissions did not change; returns `ack` or `PluginReview`. |
| `/plugins/dev/{id}/log` | `GET` | Bearer `ocdev_...` (valid dev token for `{id}`) | Long-polls for plugin log lines after `after=<seq>` (up to 25 s). Returns protobuf `Response` containing `PluginLog`. |
| `/plugins/{id}/hooks` / `/plugins/{id}/hooks/{*path}` | Any | None / Plugin-managed | Routes incoming web hook requests to the running plugin holding `receive_web_requests`. |

### Custom Channels and Views

- `Channel.kind`: `CHANNEL_KIND_PLUGIN` (4) identifies a custom plugin channel.
- `Channel.plugin_id`: plugin identifier owning the custom channel.
- `Channel.type_key`: custom channel type key registered by the plugin.
- `Channel.plugin_state`: availability status (`UNSPECIFIED`, `AVAILABLE`, `PLUGIN_STOPPED`, `TYPE_GONE`).
- `CreateChannel.plugin_id` / `CreateChannel.type_key`: specifies the plugin and type key when creating a plugin channel.
- `CreateUpload.view_id`: associates an upload with an active plugin view instead of a channel.
- `Ready.plugin_channel_types`: lists all available custom channel types on initial connection.
- `Identify.features`: includes `"plugin_channels"` when the client supports custom channels and views.
- `OpenView`: opens a client view for a channel and platform, answering `view_opened` (`ViewOpened`).
- `CloseView`: closes an open view session, answering `ack`.
- `SendViewEvent`: sends a client view event to the server plugin, answering `ack`.
- `ReportViewError`: logs a client-side view Lua error to the plugin's log, answering `ack`.
- `ViewMessage`: delivers an event from the server plugin to a specific open view.
- `ViewClosed`: server notification that an open view was closed with a `ViewCloseReason`.
- `ViewScriptsUpdate`: announces updated client scripts and assets for hot reload.
- `PluginChannelTypesUpdate`: broadcasts the updated list of available plugin channel types.

### Activities

- `Ready.plugin_activities`: lists all registered plugin activities on initial connection for sessions listing `"activities"`.
- `Ready.activity_sessions`: lists all active activity sessions in channels the user can view for sessions listing `"activities"`.
- `Identify.features`: includes `"activities"` when the client supports activities in voice channels.
- `StartActivity`: starts an activity in a voice channel, answering `activity_session` (`ActivitySession`).
- `EndActivity`: ends an active activity session, answering `ack`.
- `PluginActivitiesUpdate`: broadcasts the updated list of registered activities.
- `ActivitySessionCreate`: announces a newly started activity session.
- `ActivitySessionUpdate`: announces updates to an activity session (e.g. viewers list).
- `ActivitySessionDelete`: announces that an activity session ended, with an `ActivityEndReason` (`ACTIVITY_END_REASON_ENDED`, `ACTIVITY_END_REASON_PLUGIN`, `ACTIVITY_END_REASON_CALL_EMPTY`, `ACTIVITY_END_REASON_PLUGIN_STOPPED`, `ACTIVITY_END_REASON_UNAVAILABLE`).
- `ViewPlace`: opens a view in a channel (`channel_id`) or an activity session (`activity_session_id`).
- `ViewCloseReason`: includes `VIEW_CLOSE_REASON_ACTIVITY_ENDED` (5) and `VIEW_CLOSE_REASON_LEFT_CALL` (6).



