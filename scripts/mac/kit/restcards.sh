#!/bin/zsh
# restcards.sh <isolated bench .app> <out> <WxH> [extra launch args…] — Cards at rest, headless (no real events, so it
# runs without the Accessibility grant): opens Cards on the isolated copy's library at a pinned window size, waits
# SETTLE s (45), records 10 s, prints layer redraws, CPU, main-thread busy, card pictures drawn, display-link ticks.
# Sweep 2c · 1.1 (from session 10's /tmp script; launches through openapp.sh, never the binary directly).
set -u
APP=${1:?app}; OUT=${2:?out}; WIN=${3:?WxH}; shift 3
KIT=${0:A:h}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
[[ $APP == *AirPadMacA.app ]] || { echo "not the isolated copy"; exit 2 }
mkdir -p $OUT; OUT=${OUT:A}
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
pkill -f "AirPadMacA.app/Contents/MacOS/AirPad"; sleep 1; rm -rf $C/Library/Caches/PerfRecordings
P=$($KIT/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 400 -PerfSampleAfter 3 -ProUnlocked YES -OpenCardView -MacWindowSize $WIN "$@") || exit 1
trap "kill $P 2>/dev/null" EXIT
sleep ${SETTLE:-45}
t0=$(python3 -c 'import time; print("%.3f" % time.time())'); sleep 10; t1=$(python3 -c 'import time; print("%.3f" % time.time())')
print -- "cards-rest\t$t0\t$t1" > $OUT/phases.tsv
notifyutil -p com.airpad.perf.save; sleep 6
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json
kill $P 2>/dev/null; trap - EXIT
echo "win $WIN · args $* · powermode $(pmset -g | awk '/powermode/ {print $2}') · $(pmset -g batt | head -1) · front $(lsappinfo info -only name $(lsappinfo front) | head -1)" > $OUT/setup.txt
python3 - $OUT/recording.json $t0 $t1 >> $OUT/setup.txt <<'PY'
import json,sys
d=json.load(open(sys.argv[1])); off=d["wallOffset"]; t0=float(sys.argv[2])-off; t1=float(sys.argv[3])-off
dr=sum(sum(c.values()) for t,c in d.get("draws",[]) if t0<=t<=t1)
v=[x for x in d["vitals"] if t0<=x[0]<=t1]
cpu=sum(x[2] for x in v)/max(1,len(v)); main=sum(x[3] for x in v)/max(1,len(v))
marks=[m for m in d["marks"] if t0<=m[0]<=t1 and m[1].startswith("cardpic")]
allpics=[m for m in d["marks"] if m[1].startswith("cardpic")]
fr=[f for f in d["frames"] if t0<=f[0]<=t1]
print(f"window {d['device']['windowPt']} lowPower {d['device']['lowPower']} maxFPS {d['device']['maxFPS']}")
print(f"REST 10 s: layer redraws {dr} · cpu {cpu:.2f} % · main {main:.2f} % · pictures drawn in window {len(marks)} (whole run {len(allpics)}) · display-link ticks {len(fr)}")
PY
cat $OUT/setup.txt
