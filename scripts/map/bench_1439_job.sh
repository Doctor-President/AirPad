#!/bin/zsh
# bench_1439_job.sh <isolated .app> <out dir> <sk|trial|new|newflat> [gpu|shot] — ONE measured Map run at T's size (Map 1439 × 1028).
# 2d stage 0. Runs INSIDE an axrun.sh job (T's Terminal helper: real events need Accessibility); bench_1439.sh queues it.
# Launches the copy through kit/openapp.sh (never an exec of the binary), sidebar shown at $SB pt (default 288),
# Librarian closed, window $WIN (default 1728 1028) at 0,$WINY (default 33, under the menu bar) = the window of T's
# 11-25 recordings (windowPt 1728 × 1028, Map 1439 × 1028). macOS full screen (FS=1, AXFullScreen) gives a 1728 × 1084
# window and a 1438 × 1084 Map on this display (2d stage 0, 12-02), not T's size, and hides the toolbar's view buttons
# (the steps' toolbar clicks miss). Library place, then bench_1439.steps in two parts with the app's recorder on. gpu = a Metal System Trace (all processes) over the Map part; shot = stills after the pinch-in
# (the size / titles check run, not measured). Writes <out>/{setup.txt,rperf.txt,recording.json,app.log,…}.
set -u
ROOT=${0:A:h:h:h}; H=$ROOT/scripts/mac/realclick; B=$ROOT/build/mac-perf; K=$ROOT/build/kit
APP=${1:?app}; OUT=${2:?out}; MAP=${3:?sk|trial|new|newflat}; MODE=${4:-}; mkdir -p $OUT; OUT=${OUT:A}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data
PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
STEPS=${STEPS:-${0:A:h}/bench_1439.steps}
for t in rclick rperf locked; do [[ -x $B/$t ]] || { echo "missing $B/$t (bench_1439.sh compiles the tools)"; exit 2 }; done
[[ -x $K/axfullscreen ]] || { echo "missing $K/axfullscreen"; exit 2 }
R=$B/rclick
[[ ${DRY:-0} != 1 && $($B/locked) == "locked 1"* ]] && { echo "LOCKED: not running" | tee $OUT/setup.txt; exit 3 }
# The layout the Map's size follows: sidebar shown at $SB, Librarian closed and docked (not floating), callouts seen.
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
defaults write $PREF mac.layout.sidebar.v1 -bool true
defaults write $PREF mac.layout.sidebarWidth.v1 -int ${SB:-288}
defaults write $PREF mac.layout.librarian.v1 -bool false
defaults write $PREF mac.layout.librarianFloat.v1 -bool false
# the Map's launch arguments (bench_1439.sh's map_args: stage 3 passes MAP_ARGS for every Map; the stage-0 form NEW_ARGS
# for the trial still works)
X=(${=MAP_ARGS:-}); [[ -z ${MAP_ARGS:-} && $MAP == trial ]] && X=(${=NEW_ARGS:--LivingTrial map})
# 2d stage 8 · 8.1: no stored `goodflow.map.*` key may outlive an earlier run (a stored "Orbs" or dial would override the
# launch's Map and T's defaults; clear_map_keys.sh: the isolated copy's container only). After the kill, before the launch.
# DRY=1: the clear and the launch line only (no kill, no launch), for the check before a reading.
[[ ${DRY:-0} == 1 ]] || { pkill -f "AirPadMacA.app/Contents/MacOS/AirPad"; sleep 1 }
CLR=$(zsh $ROOT/scripts/map/clear_map_keys.sh mac); echo "${CLR:-clear_map_keys mac: none stored}" > $OUT/clear-keys.txt
if [[ ${DRY:-0} == 1 ]]; then
  cat $OUT/clear-keys.txt
  echo "DRY job: would launch openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 900 $X ${EXTRA:-}"
  exit 0
fi
rm -rf $C/Library/Caches/PerfRecordings
P=$(zsh $ROOT/scripts/mac/kit/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 900 $X ${=EXTRA:-}) || exit 1
trap "kill $P 2>/dev/null" EXIT
sleep 8; for i in $(seq 1 30); do [[ $($R winpos $P) != *"0×0"* ]] && break; sleep 1; done
# to the front (no System Events: `open` on the running copy's unique bundle activates it; lsappinfo reads the front pid)
for i in 1 2 3 4 5; do
  /usr/bin/open "$APP"; sleep 1
  FRONT=$(lsappinfo info -only pid $(lsappinfo front) | tr -dc '0-9')
  [[ $FRONT == $P ]] && break
