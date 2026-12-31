#!/bin/zsh
# Lab Map port (2026-12-31) — the Lab's reference: today's Map (iPhone 17 Pro Simulator "CC 2d", the Sample Library in a
# fresh UI-test scratch, frozen clock) in Flat, dark + light, at the four stops S0 4.0 · S1 2.0 · S2 1.0 · S3 0.5, centred
# where the Map opens. Offscreen stills + manifest (run_proof.sh stills with -MapLookStillsStops), then each stop held on
# screen and shot with `simctl io screenshot` (the SwiftUI pills the offscreen stills do not draw).
#   lab_stops.sh <out_dir>      → <out>/stills/{dark,light}-flat-s{0..3}.png + manifest.jsonl, <out>/screens/*.png
set -uo pipefail
OUT=${1:?out}; OUT=${OUT:A}; R=${0:A:h:h:h}; mkdir -p $OUT/screens
SIM=$(xcrun simctl list devices | awk -F'[()]' '/ CC 2d \(/{print $2; exit}')
EXTRA_ARGS="-MapLookStillsStops -MapLookStillsHold" zsh $R/scripts/map/run_proof.sh ios $OUT stills &
RP=$!
seen=()
while kill -0 $RP 2>/dev/null; do
  for h in $(grep -o "\[MAPPROOF\] hold [a-z]*-s[0-9]" $OUT/app.log 2>/dev/null | awk '{print $3}'); do
    if (( ! ${seen[(Ie)$h]} )); then
      seen+=$h
      [[ -z $SIM ]] && SIM=$(xcrun simctl list devices | awk -F'[()]' '/ CC 2d \(/{print $2; exit}')
      xcrun simctl io $SIM screenshot $OUT/screens/$h.png >/dev/null 2>&1 && echo "screen $h"
    fi
  done
  sleep 0.5
done
wait $RP
