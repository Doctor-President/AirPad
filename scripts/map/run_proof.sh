#!/bin/zsh
# 2d stage 0 — run the Map proof harnesses once on one platform (headless; works with the screen locked).
#   run_proof.sh <ios|mac> <out_dir> [stills|replay|both|ground]      (default both)
# ios: the DEBUG Simulator build (build/dd-ios-debug) on the ONE simulator "CC 2d" (created if missing).
# mac: APP=<isolated Debug AirPadMacA.app> (build1.sh Debug <tag>), launched through kit/openapp.sh only.
# Library: the Sample Library in a FRESH UI-test scratch (-UITestLibrary -UITestSampleLibrary -UITestLibraryFresh: its baked
# layout), never T's. SWIFT_DETERMINISTIC_HASHING=1 unless HASH=0 (the push-apart's pair order follows dictionary order).
# Writes <out_dir>/{stills/,replay/,app.log}. Exit 0 when every asked harness logged "done".
set -uo pipefail
P=${1:?ios|mac}; OUT=${2:?out}; WHAT=${3:-both}; OUT=${OUT:A}; mkdir -p $OUT
R=${0:A:h:h:h}; APPID=com.doctorpresident.airpad
ARGS=(-UITestLibrary -UITestSampleLibrary -UITestLibraryFresh -EmbedCPUOnly -OpenMap -NoMapDebugHUD -MapHeatSim normal)
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do ARGS+=(-com.airpad.callouts.$k YES); done
NEED=0
[[ $WHAT == stills || $WHAT == both ]] && { ARGS+=(-MapLookStills stills); NEED=$((NEED+1)); }
[[ $WHAT == replay || $WHAT == both ]] && { ARGS+=(-MapReplay replay); NEED=$((NEED+1)); }
# 2d · stage 3 · 3.7b — ground: the new Map's ground stills (-NewMapGroundStills; add EXTRA_ARGS="-MapRenderer new -ProUnlocked YES")
[[ $WHAT == ground ]] && { ARGS+=(-NewMapGroundStills ground); NEED=$((NEED+1)); }
[[ -n ${EXTRA_ARGS:-} ]] && ARGS+=(${=EXTRA_ARGS})   # e.g. EXTRA_ARGS=-MapProofDirectStep (stage 0's stepping, the 1.0 control)
HASHV=${HASH:-1}
LOG=$OUT/app.log; : > $LOG
waitdone() {   # waitdone <pid-or-empty> <secs>
  for i in $(seq 1 $2); do
    (( $(grep -c "\[MAPPROOF\] done" $LOG 2>/dev/null) >= NEED )) && return 0
    grep -q "\[MAPPROOF\] FAIL" $LOG 2>/dev/null && return 1
    [[ -n $1 ]] && ! kill -0 $1 2>/dev/null && return 1
    sleep 1
  done; return 1
}
if [[ $P == ios ]]; then
  APP=${APP:-$R/build/dd-ios-debug/Build/Products/Debug-iphonesimulator/AirPad.app}
  SIM=$(xcrun simctl list devices | awk -F'[()]' '/ CC 2d \(/{print $2; exit}')
  [[ -z $SIM ]] && SIM=$(xcrun simctl create "CC 2d" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0)
  xcrun simctl bootstatus $SIM -b >/dev/null 2>&1
  xcrun simctl terminate $SIM $APPID >/dev/null 2>&1
  xcrun simctl install $SIM $APP || exit 1
  rm -rf "$(xcrun simctl get_app_container $SIM $APPID data)/tmp/mapproof"   # 2d · 1.0 — no stale outputs from an earlier run
  zsh $R/scripts/map/clear_map_keys.sh ios   # amend k · k.5b — no stored goodflow.map.* key from an earlier test
  [[ $HASHV == 1 ]] && export SIMCTL_CHILD_SWIFT_DETERMINISTIC_HASHING=1
  xcrun simctl launch --console-pty $SIM $APPID $ARGS > $LOG 2>&1 &
  LP=$!
  waitdone "" 900; ok=$?
  DATA=$(xcrun simctl get_app_container $SIM $APPID data)
  rm -rf $OUT/stills $OUT/replay $OUT/ground; cp -R $DATA/tmp/mapproof/* $OUT/ 2>/dev/null
  xcrun simctl terminate $SIM $APPID >/dev/null 2>&1; kill $LP 2>/dev/null
else
  APP=${APP:?APP=<isolated Debug AirPadMacA.app>}; APP=${APP:A}
  pkill -f "$APP/Contents/MacOS/AirPad"; sleep 2   # 2d · 4.5 — only this copy (never another AirPadMacA)
  SHOTS=~/Library/Containers/com.doctorpresident.airpad.macA/Data/tmp/mapproof
  rm -rf $SHOTS
  zsh $R/scripts/map/clear_map_keys.sh mac   # amend k · k.5b — no stored goodflow.map.* key from an earlier test
  [[ $HASHV == 1 ]] && export OPEN_ENV="SWIFT_DETERMINISTIC_HASHING=1"
  # 2d · 1.0 / 1.1 — the Mac layout is remembered in the isolated copy's defaults, and other runs (the self-tests) change
  # it: the sidebar's width (288 left → Map 911 pt) and whether the Librarian is open (open = floating over the Map at
  # 1200 pt → the card's G4 camera offset). Pin both: the width in the argument domain (232 → Map 967 × 800), and -MacSidebar on / -MacLibrarian closed
  # (MacLayout's launch flags; a Bool key can't be set from the argument domain: it reads `as? Bool`).
  PID=$(zsh $R/scripts/mac/kit/openapp.sh $APP $LOG -ApplePersistenceIgnoreState YES -MacWindowSize 1200x800 \
        -mac.layout.sidebarWidth.v1 232 -MacSidebar on -MacLibrarian closed -MacPanelFloat off $ARGS) || exit 1
  waitdone $PID 900; ok=$?
  rm -rf $OUT/stills $OUT/replay $OUT/ground; cp -R $SHOTS/* $OUT/ 2>/dev/null
  kill $PID 2>/dev/null; for i in {1..20}; do kill -0 $PID 2>/dev/null || break; sleep 0.5; done
fi
grep -h "\[MAPPROOF\]" $LOG | sed 's/.*\[MAPPROOF\]/[MAPPROOF]/' | grep -v "^\[MAPPROOF\] still " > $OUT/summary.txt
cat $OUT/summary.txt
exit $ok
