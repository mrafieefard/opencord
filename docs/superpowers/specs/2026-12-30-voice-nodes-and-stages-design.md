# Voice nodes, TCP, proxies, stages and encrypted calls: design

Date: 2026-12-30. Branch: `docs/voice-nodes-and-stages` (from `origin/beta`
f2eb9757). Status: **approved by the owner on 2026-12-30.** Nothing here is built.

Eight features that build on each other. This document fixes what each one does
and how they fit together. Each feature then gets its own plan, branch and pull
requests, in the order of §4.

"Server" below means an Opencord server (the main server). "Node" means a voice
node: the one inside the server (the **local voice server**) or one on another
machine.

## 1. What and why

Today voice needs UDP, extra nodes are set up by editing files on two machines,
a node serves one server only, and a node can hear the calls it carries. After
this work:

- People on networks that block UDP, or behind a proxy, can join calls.
- Owners run their server from the app, without editing a config file.
- Owners add voice nodes in the app, pick one for each channel, and can share
  nodes privately or publicly, as people do with Lavalink.
- Calls are end-to-end encrypted, and the app shows it.
- Stage channels host events, with a stream from OBS or any RTMP app.

### Non-goals

- A central Opencord service, an official node, or a public list of nodes.
- RTMP into the main server or into the app.
- End-to-end encryption for stages, music or the soundboard.
- Several video qualities made from one RTMP stream (the node never re-encodes
  video).
- Routing OBS through the app's proxy. OBS has its own settings.

### Anti-goals (a failure even if it works)

- A direct connection while the user believes a proxy is used.
- A lock on a call that someone outside it can hear.
- An update after which an existing server doesn't start, loses its settings, or
  loses its external nodes.
- UDP users getting worse calls because TCP exists.

## 2. Decided by the owner

1. TCP is a fallback for voice. The server and the voice server stay separate:
   the app connects to the node itself, over TCP too.
2. A server can have several nodes, and each voice channel can have its own.
3. Nodes can be public or private.
4. Calls are end-to-end encrypted, and users can see that they are.
5. No password for private nodes: the node gives a certificate that only that
   server can use. It isn't tied to an IP address: the certificate is enough
   (2026-12-30; an earlier version of this design checked the address too).
6. HTTP and SOCKS proxies, for both the server and the voice node.
7. The local voice server stays as it is unless the owner turns it off.
8. Settings move from the local config file to the server settings in the app.
9. A user setting named "High quality voice connection" changes UDP to TCP, with
   a short explanation under it.
10. A user setting chooses whether voice goes through the proxy. Default: on.
11. A new channel type, Stage, like Discord's, whose hosts can also stream to it
    with RTMP.
12. The RTMP server is in the voice node, and stages are not end-to-end
    encrypted: the main server may not handle the stream, the host's app
    shouldn't pay for it, and hosts must be able to stream from another PC.
13. Lavalink sends its audio straight to the voice node (as it does today).
14. Voice channels require encryption once it is released; older apps must update
    to join (§11).
15. Only hosts control the music on a stage, and it pauses when an RTMP stream
    starts (§9.2).
16. Risky settings stay out of the app (§5).

Everything else is a proposal. The ones worth checking are in §14.

## 3. How it is today

Checked in the code on `beta`:

- Media is UDP only. `opencord-media`'s `transport/media.rs` opens one UDP
  socket to the node. Joining goes over a TLS WebSocket, the voice gateway:
  `/voice` on the server's port (7710), or an external node's own port (7712).
- An external node dials the server at `/internal/voice` and proves a shared
  secret. It is listed under `[[voice.external_nodes]]`, and both sides restart.
- A channel gets the node with the fewest people and keeps it until it is empty.
  If the node goes away, its calls move to another one.
- A node keys its state by `channel_id` alone, so it can serve one server only.
- `VoiceTokenClaims` names the user, channel and session, but **neither the
  server nor the node**. Any node of a server accepts any of its fresh tokens.
- `FrameTransform` marks where encryption goes, and fields 100 to 149 of the
  voice gateway's `Envelope` are reserved for MLS.
- `Config` and its sections use `deny_unknown_fields`: a server refuses to start
  on a key it doesn't know.
