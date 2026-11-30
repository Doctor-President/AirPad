#!/bin/zsh
# Sweep 2c 0.3 — reconcile the fixture scratch BEFORE a gauntlet launch, so a fresh Simulator scores like a used one.
#   warm_fixture.zsh <sim> [fixture]      (the app must already be installed on <sim>; the Simulator is booted)
# Why (measured, design-refs/sweep-2c/rig-or8.md): the fixture clone's on-disk block index is stale for 60 nodes
# (59 + OR8's entry, which lacks a block for one short item). The app's block / catalog reconcilers fix that ~5 s
# after launch, in the background, in ~4–5 min — but the gauntlet starts at once, so on a fresh Simulator OR8 is
# asked before its entry is indexed ("No matching entries"). A Simulator whose scratch was reconciled earlier passes.
# This launches the app on the fixture with NO model arguments (it contacts no server), waits until both reconcilers
# log SKIP or END (os_log category bug16), then terminates it. Exit 0 = reconciled; 3 = timed out (stale index).
set -u
SIM=$1; FIXTURE=${2:-~/Developer/fixtures/tom-corpus-2026-09-21}; BID=com.doctorpresident.airpad; LIMIT=${WARM_LIMIT_S:-900}
xcrun simctl boot $SIM 2>/dev/null; xcrun simctl bootstatus $SIM -b >/dev/null
T0=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch --terminate-running-process $SIM $BID -CorpusFixture $FIXTURE -EmbedCPUOnly >/dev/null || exit 1
seen() { xcrun simctl spawn $SIM log show --style compact --start "$T0" \
  --predicate "subsystem == \"$BID\" AND category == \"bug16\" AND eventMessage CONTAINS \"$1\"" 2>/dev/null | grep -cE "$1 (SKIP|END)"; }
t=0; while (( t < LIMIT )); do
  sleep 10; ((t+=10))
  (( $(seen BlockBackfill) > 0 && $(seen CatalogBackfill) > 0 )) && break
done
xcrun simctl terminate $SIM $BID 2>/dev/null
xcrun simctl spawn $SIM log show --style compact --start "$T0" \
  --predicate "subsystem == \"$BID\" AND category == \"bug16\" AND eventMessage CONTAINS \"Backfill\"" 2>/dev/null \
  | grep -oE '(Block|Catalog)Backfill (SKIP|END)[^—]*' | sed 's/^/warm: /'
(( t < LIMIT )) && { echo "warm: fixture reconciled in ${t}s"; exit 0; }
echo "warm: TIMED OUT after ${LIMIT}s: the fixture index may be stale (OR8 reads no entry)"; exit 3
