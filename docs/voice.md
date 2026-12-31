# Voice and video

How Opencord carries voice, cameras and screen shares, which ports it uses, and how to host it behind a home router. The decisions behind it are in `docs/decisions.md` (D24 to D36); the measurements are in `docs/performance.md`.

## How it fits together

```
 app ──TLS WebSocket──► main server (7710/tcp)      chat, voice states, who may do what
  │                         │
  │                         └── control channel ──► voice node   (inside the server, or
  │                                                  on its own machine: 7712/tcp)
  ├──TLS WebSocket──► voice gateway (/voice on the node's port)   joining a call
  └──DTLS-SRTP over UDP──► voice node's SFU (7711/udp)            the media itself
```

- **Main server.** Joining a voice channel is a request on the main gateway. The server checks permissions (Connect, Speak, Video, Stream and so on), records the voice state, and answers with where to connect: a voice node, and a token signed with its voice-signing key that is good for 60 seconds, once. Server mute, deafen, move, disconnect and AFK moves all happen here, and the node is told.
- **Voice node.** A selective forwarding unit (SFU) built on str0m. It never decodes anything: it forwards each person's Opus audio to the others in their channel, and each camera's and screen share's H.264 layers to whoever watches, choosing for each receiver the layer that fits their tile and their downlink. A server has its own node inside it; more nodes can run on other machines (README, "Voice on other machines"), and a call moves to another node if its node stops.
- **App.** A Rust media engine: capture, echo cancellation, noise suppression, Opus, the jitter buffer and mixer, hardware video encoding and decoding, and the transport. Flutter only draws the textures the engine fills.

Media is encrypted in transit (DTLS-SRTP), but the voice node can read it, as on Discord before its DAVE protocol. The app shows no lock for voice. End-to-end encryption has hooks in place (a frame transform on both sides) and comes later.

## Ports

| Port | Protocol | What | Needed for |
|---|---|---|---|
| 7710 | TCP | The main gateway (TLS WebSocket), the media HTTP endpoints, and the embedded node's voice gateway at `/voice` | Everything |
| 7711 | UDP | Voice, camera and screen share media to and from the embedded node | Calls |
| 7712 | TCP | An external voice node's voice gateway | Only with external nodes |
| 7711 | UDP | An external voice node's media | Only with external nodes |
| 7713 | UDP | Music audio from Lavalink to an external voice node | Only with `[music]` on there (`docs/music.md`) |

The main port is `bind` under `[server]` in `opencord.toml` (or `OPENCORD_BIND`). The voice and music ports are set in the app, under Server settings → Voice & video (`voice.udp_port`) and Music (`music.audio_udp_port`), or with `OPENCORD_VOICE_UDP_PORT` and `OPENCORD_MUSIC_UDP_PORT`, which the app then shows as set by the environment. The node's own ports are in its `opencord-voice-node.toml`. A new voice or music port applies when local voice next starts: at a restart, or by turning **Local voice server** off and on.

## Hosting at home, behind a router

1. **Forward the ports** on the router to the server's machine: 7710 TCP and 7711 UDP. Without the UDP port, people join the voice channel but hear nothing; the app's voice panel stays on "Connecting" and then says it found no route.
2. **Set the public host.** The public host (Server settings → Domains & network → Invite address, key `server.public_host`, or `OPENCORD_PUBLIC_HOST`) is the name or address people reach the server at, from outside: a domain pointing at your home address, or the address itself. It goes into invite links and the TLS certificate.
3. **Media follows the main connection.** With the voice address on `auto` (the default; Voice & video → Voice address, key `voice.public_address`, or `OPENCORD_VOICE_PUBLIC_ADDRESS`), the app sends media to the host it used to reach the server, so whatever name works for chat works for voice. Change the voice address only when media must go somewhere else.
4. **People on your own network.** Many home routers do not let a device reach the house's public address from inside ("NAT loopback" or "hairpin NAT"). If friends outside can talk but you cannot from home, add the server from home by its local address (for example `192.168.1.20:7710`) instead.
5. **A slow upload.** `max_egress_mbps` under `[voice]` has no effect: no code limits anything by it, so it caps nothing. A file that has it still loads, and the server logs `voice.max_egress_mbps in the config file has no effect` at start when its value is not 0.

There is no relay over TCP or TURN yet, so a network that blocks all UDP (some offices, some hotel Wi-Fi) cannot join calls.

## Docker

`deploy/` has a Dockerfile, a compose file and a systemd unit. Each release publishes the server's image as `ghcr.io/mrafieefard/opencord-server` (`latest` for stable, `beta` and `canary` for those channels; docs/releasing.md), which the compose file runs. In `deploy/`:

