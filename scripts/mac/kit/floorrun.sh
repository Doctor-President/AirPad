#!/bin/zsh
# floorrun.sh <isolated bench .app> <out> <WxH> <rest|auto> <arm> [extra launch args…] — sweep 2c · 1.2, one Cards floor
# run, headless (no posted events, no Accessibility grant). Launches through openapp.sh (never the binary directly).
#   rest  settle SETTLE s (30), then a REST s (20) window at rest; floor.py over that window.
#   auto  `-MacCardsAutoScroll SPEED` (1800) starting at SETTLE s, 10 s down then up; floor.py --marks autoscroll.
# Arms: scroll · cells · a (flat) · b (today's shader) · d (1.1's still picture) · today (today's SwiftUI grid, no spike).
# Writes <out>/recording.json, setup.txt, floor.txt (+ floor.json).
set -u
APP=${1:?app}; OUT=${2:?out}; WIN=${3:?WxH}; MODE=${4:?rest|auto}; ARM=${5:?arm}; shift 5
KIT=${0:A:h}; ROOT=${KIT:h:h:h}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
[[ $APP == *AirPadMacA.app ]] || { echo "not the isolated copy"; exit 2 }
case $ARM in
  scroll) A=(-MacCardsCollection B -MacCardsEmpty scroll) ;;
  cells)  A=(-MacCardsCollection B -MacCardsEmpty cells) ;;
  a)      A=(-MacCardsCollection B -MacCardsResize scale -MacPerfAB cardflat) ;;
  b)      A=(-MacCardsCollection B -MacCardsResize scale -MacPerfAB cardshader) ;;
  d)      A=(-MacCardsCollection B -MacCardsResize scale) ;;
  today)  A=(-MacCardsCollection today) ;;
  *) echo "arm: scroll|cells|a|b|d|today"; exit 2 ;;
esac
SETTLE=${SETTLE:-30}; REST=${REST:-20}; SPEED=${SPEED:-1800}
[[ $MODE == auto ]] && A+=(-MacCardsAutoScroll $SPEED -MacCardsAutoScrollAfter $SETTLE -MacCardsAutoScrollSeconds 10)
mkdir -p $OUT; OUT=${OUT:A}
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
pkill -f "AirPadMacA.app/Contents/MacOS/AirPad"; sleep 1; rm -rf $C/Library/Caches/PerfRecordings
P=$($KIT/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 400 -PerfSampleAfter 3 -ProUnlocked YES -OpenCardView -MacWindowSize $WIN $A "$@") || exit 1
trap "kill $P 2>/dev/null" EXIT
sleep $SETTLE
t0=$(python3 -c 'import time; print("%.3f" % time.time())')
if [[ $MODE == auto ]]; then sleep 16; else sleep $REST; fi
t1=$(python3 -c 'import time; print("%.3f" % time.time())')
print -- "$MODE\t$t0\t$t1" > $OUT/phases.tsv
notifyutil -p com.airpad.perf.save; sleep 6
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json
kill $P 2>/dev/null; trap - EXIT
echo "arm $ARM · $MODE · win $WIN · args $A $* · powermode $(pmset -g | awk '/powermode/ {print $2}') · $(pmset -g batt | head -1) · front $(lsappinfo info -only name $(lsappinfo front) | head -1)" > $OUT/setup.txt
[[ -f $OUT/recording.json ]] || { echo "no recording"; cat $OUT/setup.txt; exit 1 }
if [[ $MODE == auto ]]; then W=(--marks autoscroll); else W=(--phases $OUT/phases.tsv); fi
python3 $ROOT/scripts/mac/perf/floor.py $OUT/recording.json $W > $OUT/floor.txt
python3 $ROOT/scripts/mac/perf/floor.py $OUT/recording.json $W --json > $OUT/floor.json
grep -h "autoscroll\|cards floor\|cards B make" <(python3 -c "import json,sys; [print(m[1]) for m in json.load(open(sys.argv[1]))['marks']]" $OUT/recording.json) | head -5 >> $OUT/setup.txt
cat $OUT/setup.txt $OUT/floor.txt
