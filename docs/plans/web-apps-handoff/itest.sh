#!/usr/bin/env bash
# itest.sh <test file> <log> [extra flutter args]
cd /home/amin/dev/opencord-webapps-native/app
source /home/amin/dev/opencord/.superpowers/sdd/media/env.sh
source /home/amin/.cache/opencord-webkit/env.sh
export CARGO_BUILD_JOBS=4 CARGO_TARGET_DIR=/home/amin/opencord/target SQLX_OFFLINE=true CARGO_INCREMENTAL=0 WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1
unset WEBKIT_DISABLE_DMABUF_RENDERER
export GST_PLUGIN_PATH=/home/amin/.cache/opencord-webkit/root/usr/lib/x86_64-linux-gnu/gstreamer-1.0
t=$1; log=$2; shift 2
timeout 3000 xvfb-run -a -s "-screen 0 1280x800x24" flutter test "$t" -d linux "$@" > "$log" 2>&1
echo "exit $?" >> "$log"