- `channels.kind` has a CHECK constraint, so a new kind means rebuilding the
  table, as migration 0016 did.

## 4. Order and dependencies

| # | Feature | Needs |
|---|---|---|
| 1 | Settings in the app (§5) | |
| 2 | TCP voice connection (§6) | |
| 3 | Proxy (§7) | 2 |
| 4 | Voice nodes in the app, a node for each channel (§8) | 1 |
| 5 | Stage channels, then RTMP (§9) | 4 |
| 6 | Certificates and private nodes (§10) | 4 |
| 7 | End-to-end encryption (§11) | |
| 8 | Public nodes (§12) | 6 and 7 |

Stages and RTMP are two pull requests. Feature 8 isn't released before 7: public
nodes are run by strangers.

### Compatibility, for every feature

- New app with an old server or node, and the reverse, must still make calls the
  way they do today. New abilities are announced in the protocol, never guessed
  from a version number.
- New channel kinds are hidden from apps that don't list the feature in
  `Identify.features`, as plugin channels are.
- Everything new in the app's core is exposed to both the desktop and the phone
  apps.

## 5. Feature 1: settings in the app

### What the owner sees

Server settings gains the settings that are only in `opencord.toml` today. A new
install needs no file: the server starts on its defaults.

**Local voice server** is a switch on the Voice & video page, on by default.
"Runs voice on this server. Turn it off to use only your other voice nodes."

- Turning it off with no other node online asks first: "Nobody can join a call
  until another voice node connects."
- Calls on it move to another node, with a short gap. Without one, they wait, as
  they do today when the last node goes away.
- Turning it on starts it without a restart, also on a server that started with it
  off. If its UDP port is taken, the switch stays off and says why.
- It never turns itself back on. If every node is offline, the owner gets a
  notice with a button to turn it on.
- Uploaded songs keep working on other nodes. Lavalink needs a node with music.

### Which settings move

| Section | To the app | Stays at startup (file or environment) |
|---|---|---|
| `server` | `public_host`, `public_port`, `name` | `bind`, `data_dir`, `secrets_file` |
| `tls` | | all |
| `gateway` | all | |
| `log` | `filter` | |
| `voice` | all; `external_nodes` moves with feature 4 | |
| `music` | `enabled`, `audio_udp_port`, `bridge_domain` | `allow_unsafe_sources` |
| `uploads` | `max_file_mb` | `local_dir` |
| `private_messages` | all | |
| `plugins` | all | |
| `network`, `acme`, `tunnel` | | all |

What stays is either needed before anyone can connect, or is a path, a program
or a service address that someone who took over the owner's account shouldn't be
able to change. `allow_unsafe_sources` lets members read files on the Lavalink
machine, so it stays for the same reason. Where the app already has a setting
(the name, the bridge domain), that setting stays the only one.

### Rules

- **Where they live.** In the database, like `voice.*` in `server_meta` today.
- **Order.** Environment variable, then the app's value, then the default. A
  setting held by the environment is shown locked: "Set by the server's
  environment (OPENCORD_…)."
- **Existing servers.** On the first start after the update, moved keys whose
  value differs from the default are imported once, and a marker records it.
  `voice.mode = "external"` imports as local voice server off. After that, those
  keys in the file are ignored, and a log line lists the ones that differ from
  the app's values.
- **The file is never changed or deleted.** Going back to an older version keeps
  working. Moved keys must still parse, because unknown keys stop the server.
- **Restart.** The local voice switch, limits, addresses and the log filter apply
  at once. Ports, `voice.enabled` and `music.enabled` may need a restart; the app
  then says "Restart needed" beside them.
- **Who.** Only the owner changes addresses, ports, the local voice switch and
  nodes, as on the Domains & network page. The rest needs Manage server.
- **Recovery.** `opencord-server setting list | set KEY VALUE | reset KEY` on the
  server's machine, for an owner locked out by a wrong value.

### Done when

A server with today's `opencord.toml` updates and behaves the same. A new one
starts with no file. A Docker server with environment variables shows them
locked. The local voice server can be turned off and on during a call.

## 6. Feature 2: TCP voice connection

### What the user sees

User settings → Voice & audio, saved on the device, for every server:

