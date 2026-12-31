#!/usr/bin/env bash
# The plugin page compositor's tests (Linux plugin pages plan, Tasks 1-2).
# Builds app/packages/opencord_web_area/linux/compositor on its own with
# its tests (AddressSanitizer and UBSan on) and runs each test in its own
# process.
#
#   tests/compositor/run.sh            every test
#   tests/compositor/run.sh NAME...    only these
#
# The clients connect only to the compositor under test: each test runs in
# a private D-Bus session with WAYLAND_DISPLAY and DISPLAY unset, and every
# client gets its connection as WAYLAND_SOCKET, a WAYLAND_DISPLAY path that
# doesn't exist and an empty XDG_RUNTIME_DIR. Nothing opens on the desktop.
#
# The GPU tests need a render node (/dev/dri/renderD*); where there is none
# (CI) they print "SKIP: <reason>" and pass.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="$repo/app/packages/opencord_web_area/linux/compositor"
build="${OC_COMPOSITOR_BUILD:-$repo/app/packages/opencord_web_area/build/compositor-tests}"

generator=()
command -v ninja >/dev/null && generator=(-G Ninja)
cmake -S "$src" -B "$build" "${generator[@]}" \
  -DCMAKE_BUILD_TYPE=Debug -DOC_BUILD_COMPOSITOR_TESTS=ON
cmake --build "$build"

test_bin="$build/oc_compositor_test"
if [[ $# -gt 0 ]]; then
  tests=("$@")
else
  mapfile -t tests < <("$test_bin" --list)
fi

export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=1:abort_on_error=1}"
# NVIDIA's GBM and EGL leak past gbm_device_destroy and eglTerminate: where
# its driver is loaded (and not in CI), leaks through its libraries are
# suppressed (lsan.supp), with slow unwinding so each leak's whole stack is
# matched. Elsewhere nothing is suppressed.
if [[ -z "${LSAN_OPTIONS:-}" && -z "${CI:-}" && -e /proc/driver/nvidia/version ]]; then
  LSAN_OPTIONS="suppressions=$here/lsan.supp:print_suppressions=0"
  ASAN_OPTIONS="$ASAN_OPTIONS:fast_unwind_on_malloc=0"
  # The driver libraries stay loaded, so the names in lsan.supp match.
  export OC_TEST_KEEP_DRIVERS_LOADED=1
  echo "NVIDIA driver loaded: its leaks are suppressed (lsan.supp)"
fi
export LSAN_OPTIONS="${LSAN_OPTIONS:-}"
export UBSAN_OPTIONS="${UBSAN_OPTIONS:-print_stacktrace=1:halt_on_error=1}"

failed=()
for t in "${tests[@]}"; do
  if ! env -u WAYLAND_DISPLAY -u DISPLAY -u WAYLAND_SOCKET \
      timeout --kill-after=10 300 \
      dbus-run-session --config-file="$here/session-bus.conf" -- "$test_bin" "$t"; then
    failed+=("$t")
  fi
done

echo
if [[ ${#failed[@]} -gt 0 ]]; then
  echo "compositor tests failed: ${failed[*]}"
  exit 1
fi
echo "compositor tests passed: ${#tests[@]}"
