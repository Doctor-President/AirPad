#!/bin/zsh
# sess.sh <out>   (kit copy of build/runs/b2/sess3.sh; unc / rperf binaries are built from unc.swift and scripts/mac/realclick/rperf.swift)
# sess.sh <out> [steps] — block 2 session (run inside axrun): launch the isolated copy through openapp (never exec), window
# at (0,40) WIN (default 1703 924), front, sidebar shown, Librarian open, Library; rperf the steps; then $POST (zsh, $P/$R
# set); kill by pid. Refuses if another isolated copy is running (never pkill: another agent may own one).
set -u
W=/Users/thomasjurgensen/Developer/AirPad/.claude/worktrees/ws-mac; B=$W/build/mac-perf; R=$B/rclick; K=$W/build/kit
APP=${APP:-$W/build/runs/b2/app/AirPadMacA.app}; OUT=${1:?out}; STEPS=${2:-}; mkdir -p $OUT; OUT=${OUT:A}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
[[ -f ~/Developer/Ops/meta/relay/STOP ]] && { echo STOP; exit 7 }
for i in $(seq 1 9000); do O=$(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad"); [[ -z $O ]] && break; (( i % 600 == 1 )) && echo "waiting: another copy running ($O) $(date +%T)"; sleep 0.2; done   # block 2: grab the gap at once (the builder's matrix yields to a running copy)
O=$(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad"); [[ -n $O ]] && { echo "ANOTHER COPY RUNNING: $O"; exit 5 }
[[ $($B/locked) == "locked 1"* ]] && { echo "LOCKED"; exit 3 }
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
defaults write $PREF mac.cards.width.v1 -float 210
P=$(zsh $W/scripts/mac/kit/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -ProUnlocked YES -MacSelLog YES ${=EXTRA:-}) || exit 1
echo $P > $OUT/pid; trap "kill $P 2>/dev/null" EXIT
# block 2: if another copy started with ours (the builder's matrix polls too), ours yields: quit it, wait, relaunch (≤ 5 tries)
for y in 1 2 3 4 5; do
  sleep 4; F=$(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad" | grep -vx $P); [[ -z $F ]] && break
  echo "yield $y: another copy ($F) started with ours $(date +%T)" | tee -a $OUT/yield.txt; kill $P; sleep 2
  for i in $(seq 1 9000); do O=$(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad"); [[ -z $O ]] && break; sleep 0.2; done
  P=$(zsh $W/scripts/mac/kit/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -ProUnlocked YES -MacSelLog YES ${=EXTRA:-}) || exit 1
  echo $P > $OUT/pid; trap "kill $P 2>/dev/null" EXIT
done
F=$(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad" | grep -vx $P); [[ -n $F ]] && { echo "ANOTHER COPY RUNNING: $F"; exit 5 }
sleep 4; for i in $(seq 1 30); do [[ $($R winpos $P) != *"0×0"* ]] && break; sleep 1; done
$R winmove $P 0 40 >/dev/null; $R winsize $P ${=WIN:-1703 924} >/dev/null; sleep 1
for i in 1 2 3 4 5; do /usr/bin/open "$APP"; sleep 1; FRONT=$(lsappinfo info -only pid $(lsappinfo front) | tr -dc '0-9'); [[ $FRONT == $P ]] && break; done
[[ $FRONT != $P ]] && { echo "NOT FRONTMOST ($FRONT)"; exit 4 }
[[ $($R has $P sidebar.today) == no ]] && { $R click $P toolbar.sidebar >/dev/null; sleep 1 }
LIB=$($R get $P toolbar.librarian AXValue)
[[ ${LIBRARIAN:-open} == open && $LIB != Open ]] && { $R click $P toolbar.librarian >/dev/null; sleep 1 }
[[ ${LIBRARIAN:-open} == closed && $LIB == Open ]] && { $R click $P toolbar.librarian >/dev/null; sleep 1 }
[[ -z ${NOLIB:-} ]] && { $R click $P sidebar.library >/dev/null; sleep 3 }
echo "pid $P · nodes $(ls $C/Documents/AirPad/nodes | wc -l | tr -d ' ') · window $($R winpos $P) · app ${APP:h:t}" > $OUT/setup.txt
$W/build/runs/b2/unc press > $OUT/unc-before.txt 2>&1
[[ -n ${PRE:-} ]] && eval "$PRE"
if [[ -n $STEPS ]]; then grep -v '^#' $STEPS > $OUT/steps.steps; mkdir -p $OUT/shots; RPERF_SHOTS=$OUT/shots RPERF_CSV=$OUT/steps.csv ${RPERF:-$W/build/runs/b2/rperf2} $P $OUT/steps.steps > $OUT/rperf.txt 2>&1; fi
F=$(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad" | grep -vx $P); [[ -n $F ]] && echo "FOREIGN COPY DURING RUN: $F" | tee -a $OUT/setup.txt
$W/build/runs/b2/unc > $OUT/unc-after.txt 2>&1; grep -q "windows [1-9]" $OUT/unc-after.txt && echo "UNC ALERT DURING RUN" | tee -a $OUT/setup.txt
[[ -n ${POST:-} ]] && eval "$POST"
sleep 1; kill $P 2>/dev/null; trap - EXIT
cat $OUT/setup.txt; grep -E 'NOT FOUND|unknown verb|absent' $OUT/rperf.txt 2>/dev/null | head
