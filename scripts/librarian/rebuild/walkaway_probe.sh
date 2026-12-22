#!/bin/zsh
# walkaway_probe.sh <udid> <app> <route: server|apple|claude> <tag> <outroot> [leaveAfterS=8] [awayS=90]
# One Librarian question (General by default) through the real Ask call; the Simulator is sent to Settings after
# LEAVE seconds and brought back after AWAY seconds; results.json + the walk-away log land in <outroot>/<tag>.
# Env: QUESTION, MODEL (server; default qwen3.5:4b), LIB_SRC (a synthetic library to copy; else Sample Library),
#      LIBRARY=YES (ask in Library mode), STANDIN (Claude stand-in base URL, default http://127.0.0.1:8790),
#      PREP=<seconds> (DEBUG: hold the turn's preparation that long, to leave before the request is formed),
#      EXTRA="<more launch args>" (step 5: e.g. "-WebSearchMock YES -claudeSearchRunner ownKey -GeneralPrefetch off"),
#      SERVER=<base URL> (fix-up 1: e.g. the LM Studio stand-in, scripts/librarian/fixup/lmstudio_standin.py),
#      AGAIN=<s> AWAY2=<s> (fix-up 1, F6: AGAIN seconds after the return, leave a second time for AWAY2 seconds).
# The server is CC's own Ollama on 127.0.0.1:11500 — never 11434.
set -u
UDID=$1; APP=$2; ROUTE=$3; TAG=$4; ROOT=$5; LEAVE=${6:-8}; AWAY=${7:-90}
OUT=$ROOT/$TAG; rm -rf $OUT; mkdir -p $OUT
xcrun simctl terminate $UDID com.doctorpresident.airpad 2>/dev/null
xcrun simctl uninstall $UDID com.doctorpresident.airpad 2>/dev/null
xcrun simctl install $UDID $APP
xcrun simctl privacy $UDID grant all com.doctorpresident.airpad 2>/dev/null
Q=${QUESTION:-"Write a detailed explanation, about 1,500 words, of how ocean tides work, section by section."}
ARGS=(-EmbedCPUOnly -WalkAwayProbe "$Q" -WalkAwayProbeOut $OUT -WalkAwayProbeWait ${WAIT:-400} -WalkAwayProbeProvisional YES)
if [[ -n ${LIB_SRC:-} ]]; then rm -rf $OUT/lib; cp -R $LIB_SRC $OUT/lib; ARGS+=(-TwoDeviceRoot $OUT/lib -UITestLibrary); else ARGS+=(-SampleSeedDemo); fi
[[ ${LIBRARY:-NO} == YES ]] || ARGS+=(-WalkAwayProbeGeneral YES)
[[ -n ${PREP:-} ]] && ARGS+=(-WalkAwayProbePrepDelay $PREP)
[[ -n ${EXTRA:-} ]] && ARGS+=(${=EXTRA})
case $ROUTE in
  server) ARGS+=(-DebugEndpointModel ${MODEL:-qwen3.5:4b} -DebugEndpointURL ${SERVER:-http://127.0.0.1:11500} -airpadLibrarianRoute endpoint -ClearHostPairing YES) ;;
  apple)  ARGS+=(-airpadLibrarianRoute onDevice -ClearHostPairing YES) ;;
  claude) ARGS+=(-CloudStandinRoute YES -DebugAnthropicBaseURL ${STANDIN:-http://127.0.0.1:8790} -DebugAnthropicKey sk-ant-standin-ok -ClearHostPairing YES) ;;
esac
xcrun simctl launch --console-pty $UDID com.doctorpresident.airpad "${ARGS[@]}" > $OUT/console.log 2>&1 &
LP=$!
MARK='\[WalkAway\] send'; [[ -n ${PREP:-} ]] && MARK='\[WalkAwayProbe\] START'   # with PREP, leave during the preparation
for i in {1..240}; do grep -q "$MARK" $OUT/console.log 2>/dev/null && break; sleep 1; done
sleep $LEAVE
echo "$(date +%T) leave" >> $OUT/timeline.txt
xcrun simctl launch $UDID com.apple.Preferences >/dev/null
sleep $AWAY
echo "$(date +%T) return" >> $OUT/timeline.txt
xcrun simctl launch $UDID com.doctorpresident.airpad >/dev/null 2>&1 || true
if [[ -n ${AGAIN:-} ]]; then
  sleep $AGAIN
  echo "$(date +%T) leave again" >> $OUT/timeline.txt
  xcrun simctl launch $UDID com.apple.Preferences >/dev/null
  sleep ${AWAY2:-60}
  echo "$(date +%T) return again" >> $OUT/timeline.txt
  xcrun simctl launch $UDID com.doctorpresident.airpad >/dev/null 2>&1 || true
fi
for i in {1..480}; do [[ -f $OUT/results.json ]] && break; sleep 1; done
sleep 2; kill $LP 2>/dev/null
xcrun simctl terminate $UDID com.doctorpresident.airpad 2>/dev/null
/usr/bin/python3 -c "import json;r=json.load(open('$OUT/results.json'));log=r.pop('log');print(json.dumps(r));print('\n'.join(log))" 2>/dev/null || echo "no results.json"
