#!/bin/zsh
# bench_1439_job.sh <isolated .app> <out dir> <sk|trial|new|newflat|newfast> [gpu|shot|tp] — ONE measured Map run at T's size (Map 1439 × 1028).
# 2d stage 0. Runs INSIDE an axrun.sh job (T's Terminal helper: real events need Accessibility); bench_1439.sh queues it.
# Launches the copy through kit/openapp.sh (never an exec of the binary), sidebar shown at $SB pt (default 288),
# Librarian closed, window $WIN (default 1728 1028) at 0,$WINY (default 33, under the menu bar) = the window of T's
# 11-25 recordings (windowPt 1728 × 1028, Map 1439 × 1028). macOS full screen (FS=1, AXFullScreen) gives a 1728 × 1084
# window and a 1438 × 1084 Map on this display (2d stage 0, 12-02), not T's size, and hides the toolbar's view buttons
# (the steps' toolbar clicks miss). Library place, then bench_1439.steps in two parts with the app's recorder on. gpu = a Metal System Trace (all processes) over the Map part; shot = stills after the pinch-in
# (the size / titles check run, not measured); tp = a Time Profiler attached to the app over the Map part (2d fast-core
# try; from investigator H's uncommitted kit edit). Every run samples proc_pid_rusage into energy.csv (scripts/map/energy.py). Writes <out>/{setup.txt,rperf.txt,recording.json,app.log,…}.
set -u
ROOT=${0:A:h:h:h}; H=$ROOT/scripts/mac/realclick; B=$ROOT/build/mac-perf; K=$ROOT/build/kit
APP=${1:?app}; OUT=${2:?out}; MAP=${3:?sk|trial|new|newflat|newfast}; MODE=${4:-}; mkdir -p $OUT; OUT=${OUT:A}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data
PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
STEPS=${STEPS:-${0:A:h}/bench_1439.steps}
for t in rclick rperf locked; do [[ -x $B/$t ]] || { echo "missing $B/$t (bench_1439.sh compiles the tools)"; exit 2 }; done
[[ -x $K/axfullscreen ]] || { echo "missing $K/axfullscreen"; exit 2 }
R=$B/rclick
[[ $($B/locked) == "locked 1"* ]] && { echo "LOCKED: not running" | tee $OUT/setup.txt; exit 3 }
# The layout the Map's size follows: sidebar shown at $SB, Librarian closed and docked (not floating), callouts seen.
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
defaults write $PREF mac.layout.sidebar.v1 -bool true
defaults write $PREF mac.layout.sidebarWidth.v1 -int ${SB:-288}
defaults write $PREF mac.layout.librarian.v1 -bool false
defaults write $PREF mac.layout.librarianFloat.v1 -bool false
pkill -f "AirPadMacA.app/Contents/MacOS/AirPad"; sleep 1
rm -rf $C/Library/Caches/PerfRecordings
# the Map's launch arguments (bench_1439.sh's map_args: stage 3 passes MAP_ARGS for every Map; the stage-0 form NEW_ARGS
# for the trial still works)
X=(${=MAP_ARGS:-}); [[ -z ${MAP_ARGS:-} && $MAP == trial ]] && X=(${=NEW_ARGS:--LivingTrial map})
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
echo "nodes $(ls $C/Documents/AirPad/nodes | wc -l | tr -d ' ') · $FS · map $MAP · sidebar ${SB:-288} · app $(git -C ${APP:h:h:h:h} rev-parse --short HEAD 2>/dev/null) · kit $(git -C $ROOT rev-parse --short HEAD)$(git -C $ROOT diff --quiet || echo +dirty) · powermode $(pmset -g | awk '/powermode/ {print $2}') · EXTRA $X ${EXTRA:-} · mode ${MODE:-measure}" > $OUT/setup.txt
# the two parts of the steps file
awk '/^#-- map/ {exit} !/^#/' $STEPS > $OUT/steps-pre.steps
awk 'f && !/^#/; /^#-- map/ {f=1}' $STEPS > $OUT/steps-map.steps
if [[ $MODE == shot ]]; then   # size / titles check: stills after the pinch-in and at the end (not a measured run)
  awk '{print} /^map-pinchin/ && ++n == 2 {print "shot-in      wait 1500"; print "shot-in      shot titles-in screen"}' $OUT/steps-map.steps > $OUT/s.tmp
  echo "shot-end     shot end screen" >> $OUT/s.tmp; mv $OUT/s.tmp $OUT/steps-map.steps
fi
RPERF_CSV=$OUT/steps-pre.csv $B/rperf $P $OUT/steps-pre.steps > $OUT/rperf.txt 2>&1
XT=
if [[ $MODE == gpu || $MODE == tp ]]; then
  (( $(df -g / | awk 'NR==2 {print $4}') < 20 )) && { echo "DISK < 20 GB: no trace" >> $OUT/setup.txt; MODE=; }
fi
if [[ $MODE == gpu ]]; then
  xcrun xctrace record --template 'Metal System Trace' --all-processes --time-limit ${TL:-50}s --output $OUT/gpu.trace --no-prompt > $OUT/xctrace.log 2>&1 & XT=$!
  ( while kill -0 $XT 2>/dev/null; do (( $(df -g / | awk 'NR==2 {print $4}') < 15 )) && { echo "DISK GUARD: stopping xctrace" >> $OUT/setup.txt; kill -9 $XT; pkill -9 -f DTServiceHub; }; sleep 2; done ) &
fi
if [[ $MODE == tp ]]; then   # the app's own samples only (attached), main thread split by cause and core type afterwards
  xcrun xctrace record --template 'Time Profiler' --attach $P --time-limit ${TL:-50}s --output $OUT/tp.trace --no-prompt > $OUT/xctrace-tp.log 2>&1 & XT=$!
  ( while kill -0 $XT 2>/dev/null; do (( $(df -g / | awk 'NR==2 {print $4}') < 15 )) && { echo "DISK GUARD: stopping xctrace" >> $OUT/setup.txt; kill -9 $XT; }; sleep 2; done ) &
fi
python3 $ROOT/scripts/map/energy.py $P $OUT/energy.csv 0.5 & EN=$!   # proc_pid_rusage every 0.5 s (energy, P-core share)
sleep 4   # the same pause in every run (the trace's start-up when asked)
date +%s > $OUT/map-start.txt
RPERF_SHOTS=$OUT RPERF_CONTINUOUS=1 RPERF_CSV=$OUT/steps-map.csv $B/rperf $P $OUT/steps-map.steps >> $OUT/rperf.txt 2>&1
ps -o %cpu= -p $P >> $OUT/setup.txt
notifyutil -p com.airpad.perf.save; sleep 3
for i in $(seq 1 30); do ls $C/Library/Caches/PerfRecordings/*.json(N) | grep -q . && { sleep 2; break }; sleep 1; done
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json || echo "NO RECORDING" >> $OUT/setup.txt
[[ -n $XT ]] && wait $XT 2>/dev/null
kill $EN 2>/dev/null
kill $P 2>/dev/null; trap - EXIT
cat $OUT/setup.txt
