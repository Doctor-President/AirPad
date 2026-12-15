#!/bin/zsh
# Hero theme fix · 3 — the Cards speed gate on T's phone (one short run, ~10 min): the "Map Bench" app (build_bench.sh:
# com.doctorpresident.mapbench, no iCloud, its own scratch with the Sample Library: it cannot reach T's library) runs
# `-HeroCardsBench <layout>` under each Hero theme; the summaries come back from the app's Caches/herocards.txt; the app is
# removed at the end (also on an error or Ctrl-C).
#   scripts/map/phone/run_cards.sh <MapBench.app> <out> --i-warned-T
# No XCUITest (no automation prompt), no setting of T's changed, no App Store Connect.
set -u
APP=${1:?app}; OUT=${2:?out}; [[ ${3:-} == --i-warned-T ]] || { echo "tell T first (relay.py notify), then pass --i-warned-T"; exit 2 }
UDID=00008150-001E58283A8B401C; BUNDLE=com.doctorpresident.mapbench; mkdir -p $OUT; LOG=$OUT/run.log; : > $LOG
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
T0=$(date +%s); say() { echo "[$(( ($(date +%s) - T0) / 60 ))m] $*" | tee -a $LOG }
cleanup() { timeout 120 xcrun devicectl device uninstall app --device $UDID $BUNDLE > $OUT/uninstall.log 2>&1 && say "Map Bench removed" || say "REMOVE BY HAND: xcrun devicectl device uninstall app --device $UDID $BUNDLE" }
zsh ${0:A:h}/build_bench.sh --verify $APP > /dev/null 2>&1 || { say "STOP: the bench does not verify"; exit 3 }
timeout 90 xcrun devicectl device info details --device $UDID > $OUT/details.txt 2>&1   # wakes the tunnel
timeout 60 xcrun devicectl device info lockState --device $UDID --json-output $OUT/lock.json > /dev/null 2>&1 || { say "STOP: phone not reachable (plug in, unlock)"; exit 2 }
say "installing Map Bench"
timeout 300 xcrun devicectl device install app --device $UDID $APP > $OUT/install.log 2>&1 || { tail -3 $OUT/install.log | tee -a $LOG; say "STOP: install failed"; exit 4 }
trap cleanup EXIT INT TERM
CALL=(); for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do CALL+=(-com.airpad.callouts.$k YES); done
# a seeding launch first (the Sample Library seeds into the bench's scratch), then the cases
timeout 90 xcrun devicectl device process launch --device $UDID --terminate-existing $BUNDLE -- $CALL > $OUT/launch-seed.log 2>&1; sleep 25
for TH in today goodFlow; do for L in grid2 grid3 carousel vertical; do
  say "case $TH $L"
  timeout 90 xcrun devicectl device process launch --device $UDID --terminate-existing $BUNDLE -- -hero.theme $TH -HeroCardsBench $L $CALL > $OUT/launch-$TH-$L.log 2>&1 || say "launch failed ($TH $L)"
  sleep 48
done; done
timeout 120 xcrun devicectl device copy from --device $UDID --domain-type appDataContainer --domain-identifier $BUNDLE \
  --source Library/Caches/herocards.txt --destination $OUT/herocards.txt > /dev/null 2>&1 || say "could not copy the results"
grep SUMMARY $OUT/herocards.txt 2>/dev/null | sed 's/.*SUMMARY //' | tee -a $LOG
say "done"
