#!/bin/zsh
# bench_1439.sh <today's Map Perf app> [<trial / new Map Perf app>] — 2d: the Maps at T's size (Map 1439 × 1028), one command.
# The map-port plan §6 reading ("Both Maps at 1439 pt"), first run at stage 0; again at the end of stages 3, 5 and 8.
#   SK app    = build1.sh Perf <tag> on ws-mac           (today's SpriteKit Map)
#   new app   = build1.sh Perf <tag> on the new-Map branch, opened with $NEW_ARGS (default "-LivingTrial map", the 2b trial)
# Env: OUT (default build/runs/2d-s0-1439) · REPEATS (3) · GPU (1: one Metal System Trace run per Map) · CONFIRM (1: a
#      stills run per Map first, the size gate) · MAPS ("sk trial") · SB (sidebar pt, 288 → Map 1439 wide) · WIN / WINY (1728 1028 at y 33 = T's window) · FS=1 (macOS full screen instead)
#      NEW_ARGS ("-LivingTrial map") · IDLE (120 s of T idle before each run) · TWAIT (7200 s cap waiting for T)
# 2d stage 3 (§6 item 1): three Maps from ONE Perf build of the stage's head (the second app defaults to the first):
#   MAPS="sk new newflat" zsh scripts/map/bench_1439.sh build/runs/<Perf tag>/AirPadMacA.app
#   sk      = today's Map, opened with SK_ARGS      (default "-MapRenderer today -goodflow.map.orbs flat")
#   new     = the new Map, Gravity on, the full ground, "Orbs" = "Reveal": NEW_ARGS (default for `new`
#             "-MapRenderer new -goodflow.map.orbs reveal"; for the stage-0 `trial` "-LivingTrial map")
#   newflat = the new Map with Flat orbs, the control: NEWFLAT_ARGS (default "-MapRenderer new -goodflow.map.orbs flat")
#   newfast = 2d fast-core try (amend c): `new` + -MapFastCores rt (NEWFAST_ARGS). MAPS="new newfast" interleaves them.
#   TP=1: after the repeats, one more run per Map with a Time Profiler attached over the Map part (job mode tp), then
#   scripts/map/tp/report.py → <run>/tp-report.txt (the E-core share row, per cause). Every run also samples
#   proc_pid_rusage (scripts/map/energy.py → energy.csv: energy mJ / s and the P-core share, input block and rest).
#   The reader adds the new Map's size mark ("metal layers new map:") and the fill rows (codes 43–45: fill GPU, frame +
#   fill, fills / s, pool MB). DRY=1 prints each run's job line and the app's launch arguments and exits (no helper,
#   no library restore, no launch).
# Every real-event phase is queued to T's Terminal helper (Ops meta/relay/bin/axrun.sh); this script never posts an event
# and never execs the app (the job launches it through kit/openapp.sh). Before each run: unlocked, T idle ≥ $IDLE s, no
# build / Simulator / model server (quiet_watch.sh; a run with BUSY seconds is thrown away and repeated), ≥ 15 GB free.
# A run counts only when its recording dumps the Map layer at 1439 × 1028 (± 1). caffeinate -d -u -i is held (through the
# helper) for the whole phase. Output: <OUT>/<map>-<n>/ per run (read.json), <OUT>/table.md, <OUT>/progress.log.
# Library: every reading starts from the same settled realistic library, Documents/AirPad.realistic-settled in the
# copy's container (262 entries; made at 2d stage 0 on 12-02: fresh install + the kit's warm-up + two more launches until
# the launch scan had nothing left (every needs_ai_processing false, 40 entries with an FM substrate summary, the
# Map's layout persisted) — a fresh install still runs the FM and moves orbs in its first launches). LIBRESET=0 skips the
# restore. To remake it: rm the seed's realistic-library.done, LIB=realistic scripts/mac/perf/run.sh install <Debug app>
# <SK app>, open the SK copy (kit/openapp.sh) until its log stops growing and no node.json has
# "needs_ai_processing" : true, quit it, ditto Documents/AirPad → that folder.
set -u
ROOT=${0:A:h:h:h}; HERE=${0:A:h}; cd $ROOT
SK=${1:?today\'s Map Perf app}; NEW=${2:-$1}; SK=${SK:a}; NEW=${NEW:a}   # :a, not :A (the trial worktree's build/ is a symlink to ws-mac's)
OUT=${OUT:-$ROOT/build/runs/2d-s0-1439}; mkdir -p $OUT; touch $OUT/.keep; OUT=${OUT:A}
REPEATS=${REPEATS:-3}; IDLE=${IDLE:-120}; TWAIT=${TWAIT:-7200}
AX=~/Developer/Ops/meta/relay/bin/axrun.sh; RELAY=~/Developer/Ops/meta/relay/bin/relay.py
B=$ROOT/build/mac-perf; K=$ROOT/build/kit; H=$ROOT/scripts/mac/realclick; JOB=$HERE/bench_1439_job.sh
C=~/Library/Containers/com.doctorpresident.airpad.macA/Data
log() { echo "$(date '+%F %T') $*" | tee -a $OUT/progress.log }
# each Map's app and launch arguments (stage 3: three Maps from one build)
map_app() { [[ $1 == sk ]] && echo $SK || echo $NEW }
map_args() {
  case $1 in
    sk)      echo ${SK_ARGS--MapRenderer today -goodflow.map.orbs flat} ;;
    new)     echo ${NEW_ARGS:--MapRenderer new -goodflow.map.orbs reveal} ;;
    newflat) echo ${NEWFLAT_ARGS:--MapRenderer new -goodflow.map.orbs flat} ;;
    newfast) echo ${NEWFAST_ARGS:--MapRenderer new -goodflow.map.orbs reveal -MapFastCores rt} ;;   # 2d fast-core try
    trial)   echo ${NEW_ARGS:--LivingTrial map} ;;
    *)       echo "unknown map $1" >&2; return 1 ;;
  esac
}
# the job line queued to T's Terminal helper (run_one sends it; DRY=1 prints it)
job_line() {   # job_line <map> <out dir> [mode]
  echo "SB=${SB:-288} WIN='${WIN:-1728 1028}' WINY=${WINY:-33} FS=${FS:-0} MAP_ARGS='$(map_args $1)' EXTRA='${EXTRA:-}' zsh $JOB $(map_app $1) $2 $1 ${3:-}"
}
MAPS=(${=MAPS:-sk trial})
for m in $MAPS; do map_args $m >/dev/null || exit 2; done
if [[ ${DRY:-0} == 1 ]]; then   # the argument assembly only: what each run would queue and launch
  echo "DRY: OUT $OUT · REPEATS $REPEATS · GPU ${GPU:-1} · CONFIRM ${CONFIRM:-1} · MAPS $MAPS"
  for m in $MAPS; do
    echo "== $m · app $(map_app $m) ($(git -C ${$(map_app $m):h:h:h:h} rev-parse --short HEAD 2>/dev/null))"
    echo "   job: $(job_line $m $OUT/$m-1)"
    echo "   the job launches: openapp.sh $(map_app $m) <out>/app.log -ApplePersistenceIgnoreState YES -PerfRecorder YES -PerfRecorderSeconds 900 $(map_args $m) ${EXTRA:-}"
  done
  echo "   order: $( [[ ${CONFIRM:-1} == 1 ]] && for m in $MAPS; do echo -n "$m-confirm(shot) "; done)$(for i in $(seq 1 $REPEATS); do for m in $MAPS; do echo -n "$m-$i "; done; done)$( [[ ${GPU:-1} == 1 ]] && for m in $MAPS; do echo -n "$m-gpu(trace) "; done)$( [[ ${TP:-0} == 1 ]] && for m in $MAPS; do echo -n "$m-tp(time profiler) "; done)"
  exit 0
