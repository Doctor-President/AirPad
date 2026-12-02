#!/bin/zsh
# restcards.sh <isolated bench .app> <out> <WxH> [extra launch args…] — Cards at rest, headless (no real events, so it
# runs without the Accessibility grant): opens Cards on the isolated copy's library at a pinned window size, waits
# SETTLE s (45), records 10 s, prints layer redraws, CPU, main-thread busy, card pictures drawn, display-link ticks.
# Sweep 2c · 1.1 (from session 10's /tmp script; launches through openapp.sh, never the binary directly).
#
# 2d · outcome 3 — `PLACE=recents`: Recents (the launch place) instead of Cards, and the app scrolls its list itself
# (`-MacCardsAutoScroll`, no real events) SCROLL_AT s (30) after launch for 3 s. Prints a per-second table of layer
# redraws from launch, and four windows: arrival (launch → +8 s), rest before the scroll (+16 → scroll start), the scroll
# (start → end + 3 s, the settle tail), rest after it (end + 6 s → + 16 s). Bar (T, "Settle"): both rest windows 0.
# The screen must be on (a display asleep stops the display link: a false 0); the caller holds it (`caffeinate -d -u`).
set -u
APP=${1:?app}; OUT=${2:?out}; WIN=${3:?WxH}; shift 3
KIT=${0:A:h}
PLACE=${PLACE:-cards}
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; PREF=$C/Library/Preferences/com.doctorpresident.airpad.macA
[[ $APP == *AirPadMacA.app ]] || { echo "not the isolated copy"; exit 2 }
mkdir -p $OUT; OUT=${OUT:A}
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
pkill -f "AirPadMacA.app/Contents/MacOS/AirPad"; sleep 1; rm -rf $C/Library/Caches/PerfRecordings
if [[ $PLACE == recents ]]; then
  SCROLL_AT=${SCROLL_AT:-30}
  PLACEARGS=(-MacCardsAutoScroll 400 -MacCardsAutoScrollSeconds 3 -MacCardsAutoScrollAfter $SCROLL_AT)
else
  PLACEARGS=(-OpenCardView)
fi
tl=$(python3 -c 'import time; print("%.3f" % time.time())')
P=$($KIT/openapp.sh $APP $OUT/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 400 -PerfSampleAfter 3 -ProUnlocked YES $PLACEARGS -MacWindowSize $WIN "$@") || exit 1
trap "kill $P 2>/dev/null" EXIT
if [[ $PLACE == recents ]]; then
  sleep $(( SCROLL_AT + 3 + 6 + 10 + 8 ))
  t0=$tl; t1=$(python3 -c 'import time; print("%.3f" % time.time())')
  print -- "recents-run\t$t0\t$t1" > $OUT/phases.tsv
else
  sleep ${SETTLE:-45}
  t0=$(python3 -c 'import time; print("%.3f" % time.time())'); sleep 10; t1=$(python3 -c 'import time; print("%.3f" % time.time())')
  print -- "cards-rest\t$t0\t$t1" > $OUT/phases.tsv
fi
notifyutil -p com.airpad.perf.save; sleep 6
REC=$(ls -t $C/Library/Caches/PerfRecordings/*.json 2>/dev/null | head -1)
[[ -n $REC ]] && cp $REC $OUT/recording.json
kill $P 2>/dev/null; trap - EXIT
echo "place $PLACE · win $WIN · args $* · powermode $(pmset -g | awk '/powermode/ {print $2}') · $(pmset -g batt | head -1) · front $(lsappinfo info -only name $(lsappinfo front) | head -1) · display $(pmset -g assertions | awk '/PreventUserIdleDisplaySleep/ {print $2; exit}')" > $OUT/setup.txt
if [[ $PLACE == recents ]]; then
python3 - $OUT/recording.json $t0 $t1 >> $OUT/setup.txt <<'PY'
import json,sys,math
d=json.load(open(sys.argv[1])); off=d["wallOffset"]; L=float(sys.argv[2])-off; E=float(sys.argv[3])-off
marks=d["marks"]
st=[m[0] for m in marks if m[1].startswith("autoscroll start")]; en=[m[0] for m in marks if m[1].startswith("autoscroll end")]
none=[m for m in marks if m[1].startswith("autoscroll none")]
print(f"window {d['device']['windowPt']} lowPower {d['device']['lowPower']} maxFPS {d['device']['maxFPS']} · lava settle marks {[round(m[0]-L,2) for m in marks if m[1].startswith('lava ')]}")
if none or not st or not en: print("NO SCROLL (autoscroll marks missing):", none); sys.exit(0)
S,N=st[0],en[0]
def win(a,b):
    dr=sum(sum(c.values()) for t,c in d.get("draws",[]) if a<=t<b)
    big=sum(v for t,c in d.get("draws",[]) if a<=t<b for k,v in c.items() if "×" in k and int(k.split()[1].split("×")[0])*int(k.split()[1].split("×")[1])>300000)
    v=[x for x in d["vitals"] if a<=x[0]<b]; cpu=sum(x[2] for x in v)/max(1,len(v))
    fr=len([f for f in d["frames"] if a<=f[0]<b])
    return dr,big,cpu,fr
rows=[("arrival (launch → +8 s)",L,L+8),("REST before scroll (+16 s → scroll)",L+16,S),("scroll + settle tail (start → end + 3 s)",S,N+3),("REST after scroll (end + 6 → + 16 s)",N+6,N+16)]
print(f"scroll {S-L:.1f} → {N-L:.1f} s after launch")
for name,a,b in rows:
    dr,big,cpu,fr=win(a,b); print(f"{name}: {b-a:.1f} s · layer redraws {dr} (full-ground layers {big}) · cpu {cpu:.2f} % · display-link ticks {fr}")
print("per second from launch (s: redraws, ground-layer redraws):")
line=[]
for t,c in d.get("draws",[]):
    if L<=t<=E:
        big=sum(v for k,v in c.items() if "×" in k and int(k.split()[1].split("×")[0])*int(k.split()[1].split("×")[1])>300000)
        line.append(f"{t-L:.0f}:{sum(c.values())}/{big}")
print(" ".join(line))
PY
else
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
fi
cat $OUT/setup.txt
