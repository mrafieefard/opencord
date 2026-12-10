#!/usr/bin/env bash
# Plugin pages' live check (smooth plugin pages plan, Task 13 steps 1-3):
# the real app (integration_test/plugin_pages_live_test.dart) on a latency
# lab's server (crates/opencord-voicebot/latency-lab.sh) with members near
# (10-12 ms each way) and far (60-65 ms each way, jitter, loss: up to
# about 150 ms round trip). The app's own
# link to the server is 10 ms each way. It runs three times on one profile:
# setup and the pages, then a restart, then the swap at twice the scale
# (GDK_SCALE=2: the 1280x800 window is 2560x1600 pixels).
#
# Kept away from this machine: the app draws on a virtual display (Xvfb,
# X11 forced), talks to a D-Bus and keyring of its own and keeps its data
# in the work folder. Its web pages reach the internet (the Zomboid Map's
# site) only through an HTTP proxy this script runs. Nothing is typed into
# this desktop: xdotool runs inside Xvfb only.
#
#   app/tool/check_plugin_pages.sh [work folder]
#
# Needs target/debug/opencord-server and opencord-voicebot, Xvfb, xdotool,
# ImageMagick's import, gnome-keyring, ncat and socat.
set -euo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="$(dirname "$app")"
lab="$repo/crates/opencord-voicebot/latency-lab.sh"
# The build environment, kept in the main checkout (also for a worktree).
env_sh="$(realpath -m "$(git -C "$repo" rev-parse --git-common-dir)/../.superpowers/sdd/media/env.sh")"

if [[ -z ${PP_INSIDE:-} ]]; then
  work="$(realpath -m "${1:-$(mktemp -d)}")"
  mkdir -p "$work"
  echo "work folder: $work"
  for plugin in page-counter zomboid-map; do
    case $plugin in
      page-counter) dir="$app/integration_test/plugins/page-counter" ;;
      zomboid-map) dir="${ZOMBOID_MAP_DIR:-/home/amin/dev/opencord-plugin/zomboid-map}" ;;
    esac
    rm -f "$work/$plugin.zip"
    (cd "$dir" && zip -qrX "$work/$plugin.zip" manifest.lua server web)
  done
  # The pages' way to the internet: an HTTP proxy here, reached from the
  # app's network namespace through a socket file.
  proxy_port=$((20000 + RANDOM % 20000))
  ncat --listen --keep-open --proxy-type http 127.0.0.1 "$proxy_port" &
  proxy=$!
  rm -f "$work/proxy.sock"
  socat "UNIX-LISTEN:$work/proxy.sock,fork" "TCP:127.0.0.1:$proxy_port" &
  bridge=$!
  trap 'kill $proxy $bridge 2>/dev/null || true' EXIT
  export PP_INSIDE=1 PP_WORK="$work" PP_UID="$(id -u)" PP_GID="$(id -g)"
  status=0
  xvfb-run -a -s "-screen 0 3840x2400x24" \
    unshare -rnm --propagation private "$0" || status=$?
  found="$(find "${XDG_DATA_HOME:-$HOME/.local/share}" "${XDG_CONFIG_HOME:-$HOME/.config}" \
    "${XDG_CACHE_HOME:-$HOME/.cache}" -path '*opencord*' -name 'e2e_plugin_pages*' 2>/dev/null || true)"
  if [[ -n $found ]]; then
    echo "!!! the test's profile is outside the work folder:" >&2
    echo "$found" >&2
    status=1
  fi
  for phase in first restart swap2x; do
    grep -q 'All tests passed' "$work/test-$phase.out" 2>/dev/null ||
      { echo "!!! phase $phase didn't pass" >&2; status=1; }
  done
  grep -h '^PP ' "$work"/test-*.out >"$work/record.txt" 2>/dev/null || true
  echo "record: $work/record.txt"
  exit "$status"
fi

# Inside: root of a user and network namespace of its own, on Xvfb.
work=$PP_WORK
# `ip netns` needs /run/netns. Where it doesn't exist (and /run isn't ours
# to write), a private /run is put in its place, keeping the host's
# user, dbus and systemd folders.
if ! mkdir -p /run/netns 2>/dev/null; then
  mkdir -p "$work/hostrun"
  mount --rbind /run "$work/hostrun"
  mount -t tmpfs none /run
  for dir in user dbus systemd; do
    [[ -e $work/hostrun/$dir ]] || continue
    mkdir -p "/run/$dir"
    mount --rbind "$work/hostrun/$dir" "/run/$dir"
  done
  mkdir -p /run/netns