> **High quality voice connection** (on by default)
> Uses UDP for the best sound and the least delay. Turn this off to use TCP
> instead if calls don't connect or keep cutting out. TCP may add some delay.

| Setting | Connection |
|---|---|
| On | UDP, and TCP by itself when UDP doesn't work |
| Off | Always TCP; no UDP packet is sent |
| Voice through a proxy (§7) | Always TCP; the switch is locked: "Your proxy uses TCP" |

It covers voice, cameras, screen shares, music and stage streams. Changing it in
a call switches without leaving. The card behind "Voice connected" shows **UDP**
or **TCP**.

### How it works

- **A second WebSocket.** Media goes over its own TLS WebSocket on the voice
  gateway's host and port, at the gateway's path plus `/media`. One binary
  message is one packet, exactly as it would be over UDP: ICE, DTLS, SRTP. No new
  port, and the same certificate checks as the gateway. It also works through
  Cloudflare Tunnel and reverse proxies, which carry no UDP.
- **Separate from the gateway's socket,** so video never delays control messages.
- **Letting it in.** The voice token is single use and already spent, so `Ready`
  carries a random 32-byte media secret for the voice session. The first message
  on the media socket gives the session id and that secret. It works while the
  session lives; a newer media socket replaces the older one. `Ready` also says
  that the node takes TCP.
- **It goes to the gateway's host,** never to the UDP candidate's address.
- **The same session.** To the node, TCP is one more address of the same peer.
  Moving between UDP and TCP uses today's path for a network change (a new
  socket, a new ICE candidate, a signed nomination). No one sees a leave or join.
- **In the node,** packets from a media socket enter the SFU under an address
  made up for that socket, and packets for that address go back to it. The SFU
  forwards between UDP and TCP people without knowing the difference.

### When it switches

- **Joining:** UDP first. With no connection after 2.5 seconds, TCP starts beside
  it, and the first one that works is used.
- **In a call:** when media on UDP has been silent for 3 seconds while the
  gateway is alive, TCP is tried.
- **Back to UDP:** tried after a network change and every 5 minutes, and used only
  after 10 seconds of answers. At most one switch a minute, so a bad network
  doesn't make it jump back and forth.

### Keeping the delay down

TCP holds everything behind a lost packet, so old data must be thrown away before
it is sent:

- `TCP_NODELAY`, and a small limit on unsent data in the system's buffer.
  Otherwise the delay hides there.
- Send queues in the app and the node are limited by age: audio older than 200 ms
  is dropped, oldest first. Video older than 500 ms is dropped up to the next
  keyframe, which is asked for.
- Audio goes before video.
- The existing bandwidth estimate lowers the video layer first.

These numbers are starting points. The latency lab (§13) decides them.

### Old servers and nodes

With the switch on, nothing changes. With it off, or behind a proxy, the call
doesn't start, and the app says "This server doesn't support TCP voice yet."

### Done when

A call works with all UDP blocked. A UDP and a TCP person hear and see each other.
Blocking UDP in the middle of a call moves it to TCP without anyone leaving.
UDP calls measure the same as before.

## 7. Feature 3: proxy

### What the user sees

User settings → **Proxy**:

- Off (default), System, HTTP or SOCKS5; address, port, optional user name and
  password. The password goes in the device's keychain.
- **Test**: checks a server and its voice separately, and says for example "Chat
  works, but your proxy blocks voice."

With a proxy set, a second switch shows:

> **Use proxy for voice** (on by default)
> Sends voice and video through your proxy. Turn this off for less delay, but
> voice servers will see your real IP address.

| Use proxy for voice | Everything else | Voice and video | High quality voice connection |
|---|---|---|---|
| On | Proxy | Proxy, TCP only | Locked |
| Off | Proxy | Direct | Works as in §6 |

Turning it off asks for confirmation. While voice goes through the proxy, the
call's card says "Connected through proxy".

### Rules

- **Never direct by itself.** If the proxy fails, the app shows an error with a
  button to this page. No connection, UDP socket or name lookup goes around it.
- **Names go to the proxy,** not to the device's DNS. `media.rs` and
  `openh264.rs` look names up themselves today.
