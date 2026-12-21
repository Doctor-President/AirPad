#!/bin/zsh
# run_probe.sh <arm> <route: server|apple> <tag> [leaveAfterSendS=8] [awayS=90]
# General mode. SEARCHKEY=YES (default) makes a search key "saved" (-WebSearchMock) so the server turn takes the tool loop,
# as on T's phone. QUESTION overrides the question. The server is CC's own Ollama on 127.0.0.1:11500.
set -u
ARM=$1; ROUTE=$2; TAG=$3; LEAVE=${4:-8}; AWAY=${5:-90}
J=/Users/thomasjurgensen/.claude/jobs/b5382f22/tmp/wa
UDID=$(cat $J/udid); APP=~/Developer/AirPad/.claude/worktrees/spike-walk-away/build/DerivedData/Build/Products/Debug-iphonesimulator/AirPad.app
OUT=$J/runs/$TAG; rm -rf $OUT; mkdir -p $OUT; rm -rf $J/lib; cp -R $J/lib-src $J/lib
xcrun simctl terminate $UDID com.doctorpresident.airpad 2>/dev/null
xcrun simctl uninstall $UDID com.doctorpresident.airpad 2>/dev/null
xcrun simctl install $UDID $APP
xcrun simctl privacy $UDID grant all com.doctorpresident.airpad 2>/dev/null
Q=${QUESTION:-"Write a detailed explanation, about 1,500 words, of how ocean tides work, section by section."}
ARGS=(-TwoDeviceRoot $J/lib -UITestLibrary -EmbedCPUOnly -OpenLibrarian -walkAwayArm $ARM -WalkAwayProbeGeneral YES
      -WalkAwayProbe "$Q" -WalkAwayProbeOut $OUT -WalkAwayProbeWait ${WAIT:-400} -WalkAwayProbeProvisional YES)
[[ ${SEARCHKEY:-YES} == YES ]] && ARGS+=(-WebSearchMock YES)
case $ROUTE in
  server) ARGS+=(-DebugEndpointModel ${MODEL:-qwen3.5:4b} -DebugEndpointURL http://127.0.0.1:11500 -airpadLibrarianRoute endpoint -ClearHostPairing YES) ;;
  apple)  ARGS+=(-airpadLibrarianRoute onDevice -ClearHostPairing YES) ;;
esac
xcrun simctl launch --console-pty $UDID com.doctorpresident.airpad "${ARGS[@]}" > $OUT/console.log 2>&1 &
LP=$!
for i in {1..240}; do grep -q "\[WalkAway\] send" $OUT/console.log 2>/dev/null && break; sleep 1; done
sleep $LEAVE
echo "$(date +%T) leave" >> $OUT/timeline.txt
xcrun simctl launch $UDID com.apple.Preferences >/dev/null
sleep $AWAY
echo "$(date +%T) return" >> $OUT/timeline.txt
xcrun simctl launch $UDID com.doctorpresident.airpad >/dev/null 2>&1 || true
for i in {1..420}; do [[ -f $OUT/results.json ]] && break; sleep 1; done
sleep 2; kill $LP 2>/dev/null
xcrun simctl terminate $UDID com.doctorpresident.airpad 2>/dev/null
grep "\[WalkAway" $OUT/console.log | sed 's/^.*\[WalkAway/[WalkAway/' > $OUT/walkaway.log
python3 -c "import json;r=json.load(open('$OUT/results.json'));log=r.pop('log');print(json.dumps(r));print('\n'.join(log))" 2>/dev/null || echo "no results.json"