fi

# ── preflight (compiles happen here, never during a run) ──
mkdir -p $B $K
for t in rclick rperf locked; do [[ $B/$t -nt $H/$t.swift ]] || swiftc -O -o $B/$t $H/$t.swift 2>/dev/null; done
[[ $K/axfullscreen -nt $HERE/axfullscreen.swift ]] || swiftc -O -o $K/axfullscreen $HERE/axfullscreen.swift 2>/dev/null
for t in $B/rclick $B/rperf $B/locked $K/axfullscreen; do [[ -x $t ]] || { log "missing tool $t"; exit 2 }; done
zsh scripts/mac/kit/check_no_exec.sh >/dev/null || { log "check_no_exec failed"; exit 2 }
/usr/bin/python3 $RELAY clicks "2d Map reading at 1439" || { log "click helper not running (T pushed once): stop"; exit 90 }
pmset -g batt | grep -q "AC Power" || { log "not on AC: stop"; exit 2 }
pm=$(pmset -g | awk '/powermode/ {print $2}'); [[ $pm == 1 ]] && { log "Low Power Mode on: stop"; exit 2 }
SNAP=$C/Documents/AirPad.realistic-settled
if [[ ${LIBRESET:-1} == 1 ]]; then
  [[ -d $SNAP ]] || { log "no $SNAP (see the header): stop"; exit 2 }
  pgrep -f "AirPadMacA.app/Contents/MacOS/AirPad" >/dev/null && { log "an isolated copy is running: quit it first: stop"; exit 2 }
  rm -rf $C/Documents/AirPad && ditto $SNAP $C/Documents/AirPad && log "library restored from ${SNAP:t}"
