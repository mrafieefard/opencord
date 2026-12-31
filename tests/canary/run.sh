#!/usr/bin/env bash
# The canary test (web apps plan Task 8): starts the canary server, writes
# the core's content policy and bridge, and runs
# app/integration_test/web_area_canary_test.dart on this desktop.
#
#   tests/canary/run.sh            plain canary only (no root needed)
#   tests/canary/run.sh --tls      also two websites over HTTPS: needs
#                                  root once, to trust a throwaway CA and
#                                  point the two names at 127.0.0.1 (CI)
#
#   CANARY_ENGINE=compositor tests/canary/run.sh ...
#                                  Linux: the pages run in the page helper,
#                                  drawn inside Flutter through the app's
#                                  compositor (forced on Xvfb's X11)
#
# On Linux, run it inside Xvfb: xvfb-run -a tests/canary/run.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out="$here/out"
log="$out/canary.log"
port="${CANARY_PORT:-18733}"
tls=false
[[ "${1:-}" == "--tls" ]] && tls=true
site=site.canary.test
other=other.canary.test

rm -rf "$out"
mkdir -p "$out"
: > "$log"

# This checkout's code, wherever the script is started from.
cd "$repo"

# On a Linux desktop: draw on the X display xvfb-run gives, not on the
# session's Wayland one, and don't hand over to an Opencord already running
# (the app allows one instance per profile).
if [[ "$(uname -s)" == Linux ]]; then
  unset WAYLAND_DISPLAY
  export GDK_BACKEND=x11 OPENCORD_PROFILE=canary
fi

# The core's own policy and bridge (views/web/tests.rs).
OPENCORD_CANARY_OUT="$out" \
  cargo test -p opencord_core --lib views::web::tests::write_canary_files \
  -- --ignored --exact >/dev/null

server_args=(--log "$log" --port "$port")
if $tls; then
  # A throwaway CA, trusted by the system (WebKitGTK reads its store),
  # and a certificate for the two names.
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Opencord canary CA" \
    -keyout "$out/ca.key" -out "$out/ca.crt" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -subj "/CN=$site" \
    -keyout "$out/site.key" -out "$out/site.csr" 2>/dev/null
  printf 'subjectAltName=DNS:%s,DNS:%s\nbasicConstraints=CA:FALSE\n' "$site" "$other" > "$out/ext.cnf"
  openssl x509 -req -in "$out/site.csr" -CA "$out/ca.crt" -CAkey "$out/ca.key" \
    -CAcreateserial -days 2 -extfile "$out/ext.cnf" -out "$out/site.crt" 2>/dev/null
  sudo cp "$out/ca.crt" /usr/local/share/ca-certificates/opencord-canary.crt
  sudo update-ca-certificates >/dev/null
  grep -q "$other" /etc/hosts || echo "127.0.0.1 $site $other" | sudo tee -a /etc/hosts >/dev/null
  server_args+=(--tls-port 443 --cert "$out/site.crt" --key "$out/site.key"
    --site "$site" --other "$other")
  launch=(sudo python3)
else
  launch=(python3)
fi

"${launch[@]}" "$here/canary.py" "${server_args[@]}" > "$out/server.out" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || sudo kill $server 2>/dev/null || true' EXIT
for _ in $(seq 50); do
  grep -q "canary ready" "$out/server.out" 2>/dev/null && break
  sleep 0.2
done
grep -q "canary ready" "$out/server.out" || { cat "$out/server.out"; exit 1; }

case "$(uname -s)" in
  Linux) device=linux ;;
  Darwin) device=macos ;;
  *) device=windows ;;
esac
cd "$repo/app"
engine=()
if [[ "${CANARY_ENGINE:-}" == compositor ]]; then
  engine=(--dart-define=WEB_AREA_ENGINE=compositor)
  export OC_WEB_FORCE_COMPOSITOR=1
fi
status=0
flutter test integration_test/web_area_canary_test.dart -d "$device" \
  --dart-define=CANARY_DIR="$here" --dart-define=CANARY_LOG="$log" \
  --dart-define=CANARY_PORT="$port" --dart-define=CANARY_TLS="$tls" \
  ${engine[@]+"${engine[@]}"} || status=$?
echo "--- the canary's log ($log):"
cat "$log"
exit $status
