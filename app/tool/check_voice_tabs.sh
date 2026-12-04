#!/usr/bin/env bash
# Voice tabs' live check (plan Task 18): the real app
# (integration_test/voice_tabs_test.dart) in two calls on two servers. Each
# server is a latency lab (crates/opencord-voicebot/latency-lab.sh) with
# four voicebots, two near (10-25 ms) and two far (60-75 ms, jitter, loss,
# --spike). The app has its own link: 15 ms to server A, 70 ms to B.
#
# Kept away from this machine: the app draws on a virtual display (Xvfb,
# X11 forced), talks to a D-Bus and keyring of its own, keeps its data in
# the work folder, and plays into and listens to two null sinks of its own
# (its microphone plays a 1 kHz tone). The defaults stay as they were; the
# sinks go at the end. Nothing is typed into this desktop: the test sends
# keys inside the app.
#
#   app/tool/check_voice_tabs.sh [work folder]
#
# Needs target/release/opencord-server and opencord-voicebot (built with
# CARGO_BUILD_JOBS=4 if missing), Xvfb, gnome-keyring, pactl and paplay.
set -euo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="$(dirname "$app")"
lab="$repo/crates/opencord-voicebot/latency-lab.sh"

if [[ -z ${T18_INSIDE:-} ]]; then
  work="$(realpath -m "${1:-$(mktemp -d)}")"
  mkdir -p "$work"
  echo "work folder: $work"
  # shellcheck source=/dev/null
  source "$repo/.superpowers/sdd/media/env.sh"
  export CARGO_BUILD_JOBS=4
  if [[ ! -x $repo/target/release/opencord-server || ! -x $repo/target/release/opencord-voicebot ]]; then
    cargo build --release --locked -p opencord-server -p opencord-voicebot
  fi

  mic="t18_mic_$$" out="t18_out_$$"
  default_sink="$(pactl get-default-sink)"
  default_source="$(pactl get-default-source)"
  modules=()
  for sink in "$mic" "$out"; do
    modules+=("$(pactl load-module module-null-sink sink_name="$sink" \
      channels=1 rate=48000 sink_properties=device.description="$sink")")
  done
  tone_pid=""
  finish() {
    [[ -n $tone_pid ]] && kill "$tone_pid" 2>/dev/null || true
    for module in "${modules[@]}"; do
      pactl unload-module "$module" 2>/dev/null || true
    done
    echo "defaults: sink $(pactl get-default-sink), source $(pactl get-default-source)"
  }
  trap finish EXIT
  [[ $(pactl get-default-sink) == "$default_sink" && $(pactl get-default-source) == "$default_source" ]] ||
    { echo "a null sink became a default; stopping" >&2; exit 1; }

  # The app's microphone: a 1 kHz tone at -12 dBFS, over and over.
  python3 -I - "$work/tone.wav" <<'PY'
import math, struct, sys, wave
with wave.open(sys.argv[1], "wb") as out:
    out.setnchannels(1)
    out.setsampwidth(2)
    out.setframerate(48000)
    out.writeframes(b"".join(
        struct.pack("<h", int(0.25 * 32767 * math.sin(2 * math.pi * 1000 * n / 48000)))
        for n in range(48000 * 30)))
PY
  (while :; do paplay --device="$mic" "$work/tone.wav" || exit; done) &
  tone_pid=$!

  touch "$work/started"
  export T18_INSIDE=1 T18_WORK="$work" T18_MIC="$mic" T18_OUT="$out"
  export T18_UID="$(id -u)" T18_GID="$(id -g)"
  status=0
  xvfb-run -a -s "-screen 0 1600x1000x24" \
    unshare -rnm --propagation private "$0" || status=$?
  # The test's profile lives only in the work folder.
  found="$(find "${XDG_DATA_HOME:-$HOME/.local/share}" "${XDG_CONFIG_HOME:-$HOME/.config}" \
    "${XDG_CACHE_HOME:-$HOME/.cache}" -path '*opencord*' -name 'e2e_voice_tabs*' 2>/dev/null || true)"
  if [[ -n $found ]]; then
    echo "!!! the test's profile is outside the work folder:" >&2
    echo "$found" >&2
    status=1
  else
    echo "the test's profile: only in $(find "$work/xdg" -name 'e2e_voice_tabs' -type d)"
  fi
  python3 -I "$app/tool/voice_tabs_report.py" "$work" || status=$?
  exit "$status"
fi

# Inside: root of a user and network namespace of its own, on Xvfb.
work=$T18_WORK
mount -t tmpfs none /run/netns 2>/dev/null || { mkdir -p /run/netns; mount -t tmpfs none /run/netns; }
ip link set lo up
ip link add br0 type bridge
ip link set br0 up

