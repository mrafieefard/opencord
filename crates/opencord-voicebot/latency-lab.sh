#!/usr/bin/env bash
# A voice call with members far apart, on this machine, without root: a
# server and one voicebot per member, each in its own network namespace
# whose link to the server has its own delay, jitter and loss (tc netem in
# a user namespace). Every bot plays its own tone and reports, for each
# voice and the music, what reached it and how the app would play it.
#
#   crates/opencord-voicebot/latency-lab.sh [options] [member ...]
#
# A member is NAME:DELAY:JITTER:LOSS, each way, in ms, ms and percent; the
# round trip is twice the delay. The default call:
#
#   near1:10:2:0  near2:12:3:0  far1:75:10:1  far2:60:15:0.5
#
# Options:
#   --seconds N      how long the bots stay (default 40)
#   --song FILE      the first member plays this song once joined
#   --stagger MS     each member joins this much after the one before
#   --rejoin NAME    this member leaves and joins again halfway through
#   --spike MS:EVERY:FOR  every EVERY seconds, the links of members 40 ms
#                    or more away take MS ms longer for FOR ms, as a busy
#                    Wi-Fi or a long, congested route does
#   --outage NAME:AT:FOR  this member's network goes away AT seconds after
#                    the last member joined, for FOR seconds (repeatable)
#   --tcp NAME       this member's voicebot uses TCP only, as the app does
#                    with "High quality voice connection" off (repeatable)
#   --block-udp NAME[:AT[:FOR]]  this member's UDP is dropped, silently, as
#                    at a firewall: from the start, or AT seconds after the
#                    last member joined, and, with FOR, for FOR seconds
#                    (repeatable). TCP is not touched. Such a member's link
#                    is a tc prio qdisc: its delay, jitter and loss are on
#                    band 1:1, blocked UDP goes to band 1:4 (loss 100%)
#   --rate NAME:KBIT  this member's link carries at most KBIT kbit/s each
#                    way, with a short queue (50 packets) (repeatable)
#   --bot NAME:ARGS  more options for this member's voicebot, as words, like
#                    "near1:--screen 720p30" (repeatable)
#   --bin DIR        where opencord-server and opencord-voicebot are
#                    (default target/release)
#   --keep           keep the lab's folder (logs, data) afterwards
#   --dir DIR        the lab's folder, kept afterwards (default: a new
#                    temporary one)
#   --port P         the server's port (default 7710); its voice and music
#                    UDP ports are P+1 and P+2
#   --net N          the lab's addresses are 10.77.N.x (default 0), so labs
#                    started side by side in one network (LAB_INSIDE=1, the
#                    namespace and bridge br0 made by the caller) don't meet
#   --tone-base HZ   the first member's tone (default 300), 200 Hz apart
#   --listen-extra HZ  the bots also listen for this tone (repeatable)
#   --ready FILE     once the server is up, its invite link goes here
#   --timeline       the bots print when each voice starts and stops, and
#                    others' mute and deafen, in Unix milliseconds
#   --until FILE     the bots stop (and report) once FILE exists, before
#                    --seconds
#   --claim-out FILE the owner's claim token goes here, for the app, and no
#                    bot takes it
#
# Build first:  cargo build --release -p opencord-server -p opencord-voicebot
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
seconds=40 song="" stagger=0 rejoin="" bin="$root/target/release" keep=0
members=() outages=() spike="" dir="" port=7710 net=0 tone_base=300
extra_tones=() ready="" timeline=0 until="" claim_out=""
tcps=() blocks=() rates=() bots_args=()
while (($#)); do
  case $1 in
    --seconds) seconds=$2; shift 2 ;;
    --song) song=$(realpath "$2"); shift 2 ;;
    --stagger) stagger=$2; shift 2 ;;
    --rejoin) rejoin=$2; shift 2 ;;
    --outage) outages+=("$2"); shift 2 ;;
    --spike) spike=$2; shift 2 ;;
    --tcp) tcps+=("$2"); shift 2 ;;
    --block-udp) blocks+=("$2"); shift 2 ;;
    --rate) rates+=("$2"); shift 2 ;;
    --bot) bots_args+=("$2"); shift 2 ;;
    --bin) bin=$(realpath "$2"); shift 2 ;;
    --keep) keep=1; shift ;;
    --dir) dir=$(realpath -m "$2"); keep=1; shift 2 ;;
    --port) port=$2; shift 2 ;;
    --net) net=$2; shift 2 ;;
    --tone-base) tone_base=$2; shift 2 ;;
    --listen-extra) extra_tones+=("$2"); shift 2 ;;
    --ready) ready=$(realpath -m "$2"); shift 2 ;;
    --timeline) timeline=1; shift ;;
    --until) until=$(realpath -m "$2"); shift 2 ;;
    --claim-out) claim_out=$(realpath -m "$2"); shift 2 ;;
    -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) members+=("$1"); shift ;;
  esac