fi
N=$(ls $C/Documents/AirPad/nodes | wc -l | tr -d ' '); E=$(grep -l '"substrate_summary"' $C/Documents/AirPad/nodes/*/node.json | wc -l | tr -d ' '); LIBK=$(cat $C/Documents/AirPad/.k3-library 2>/dev/null)
log "preflight: OS $(sw_vers -productVersion) ($(sw_vers -buildVersion)) · powermode $pm · AC · free $(df -g / | awk 'NR==2 {print $4}') GB · library $LIBK $N entries ($E with a substrate summary) · SK $(git -C ${SK:h:h:h:h} rev-parse --short HEAD) · new $(git -C ${NEW:h:h:h:h} rev-parse --short HEAD)"
[[ $LIBK == realistic ]] || { log "the copy's library is not the realistic one: stop"; exit 2 }

# ── keep awake for the whole phase (through the helper, like earlier runs), bound to this script's pid (-w: never
#    open-ended, builder-common amend a; it ends with the script even if the EXIT trap never runs) ──
CAF=$($AX "nohup caffeinate -d -u -i -w $$ >/dev/null 2>&1 & echo \$!" 60 | tr -dc '0-9')
[[ -n $CAF ]] && kill -0 $CAF 2>/dev/null || { log "caffeinate did not start (helper rc $?): stop"; exit 90 }
log "caffeinate -d -u -i pid $CAF"
trap 'kill $CAF 2>/dev/null; log "caffeinate $CAF stopped"' EXIT

# ── T first: unlocked, T idle ≥ IDLE; a drop in idle while we post nothing = T is here → wait (5 min polls, cap TWAIT) ──
LASTEND=0; TSTART=
gate() {
  local now idle lk tflag=0
  while true; do
    now=$(date +%s); idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}')
    lk=$($B/locked)
    if (( LASTEND > 0 && idle + 10 < now - LASTEND )) || [[ $lk == "locked 1"* ]]; then
      (( tflag == 0 )) && { log "T active or screen locked (idle ${idle}s, $(( now - LASTEND ))s since our last event; $lk; front $(lsappinfo info -only bundleid $(lsappinfo front) | sed -n 's/.*bundleID="\(.*\)".*/\1/p')): waiting"; tflag=1; TSTART=${TSTART:-$now}; }
      (( now - TSTART > TWAIT )) && { log "waited ${TWAIT}s for T: stop"; exit 8 }
      LASTEND=0; sleep 300; continue
    fi
    (( idle >= IDLE )) && break
    sleep 15
  done
  TSTART=
  local free=$(df -g / | awk 'NR==2 {print $4}'); (( free < 15 )) && { log "DISK $free GB < 15: stop"; exit 5 }
  GATE="idle ${idle}s · free ${free} GB · front $(lsappinfo info -only bundleid $(lsappinfo front) | sed -n 's/.*bundleID="\(.*\)".*/\1/p')"
}