done
[[ $FRONT != $P ]] && { echo "NOT FRONTMOST (front pid $FRONT): not running" | tee $OUT/setup.txt; exit 4 }
[[ $($R has $P sidebar.today) == no ]] && { $R click $P toolbar.sidebar >/dev/null; sleep 1 }
[[ $($R get $P toolbar.librarian AXValue) == Open ]] && { $R click $P toolbar.librarian >/dev/null; sleep 1 }
if [[ ${FS:-0} == 1 ]]; then
  FS=$($K/axfullscreen $P on); sleep 2
  [[ $FS != "fullscreen 1"* ]] && { echo "NOT FULL SCREEN ($FS): not running" | tee $OUT/setup.txt; exit 5 }
else
  $K/axfullscreen $P off >/dev/null   # a window restored in full screen would refuse the size
  $R winmove $P 0 ${WINY:-33} >/dev/null; $R winsize $P ${=WIN:-1728 1028} >/dev/null; sleep 1
  FS="$($K/axfullscreen $P get)"
fi
$R click $P sidebar.library >/dev/null; sleep 3
echo "nodes $(ls $C/Documents/AirPad/nodes | wc -l | tr -d ' ') · $FS · map $MAP · sidebar ${SB:-288} · app $(git -C ${APP:h:h:h:h} rev-parse --short HEAD 2>/dev/null) · kit $(git -C $ROOT rev-parse --short HEAD)$(git -C $ROOT diff --quiet || echo +dirty) · powermode $(pmset -g | awk '/powermode/ {print $2}') · EXTRA $X ${EXTRA:-} · mode ${MODE:-measure} · keys cleared $(grep -c '^clear_map_keys mac: goodflow' $OUT/clear-keys.txt)" > $OUT/setup.txt
# the two parts of the steps file
awk '/^#-- map/ {exit} !/^#/' $STEPS > $OUT/steps-pre.steps
awk 'f && !/^#/; /^#-- map/ {f=1}' $STEPS > $OUT/steps-map.steps
if [[ $MODE == shot ]]; then   # size / titles check: stills after the pinch-in and at the end (not a measured run)
  awk '{print} /^map-pinchin/ && ++n == 2 {print "shot-in      wait 1500"; print "shot-in      shot titles-in screen"}' $OUT/steps-map.steps > $OUT/s.tmp
  echo "shot-end     shot end screen" >> $OUT/s.tmp; mv $OUT/s.tmp $OUT/steps-map.steps
fi
RPERF_CSV=$OUT/steps-pre.csv $B/rperf $P $OUT/steps-pre.steps > $OUT/rperf.txt 2>&1
XT=
if [[ $MODE == gpu ]]; then
  (( $(df -g / | awk 'NR==2 {print $4}') < 20 )) && { echo "DISK < 20 GB: no trace" >> $OUT/setup.txt; MODE=; }
fi
if [[ $MODE == gpu ]]; then
  xcrun xctrace record --template 'Metal System Trace' --all-processes --time-limit ${TL:-50}s --output $OUT/gpu.trace --no-prompt > $OUT/xctrace.log 2>&1 & XT=$!
  ( while kill -0 $XT 2>/dev/null; do (( $(df -g / | awk 'NR==2 {print $4}') < 15 )) && { echo "DISK GUARD: stopping xctrace" >> $OUT/setup.txt; kill -9 $XT; pkill -9 -f DTServiceHub; }; sleep 2; done ) &
fi
sleep 4   # the same pause in every run (the trace's start-up when asked)
date +%s > $OUT/map-start.txt
RPERF_SHOTS=$OUT RPERF_CONTINUOUS=1 RPERF_CSV=$OUT/steps-map.csv $B/rperf $P $OUT/steps-map.steps >> $OUT/rperf.txt 2>&1
ps -o %cpu= -p $P >> $OUT/setup.txt
notifyutil -p com.airpad.perf.save; sleep 3
for i in $(seq 1 30); do ls $C/Library/Caches/PerfRecordings/*.json(N) | grep -q . && { sleep 2; break }; sleep 1; done
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json || echo "NO RECORDING" >> $OUT/setup.txt
[[ -n $XT ]] && wait $XT 2>/dev/null
kill $P 2>/dev/null; trap - EXIT
cat $OUT/setup.txt
