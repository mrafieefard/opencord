#!/usr/bin/env bash
# Checks latency-lab.sh's options without root or a network namespace: the
# help, bad values failing with a message before anything is made, and the
# options reaching the script's second start inside the namespace (a stand-in
# for `unshare` on PATH prints the arguments it is given). The lab itself
# (tc, the namespaces) is not run here.
#
#   crates/opencord-voicebot/latency-lab-test.sh
set -uo pipefail

lab=$(cd "$(dirname "$0")" && pwd)/latency-lab.sh
scratch=$(mktemp -d "${TMPDIR:-/tmp}/latency-lab-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@"\n' >"$scratch/unshare"
chmod +x "$scratch/unshare"

failed=0
check() { # what, condition result
  if (($2)); then echo "FAIL: $1"; failed=1; else echo "ok:   $1"; fi
}
# The lab's output and exit code for these arguments, with no namespaces.
run() { PATH="$scratch:$PATH" LAB_INSIDE= bash "$lab" "$@" 2>&1; }

bash -n "$lab"
check "bash -n" $?

help=$(bash "$lab" --help)
for option in '--bot NAME:ARGS' '--tcp NAME' '--block-udp NAME\[:AT\[:FOR\]\]' '--rate NAME:KBIT'; do
  grep -q -- "$option" <<<"$help"
  check "--help lists $option" $?
done
check "--help ends with the build line" $(grep -q '^Build first' <<<"$help"; echo $?)

# Each of these must fail, naming the option, before the second start.
refuses() { # what, args...
  local what=$1 out code
  shift
  out=$(run "$@")
  code=$?
  [[ $code -ne 0 && $out == *latency-lab:* && $out != *--seconds* ]]
  check "$what" $?
}
refuses "--tcp with an unknown NAME" --tcp nobody a:1:0:0
refuses "--block-udp with an unknown NAME" --block-udp nobody:5 a:1:0:0
refuses "--block-udp with a bad AT" --block-udp a:soon a:1:0:0
refuses "--block-udp with a bad FOR" --block-udp a:5:-3 a:1:0:0
refuses "--block-udp with FOR but no AT" --block-udp a::5 a:1:0:0
refuses "--block-udp with too many parts" --block-udp a:1:2:3 a:1:0:0
refuses "--bot with no ARGS" --bot a: a:1:0:0
refuses "--bot with an unknown NAME" --bot nobody:--x a:1:0:0
refuses "--rate with no KBIT" --rate a a:1:0:0
refuses "--rate with a bad KBIT" --rate a:fast a:1:0:0
refuses "--rate with KBIT 0" --rate a:0 a:1:0:0
refuses "--rate with an unknown NAME" --rate nobody:600 a:1:0:0

# A good call is passed on, each option as it was given.
out=$(run --tcp near1 --tcp far1 --block-udp far1:20 --block-udp near1 \
  --block-udp far2:5:10 --rate far1:600 --rate near2:300 --bot 'near1:--screen 720p30' \
  near1:10:2:0 near2:12:3:0 far1:75:10:1 far2:60:15:0.5)
check "a good call is started again" $([[ $out == *--seconds* ]]; echo $?)
pairs=$(tr '\n' ' ' <<<"$out")
for pair in '--tcp near1' '--tcp far1' '--block-udp far1:20' '--block-udp near1' \
  '--block-udp far2:5:10' '--rate far1:600' '--rate near2:300' '--bot near1:--screen 720p30'; do
  [[ $pairs == *"$pair "* ]]
  check "passed on: $pair" $?
done
# The default call, as check_voice_tabs.sh and check_plugin_pages.sh start it.
out=$(run --seconds 5 --net 3 --timeline)
check "the default call is still passed on" $([[ $out == *near1:10:2:0* && $out != *--tcp* && $out != *--block-udp* && $out != *--rate* ]]; echo $?)

# The markers carry Unix ms, as the bots' "path ... at" lines do, and come
# after the tc command, so a failed tc (set -e) leaves no marker.
grep -q "UDP dropped at \$(date +%s%3N) ms" "$lab"
check "the block marker has a Unix ms time" $?
grep -q "UDP back at \$(date +%s%3N) ms" "$lab"
check "the unblock marker has a Unix ms time" $?
[[ $(grep -n 'block_udp "\$name"$' "$lab" | head -1 | cut -d: -f1) -lt $(grep -n "UDP dropped at" "$lab" | cut -d: -f1) ]]
check "the block marker follows the tc command" $?

exit $failed
