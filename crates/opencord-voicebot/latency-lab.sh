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
#   --bin DIR        where opencord-server and opencord-voicebot are
#                    (default target/release)
#   --keep           keep the lab's folder (logs, data) afterwards
#
# Build first:  cargo build --release -p opencord-server -p opencord-voicebot
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
seconds=40 song="" stagger=0 rejoin="" bin="$root/target/release" keep=0
members=() outages=() spike=""
while (($#)); do
  case $1 in
    --seconds) seconds=$2; shift 2 ;;
    --song) song=$(realpath "$2"); shift 2 ;;
    --stagger) stagger=$2; shift 2 ;;
    --rejoin) rejoin=$2; shift 2 ;;
    --outage) outages+=("$2"); shift 2 ;;
    --spike) spike=$2; shift 2 ;;
    --bin) bin=$(realpath "$2"); shift 2 ;;
    --keep) keep=1; shift ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) members+=("$1"); shift ;;
  esac
done
((${#members[@]})) || members=(near1:10:2:0 near2:12:3:0 far1:75:10:1 far2:60:15:0.5)

# Once more inside a user and network namespace of its own.
if [[ -z ${LAB_INSIDE:-} ]]; then
  export LAB_INSIDE=1
  args=(--seconds "$seconds" --stagger "$stagger" --bin "$bin")
  [[ -n $song ]] && args+=(--song "$song")
  [[ -n $rejoin ]] && args+=(--rejoin "$rejoin")
  for outage in "${outages[@]}"; do args+=(--outage "$outage"); done
  [[ -n $spike ]] && args+=(--spike "$spike")
  ((keep)) && args+=(--keep)
  exec unshare -rnm --propagation private "$0" "${args[@]}" "${members[@]}"
fi

lab=$(mktemp -d "${TMPDIR:-/tmp}/latency-lab.XXXXXX")
cleanup() {
  jobs -p | xargs -r kill 2>/dev/null || true
  wait 2>/dev/null || true
  if ((keep)); then echo "lab folder: $lab"; else rm -rf "$lab"; fi
}
trap cleanup EXIT

mount -t tmpfs none /run/netns 2>/dev/null || { mkdir -p /run/netns; mount -t tmpfs none /run/netns; }
ip link set lo up
ip link add br0 type bridge
ip link set br0 up

# The server's namespace and link: no impairment of its own.
attach() { # name address
  ip netns add "$1"
  ip link add "h$1" type veth peer name eth0 netns "$1"
  ip link set "h$1" master br0 up
  ip netns exec "$1" ip link set lo up
  ip netns exec "$1" ip addr add "$2/24" dev eth0
  ip netns exec "$1" ip link set eth0 up
}
attach srv 10.77.0.1

netem() { # delay jitter loss
  local spec=(delay "${1}ms")
  [[ $2 != 0 ]] && spec+=("${2}ms" distribution normal)
  [[ $3 != 0 ]] && spec+=(loss "${3}%")
  echo "${spec[@]}"
}

i=0
for member in "${members[@]}"; do
  IFS=: read -r name delay jitter loss <<<"$member"
  i=$((i + 1))
  attach "$name" "10.77.0.$((i + 1))"
  # Both ways: leaving the member, and coming to it.
  # shellcheck disable=SC2046
  ip netns exec "$name" tc qdisc add dev eth0 root netem $(netem "$delay" "$jitter" "$loss") limit 10000
  # shellcheck disable=SC2046
  tc qdisc add dev "h$name" root netem $(netem "$delay" "$jitter" "$loss") limit 10000
done

mkdir -p "$lab/srv"
cat >"$lab/srv/opencord.toml" <<EOF
[server]
bind = "10.77.0.1:7710"
public_host = "10.77.0.1"
data_dir = "$lab/srv/data"
name = "Latency lab"

[log]
filter = "info"

[voice]
enabled = true
mode = "embedded"
udp_port = 7711
public_address = "10.77.0.1"

[music]
enabled = true
audio_udp_port = 7712
EOF
ip netns exec srv "$bin/opencord-server" -c "$lab/srv/opencord.toml" run >"$lab/server.log" 2>&1 &
for _ in $(seq 100); do
  grep -q 'claim_token' "$lab/server.log" 2>/dev/null && break
  sleep 0.1
done
claim=$(grep -o 'claim_token=[A-Za-z0-9_-]*' "$lab/server.log" | head -1 | cut -d= -f2)
[[ -n $claim ]] || { echo "the server did not start:"; cat "$lab/server.log"; exit 1; }
invite=$("$bin/opencord-server" -c "$lab/srv/opencord.toml" invite create 2>/dev/null | tail -1)

echo "server 10.77.0.1:7710; members:"
for member in "${members[@]}"; do
  IFS=: read -r name delay jitter loss <<<"$member"
  rtt=$(ip netns exec "$name" ping -c 5 -i 0.2 -q 10.77.0.1 | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p')
  echo "  $name: ${delay} ms ±${jitter} each way, ${loss}% loss; ping ${rtt} ms"
done

# Each member's tone: 300, 500, 700... Hz, all listened for.
tones=()
for ((n = 0; n < ${#members[@]}; n++)); do tones+=($((300 + 200 * n))); done
listen=$(IFS=,; echo "${tones[*]}")

bot() { # name tone seconds extra...
  local name=$1 tone=$2 secs=$3
  shift 3
  ip netns exec "$name" "$bin/opencord-voicebot" --server "$server" --name "$name" \
    --tone "$tone" --listen-for "$listen" --playout --seconds "$secs" "$@"
}

n=0
bots=()
for member in "${members[@]}"; do
  IFS=: read -r name _ <<<"$member"
  extra=()
  if ((n == 0)); then
    server="10.77.0.1:7710" extra+=(--claim "$claim")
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
if [[ -n $spike ]]; then
  IFS=: read -r extra every for <<<"$spike"
  for member in "${members[@]}"; do
    IFS=: read -r name delay jitter loss <<<"$member"
    ((delay >= 40)) || continue
    (
      while sleep "$every"; do
        # shellcheck disable=SC2046
        ip netns exec "$name" tc qdisc change dev eth0 root netem $(netem $((delay + extra)) "$jitter" "$loss") limit 10000
        # shellcheck disable=SC2046
        tc qdisc change dev "h$name" root netem $(netem $((delay + extra)) "$jitter" "$loss") limit 10000
        sleep "$(awk "BEGIN { print $for / 1000 }")"
        # shellcheck disable=SC2046
        ip netns exec "$name" tc qdisc change dev eth0 root netem $(netem "$delay" "$jitter" "$loss") limit 10000
        # shellcheck disable=SC2046
        tc qdisc change dev "h$name" root netem $(netem "$delay" "$jitter" "$loss") limit 10000
      done
    ) &
  done
fi
wait "${bots[@]}" || true

for log in "$lab"/*.log; do
  [[ $log == */server.log ]] && continue
  echo "== $(basename "$log" .log)"
  grep -E '^(joined|playing|user|stream|playout|round)' "$log" || cat "$log"
done
echo "== server warnings"
grep -E 'WARN|ERROR' "$lab/server.log" | tail -20 || true