- **"Voice" is everything to the node:** the voice gateway and media. Soundboard
  files come from the main server and follow the main setting.
- **One way out.** Every connection the app makes goes through one connector in
  the core, so a new feature can't forget the proxy. Today's connections are in
  `opencord-core` (`connection.rs`, `http.rs`, `openh264.rs`, `updates/`,
  `attachments/`), `opencord-media` (`transport/gateway.rs`, `media.rs`) and
  `opencord-launcher` (`github.rs`). A test fails when a socket is opened
  anywhere else.
- **The launcher** uses the same setting. If it can't read the password, it skips
  its update check rather than going direct.
- **Plugin web pages** aren't on `beta` yet. The branch that brings them must use
  the proxy, or not open pages while one is set.
- **Loopback** (`localhost`, `127.0.0.1`, `::1`) is always direct: a proxy
  elsewhere can't reach it, and nothing leaves the device.
- **HTTP proxies** are used with CONNECT, so TLS still ends at the server. Many
  allow only port 443; the docs and the test say so.
- **System** reads the system's manual proxy settings and the usual environment
  variables. Automatic configuration scripts (PAC) aren't supported at first; the
  page says so when it finds one.
- **SOCKS5 with UDP** isn't used, even where a proxy offers it.
- Links opened in the browser use the browser's own settings.
- People behind one proxy share an address, so they share the server's sign-in
  limit (`identify_per_minute`), which the owner can raise.

### Done when

With a proxy set and everything else blocked by a firewall, chat, uploads,
updates and a call work. With the proxy stopped, a packet capture shows nothing
leaving the device for the server or the node.

## 8. Feature 4: voice nodes in the app

### What the owner sees

Server settings → **Voice nodes**, built like the Lavalink nodes list: name,
address, health in words, people, ping, and whether it has music, TCP and RTMP.
Rows have Test, Enabled, Edit, Drain and Remove. The local voice server is the
first row and can't be removed, only turned off.

**Add node** gives one command to run on the node's machine:
`opencord-voice-node join <code>`. The code works once, for 10 minutes. It holds
the server's address and certificate fingerprint. The node fetches its own secret
with it and saves the rest itself, so nobody copies a file. Feature 6 replaces
this with certificates.

Each voice channel's settings get **Voice node**: Automatic (default) or a node.

### Rules

- **Automatic** is today's choice: the enabled node with the fewest people. A
  switch on each node, **Use for Automatic**, keeps a node for chosen channels
  only.
- **A chosen node that is offline:** the call uses Automatic. It goes back to the
  chosen node once the channel is empty, so a call isn't moved twice.
- **Changing the setting during a call** takes effect when the channel is empty.
  "Move the call now" does it at once.
- **Drain** takes no new calls and lets current ones finish.
- **Test** runs from the server and from the owner's device: the gateway, UDP,
  TCP, and music if it is on. It says what is closed, for example "UDP 7711
  doesn't answer."
- **Music follows the call.** After a move, Lavalink gets the new node, and an
  uploaded song goes on from its position. If the node can't play Lavalink music,
  the player says why.
- **Existing nodes keep working.** `[[voice.external_nodes]]` entries are imported
  with their secrets, sealed in the database like Lavalink passwords.
- **Tokens name their node and server from here on.** `VoiceTokenClaims` gets the
  server's id and the node's id, and a node refuses tokens for another one. This
  has to be in nodes before anyone else runs one (§10).

### Done when

A node is added, used by a channel and removed without editing a file or
restarting. A server with file-configured nodes updates without losing them.

## 9. Feature 5: stage channels

### 9.1 The stage

A new channel kind, `stage`, for a few speakers and a large audience.

| Role | Who | Can |
|---|---|---|
| Host | Has the new permission Manage stages in the channel | Start and end, set the topic, invite and remove speakers, control music, stream |
| Speaker | A host, or someone a host invited or accepted | Talk; camera and screen share with the usual permissions |
| Audience | Everyone else | Listen, raise a hand |

- **Starting:** a host sets a topic and starts. While it isn't live, people can be
  in the channel, but only hosts can talk.
- **Raising a hand** needs a new permission, Request to speak, on by default.
  Hosts see the hands in order and accept or dismiss them. A host can also invite
  someone, who has to accept, so nobody's microphone opens by surprise.