```bash
echo OPENCORD_PUBLIC_HOST=chat.example.com > .env
docker compose up -d
docker compose logs | grep claim_token
```

The compose file publishes 7710/tcp and 7711/udp, and keeps the config, database, certificate and keys in the `opencord-data` volume. Add the server in the app with the claim token from the log to become its owner, then make invites for others with `docker compose exec opencord opencord-server invite create`.

## The local voice server

Server settings → Voice & video starts with **Local voice server** ("Runs voice on this server. Turn it off to use only your other voice nodes."). It is the node and the music bridge inside the server (key `voice.local`).

- **Off and on at once.** The switch needs no restart. Turning it off stops the node and the bridge and lets go of their UDP ports; people in its calls keep their voice states and are placed on another node, or wait for one. Turning it on starts them again and places the waiting people back on it, and their music sessions are told too, so music comes back after off and on. Turning it off asks first: "Nobody can join a call until another voice node connects."
- **A taken port.** If the voice port can't be had, the switch is refused with the reason: `UDP port {port} is already in use on the server.`, `The server isn't allowed to use UDP port {port}.`, or `Voice couldn't start on UDP port {port}: {error}`. The same happens at the server's start, but then the server still starts, without local voice, logs an error and the page shows the reason. A taken voice port never stops the server, so the owner can open the page and pick another.
- **The music bridge.** If only the music port can't be had, voice keeps running without music, and the page shows the reason for the music port: the first two sentences above for a taken or forbidden port, otherwise `Music couldn't start on UDP port {port}: {error}`. No error shows while the music switch is off.
- **Ports apply when local voice next starts:** at a restart, or by turning the switch off and on.
- **The music bridge's public IPv4.** Lavalink on another machine is told the server's detected public IPv4. When a lookup finds no IPv4 (for example only an IPv6), the bridge keeps the last one it detected, and only then falls back to the voice address when that is an IP address.

### When no voice node is online

With voice on, other nodes listed in `opencord.toml` (`[[voice.external_nodes]]`) and the local voice server off, calls need an external node. If none has been online for 30 seconds, the server sends the owner one `ServerNotice` with the key `voice.offline`, the title "No voice node is online", the body "Nobody can join a call until one connects." and a **Turn on local voice** button. The wait starts over whenever those conditions stop holding: a node connects, local voice runs, or voice or its node list is switched off. A node connecting also allows the next notice. An owner who isn't connected then sees the same state on the Voice & video page.

## When a call does not work

- **The voice panel's bars.** In a call, the bars beside "Voice connected" show how the connection is doing; click "Voice connected" for a graph of the last five minutes of ping (the round trip to the node), with the average and last ping, packet loss and jitter.
- **No sound at all, "No route"**: UDP 7711 does not reach the node. Check the router's forwarding, the server machine's firewall, and that nothing else uses the port. Behind a tunnel or reverse proxy, voice goes to the server's public address instead (docs/domains.md, Cloudflare Tunnel): check that it is known under Domains & network → Public address.
- **Others hear you but you hear nothing, or the reverse**: check the devices under User settings → Voice & audio; the mic test plays back what is sent.
- **Video stays blurry**: the receiver's downlink, or the sender's uplink, is too small for the top layer. The server's screen share cap (Server settings → Voice & video) also limits quality.
- **A voicebot checks a server from the command line**: README, "Voice". Two bots in a channel each report what they heard from the other.

## Testing with far-away members

Every change to voice, music or connecting is tried with members far apart, not only on one machine: some at 15–25 ms from the server, some up to 150 ms, with jitter and some loss. `crates/opencord-voicebot/latency-lab.sh` does it without root: a server and one voicebot per member, each in a network namespace of its own whose link has its own delay, jitter and loss (`tc netem` in a user namespace).

```sh
cargo build --release -p opencord-server -p opencord-voicebot
crates/opencord-voicebot/latency-lab.sh --song some.mp3 --spike 150:5:400 \
  near1:10:2:0 near2:12:3:0 far1:75:10:3 far2:60:20:2
```

A member is `NAME:DELAY:JITTER:LOSS`, each way (the round trip is twice the delay). Every bot plays its own tone and reports, for each voice and the music, what reached it and how the app would play it (`--playout`: every packet through the app's jitter buffer): frames played, recovered by FEC, concealed, dropouts and late packets. `--spike` adds delay spikes to the far members, `--outage NAME:AT:FOR` takes a member's network away, `--rejoin NAME` has one leave and join again, and `--bin` runs other builds, to compare before and after.