fi
mount -t tmpfs none /run/netns
ip link set lo up
ip link add br0 type bridge
ip link set br0 up

LAB_INSIDE=1 "$lab" --bin "$repo/target/debug" --timeline --until "$work/stop" --seconds 3600 \
  --port 7710 --net 0 --dir "$work/lab" --ready "$work/invite" --claim-out "$work/claim" \
  near1:10:2:0 near2:12:3:0 far1:65:8:1 far2:60:10:0.5 \
  >"$work/lab.out" 2>&1 &
labpid=$!
for _ in $(seq 300); do
  [[ -s $work/invite && -s $work/claim ]] && break
  sleep 0.2
done
[[ -s $work/invite ]] || { echo "the lab didn't start"; cat "$work/lab.out"; exit 1; }

# The app's link: 10 ms ±2 each way.
ip netns add app
ip link add happ type veth peer name eth0 netns app
ip link set happ master br0 up
ip netns exec app ip link set lo up
ip netns exec app ip addr add 10.77.9.2/16 dev eth0
ip netns exec app ip link set eth0 up
ip netns exec app tc qdisc add dev eth0 root netem delay 10ms 2ms limit 10000
tc qdisc add dev happ root netem delay 10ms 2ms limit 10000
echo "app to the server: $(ip netns exec app ping -c 5 -i 0.2 -q 10.77.0.1 | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p') ms" |
  tee "$work/app-ping.txt"
grep -A6 '^server ' "$work/lab.out" | tee "$work/members.txt" || true

mkdir -p "$work/run" "$work/xdg/data" "$work/xdg/config" "$work/xdg/cache" "$work/keyring"
chmod 700 "$work/run"
cat >"$work/bus.conf" <<BUS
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
BUS
for phase in first restart swap2x; do
  scale=1
  [[ $phase == swap2x ]] && scale=2
  cat >"$work/test-$phase.sh" <<TEST
set -euo pipefail
echo -n e2e | XDG_RUNTIME_DIR="$work/run" XDG_DATA_HOME="$work/keyring" \
  gnome-keyring-daemon --unlock --components=secrets \
  --control-directory="$work/run/keyring" --daemonize >/dev/null
socat TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr "UNIX-CONNECT:$work/proxy.sock" &
[[ -f "$env_sh" ]] && source "$env_sh"
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11 GDK_SCALE=$scale CARGO_NET_OFFLINE=true CARGO_BUILD_JOBS=4
export XDG_DATA_HOME="$work/xdg/data" XDG_CONFIG_HOME="$work/xdg/config" XDG_CACHE_HOME="$work/xdg/cache"
export http_proxy=http://127.0.0.1:3128 https_proxy=http://127.0.0.1:3128
export no_proxy=10.77.0.0/16,127.0.0.1,localhost GIO_USE_PROXY_RESOLVER=libproxy
cd "$app"
flutter test integration_test/plugin_pages_live_test.dart -d linux --no-pub \
  --dart-define=OPENCORD_E2E_INVITE="\$(cat "$work/invite")" \
  --dart-define=OPENCORD_E2E_CLAIM="\$(cat "$work/claim")" \
  --dart-define=OPENCORD_E2E_PHASE=$phase \
  --dart-define=OPENCORD_E2E_WORK="$work" \
  --dart-define=OPENCORD_E2E_COUNTER_ZIP="$work/page-counter.zip" \
  --dart-define=OPENCORD_E2E_MAP_ZIP="$work/zomboid-map.zip"
TEST
done
status=0
for phase in first restart swap2x; do
  ip netns exec app unshare -U --map-user="$PP_UID" --map-group="$PP_GID" -- \
    dbus-run-session --config-file="$work/bus.conf" -- bash "$work/test-$phase.sh" \
    >"$work/test-$phase.out" 2>&1 || { status=$?; echo "phase $phase failed ($status)"; break; }
  echo "phase $phase passed"
done
touch "$work/stop"
wait "$labpid" || true
exit "$status"
