#!/bin/zsh
# speedrun.sh <isolated bench .app> <out> <WxH> <switch|zoom> [extra launch args…] — sweep 2c · 1.3 speed fix-up: the
# switch-in / ⌘± rows driven IN-PROCESS by router commands (`-MacSpeedBench`, no posted events, no Accessibility grant).
# Launches through openapp.sh (never the binary). Writes <out>/recording.json, setup.txt, speed.txt.
set -u
APP=${1:?app}; OUT=${2:?out}; WIN=${3:?WxH}; KIND=${4:?switch|zoom}; shift 4
KIT=${0:A:h}; ROOT=${KIT:h:h:h}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
[[ $APP == *AirPadMacA.app ]] || { echo "not the isolated copy"; exit 2 }
mkdir -p $OUT; OUT=${OUT:A}
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
rm -rf $C/Library/Caches/PerfRecordings
AFTER=${AFTER:-30}
P=$($KIT/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 400 -PerfSampleAfter 40 -ProUnlocked YES -OpenCardView -MacWindowSize $WIN -MacSpeedBench $KIND -MacSpeedBenchAfter $AFTER "$@") || exit 1
trap "kill $P 2>/dev/null" EXIT
for i in $(seq 1 $((AFTER + 120))); do grep -q "MacSpeedBench\] done" $OUT/app.log 2>/dev/null && break; kill -0 $P 2>/dev/null || break; sleep 1; done
sleep 1; notifyutil -p com.airpad.perf.save; sleep 6
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json
kill $P 2>/dev/null; trap - EXIT
echo "speed $KIND · win $WIN · args $* · powermode $(pmset -g | awk '/powermode/ {print $2}') · $(pmset -g batt | head -1) · front $(lsappinfo info -only name $(lsappinfo front) | head -1)" > $OUT/setup.txt
[[ -f $OUT/recording.json ]] || { echo "no recording"; cat $OUT/setup.txt; exit 1 }
python3 $ROOT/scripts/mac/perf/speedbench.py $OUT/recording.json > $OUT/speed.txt
cat $OUT/setup.txt $OUT/speed.txt
