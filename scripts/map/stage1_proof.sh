#!/bin/zsh
# 2d stage 0 — THE stage-1 proof: today's Map (the golden baseline) vs this tree, on the iPhone Simulator and the Mac.
#   scripts/map/stage1_proof.sh <tag>
# 1. builds Debug for the iOS Simulator (build/dd-ios-debug) and the Mac (isolated copy build/runs/<tag>/AirPadMacA.app)
#    (SKIP_BUILD=1 reuses what is there: APP_MAC=<app> to pick the Mac copy)
# 2. runs -MapLookStills (28 look cells × 2 framings, offscreen) and -MapReplay (16 s fixed-step camera path) on both
#    (scripts/map/run_proof.sh; headless, works with the screen locked; Sample Library scratch only)
# 3. compares each against the golden (BASE=build/runs/2d-s1-golden by default: re-captured at step 1.1 with the 1.0
#    scenarios; the stage-0 one stays at build/runs/2d-s0-baseline) with scripts/map/proof_compare.py: stills
#    pixel-identical (TOL_PX, default 0) + orb places ≤ 0.5 pt; replay + every scenario: orb places, camera, pills,
#    hover, card 8 values ≤ 0.5 pt (TOL_PT) every frame, haptics exact; SpriteKit's curves equal.
#    HASH=0 runs without SWIFT_DETERMINISTIC_HASHING (since 1.1 the Map's order is explicit: same result).
# Prints one PASS/FAIL table (also build/runs/<tag>/proof-table.txt); exit 0 = PASS.
# SELFTESTS=1 also runs the Mac Map self-tests (MapPointerSelfTest MacZoomFitSelfTest MacCardSizeSelfTest MacLayoutSelfTest
# EntryMenuSelfTest MapHoverStillsSelfTest MapModelSelfTest MapPauseSelfTest MapReattachSelfTest MapCardHoverSelfTest)
# and the iPhone Simulator's (scripts/map/ios_selftests.sh: MapPointerSelfTest EntryMenuSelfTest MapPauseSelfTest
# MapReattachSelfTest MapCardHoverSelfTest).
set -uo pipefail
TAG=${1:?tag}; R=${0:A:h:h:h}; cd $R
O=$R/build/runs/$TAG; mkdir -p $O; BASE=${BASE:-$R/build/runs/2d-s1-golden}
TOL_PT=${TOL_PT:-0.5}; TOL_PX=${TOL_PX:-0}
log() { echo "$(date '+%F %T') $*" | tee -a $O/proof.log; }
FAIL=0
if [[ ${SKIP_BUILD:-0} != 1 ]]; then
  log "build mac Debug"; zsh scripts/mac/kit/build1.sh Debug $TAG > $O/build-mac.out 2>&1 || { log "mac build FAILED (see $O/build.log)"; FAIL=1; }
  [[ -f $O/build.log ]] && mv $O/build.log $O/build-mac.log
  log "build ios Debug"; zsh scripts/mac/kit/buildios.sh Debug $TAG > $O/build-ios.out 2>&1 || { log "ios build FAILED"; FAIL=1; }
  [[ -f $O/build.log ]] && mv $O/build.log $O/build-ios.log
  (( FAIL )) && { echo "BUILD FAILED"; exit 1; }
fi
APP_MAC=${APP_MAC:-$O/AirPadMacA.app}
[[ -d $APP_MAC ]] || { echo "no Mac app at $APP_MAC"; exit 1; }
log "run ios"; zsh scripts/map/run_proof.sh ios $O/ios both > $O/run-ios.out 2>&1 || { log "ios run did not finish"; FAIL=1; }
log "run mac"; APP=$APP_MAC zsh scripts/map/run_proof.sh mac $O/mac both > $O/run-mac.out 2>&1 || { log "mac run did not finish"; FAIL=1; }
T=$O/proof-table.txt; : > $T
for p in ios mac; do
  python3 scripts/map/proof_compare.py $BASE/$p $O/$p --tol-pt $TOL_PT --tol-px $TOL_PX --label $p \
    --perframe $O/$p-replay-deltas.csv --json $O/$p-compare.json >> $T 2>&1 || FAIL=1
done
if [[ ${SELFTESTS:-0} == 1 ]]; then
  # 2d · 1.3 — MacLayout E1 reads the isolated copy's REMEMBERED sidebar width (another self-test leaves 288; E1 then wants
  # ‹ at 297 while a 900 pt window draws it at 276). Back to the default (232) before the run: 29/29.
  defaults delete ~/Library/Containers/com.doctorpresident.airpad.macA/Data/Library/Preferences/com.doctorpresident.airpad.macA \
    mac.layout.sidebarWidth.v1 2>/dev/null
  ONLY="MapPointerSelfTest MacZoomFitSelfTest MacCardSizeSelfTest MacLayoutSelfTest EntryMenuSelfTest MapHoverStillsSelfTest MapModelSelfTest MapPauseSelfTest MapReattachSelfTest MapCardHoverSelfTest" zsh scripts/mac/kit/selftests.sh $APP_MAC $O/selftests >/dev/null 2>&1
  grep -v DONE $O/selftests/summary.txt | sed 's/^/[selftest] /' >> $T
  grep -v DONE $O/selftests/summary.txt | grep -q ":: \[[A-Za-z]*\] PASS" || true
  grep -v DONE $O/selftests/summary.txt | grep -qv ":: \[[A-Za-z]*\] PASS" && FAIL=1
  # 2d · 1.1 — the iPhone Simulator's Map self-tests (MapPointerSelfTest, EntryMenuSelfTest)
  zsh scripts/map/ios_selftests.sh $O/selftests-ios > /dev/null 2>&1 || FAIL=1
  sed 's/^/[selftest] /' $O/selftests-ios/summary.txt >> $T
fi
echo; echo "== stage-1 proof · $TAG vs ${BASE:t} · $(git rev-parse --short HEAD)$(git diff --quiet || echo +dirty) =="
cat $T
echo "== $( (( FAIL )) && echo FAIL || echo PASS ) =="
exit $FAIL