common=(--timeline --until "$work/stop" --seconds 1800 --spike 120:8:600)
LAB_INSIDE=1 "$lab" "${common[@]}" --port 7710 --net 0 --dir "$work/labA" \
  --ready "$work/inviteA" --tone-base 300 --listen-extra 1000 \
  a_near1:10:2:0 a_near2:22:4:0.5 a_far1:75:10:1 a_far2:62:15:0.5 \
  >"$work/labA.out" 2>&1 &
labA=$!
LAB_INSIDE=1 "$lab" "${common[@]}" --port 7720 --net 1 --dir "$work/labB" \
  --ready "$work/inviteB" --tone-base 1300 --listen-extra 1000 \
  b_near1:12:3:0 b_near2:18:3:0 b_far1:70:10:1 b_far2:65:12:0.5 \
  >"$work/labB.out" 2>&1 &
labB=$!
for _ in $(seq 300); do
  [[ -s $work/inviteA && -s $work/inviteB ]] && break
  sleep 0.2
done
[[ -s $work/inviteA && -s $work/inviteB ]] || { echo "the labs didn't start"; cat "$work"/lab?.out; exit 1; }

# The app's link: 15 ms ±3 to A, 70 ms ±10 with 1 % loss to B, each way.
ip netns add app
ip link add happ type veth peer name eth0 netns app
ip link set happ master br0 up
ip netns exec app ip link set lo up
ip netns exec app ip addr add 10.77.9.2/16 dev eth0
ip netns exec app ip link set eth0 up
shape() { # netns-or-empty device match
  local run=() dev=$2 match=$3
  [[ -n $1 ]] && run=(ip netns exec "$1")
  "${run[@]}" tc qdisc add dev "$dev" root handle 1: prio bands 3 priomap 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
  "${run[@]}" tc qdisc add dev "$dev" parent 1:1 handle 10: netem delay 15ms 3ms distribution normal limit 10000
  "${run[@]}" tc qdisc add dev "$dev" parent 1:2 handle 20: netem delay 70ms 10ms distribution normal loss 1% limit 10000
  "${run[@]}" tc filter add dev "$dev" parent 1: protocol ip u32 match ip "$match" 10.77.0.1/32 flowid 1:1
  "${run[@]}" tc filter add dev "$dev" parent 1: protocol ip u32 match ip "$match" 10.77.1.1/32 flowid 1:2
}
shape app eth0 dst
shape "" happ src
for server in 10.77.0.1 10.77.1.1; do
  echo "app to $server: $(ip netns exec app ping -c 5 -i 0.2 -q "$server" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p') ms"
done | tee "$work/app-ping.txt"

# The test asks for B's link to be cut and restored.
(
  while :; do
    if [[ -e $work/cut && ! -e $work/cut.done ]]; then
      ip netns exec app ip route add blackhole 10.77.1.1/32
      echo "cut $(date +%s%3N)" >>"$work/link.txt"
      touch "$work/cut.done"
    fi
    if [[ -e $work/restore && ! -e $work/restore.done ]]; then
      ip netns exec app ip route del blackhole 10.77.1.1/32
      echo "restore $(date +%s%3N)" >>"$work/link.txt"
      touch "$work/restore.done"
    fi
    sleep 0.1
  done
) &
link=$!

mkdir -p "$work/run" "$work/xdg/data" "$work/xdg/config" "$work/xdg/cache" "$work/keyring"
chmod 700 "$work/run"
cat >"$work/bus.conf" <<EOF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:dir=$work/run</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
EOF
cat >"$work/test.sh" <<EOF
set -euo pipefail
echo -n e2e | XDG_RUNTIME_DIR="$work/run" XDG_DATA_HOME="$work/keyring" \
  gnome-keyring-daemon --unlock --components=secrets \
  --control-directory="$work/run/keyring" --daemonize >/dev/null
source "$repo/.superpowers/sdd/media/env.sh"
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11 CARGO_NET_OFFLINE=true CARGO_BUILD_JOBS=4
export XDG_DATA_HOME="$work/xdg/data" XDG_CONFIG_HOME="$work/xdg/config" XDG_CACHE_HOME="$work/xdg/cache"
cd "$app"
flutter test integration_test/voice_tabs_test.dart -d linux --no-pub \
  --dart-define=OPENCORD_E2E_INVITE_A="\$(cat "$work/inviteA")" \
  --dart-define=OPENCORD_E2E_INVITE_B="\$(cat "$work/inviteB")" \
  --dart-define=OPENCORD_E2E_MIC="$T18_MIC" \
  --dart-define=OPENCORD_E2E_OUT="$T18_OUT" \
  --dart-define=OPENCORD_E2E_WORK="$work"
EOF
status=0
ip netns exec app unshare -U --map-user="$T18_UID" --map-group="$T18_GID" -- \
  dbus-run-session --config-file="$work/bus.conf" -- bash "$work/test.sh" \
  >"$work/test.out" 2>&1 || status=$?
echo "test exit $status"
touch "$work/stop"
kill "$link" 2>/dev/null || true
wait "$labA" "$labB" || true
exit "$status"
