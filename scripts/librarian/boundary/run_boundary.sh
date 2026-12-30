#!/bin/zsh
# Amend 12-28e — the chat-boundary self-test on the Simulator: `-CloudKeysSelfTest -CloudOnly <parts>` (default
# chatboundary) with the Claude stand-in, the server stand-in (fake_server.py, every request logged whole) and a fake Mac
# pairing (the Mac rows answer from `-StubAnswerModels`). Sample Library only.
#   run_boundary.sh <udid> <app> <outdir> [parts=chatboundary; "" = every part] [more launch args…]
# Take the Simulator lock first (one job at a time). Writes <outdir>/result.txt (the self-test's lines).
# PORT_CLAUDE / PORT_SERVER (default 8797 / 8798): other ports when another builder runs this at the same time.
set -u
zmodload zsh/datetime
UDID=$1; APP=$2; OUT=${3:A}; PARTS=${4-chatboundary}; shift 4 2>/dev/null || shift 3
H=${0:A:h:h:h:h}
mkdir -p $OUT/fake; rm -f $OUT/fake/requests.jsonl $OUT/result.txt
PC=${PORT_CLAUDE:-8797}; PS=${PORT_SERVER:-8798}
python3 $H/scripts/cloud/standin.py --port $PC --delay ${DELAY:-0.15} --log $OUT/standin.jsonl > $OUT/standin.log 2>&1 & SP=$!
python3 $H/scripts/librarian/boundary/fake_server.py $PS $OUT/fake 8 30 > $OUT/fake.log 2>&1 & FP=$!
for i in {1..40}; do curl -s -m 1 http://127.0.0.1:$PC/v1/models -H 'x-api-key: sk-ant-standin-ok' >/dev/null && curl -s -m 1 http://127.0.0.1:$PS/v1/models >/dev/null && break; sleep 0.5; done
BID=com.doctorpresident.airpad
PAIR="-FakeHostPairing YES"; [[ -n ${NOPAIR:-} ]] && PAIR=""   # NOPAIR=1: no fake Mac (the full CloudKeys run)
xcrun simctl terminate $UDID $BID >/dev/null 2>&1; xcrun simctl uninstall $UDID $BID >/dev/null 2>&1; xcrun simctl install $UDID $APP
xcrun simctl launch --console-pty $UDID $BID -SampleSeedDemo -EmbedCPUOnly -DebugAnthropicBaseURL http://127.0.0.1:$PC \
  -DebugAnthropicKey sk-ant-standin-ok -CloudKeysSelfTest ${PARTS:+-CloudOnly} ${PARTS:+$PARTS} -BoundaryServerURL http://127.0.0.1:$PS \
  -BoundaryServerLog $OUT/fake/requests.jsonl ${=PAIR} "$@" > $OUT/console.log 2>&1 &
LP=$!
t=$EPOCHSECONDS
while (( EPOCHSECONDS - t < ${LIMIT:-2400} )); do
  sleep 5
  grep -qE "\[CloudKeysSelfTest\] (PASS|FAIL) — " $OUT/console.log && break
  kill -0 $LP 2>/dev/null || break
done
sleep 3
C=$(xcrun simctl get_app_container $UDID $BID data 2>/dev/null)
[[ -n $C && -f $C/Documents/selftest/CloudKeysSelfTest.txt ]] && cp $C/Documents/selftest/CloudKeysSelfTest.txt $OUT/result.txt
[[ -n $C && -f "$C/Library/Application Support/walkaway/log.txt" ]] && cp "$C/Library/Application Support/walkaway/log.txt" $OUT/walkaway.log
kill $LP $SP $FP 2>/dev/null
xcrun simctl terminate $UDID $BID >/dev/null 2>&1
echo "$(( EPOCHSECONDS - t )) s"; head -1 $OUT/result.txt 2>/dev/null || echo "no result"