# run_one <map> <tag> [gpu|shot] → 0 counted, 1 thrown (dir renamed), exits on a dead helper
run_one() {
  local map=$1 tag=$2 mode=${3:-} o=$OUT/$2 rc busy
  gate
  rm -rf $o; mkdir -p $o
  zsh scripts/mac/perf/quiet_watch.sh $o/quiet.log & local QW=$!
  # the job runs in T's Terminal; it adds the Map's arguments (map_args) to the launch
  $AX "$(job_line $map $o $mode)" 420 > $o/job.out 2>&1; rc=$?
  LASTEND=$(date +%s)
  kill $QW 2>/dev/null
  (( rc == 90 )) && { /usr/bin/python3 $RELAY clicks "2d stage-0 Map reading"; log "helper dead (90) at $tag: stop"; exit 90 }
  busy=$(grep -c BUSY $o/quiet.log)
  if [[ $mode == gpu && -d $o/gpu.trace ]]; then
    xcrun xctrace export --input $o/gpu.trace --xpath '/trace-toc/run[@number="1"]/data/table[@schema="metal-gpu-intervals"]' --output $o/gpu.xml > /dev/null 2>&1
    { for p in AirPad WindowServer; do echo "== gpuparse $p"; python3 scripts/perf/gpuparse.py $o/gpu.xml $p; python3 scripts/perf/gpudist.py $o/gpu.xml $p; done; } > $o/gpu-summary.txt 2>&1
    rm -f $o/gpu.xml; [[ ${KEEPTRACE:-1} == 1 ]] || rm -rf $o/gpu.trace
  fi
  [[ -f $o/recording.json ]] && python3 $HERE/bench_1439_read.py $o > $o/read.txt 2>&1
  if [[ $mode == tp && -d $o/tp.trace ]]; then   # the fast-core try: main-thread samples by cause and core type
    xcrun xctrace export --input $o/tp.trace --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' --output $o/tp.xml > /dev/null 2>&1
    python3 $HERE/tp/tp.py $o/tp.xml > /dev/null 2>&1 && python3 $HERE/tp/report.py $o > $o/tp-report.txt 2>&1
    rm -f $o/tp.xml; [[ ${KEEPTRACE:-1} == 1 ]] || rm -rf $o/tp.trace
  fi
  local ok=$(python3 -c "import json; print(int(json.load(open('$o/read.json')).get('size_ok', False)))" 2>/dev/null)
  local sz=$(grep '^size:' $o/read.txt 2>/dev/null | head -1)
  log "$tag ($map${mode:+ $mode}) rc $rc · $GATE · BUSY $busy · $sz · $(grep -E '^one_vsync_pct|^per_second_median|^per_second_min|^main_vitals_p50_p95|^drawable_wait_p50_p95|^rest_frames|^fastcores|^energy' $o/read.txt 2>/dev/null | tr '\n' ' ')$(head -1 $o/tp-report.txt 2>/dev/null)"
  if [[ $rc != 0 || $busy != 0 || $ok != 1 ]]; then
    local k=1; while [[ -e $o-thrown-$k ]]; do k=$((k+1)); done; mv $o $o-thrown-$k
    log "$tag THROWN (rc $rc, BUSY $busy, size_ok ${ok:-?}) → $tag-thrown-$k"; return 1
  fi
  return 0
}
try() { local n=0; while (( n < 3 )); do run_one "$@" && return 0; n=$((n+1)); done; log "$2: 3 tries thrown: stop"; exit 7 }

if [[ ${CONFIRM:-1} == 1 ]]; then
  for m in $MAPS; do
    run_one $m $m-confirm shot || { log "size gate failed for $m: read $OUT/$m-confirm-thrown-*/read.txt, then set SB (or report the size); stop"; exit 7 }
  done
fi
for i in $(seq 1 $REPEATS); do for m in $MAPS; do try $m $m-$i; done; done
[[ ${GPU:-1} == 1 ]] && for m in $MAPS; do try $m $m-gpu gpu; done
[[ ${TP:-0} == 1 ]] && for m in $MAPS; do try $m $m-tp tp; done
(( REPEATS + ${GPU:-1} + ${TP:-0} == 0 )) && { log "confirm only: done"; exit 0 }
python3 $HERE/bench_1439_read.py --table $(for m in $MAPS; do for i in $(seq 1 $REPEATS); do echo $OUT/$m-$i; done; [[ ${GPU:-1} == 1 ]] && echo $OUT/$m-gpu; [[ ${TP:-0} == 1 ]] && echo $OUT/$m-tp; done) > $OUT/table.md
[[ ${TP:-0} == 1 ]] && for m in $MAPS; do { echo; echo "### $m-tp (Time Profiler, main thread)"; echo '```'; cat $OUT/$m-tp/tp-report.txt 2>/dev/null; echo '```'; } >> $OUT/table.md; done
log "done: $OUT/table.md"
cat $OUT/table.md
