#!/bin/zsh
# hoverbench.sh <isolated bench .app> <out> <WxH> <today|goodflow> [extra launch args…] — sweep 2c · 1.5, the hovered card's
# cost, headless (no posted events: the app's `-MacHoverAliveBench` drives the collection view's hover entry point).
# Cards on the copy's own library at a pinned window size; after SETTLE s (30) three 10 s phases: rest · one card live ·
# after leaving (from 1 s after). Per phase: the app's own CPU (getrusage, % of one core) and live-field frames, and from
# the recorder: layer redraws (SwiftUI's drawn layers), the recorder's CPU and main-thread busy. Launches through
# openapp.sh (never the binary directly); quits the copy it started by pid.
set -u
APP=${1:?app}; OUT=${2:?out}; WIN=${3:?WxH}; LOOK=${4:?today|goodflow}; shift 4
KIT=${0:A:h}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
[[ $APP == *AirPadMacA.app ]] || { echo "not the isolated copy"; exit 2 }
case $LOOK in today) L=(-hero.theme today) ;; goodflow) L=(-hero.theme goodFlow) ;; *) echo "look: today|goodflow"; exit 2 ;; esac
mkdir -p $OUT; OUT=${OUT:A}
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
for p in $(pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad"); do kill $p; done; sleep 1   # an isolated copy left running, by pid
rm -rf $C/Library/Caches/PerfRecordings
P=$($KIT/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 400 -PerfSampleAfter 3 \
  -ProUnlocked YES -MacWindowSize $WIN -macFeelHoverAlive YES $L -MacHoverAliveBench -MacHoverAliveBenchSettle ${SETTLE:-30} "$@") || exit 1
trap "kill $P 2>/dev/null" EXIT
for i in $(seq 1 180); do grep -q "\[HoverAliveBench\] \(DONE\|FAIL\)" $OUT/app.log 2>/dev/null && break; kill -0 $P 2>/dev/null || break; sleep 1; done
notifyutil -p com.airpad.perf.save; sleep 6
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json
kill $P 2>/dev/null; trap - EXIT
echo "look $LOOK · win $WIN · args $* · powermode $(pmset -g | awk '/powermode/ {print $2}') · $(pmset -g batt | head -1) · front $(lsappinfo info -only name $(lsappinfo front) | head -1) · $($KIT/../../../build/kit/locked 2>/dev/null | cut -d' ' -f1-2)" > $OUT/setup.txt
grep "\[HoverAliveBench\]" $OUT/app.log | sed 's/^.*\[HoverAliveBench\] //' >> $OUT/setup.txt
[[ -f $OUT/recording.json ]] && python3 - $OUT/recording.json >> $OUT/setup.txt <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
marks={m[1]:m[0] for m in d["marks"] if m[1].startswith("hoveralive")}
print(f"recorder: window {d['device']['windowPt']} lowPower {d['device']['lowPower']} maxFPS {d['device']['maxFPS']}")
for ph in ["rest","live","after"]:
    t0=marks.get(f"hoveralive {ph} start"); t1=marks.get(f"hoveralive {ph} end")
    if t0 is None or t1 is None: print(ph, "no marks"); continue
    dr=sum(sum(c.values()) for t,c in d.get("draws",[]) if t0<=t<=t1)
    v=[x for x in d["vitals"] if t0<=x[0]<=t1]
    cpu=sum(x[2] for x in v)/max(1,len(v)); main=sum(x[3] for x in v)/max(1,len(v))
    pics=[m for m in d["marks"] if t0<=m[0]<=t1 and m[1].startswith("cardpic")]
    print(f"{ph:5s} {t1-t0:.1f} s: layer redraws {dr} ({dr/(t1-t0):.1f} a second) · recorder cpu {cpu:.2f} % · main {main:.2f} % · pictures drawn {len(pics)}")
PY
cat $OUT/setup.txt
