#!/usr/bin/env bash
# Runs a command with its own throwaway audio server: a PipeWire with one
# null sink and no hardware, its pulse server and a WirePlumber that only
# links streams to that sink. The command's sound goes nowhere; nothing
# touches the desktop's own audio server, and nothing reaches its speakers.
#
#   tests/audio/private-sink.sh <command> [args...]
#
# e.g. from app/:
#   ../tests/audio/private-sink.sh env -u WAYLAND_DISPLAY -u DISPLAY \
#     GDK_BACKEND=x11 xvfb-run -a flutter test \
#     integration_test/web_area_inside_test.dart -d linux
#
# The command runs with XDG_RUNTIME_DIR set to the private server's own
# directory, so PipeWire's and pulse's default sockets are the private
# ones, and WebKit's sandbox binds that pulse socket into the page's
# process. PULSE_SERVER and PIPEWIRE_REMOTE are unset: WebKitGTK 2.54.1
# aborts creating a sandboxed page when PULSE_SERVER starts with `unix:`.
# OC_TEST_AUDIO_SERVER names the private pulse server: the integration
# tests play sound only when it is set. Needs pipewire, pipewire-pulse's
# module, wireplumber 0.5 and pactl.
set -euo pipefail

if (($# == 0)); then
  echo "usage: $0 <command> [args...]" >&2
  exit 2
fi
for tool in pipewire wireplumber pactl; do
  command -v "$tool" >/dev/null || { echo "$0: $tool isn't installed" >&2; exit 2; }
done

dir="$(mktemp -d)"
run="$dir/run"
mkdir -m 700 "$run"
mkdir -p "$dir/config/wireplumber/wireplumber.conf.d" "$dir/state" "$dir/data"
pids=()
finish() {
  local pid
  for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2>/dev/null || true; done
  for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid" 2>/dev/null || true; done
  rm -rf "$dir"
}
trap finish EXIT
trap 'exit 130' INT TERM

# The server: no ALSA, no udev, no D-Bus; a driver and the null sink only.
cat > "$dir/server.conf" <<'EOF'
context.properties = { support.dbus = false core.daemon = true core.name = pipewire-0 }
context.spa-libs = {
    support.*       = support/libspa-support
    audio.convert.* = audioconvert/libspa-audioconvert
}
context.modules = [
    { name = libpipewire-module-protocol-native }
    { name = libpipewire-module-access }
    { name = libpipewire-module-metadata }
    { name = libpipewire-module-spa-node-factory }
    { name = libpipewire-module-client-node }
    { name = libpipewire-module-adapter }
    { name = libpipewire-module-link-factory }
]
context.objects = [
    { factory = spa-node-factory
      args = { factory.name = support.node.driver node.name = Dummy-Driver priority.driver = 20000 } }
    { factory = adapter
      args = {
        factory.name     = support.null-audio-sink
        node.name        = opencord-test-sink
        node.description = "Opencord test sink"
        media.class      = Audio/Sink
        audio.position   = "FL,FR"
        object.linger    = true
        adapter.auto-port-config = { mode = dsp monitor = true position = preserve }
      } }
]
EOF

# The pulse server, in its own process (in the server's it waits on itself).
cat > "$dir/pulse.conf" <<'EOF'
context.properties = { support.dbus = false }
context.spa-libs = {
    support.*       = support/libspa-support
    audio.convert.* = audioconvert/libspa-audioconvert
}
context.modules = [
    { name = libpipewire-module-protocol-native }
    { name = libpipewire-module-client-node }
    { name = libpipewire-module-adapter }
    { name = libpipewire-module-metadata }
    { name = libpipewire-module-protocol-pulse args = { server.address = [ "unix:native" ] } }
]
EOF

# WirePlumber links streams to the sink: no ALSA, Bluetooth, cameras,
# D-Bus or saved state.
cat > "$dir/config/wireplumber/wireplumber.conf.d/opencord-test.conf" <<'EOF'
wireplumber.profiles = {
  opencord-test = {
    inherits = [ policy, mixin.systemwide-session, mixin.stateless ]
    support.dbus = disabled
    hardware.audio = disabled
    hardware.bluetooth = disabled
    hardware.video-capture = disabled
  }
}
EOF

# The daemons see only the private directories: no session bus, no
# XDG_RUNTIME_DIR of the desktop's.
daemon=(env -i "HOME=$dir" "PATH=$PATH" "XDG_RUNTIME_DIR=$run"
  "PIPEWIRE_RUNTIME_DIR=$run" "XDG_CONFIG_HOME=$dir/config"
  "XDG_STATE_HOME=$dir/state" "XDG_DATA_HOME=$dir/data")

"${daemon[@]}" pipewire -c "$dir/server.conf" > "$dir/server.log" 2>&1 &
pids+=($!)
for _ in $(seq 50); do [[ -S "$run/pipewire-0" ]] && break; sleep 0.1; done
"${daemon[@]}" pipewire -c "$dir/pulse.conf" > "$dir/pulse.log" 2>&1 &
pids+=($!)
"${daemon[@]}" wireplumber -p opencord-test > "$dir/wireplumber.log" 2>&1 &
pids+=($!)

server="unix:$run/pulse/native"
ready=false
for _ in $(seq 100); do
  if [[ "$(env -i "PATH=$PATH" pactl --server "$server" get-default-sink 2>/dev/null)" == opencord-test-sink ]]; then
    ready=true
    break
  fi
  sleep 0.1
done
if ! $ready; then
  echo "$0: the private audio server didn't start" >&2
  cat "$dir"/*.log >&2
  exit 1
fi

status=0
env -u PULSE_SERVER -u PIPEWIRE_REMOTE XDG_RUNTIME_DIR="$run" \
  OC_TEST_AUDIO_SERVER="$server" "$@" || status=$?
exit "$status"