- **Ending** stops the stream and the music, and moves invited speakers back to
  the audience. Nobody is disconnected.
- **The audience is muted with `suppress`,** which the node already enforces.
- **Size.** Voice channels stop at 99 people (`USER_LIMIT_MAX`). Stages have their
  own limit, 250 by default, until a load test says otherwise. The owner sees the
  upload it takes: a 6 Mbps stream to 100 people is about 600 Mbps.
- **A large audience must stay cheap.** The node doesn't announce audience members
  to each other with `ClientConnect`. The server sends the audience as a number, at
  most once a second, and the list only to those who open it.
- **The node is fixed.** A stage names a node, by default the local voice server.
  It isn't Automatic, because the RTMP address belongs to one node. It can change
  only while the stage isn't live. If the node goes offline, the stage waits:
  "Waiting for the stage's voice node."
- **Encryption:** the card says "Not end-to-end encrypted". On someone else's node
  it also names who runs it, because they can see and hear the stage.

### 9.2 Streaming with RTMP

**What a host sees.** "Stream with RTMP" shows the server address and stream key
to paste into OBS, with Copy and **Reset key**, and suggested settings: H.264, no
B-frames, a keyframe every 2 seconds, AAC. While streaming, it shows resolution,
frame rate, bitrate and any problem in words. The host's app doesn't need to run
on the streaming device.

**What viewers see.** The stream is the stage's main picture, with its own volume.
It isn't a person: no tile, no speaking ring.

**In the node**

- Off by default. The owner turns RTMP on for the local voice server in the app,
  and in a remote node's own settings. Ports: 1935 TCP, and 1936 TCP for RTMPS.
- **RTMPS** is offered when the node has a certificate from a public authority,
  because OBS refuses others. Without one, the page warns: "This stream isn't
  encrypted on its way to the voice node."
- **The key** is random and belongs to the stage. The server keeps it sealed and
  gives the node only its hash. The node limits wrong tries for each address.
  Resetting it ends a stream that used the old key.
- **One stream for each stage.** It is accepted only while the stage is live. A new
  connection with the right key replaces the old one, so OBS can reconnect after
  its network drops.
- **Sound:** AAC is decoded and encoded as 48 kHz stereo Opus, as uploaded songs
  are in the server today.
- **Picture:** H.264 goes on unchanged, with its parameter sets (SPS and PPS)
  repeated before every keyframe. Other codecs, and streams with B-frames, are
  refused with a message to the hosts: "Turn off B-frames in OBS."
- **Keyframes.** The node can't ask OBS for one. Someone who joins, or loses more
  than resending repairs, waits for the next: at most 2 seconds with the suggested
  settings. Above 4 seconds, hosts get a warning.
- **One quality.** For a viewer whose connection can't carry it, the picture
  pauses and the sound goes on: "Your connection is too slow for this stream."
- **Limits by the node's owner:** streams at once, bitrate (8 Mbps by default) and
  resolution (1080p60). A stream over them is ended with the reason.
- In the protocol, it is a stream of its own beside `MusicStream`, not a
  participant.

**Music:** hosts control it. It pauses when a stream starts, and a host resumes it.

Tunnels don't carry RTMP: the port must be open on the node's own address.

### Done when

Hosts, speakers and an audience work with people both near and far. OBS on another
machine streams for an hour with picture and sound in step. Someone who joins late
sees the picture within a keyframe. Old apps don't show the channel and don't
break.

## 10. Feature 6: certificates and private nodes

One node can now serve several servers, each let in by the node's owner.

### Letting a server in

1. The node's owner runs `opencord-voice-node access create`. It prints a code
   that works once, for one hour, with the node's address and the fingerprint of
   its key.
2. The server's owner pastes it under Voice nodes → Add node.
3. The server makes a key pair for this node. The private key never leaves it.
4. The server connects to the node, checks the node's key against the code, and
   sends its public key.
5. The node signs a certificate: the server's id and public key, its limits, and
   an expiry date.

### Every connection after that

- **The server dials the node,** the reverse of today: a shared node can't be set
  up to dial every server.
- The node sends a random challenge. The server answers with its certificate and a
  signature that also covers the node's TLS certificate, so it can't be passed on.