done
((${#members[@]})) || members=(near1:10:2:0 near2:12:3:0 far1:75:10:1 far2:60:15:0.5)

# The new options are checked before anything is made.
fail() { echo "latency-lab: $*" >&2; exit 2; }
is_member() { # name
  local member
  for member in "${members[@]}"; do [[ ${member%%:*} == "$1" ]] && return 0; done
  return 1
}
is_number() { [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]]; }
for name in "${tcps[@]}"; do
  is_member "$name" || fail "--tcp $name: no member of that name"
done
for spec in "${blocks[@]}"; do
  IFS=: read -r name at for extra <<<"$spec"
  is_member "$name" || fail "--block-udp $spec: no member named '$name'"
  [[ -z $extra ]] || fail "--block-udp $spec: expected NAME[:AT[:FOR]]"
  [[ -z $at ]] || is_number "$at" || fail "--block-udp $spec: AT is seconds, like 20 or 7.5"
  [[ -z $for ]] || is_number "$for" || fail "--block-udp $spec: FOR is seconds, like 10"
  [[ -z $for || -n $at ]] || fail "--block-udp $spec: FOR needs AT (NAME:AT:FOR)"
done
for spec in "${bots_args[@]}"; do
  [[ $spec == *:?* ]] || fail "--bot $spec: expected NAME:ARGS"
  is_member "${spec%%:*}" || fail "--bot $spec: no member named '${spec%%:*}'"
done
for spec in "${rates[@]}"; do
  IFS=: read -r name kbit extra <<<"$spec"
  is_member "$name" || fail "--rate $spec: no member named '$name'"
  [[ -z $extra && $kbit =~ ^[1-9][0-9]*$ ]] || fail "--rate $spec: expected NAME:KBIT, KBIT a whole number above 0"
done

# Once more inside a user and network namespace of its own.
if [[ -z ${LAB_INSIDE:-} ]]; then
  export LAB_INSIDE=1
  args=(--seconds "$seconds" --stagger "$stagger" --bin "$bin")
  [[ -n $song ]] && args+=(--song "$song")
  [[ -n $rejoin ]] && args+=(--rejoin "$rejoin")
  for outage in "${outages[@]}"; do args+=(--outage "$outage"); done
  [[ -n $spike ]] && args+=(--spike "$spike")
  for name in "${tcps[@]}"; do args+=(--tcp "$name"); done
  for spec in "${blocks[@]}"; do args+=(--block-udp "$spec"); done
  for spec in "${rates[@]}"; do args+=(--rate "$spec"); done
  for spec in "${bots_args[@]}"; do args+=(--bot "$spec"); done
  ((keep)) && args+=(--keep)
  [[ -n $dir ]] && args+=(--dir "$dir")
  args+=(--port "$port" --net "$net" --tone-base "$tone_base")
  for tone in "${extra_tones[@]}"; do args+=(--listen-extra "$tone"); done
  [[ -n $ready ]] && args+=(--ready "$ready")
  ((timeline)) && args+=(--timeline)
  [[ -n $until ]] && args+=(--until "$until")
  [[ -n $claim_out ]] && args+=(--claim-out "$claim_out")
  exec unshare -rnm --propagation private "$0" "${args[@]}" "${members[@]}"
fi

if [[ -n $dir ]]; then
  mkdir -p "$dir"
  lab=$dir
else
  lab=$(mktemp -d "${TMPDIR:-/tmp}/latency-lab.XXXXXX")
fi
cleanup() {
  jobs -p | xargs -r kill 2>/dev/null || true
  wait 2>/dev/null || true
  if ((keep)); then echo "lab folder: $lab"; else rm -rf "$lab"; fi
}
trap cleanup EXIT

# Once per network: another lab beside this one may have made them.
if ! mountpoint -q /run/netns; then
  mount -t tmpfs none /run/netns 2>/dev/null || { mkdir -p /run/netns; mount -t tmpfs none /run/netns; }
fi
ip link set lo up
if ! ip link show br0 >/dev/null 2>&1; then
  ip link add br0 type bridge
  ip link set br0 up
fi

# The server's namespace and link: no impairment of its own.
attach() { # name address
  ip netns add "$1"
  ip link add "h$1" type veth peer name eth0 netns "$1"
  ip link set "h$1" master br0 up
  ip netns exec "$1" ip link set lo up
  ip netns exec "$1" ip addr add "$2/16" dev eth0
  ip netns exec "$1" ip link set eth0 up
}
srv="srv$port" address="10.77.$net.1"
attach "$srv" "$address"

declare -A blocked=() rated=() forced_tcp=()
for name in "${tcps[@]}"; do forced_tcp[$name]=1; done
for spec in "${blocks[@]}"; do blocked[${spec%%:*}]=1; done
for spec in "${rates[@]}"; do IFS=: read -r name kbit <<<"$spec"; rated[$name]=$kbit; done
declare -A bot_words=()
for spec in "${bots_args[@]}"; do bot_words[${spec%%:*}]+=" ${spec#*:}"; done

netem() { # name delay jitter loss: the words after "netem"
  local spec=(delay "${2}ms")
  [[ $3 != 0 ]] && spec+=("${3}ms" distribution normal)
  [[ $4 != 0 ]] && spec+=(loss "${4}%")
  if [[ -n ${rated[$1]:-} ]]; then
    spec+=(rate "${rated[$1]}kbit" limit 50)
  else
    spec+=(limit 10000)
  fi
  echo "${spec[@]}"
}

# A member's netem, on both ends of its link. Most members have it at the
# root; one with --block-udp has a prio qdisc there and it is band 1:1's,
# so blocking UDP can send it to band 1:4 instead.
link_netem() { # add|change name netem-words...
  local verb=$1 name=$2 where=(root)
  shift 2
  [[ -n ${blocked[$name]:-} ]] && where=(parent 1:1 handle 10:)
  ip netns exec "$name" tc qdisc "$verb" dev eth0 "${where[@]}" netem "$@"
  tc qdisc "$verb" dev "h$name" "${where[@]}" netem "$@"
}
# Packets of a blocked member's UDP vanish, with no answer, as at a firewall.
block_udp() { # name
  ip netns exec "$1" tc filter add dev eth0 parent 1: protocol ip prio 1 u32 match ip protocol 17 0xff flowid 1:4
  tc filter add dev "h$1" parent 1: protocol ip prio 1 u32 match ip protocol 17 0xff flowid 1:4
}
unblock_udp() { # name
  ip netns exec "$1" tc filter del dev eth0 parent 1: protocol ip prio 1
  tc filter del dev "h$1" parent 1: protocol ip prio 1
}

i=0
for member in "${members[@]}"; do
  IFS=: read -r name delay jitter loss <<<"$member"
  i=$((i + 1))
  attach "$name" "10.77.$net.$((i + 1))"
  if [[ -n ${blocked[$name]:-} ]]; then
    for end in "ip netns exec $name tc qdisc add dev eth0" "tc qdisc add dev h$name"; do
      # shellcheck disable=SC2086
      $end root handle 1: prio bands 4 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
      # shellcheck disable=SC2086
      $end parent 1:4 handle 40: netem loss 100%
    done
  fi
  # Both ways: leaving the member, and coming to it.
  # shellcheck disable=SC2046
  link_netem add "$name" $(netem "$name" "$delay" "$jitter" "$loss")
done
# Blocked from the start: those with no AT.
for spec in "${blocks[@]}"; do
  IFS=: read -r name at _ <<<"$spec"
  [[ -n $at ]] || block_udp "$name"
done

mkdir -p "$lab/srv"
cat >"$lab/srv/opencord.toml" <<EOF
[server]
bind = "$address:$port"
public_host = "$address"
data_dir = "$lab/srv/data"
name = "Latency lab"

[log]
filter = "info"

[voice]
enabled = true
mode = "embedded"
udp_port = $((port + 1))
public_address = "$address"

[music]
enabled = true
audio_udp_port = $((port + 2))
EOF
ip netns exec "$srv" "$bin/opencord-server" -c "$lab/srv/opencord.toml" run >"$lab/server.log" 2>&1 &
for _ in $(seq 100); do
  grep -q '?claim=' "$lab/server.log" 2>/dev/null && break
  sleep 0.1
done
claim=$(grep -o '[?]claim=[A-Za-z0-9]*' "$lab/server.log" | head -1 | cut -d= -f2)
[[ -n $claim ]] || { echo "the server did not start:"; cat "$lab/server.log"; exit 1; }
invite=$("$bin/opencord-server" -c "$lab/srv/opencord.toml" invite create 2>/dev/null | tail -1)
[[ -n $claim_out ]] && echo "$claim" >"$claim_out"
[[ -n $ready ]] && echo "$invite" >"$ready"

echo "server $address:$port; members:"
for member in "${members[@]}"; do
  IFS=: read -r name delay jitter loss <<<"$member"
  rtt=$(ip netns exec "$name" ping -c 5 -i 0.2 -q "$address" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p')
  echo "  $name: ${delay} ms ±${jitter} each way, ${loss}% loss; ping ${rtt} ms"
done

# Each member's tone: 300, 500, 700... Hz (from --tone-base), all
# listened for, with any --listen-extra.
tones=()
for ((n = 0; n < ${#members[@]}; n++)); do tones+=($((tone_base + 200 * n))); done
listen=$(IFS=,; echo "${tones[*]} ${extra_tones[*]}" | tr ' ' ',' | sed 's/,*$//')

bot() { # name tone seconds extra...
  local name=$1 tone=$2 secs=$3
  shift 3
  ip netns exec "$name" "$bin/opencord-voicebot" --server "$server" --name "$name" \
    --tone "$tone" --listen-for "$listen" --playout --seconds "$secs" "${timeline_arg[@]}" "$@"
}
timeline_arg=()
((timeline)) && timeline_arg=(--timeline)
[[ -n $until ]] && timeline_arg+=(--until "$until")

n=0
bots=()
for member in "${members[@]}"; do
  IFS=: read -r name _ <<<"$member"
  extra=()
  [[ -n ${forced_tcp[$name]:-} ]] && extra+=(--tcp)
  if [[ -n ${bot_words[$name]:-} ]]; then
    read -ra words <<<"${bot_words[$name]}"
    extra+=("${words[@]}")
  fi
  if ((n == 0)) && [[ -z $claim_out ]]; then
    server="$address:$port" extra+=(--claim "$claim")
    [[ -n $song ]] && extra+=(--play-song "$song")
  else
    server=$invite
  fi
  if [[ $name == "$rejoin" ]]; then
    half=$((seconds / 2))
    (
      bot "$name" "${tones[$n]}" "$half" "${extra[@]}" >"$lab/$name.1.log" 2>&1
      bot "$name" "${tones[$n]}" "$((seconds - half))" "${extra[@]}" >"$lab/$name.2.log" 2>&1
    ) &
  else
    bot "$name" "${tones[$n]}" "$seconds" "${extra[@]}" >"$lab/$name.log" 2>&1 &
  fi
  bots+=($!)
  # The owner first: the others join a server that has an owner.
  ((n == 0)) && sleep 3
  ((stagger)) && sleep "$(awk "BEGIN { print $stagger / 1000 }")"
  n=$((n + 1))
done
for outage in "${outages[@]}"; do
  IFS=: read -r name at for <<<"$outage"
  (
    sleep "$at"
    echo "outage: $name off for ${for}s"
    ip link set "h$name" down
    sleep "$for"
    ip link set "h$name" up
  ) &
done
for spec in "${blocks[@]}"; do
  IFS=: read -r name at for <<<"$spec"
  [[ -n $at ]] || continue
  (
    sleep "$at"
    block_udp "$name"
    echo "block-udp: $name's UDP dropped at $(date +%s%3N) ms"
    if [[ -n $for ]]; then
      sleep "$for"
      unblock_udp "$name"
      echo "block-udp: $name's UDP back at $(date +%s%3N) ms"
    fi
  ) &
done
if [[ -n $spike ]]; then
  IFS=: read -r extra every for <<<"$spike"
  for member in "${members[@]}"; do
    IFS=: read -r name delay jitter loss <<<"$member"
    ((delay >= 40)) || continue
    (
      while sleep "$every"; do
        # shellcheck disable=SC2046
        link_netem change "$name" $(netem "$name" $((delay + extra)) "$jitter" "$loss")
        sleep "$(awk "BEGIN { print $for / 1000 }")"
        # shellcheck disable=SC2046
        link_netem change "$name" $(netem "$name" "$delay" "$jitter" "$loss")
      done
    ) &
  done
fi
wait "${bots[@]}" || true

for log in "$lab"/*.log; do
  [[ $log == */server.log ]] && continue
  echo "== $(basename "$log" .log)"
  grep -E '^(joined|playing|user|stream|playout|round|path)' "$log" || cat "$log"
done
echo "== server warnings"
grep -E 'WARN|ERROR' "$lab/server.log" | tail -20 || true
