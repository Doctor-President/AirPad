#!/bin/zsh
# guard.sh <Debug iPhone Simulator AirPad.app> [outdir] — THE LOOKS GUARD (blob pilot, 2026-12-16; working rules §3c).
# Run it in every run that touches a surface that draws a look, and put its last line in the report.
#   1. blobs.wgsl ↔ BlobsLook.generated.metal current (pinned naga), and the Lab's copies in Ops equal the app's.
#   2. The sample set: the parity rig (-BlobParity), pages 0–1, entries 0 3 7, light + dark, time frozen, a fresh install's
#      Sample Library; every cell compared with Ops design-refs/blobs/approved/ (scripts/looks/guard_compare.py).
#      Page 3 = Good Flow (List thumb rim, 2026-12-17): the Mac List thumbnail + a Cards tile, bench entries 0 3 1 (7 % 6),
#      references in approved/current only. GUARD_PAGES overrides the pages (e.g. "3" for the Good Flow cells alone).
# Unapproved drift = FAIL: stop the run, show T the stills, get a ruling; once T approves a new look, refresh the
# references (REFS=current guard.sh …, which stores the shader's render as approved/current).
set -u
APP=${1:?app}; HERE=${0:A:h}; ROOT=${HERE:h:h}; OUT=${2:-$ROOT/build/runs/looks-guard}; OPS=${OPS:-$HOME/Developer/Ops}
APPR=$OPS/design-refs/blobs/approved; LAB=$OPS/design-refs/lab/looks/blobs
mkdir -p $OUT; rc=0
$HERE/gen_msl.sh --check || rc=1
for f in blobs.wgsl blobs.json; do cmp -s $ROOT/AirPad/Looks/blobs/$f $LAB/$f && echo "lab copy: $f equal" || { echo "lab copy: $f DIFFERS from the app's (scripts/looks/sync_lab.sh)"; rc=1; }; done
ENTRIES="0 3 7" PAGES="${GUARD_PAGES:-0 1 3}" $HERE/rig_shoot.sh $APP $OUT guard >/dev/null
if [[ -n ${REFS:-} ]]; then
  ENTRIES="0 3 7" PAGES="${GUARD_PAGES:-0 1 3}" ENGINE=$([[ $REFS == old-engine ]] && echo old || echo new) $HERE/rig_shoot.sh $APP $OUT refs >/dev/null
  python3 $HERE/guard_compare.py $OUT refs $APPR --write-refs $REFS
fi
python3 $HERE/guard_compare.py $OUT guard $APPR || rc=1
exit $rc
