#!/bin/zsh
# Hero theme fix · 5 — the late-file stand-in: every cover of the ISOLATED copy's synthetic library is unreadable at launch
# (renamed to `<name>.hold`), back at +HOLD s; the copy opens on Cards. Pass = every card gets its photo without a
# relaunch: one `[MediaArrivals] arrived` per cover on screen, no `.hold` left, stills at +HOLD-2 s (downloading state)
# and at the end (photos). The cohesion check's control on 5fe8a47e: 0 re-reads in 45 s.
# Usage: arrival_test.sh <Perf AirPadMacA.app> <out dir> [hold s=14] [total s=45]
# Never T's Library: only the isolated copy's container (com.doctorpresident.airpad.macA).
set -u
APP=${1:?app}; O=${2:?out}; HOLD=${3:-14}; TOTAL=${4:-45}
KITDIR=${0:A:h:h:h}/kit; source $KITDIR/env.sh
CONT=$HOME/Library/Containers/com.doctorpresident.airpad.macA/Data
LIB=$CONT/Documents/AirPad
[[ -d $LIB/nodes ]] || { echo "no isolated library at $LIB"; exit 2 }
mkdir -p $O; : > $O/app.log
LIST=$O/covers.txt
/usr/bin/python3 - "$LIB" > $LIST <<'PY'
import json, os, sys
lib = sys.argv[1]
for d in sorted(os.listdir(os.path.join(lib, "nodes"))):
    p = os.path.join(lib, "nodes", d, "node.json")
    try: n = json.load(open(p))
    except Exception: continue
    c = n.get("cover_image_relative_path") or n.get("coverImageRelativePath")
    if c and os.path.exists(os.path.join(lib, "nodes", d, c)): print(os.path.join(lib, "nodes", d, c))
PY
N=$(wc -l < $LIST | tr -d ' '); echo "covers: $N"
restore() { while read -r f; do [[ -e "$f.hold" ]] && mv "$f.hold" "$f"; done < $LIST }
trap restore EXIT INT TERM
pkill -f "AirPadMacA.app/Contents/MacOS/AirPad"; sleep 2
rm -rf $CONT/Library/Caches/DisplayImages                      # cold: the photos must come from the files
while read -r f; do mv "$f" "$f.hold"; done < $LIST
echo "held $(find $LIB/nodes -name '*.hold' | wc -l | tr -d ' ') at $(date +%T)"
# Stills drawn in-process (`-MacSnapshot`: works with the screen locked): at +HOLD-2 s (files still away) and at the end.
rm -f $CONT/tmp/macshots/arrival.png $CONT/tmp/macshots/arrival-2.png
P=$($KITDIR/openapp.sh $APP $O/app.log -ApplePersistenceIgnoreState YES -OpenCardView \
    -MacSnapshot arrival -MacSnapshotAfter $((HOLD - 2)) -MacSnapshotAgainAfter $((TOTAL - 1)) ${=EXTRA:-}) || exit 1
echo $P > $O/pid; T0=$(date +%s)
sleep $HOLD; restore; echo "restored at +$(( $(date +%s) - T0 )) s"
sleep $((TOTAL - HOLD + 2))
cp $CONT/tmp/macshots/arrival.png $O/before.png 2>/dev/null; cp $CONT/tmp/macshots/arrival-2.png $O/after.png 2>/dev/null
ARR=$(grep -c "\[MediaArrivals\] arrived" $O/app.log); HELD=$(find $LIB/nodes -name '*.hold' | wc -l | tr -d ' ')
echo "covers $N · arrivals $ARR · .hold left $HELD · pid $P" | tee $O/summary.txt
grep "\[MediaArrivals\]" $O/app.log | head -3
kill $P 2>/dev/null
