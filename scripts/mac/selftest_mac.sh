#!/bin/zsh
# Mac batch C — run one DEBUG self-test on the ISOLATED Mac copy and print its result block.
#   selftest_mac.sh <isolated .app> <TestName> <out_dir> [extra args…]   (waits up to $WAIT s, default 300)
# Sweep 2c (2026-11-29): launches THROUGH kit/openapp.sh (`open -n`), never by exec'ing the binary — a directly exec'd
# app's exit signalled the Claude daemon and killed every background session (kit/openapp.sh). openapp writes stdout and
# stderr to ONE log ($OUT/$T.err); $OUT/$T.out is kept (empty) so older readers still find both files.
set -uo pipefail
APP=${1:?app}; T=${2:?test}; OUT=${3:?out}; shift 3; mkdir -p $OUT
BASE=(-ApplePersistenceIgnoreState YES -UITestLibrary -UITestSampleLibrary -EmbedCPUOnly)
CALLOUTS=(); for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do CALLOUTS+=(-com.airpad.callouts.$k YES); done
: > $OUT/$T.out; : > $OUT/$T.err
zsh ${0:A:h:h}/map/clear_map_keys.sh mac > /dev/null   # amend k · k.5b — no stored goodflow.map.* key from an earlier test
PID=$(zsh ${0:A:h}/kit/openapp.sh $APP $OUT/$T.err $BASE $CALLOUTS -$T "$@") || { echo "[$T] FAIL — could not launch"; exit 1 }
for i in {1..${WAIT:-300}}; do grep -q "\[$T\] \(PASS\|FAIL\|INVALID\)" $OUT/$T.err $OUT/$T.out 2>/dev/null && break; kill -0 $PID 2>/dev/null || break; sleep 1; done
sleep 2; kill $PID 2>/dev/null
for i in {1..20}; do kill -0 $PID 2>/dev/null || break; sleep 0.5; done
cat $OUT/$T.err $OUT/$T.out | sed 's/^[0-9-]* [0-9:.]* AirPad\[[0-9:a-f]*\] //' | sed -n "/\[$T\] [PFI][AN]/,\$p" | grep -v "^\[AI\]\|^\[FM\]\|^\[Embed" > $OUT/$T.txt
cat $OUT/$T.txt
