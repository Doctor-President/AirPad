#!/bin/zsh
# Sweep 2c · 3.3 — the merge two-way check with 1.0 on a SCRATCH Simulator (created here, deleted after; never T's
# library or device). 1.0 seeds and imports a staged entry with pairs of galleries / documents / links / notes (an entry
# 1.0 WROTE); this build is installed over it and merges each pair (`-MergeTwoWay <id>`); 1.0 is installed over THAT
# and opens the merged entry (`-OpenEntryTitled <its title now>`), twice. Reads: entries before/after, the merged
# node.json before/after 1.0 opened it, FormatGuard lines, a screenshot of 1.0 showing it.
# Usage: merge_twoway.sh <1.0 AirPad.app> <this build AirPad.app> <out-dir>
set -u
OLD=$1; NEW=$2; OUT=$3; BID=com.doctorpresident.airpad; GRP=group.com.doctorpresident.airpad; HERE=${0:A:h}
rm -rf $OUT; mkdir -p $OUT
RT=$(xcrun simctl list runtimes | awk '/iOS/ && !/unavailable/ {print $NF}' | tail -1)
UDID=$(xcrun simctl create "CC s3c merge two-way" "iPhone 17 Pro Max" $RT); echo "sim $UDID ($RT)" > $OUT/sim.txt
xcrun simctl boot $UDID; xcrun simctl bootstatus $UDID -b >/dev/null
run() { local label=$1; shift
  xcrun simctl launch --terminate-running-process --console-pty $UDID $BID "$@" > $OUT/console-$label.log 2>&1 &
  local pid=$!; sleep ${SECS:-45}; xcrun simctl io $UDID screenshot $OUT/$label.png >/dev/null 2>&1
  xcrun simctl terminate $UDID $BID 2>/dev/null; sleep 2; kill $pid 2>/dev/null; }
libroot() { local c=$(xcrun simctl get_app_container $UDID $BID data)
  dirname "$(find "$c" -name corpus_index.json -not -path '*Caches*' | head -1)"; }
xcrun simctl install $UDID $OLD
run old-1                                                  # 1.0 seeds the Sample Library
G=$(xcrun simctl get_app_container $UDID $BID $GRP)
python3 $HERE/stage_merge_entry.py "$(libroot)" "$G/AirPad/inbox" > $OUT/staged.txt; ID=$(cat $OUT/staged.txt)
run old-2                                                  # 1.0 imports it: an entry 1.0 wrote
cp -R "$(libroot)" $OUT/lib-10-wrote
xcrun simctl install $UDID $NEW
SECS=60 run new-merge -MergeTwoWay $ID                     # this build merges the pairs
cp -R "$(libroot)" $OUT/lib-merged
# Its title as it is now (the build's naming may have titled it since the import).
T=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['title'])" "$OUT/lib-merged/nodes/$ID/node.json")
xcrun simctl install $UDID $OLD
SECS=50 run old-open -OpenEntryTitled "$T"                 # 1.0 opens the merged entry (screenshot)
SECS=40 run old-open2 -OpenEntryTitled "$T"
cp -R "$(libroot)" $OUT/lib-10-after
grep -h "\[Merge2Way\]" $OUT/console-new-merge.log | tail -1 > $OUT/merge-line.txt
grep -h "FormatGuard\|read-only\|newer" $OUT/console-old-open*.log | head -5 > $OUT/formatguard.txt
xcrun simctl shutdown $UDID; xcrun simctl delete $UDID
echo "$ID"