- The node checks its own signature on the certificate, the expiry, that access
  wasn't revoked, and the server's signature. A copied certificate is useless
  without the server's private key.
- **The address isn't checked.** A server can move, or change its address at home,
  and nobody has to do anything.
- After this handshake, the control messages are the ones used today.
- Certificates last 7 days and renew themselves while the server is connected. A
  server that was off for longer proves its key and gets a new one, without a new
  code, unless its access was revoked.

The certificate is a signed Opencord message (`signed::seal`, like voice tokens),
not a TLS client certificate: those break behind a reverse proxy.

**Users never get it.** They keep getting single-use tokens valid for 60 seconds.

### If a server's key is stolen

Without an address check, whoever has both the certificate and the private key can
use the node as that server. So:

- The private key is sealed in the server's database, like Lavalink passwords,
  and never appears in the app, logs or exports.
- One connection for each certificate: a new one replaces the old. When two
  addresses keep replacing each other, the node logs it and the server's owner
  gets a notice: "Another machine is using this server's access to *node*."
- The server's owner can ask for a new certificate with a new key, which cancels
  the old one. The node's owner can revoke access at any time.

### What must change in the node first

- Everything keyed by `channel_id` is keyed by server and channel. Two servers can
  use the same channel id, and must never reach each other's calls.
- Each server has its own token-signing key in the node.
- Tokens without a server and node id are accepted only over the old handshake.
- One server's restart, flood or bad message can't disturb another's calls.

### The node's owner

Works from the command line: `access list`, `create`, `revoke`, `limit`. Limits
for each server: people, calls, bandwidth, music and RTMP. Revoking ends that server's calls on the node, and they move elsewhere.

### Old nodes

The shared-secret handshake keeps working for nodes that already use it. New ones
use certificates. Until feature 7 is out, the app doesn't show a lock on any node,
and a call on someone else's node says who runs it.

### Done when

Two servers share a node with the same channel ids, and nothing crosses over. A
certificate copied to another machine without its key is refused. A server whose
address changes reconnects by itself. Revoking works during a call.

## 11. Feature 7: end-to-end encryption

### What the user sees

| Status | When |
|---|---|
| 🔒 End-to-end encrypted | Encryption is on, and the people holding keys are exactly the people shown in the call |
| Securing call… | Keys are being agreed. Nothing is sent yet |
| Couldn't secure this call | It failed. Nothing is sent, with Try again |
| Not end-to-end encrypted | A stage, or a server too old for it |

Clicking the lock shows the node, who runs it, a code to compare with the others,
and "Music and soundboard sounds aren't end-to-end
encrypted."

The app works this out itself. It never shows what a node or server claims.

### How it works

- **MLS (RFC 9420)** agrees on keys, one group for each call, following Discord's
  DAVE where it fits: the node delivers the messages and proposes joins and leaves,
  and a member commits them. The messages use the reserved fields 100 to 149 of
  the voice gateway. No library or home-made cipher is chosen here; §15 says what
  to check.
- **Who is who.** Each app signs its MLS key for this call with the user's Opencord
  identity key. Apps accept a member only if that signature matches the public key
  they have for that user, and the user is in the channel's voice states. A node
  alone can't add a hidden listener.
- **New keys** whenever someone joins or leaves. Joins and leaves close together
  are grouped. Old keys stay 10 seconds for packets still on their way.
- **Frames** are encrypted in `FrameTransform`: Opus whole, H.264 with NAL headers
  left readable. The encrypted bytes must not look like an H.264 start code.
- **Everyone's** voice, camera, screen share and its sound are covered.
- **Voice tabs:** each call has its own group.

### What it doesn't hide

- The node and the server see who is in a call, when, their addresses, and how
  much is sent.
- The server tells apps everyone's public key, so a dishonest server could swap
  one. Comparing the code in the lock finds that. The dialog says so.
- Music comes from the server or Lavalink, and the node can hear it.

### Old apps and servers

- Once a server supports it, voice channels require it. An older app gets "Update
  Opencord to join this call." One old app would otherwise expose everyone.
- A new app on an old server makes calls as today, with "Not end-to-end encrypted".
- The app remembers that a server had encryption. If it later says it hasn't, the
  app refuses the call instead of quietly going without.
- The desktop and phone apps and `opencord-voicebot` have it before a server
  requires it.

### Done when

Calls are encrypted between desktop and phone, with members near and far, while
people join and leave. A test node that records everything can't play any voice. A
test node that adds a hidden member, or drops messages, never gets a lock shown.

## 12. Feature 8: public nodes

- The node's owner sets it to public. Any server can then ask for a certificate
  without a code. Everything else is as in §10.
- **Finding one:** the owner shares a link, `opencord://voice-node/…`, that opens
  Add node. There is no list.
- **Limits have safe defaults:** people and calls for each server and in total, and
  requests from one address. Music and RTMP are off until the owner allows them.
- **Blocking** by server or address.
- **Automatic never picks a public node** unless the server's owner turns on "Use
  for Automatic" for it (off by default here).
- **Encryption is required** for voice channels. A server or app without it can't
  use a public node. Stages work only if the node's owner allows them.
- **Telling users.** Before someone's first call on a node that their server's owner
  doesn't run: "This call uses *node*, run by *name*. They can't hear you, but they
  can see your IP address and who is in the call." For a stage: "They can see and
  hear it." The name is what the node's owner wrote, and the app says it isn't
  checked.

### Done when

A server adds a public node from a link, uses it within its limits, and is turned
away beyond them. A blocked server is refused. Voice never starts unencrypted.

## 13. Testing

- **Both kinds of members, always:** some at 15 to 25 ms and some up to 150 ms,
  with jitter and loss, in `latency-lab.sh`. It gains options to block UDP, force
  TCP and put a proxy in front of a member.
- **TCP:** compare delay, dropouts and late packets with UDP at 0, 1, 3 and 10 %
  loss. The results set the numbers in §6.
- **Attack tests** are part of features 6 to 8: a token used at another node, a
  copied certificate, a hidden group member, equal channel ids on two servers.
- **Updating** is tested with a real older data folder and config file for
  features 1 and 4, and going back to the older version.
- **Load:** a stage with a full audience, for upload, CPU and message rates.
- **By hand:** Windows, macOS, real phones, OBS, a real HTTP proxy that allows only
  443, and a real SOCKS5 proxy with a password.
- `docs/voice.md`, `domains.md`, `music.md`, `protocol.md` and the README change
  with each feature, and each gets its entry in `docs/decisions.md`.

## 14. My calls, to check while reading

The owner hasn't decided these:

1. Private messages, uploads and plugin limits move to the app too, not only voice
   and music (§5).
2. "Risky" (§2.16) means file paths, TLS files, service addresses and
   `allow_unsafe_sources` (§5).
3. Public nodes are found by link only (§12).
4. Streams with B-frames are refused instead of converted (§9.2).
5. RTMP is off on a node until its owner turns it on (§9.2).
6. A stage waits for its node instead of moving (§9.1).
7. Automatic configuration scripts for proxies aren't supported at first (§7).

## 15. Approaches

| Question | Considered | Chosen, and why |
|---|---|---|
| TCP media | ICE-TCP on a new port; TURN over TLS; a WebSocket on the gateway's port | The WebSocket: no new port or service, passes proxies and tunnels, keeps the certificate checks |
| RTMP goes into | The host's app; the main server; the node | The node (owner, §2.12). The app would have kept encryption, but needs the host's PC. The main server would carry the video twice |
| Letting servers in | A shared password; TLS client certificates; a signed certificate with a challenge | The signed certificate: the owner ruled out passwords, and TLS client certificates break behind reverse proxies |
| Encryption keys | One key from the server; the private messages' Olm sessions between each pair; MLS | MLS: a key from the server can be read there, and pairs grow too fast for calls |

### Left to the builder

- The MLS library (OpenMLS, mls-rs or Discord's libdave): licence, phone builds,
  size and maintenance. Check at planning; none was checked for this document.
- An RTMP crate or our own small server side: check at planning, the same way.
- Table layouts, field numbers, permission bits and migration numbers. Unmerged
  work on `ui-rework` already uses some, so take them when each plan starts.
- The exact look of each page, following the existing settings pages.
