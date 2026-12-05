#!/bin/zsh
# 2d · stage 7 · 7.6 — the phone reading (design-refs/sweep-2d/stage7-design.md §4): install "Map Bench", run the scripted
# cases, record the traces, read them, then the hand launch for T and the uninstall.
#
#   scripts/map/phone/run_phone.sh <UDID> --i-warned-T [--no-hand] [--keep] [--app <MapBench.app>] [--continue-past-20]
#   scripts/map/phone/run_phone.sh sim --dry-sim [--no-build] [--short] [--ask-at <min>] [--force-fail <case>]
#
# DEVICE MODE is run by the lead only, inside T's stage-7 touch (after `relay.py notify` and the touch file), and only with
# --i-warned-T: the lead tells T in the same turn, before the command, "running on your phone now; no prompt is expected;
# if 'Untrusted Developer' appears, tell me". The app is "Map Bench" (com.doctorpresident.mapbench: no iCloud, no app group,
# its own scratch with the Sample Library; scripts/map/phone/build_bench.sh), never AirPad. No XCUITest on the phone, no
# setting of T's changed, no -allowProvisioningUpdates, no App Store Connect. Nothing runs past ~20 minutes without asking T.
#
# --dry-sim runs every step against the "CC 2d" Simulator instead (the same cases and launch arguments, the bench flags built
# for the Simulator, not re-signed: build/dd-ios-bench), except devicectl, which is printed as "[dry-sim] skipped: …". The
# traces are real Metal System Traces of the Simulator (7.7: so the record / kill / export / parse / delete path runs; the
# Simulator's GPU work is SimMetalHost's, so the parse reads no rows for the bench there). It checks: every case DONE, the read
# table printed, the cleanup ran (the Simulator's app removed). --short shortens the heat run's mix (300 → 40 s); the hand step
# never waits in a dry run; the halo wait still applies. --force-fail <case> (dry-sim only) fails that case 25 s in (the trap's
# test). --ask-at <min> moves the 20-minute question (the gate's test).
#
# 7.7 (review L-2, L-3, L-5):
# - A trap (EXIT / INT / TERM) stops only the processes this script started (its background trace jobs and their children:
#   timeout, xctrace), deletes any trace whose recording did not finish, and uninstalls Map Bench (com.doctorpresident.mapbench
#   only). A SIGKILL cannot be trapped: then `xcrun devicectl device uninstall app --device <UDID> com.doctorpresident.mapbench`.
# - A failed scripted step (a launch, no DONE) reads the crash logs, stops the scripted part and moves on to T's hand, as long
#   as the app is installed and the storage line read `bench-scratch`. A wrong storage line stops at once and uninstalls (it is
#   read while P0 runs, a few seconds after the launch).
# - T's time: the traces are exported and read, and the table printed, AFTER T's hand and the confirmed uninstall (T can unplug
#   then: the script says so). Every line carries the minutes since the start. From --ask-at (default 20) minutes on, the script
#   asks once ("ASK T") and, at the next step, waits for the lead: `touch <out>/continue` (go on) or `touch <out>/stop` (skip
#   the rest, uninstall); no answer in 10 min = stop. `--continue-past-20` = T already said yes to going past 20 minutes.
# - T's hand ends when the lead runs `touch <out>/hand-done` (or Return, if run in a terminal); at most 15 min.
# - The bench's executable is MapBench (build_bench.sh renames it): the trace parse filters on "MapBench", the crash logs on
#   "mapbench" (bundle id / executable); T's own AirPad never matches. Crash logs not naming the bench are deleted unread.
#
# The schedule (design §4b; 7.6 rulings):
#   P0  New · dark · Flat:  seed (+ a rest: its footprint is the seeding launch's, inflated by the seed: not the baseline)
#   P1  New · dark · Flat, a relaunch: rest = the memory baseline (no still made in this process; -MapPhoneDriveHaloWait 0 — the
#       launch's newcomer halo is live, so this rest's frames are printed with their wakes by reason, not read against the bar)
#   P2  New · light · Reveal: mix 40 s, trace 20 s
#   P3  Today · dark · Flat (the control): mix 40 s, trace 20 s
#   P4  New · dark · Reveal (heat): cool (thermal nominal, ≤ 120 s), fill, cards (10 opens, a pan to a fresh area between
#       them), mix 300 s (traces at 0:30 and 4:30), rest — the halo born at this launch is gone after the mix, so the driver's
#       halo wait (lead's ruling b) is short and this rest is the "0 frames at rest" reading; its footprint is "after fill"
#   then the hand launch (Tilt light on), the uninstall (confirmed: T can unplug), and only then (the Mac alone) the traces
#   exported, parsed and deleted, and the read table.
# Every launch passes the first-run callout keys (else the first case runs under a card). Every devicectl / xctrace / simctl
# call is under `timeout`. Recordings: <out>/<case>/{phone-drive.json,recording.json,read.txt}; the table: <out>/table.md.
set -u
W=${0:A:h:h:h:h}; cd $W
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
UDID=${1:-}; [[ -z $UDID || $UDID == --* ]] && { echo "usage: run_phone.sh <UDID> --i-warned-T [--no-hand] [--keep] | run_phone.sh sim --dry-sim"; exit 64 }
shift
WARNED=0; DRY=0; BUILD=1; HAND=1; KEEP=0; SHORT=0; APP=$W/build/runs/2d-s7-bench/MapBench.app; CONT20=0; ASKAT=20; FORCEFAIL=""
while (( $# )); do
  case $1 in
    --i-warned-T) WARNED=1 ;; --dry-sim) DRY=1 ;; --no-build) BUILD=0 ;; --no-hand) HAND=0 ;; --keep) KEEP=1 ;; --short) SHORT=1 ;;
    --app) APP=$2; shift ;; --continue-past-20) CONT20=1 ;; --ask-at) ASKAT=$2; shift ;; --force-fail) FORCEFAIL=$2; shift ;;
    *) echo "unknown option $1"; exit 64 ;;
  esac; shift
done
(( DRY || WARNED )) || { echo "REFUSED: pass --i-warned-T only after T has been told the phone run is starting (~20 min)."; exit 2 }
(( DRY )) || [[ -z $FORCEFAIL && $ASKAT == 20 ]] || { echo "REFUSED: --force-fail / --ask-at are dry-sim tests"; exit 64 }
OUT=$W/build/runs/2d-s7-phone-$( (( DRY )) && echo drysim- )$(date +%Y%m%d-%H%M%S); mkdir -p $OUT; touch $OUT/.keep; TMP=$OUT/.tmp; mkdir -p $TMP
LOG=$OUT/run.txt
T0=$SECONDS
el() { printf '%.1f' $(( (SECONDS - T0) / 60.0 )) }
say() { print -r -- "[run_phone $(date +%H:%M:%S) +$(el) min] $*" | tee -a $LOG }
die() { say "STOP: $*"; exit ${2:-2} }   # the EXIT trap stops the background jobs, deletes partial traces and uninstalls
SIM=9A9CFA0C-A27A-453F-BA3F-FE4B0496BD89
# PROC: the trace parse's process filter = the bench's executable (build_bench.sh renames it MapBench), never "AirPad"
if (( DRY )); then BUNDLE=com.doctorpresident.airpad; APP=$W/build/dd-ios-bench/Build/Products/Release-iphonesimulator/AirPad.app; TDEV=$SIM
else BUNDLE=com.doctorpresident.mapbench; TDEV=$UDID; fi
PROC=MapBench
INSTALL_TRIED=0; CLEANED=0; STORAGE_OK=0; STOP20=0; ASKED=0; BGPIDS=()

# ---- the trap: only this script's own processes; partial traces; the uninstall (7.7, review L-2) --------------------------
desc() { local p; for p in $(pgrep -P $1 2>/dev/null); do desc $p; print $p; done }
alive() { local p; for p in "$@"; do kill -0 $p 2>/dev/null && return 0; done; return 1 }
stop_bg() {      # the background jobs this script started (trace recorders) and every child of theirs (timeout, xctrace)
  local p all=() round i
  for round in 1 2; do   # twice: a child spawned between the snapshot and the kill
    all=(); for p in $BGPIDS; do all+=($(desc $p)); kill -0 $p 2>/dev/null && all+=($p); done
    (( ${#all} )) || break
    say "stopping this script's own background jobs: pids ${all}"
    kill -TERM $all 2>/dev/null
    for i in {1..30}; do alive $all || break; sleep 1; done
    alive $all && { say "  still running after 30 s: SIGKILL"; kill -KILL $all 2>/dev/null; sleep 1 }
  done
  for p in $BGPIDS; do wait $p 2>/dev/null; done
  BGPIDS=()
  local m; for m in $TMP/*.recording(N); do rm -rf ${m%.recording}.trace $m; say "  partial trace deleted: ${${m:t}%.recording}"; done
  return 0
}
waitbg() { local p; for p in $BGPIDS; do wait $p 2>/dev/null; done; BGPIDS=() }
on_exit() {
  local rc=$?
  trap - EXIT INT TERM
  stop_bg
  (( INSTALL_TRIED && ! CLEANED )) && cleanup
  local left=($TMP/*.trace(N))   # complete traces not read yet (an interrupted reading): kept, said
  (( ${#left} )) && say "${#left} complete trace(s) left unread in $TMP (read with xctrace export, or rm -rf $TMP/*.trace)"
  say "exit $rc"
  exit $rc
}
trap on_exit EXIT
trap 'say "INTERRUPTED (SIGINT)"; exit 130' INT
trap 'say "INTERRUPTED (SIGTERM)"; exit 143' TERM

# ---- the 20-minute box (7.7, review L-3): ask once; at the next step wait for the lead's answer ---------------------------
gate20() {       # gate20 <the step about to start>: 0 = go on, 1 = stop here
  (( STOP20 )) && return 1
  (( CONT20 || SECONDS - T0 < ASKAT * 60 )) && return 0
  (( ASKED )) || { ASKED=1; say "ASK T: $(el) min have passed (the box is ${ASKAT}). Go on? Lead: touch $OUT/continue to go on, or touch $OUT/stop to stop here (Map Bench is uninstalled; the reading runs on the Mac)." }
  say "waiting for the lead before '$1' (up to 10 min; no answer = stop)"
  local t=$SECONDS
  while (( SECONDS - t < 600 )); do
    [[ -e $OUT/continue ]] && { CONT20=1; say "lead: continue"; return 0 }
    [[ -e $OUT/stop ]] && { STOP20=1; say "lead: stop"; return 1 }
    sleep 5
  done
  STOP20=1; say "no answer in 10 min: stop"; return 1
}
CALLOUTS=(); for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do
  CALLOUTS+=(-com.airpad.callouts.$k YES); done
BASE=(-UITestLibrary -UITestSampleLibrary -OpenMap $CALLOUTS -perf.recorder.on YES)
MIX4=300; (( DRY && SHORT )) && MIX4=40

# The touch rule (Simulator mode only: in device mode this script IS the touch): hold while another touch is live.
hold() {
  (( DRY )) || return 0
  setopt localoptions nullglob; local R=~/Developer/Ops/meta/relay f live
  while true; do live=0; for f in $R/touch-*-start; do [[ -f ${f%-start}-answers.md ]] || live=1; done
    (( live )) || return 0; say "touch rule: hold"; sleep 60; done
}

# ---- the two targets ----------------------------------------------------------------------------------------------------
cont() { timeout 30 xcrun simctl get_app_container $SIM $BUNDLE data 2>/dev/null }
dev_install() {
  if (( DRY )); then hold; timeout 60 xcrun simctl terminate $SIM $BUNDLE > /dev/null 2>&1; timeout 120 xcrun simctl uninstall $SIM $BUNDLE > /dev/null 2>&1
    timeout 180 xcrun simctl install $SIM $APP
  else timeout 300 xcrun devicectl device install app --device $UDID $APP > $TMP/install.log 2>&1; fi
}
dev_launch() {   # dev_launch <tag> <args…>
  local tag=$1; shift
  if (( DRY )); then hold; timeout 30 xcrun simctl terminate $SIM $BUNDLE > /dev/null 2>&1
    timeout 60 xcrun simctl launch $SIM $BUNDLE "$@" > $TMP/launch-$tag.log 2>&1
  else timeout 90 xcrun devicectl device process launch --device $UDID --terminate-existing $BUNDLE -- "$@" > $TMP/launch-$tag.log 2>&1; fi
}
dev_pull() {     # dev_pull <path under the container> <dest>
  rm -rf $2
  if (( DRY )); then local D=$(cont); [[ -n $D && -e $D/$1 ]] && cp -R $D/$1 $2
  else timeout 120 xcrun devicectl device copy from --device $UDID --domain-type appDataContainer --domain-identifier $BUNDLE \
         --source $1 --destination $2 > /dev/null 2>&1; fi
  [[ -e $2 ]]
}
dev_stop() {     # the Simulator: terminate; the phone: the next launch's --terminate-existing, or the uninstall, ends it
  (( DRY )) && timeout 30 xcrun simctl terminate $SIM $BUNDLE > /dev/null 2>&1
  return 0
}
crashlogs() {    # a stalled or failed step: read the phone's crash logs before guessing (memory devicectl-tunnel-and-crash-logs)
  (( DRY )) && { say "[dry-sim] skipped: xcrun devicectl device copy from --domain-type systemCrashLogs (crash logs)"; return }
  local D=$TMP/crash-all f n=0; rm -rf $D; mkdir -p $OUT/crashlogs
  timeout 180 xcrun devicectl device copy from --device $UDID --domain-type systemCrashLogs --source / --destination $D > /dev/null 2>&1
  # the bench only (its bundle id / its executable MapBench); every other app's log is deleted unread (review I-7)
  for f in ${(0)"$(grep -l -r -i --null -- mapbench $D 2>/dev/null)"}; do [[ -f $f ]] && cp "$f" $OUT/crashlogs/ && n=$((n + 1)); done
  rm -rf $D
  say "crash logs naming the bench: $n kept in crashlogs/ ($(ls $OUT/crashlogs 2>/dev/null | head -3 | tr '\n' ' '))"
}
trace() {        # trace <name> <seconds>: record an on-screen Metal System Trace now (≈ 1 GB per 20 s on the phone); read later
  local n=$1 s=$2 rc
  hold
  : > $TMP/$n.recording   # the mark of a recording in progress: the trap deletes such a trace
  timeout $((s + 90)) xcrun xctrace record --device $TDEV --template 'Metal System Trace' --all-processes --time-limit ${s}s \
    --output $TMP/$n.trace --no-prompt > $TMP/$n.xctrace.log 2>&1; rc=$?
  if (( rc )); then rm -rf $TMP/$n.trace; say "  trace $n: xctrace exit $rc (see .tmp/$n.xctrace.log); its partial trace deleted"
  else say "  trace $n recorded$( (( DRY )) && echo ' (the Simulator)')"; fi
  rm -f $TMP/$n.recording
}
read_traces() {  # export the GPU intervals, parse (scripts/perf/gpuparse.py), delete each trace
  local t n
  for t in $TMP/*.trace(N); do
    n=${t:t:r}
    timeout 300 xcrun xctrace export --input $t --xpath '/trace-toc/run[@number="1"]/data/table[@schema="metal-gpu-intervals"]' \
      --output $TMP/$n.gpu.xml > /dev/null 2>&1
    timeout 300 python3 scripts/perf/gpuparse.py $TMP/$n.gpu.xml $PROC > $OUT/$n.gpu.txt 2>&1
    timeout 300 xcrun xctrace export --input $t --toc --output $TMP/$n.toc.xml > /dev/null 2>&1
    grep -o 'performance-state[^<]*' $TMP/$n.toc.xml 2>/dev/null | head -3 >> $OUT/$n.gpu.txt
    rm -rf $t $TMP/$n.gpu.xml
    say "  trace $n: $(head -3 $OUT/$n.gpu.txt | tr '\n' ' ')"
  done
}

# ---- one driver launch: launch, wait for its DONE line, pull the lines + the recording, read ------------------------------
cnt() { local n=0; [[ -f $2 ]] && n=$(grep -c -- "$1" $2); echo ${n:-0} }   # grep -c prints 0 AND exits 1 on no match
dones() { cnt '"recording"' $1 }
drive() {        # drive <tag> <seconds to wait at most> <args…> — the driver's DONE lines are appended per launch
  local tag=$1 limit=$2; shift 2
  mkdir -p $OUT/$tag
  dev_pull Library/Caches/phone-drive.json $TMP/pd-before.json; local before=$(dones $TMP/pd-before.json)
  dev_launch $tag $BASE "$@" || { tail -5 $TMP/launch-$tag.log | tee -a $LOG; say "$tag: launch failed (trusted developer? unlocked?)"; crashlogs; return 2 }
  say "$tag: launched ($*)"
  local t0=$SECONDS ok=0
  while (( SECONDS - t0 < limit )); do
    sleep 10
    (( STORAGE_OK )) || storage early   # a wrong storage line stops at once (review I-8)
    (( ASKED || CONT20 || SECONDS - T0 < ASKAT * 60 )) || { ASKED=1; say "ASK T: $(el) min have passed during $tag (the box is ${ASKAT}); the script asks the lead before its next step (touch $OUT/continue or $OUT/stop)" }
    if [[ $FORCEFAIL == $tag ]] && (( SECONDS - t0 >= 25 )); then say "$tag: FORCED FAILURE (--force-fail, the trap's test)"; crashlogs; return 3; fi
    dev_pull Library/Caches/phone-drive.json $TMP/pd.json || continue
    (( $(dones $TMP/pd.json) > before )) && { ok=1; break }
  done
  if (( ! ok )); then say "$tag: no DONE in ${limit} s"; crashlogs; return 1; fi
  python3 -I - $TMP/pd.json $before $OUT/$tag/phone-drive.json <<'PY'
import json, sys
lines = [l for l in open(sys.argv[1]) if l.strip()]
n, out, seen = int(sys.argv[2]), [], 0
for l in lines:   # this launch's lines: after the n-th DONE
    if seen >= n: out.append(l)
    if '"recording"' in l: seen += 1
open(sys.argv[3], "w").writelines(out)
PY
  local rec=$(python3 -I -c "import json,sys; print([json.loads(l) for l in open(sys.argv[1]) if l.strip()][-1].get('recording',''))" $OUT/$tag/phone-drive.json 2>/dev/null)
  [[ -n $rec ]] && dev_pull "Library/Caches/$rec" $OUT/$tag/recording.json
  if [[ -f $OUT/$tag/recording.json ]]; then
    timeout 300 python3 scripts/map/phone/read_phone.py $OUT/$tag > $OUT/$tag/read.txt 2>&1
    say "$tag: DONE · $(python3 -I -c "import json,sys; print(' '.join(l['case']+':'+l['status'] for l in map(json.loads,open(sys.argv[1])) if 'case' in l))" $OUT/$tag/phone-drive.json)"
  else say "$tag: DONE but the recording was not pulled ($rec)"; fi
  return 0
}

storage() {      # storage [early]: the bench's storage line; wrong = stop at once (uninstall); missing = not read yet
  dev_pull Library/Caches/phonebench-storage.txt $OUT/phonebench-storage.txt || { [[ ${1:-} == early ]] || say "storage line not read"; return 1 }
  local st=$(cat $OUT/phonebench-storage.txt 2>/dev/null)
  [[ $st == *"root=bench-scratch"* ]] || die "the storage line is not the bench scratch: '$st' — uninstalling" 5
  STORAGE_OK=1; say "storage: $st"
}

cleanup() {
  CLEANED=1
  dev_stop
  if (( DRY )); then timeout 120 xcrun simctl uninstall $SIM $BUNDLE > /dev/null 2>&1; zsh scripts/map/clear_map_keys.sh ios > /dev/null 2>&1
    say "cleanup: the Simulator's app removed ($( [[ -z $(cont) ]] && echo gone || echo STILL THERE ))"
  elif (( ! KEEP )); then timeout 120 xcrun devicectl device uninstall app --device $UDID $BUNDLE > $TMP/uninstall.log 2>&1
    timeout 60 xcrun devicectl device info apps --device $UDID --bundle-id $BUNDLE --json-output $TMP/apps.json > /dev/null 2>&1
    local gone=$(python3 -I -c "import json,sys; print('gone' if not json.load(open(sys.argv[1]))['result'].get('apps') else 'STILL THERE')" $TMP/apps.json 2>/dev/null)
    say "cleanup: Map Bench uninstalled (${gone:-not confirmed})"
    [[ $gone == gone ]] && say "T CAN UNPLUG NOW (Map Bench is gone; the reading continues on the Mac)" \
      || say "Map Bench may still be on the phone: xcrun devicectl device uninstall app --device $UDID $BUNDLE"
  else say "cleanup: Map Bench kept (--keep); remove with: xcrun devicectl device uninstall app --device $UDID $BUNDLE"; fi
}

# ---- preflight ----------------------------------------------------------------------------------------------------------
avail=$(df -g / | awk 'NR==2 {print $4}')
(( avail >= (DRY ? 15 : 30) )) || { say "STOP: only ${avail} GB free (need ≥ $((DRY ? 15 : 30)))"; exit 2 }
if (( DRY )); then
  if (( BUILD )); then hold; say "building the bench flags for the Simulator (Release + PERFLOG + PANBENCH + PHONEBENCH)"
    timeout 3000 xcodebuild -project AirPad.xcodeproj -scheme AirPad -configuration Release -destination "generic/platform=iOS Simulator" \
      -derivedDataPath build/dd-ios-bench ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
      OTHER_SWIFT_FLAGS='$(inherited) -Xcc -DACCELERATE_NEW_LAPACK -D PERFLOG -D PANBENCH -D PHONEBENCH' build > $OUT/build.log 2>&1
    local_rc=$?; git checkout -- AirPad.xcodeproj/xcshareddata/xcschemes/AirPad.xcscheme 2>/dev/null
    (( local_rc == 0 )) || { say "STOP: Simulator bench build failed ($OUT/build.log)"; exit 3 }
  fi
  [[ -d $APP ]] || { say "STOP: no Simulator bench app at $APP"; exit 3 }
  say "[dry-sim] skipped: xcrun devicectl device info details --device <UDID> (wake the tunnel); list devices; lockState"
else
  [[ -d $APP ]] || { say "STOP: no Map Bench at $APP (scripts/map/phone/build_bench.sh)"; exit 3 }
  zsh scripts/map/phone/build_bench.sh --verify $APP $TMP/verify > /dev/null 2>&1 || { say "STOP: the bench does not verify ($TMP/verify/verify.txt)"; exit 3 }
  say "bench verified: $(grep -c '^PASS' $TMP/verify/verify.txt) PASS, $(grep -c '^FAIL' $TMP/verify/verify.txt) FAIL"
  timeout 90 xcrun devicectl device info details --device $UDID > $TMP/details.txt 2>&1   # wakes an idle tunnel
  timeout 60 xcrun devicectl list devices --json-output $TMP/devices.json > /dev/null 2>&1 || { say "STOP: devicectl list devices failed"; exit 2 }
  python3 -I - "$TMP/devices.json" "$UDID" <<'PY' | tee -a $LOG || { say "STOP: the phone is not ready"; exit 2 }
import json, sys
devs = json.load(open(sys.argv[1]))["result"]["devices"]
d = next((x for x in devs if x.get("hardwareProperties", {}).get("udid") == sys.argv[2] or x.get("identifier") == sys.argv[2]), None)
if d is None: sys.exit(f"  no paired device {sys.argv[2]}")
c, p = d.get("connectionProperties", {}), d.get("deviceProperties", {})
print(f"  {p.get('name','?')} · {d['hardwareProperties'].get('productType')} · iOS {p.get('osVersionNumber')} · tunnel {c.get('tunnelState')} · developer mode {p.get('developerModeStatus')}")
if c.get("tunnelState") != "connected": sys.exit("  not connected: plug in and unlock")
if p.get("developerModeStatus") != "enabled": sys.exit("  Developer Mode is not enabled")
PY
  timeout 60 xcrun devicectl device info lockState --device $UDID --json-output $TMP/lock.json > /dev/null 2>&1 || { say "STOP: could not read the lock state"; exit 2 }
  python3 -I -c "import json,sys; r=json.load(open(sys.argv[1])).get('result',{}); print('  lock state:', r); sys.exit(1 if r.get('passcodeRequired') and not r.get('unlockedSinceBoot', True) else 0)" $TMP/lock.json | tee -a $LOG \
    || { say "STOP: the phone is locked"; exit 2 }
fi
say "installing $( (( DRY )) && echo 'the Simulator bench build' || echo 'Map Bench') ($BUNDLE)"
INSTALL_TRIED=1
dev_install || { tail -5 $TMP/install.log 2>/dev/null | tee -a $LOG; die "install failed (fallback (b) needs T's yes: design §5)" 4 }

# ---- the scripted part: a failed step (a launch, no DONE) stops it; T's hand follows if the storage line read bench-scratch --
scripted() {
  # P0: seed (its rest is inflated by the seeding itself: not the baseline) — New, dark, Flat
  gate20 P0 || return 9; say "== P0 seed"
  drive p0-seed 240 -MapRenderer new -appearance.override dark -goodflow.map.orbs flat -MapPhoneDrive seed,rest -MapPhoneDriveHaloWait 0 \
    -PerfRecorderSeconds 330; local rc=$?
  (( STORAGE_OK )) || storage   # wrong = stop at once (die → the trap uninstalls); missing = no hand
  (( rc )) && return $rc
  (( STORAGE_OK )) || return 6
  python3 -I -c "
import json,sys
h=next(json.loads(l) for l in open(sys.argv[1]) if '\"START\"' in l)
print(f\"  header: orbs {h.get('orbs')} · battery {h.get('battery')} state {h.get('batteryState')} · low power {h.get('lowPower')} · thermal {h.get('thermal')} · view {h.get('view')} · maxFPS {h.get('maxFPS')}\")
sys.exit(3 if h.get('lowPower') else 0)" $OUT/p0-seed/phone-drive.json | tee -a $LOG
  [[ ${pipestatus[1]} == 3 ]] && say "NOTE FOR T: Low Power Mode is on (his setting; he turns it off, the run waits 60 s)" && sleep 60

  # P1: the memory baseline in a relaunch (the seed's launch is inflated by the seeding itself: 127 MB on the Simulator vs
  # ~55 after a relaunch) — New, dark, Flat: no still is ever made in this process; the launch's halo is live (no wait: frames INFO)
  gate20 P1 || return 9; say "== P1 base"
  drive p1-base 120 -MapRenderer new -appearance.override dark -goodflow.map.orbs flat -MapPhoneDrive rest -MapPhoneDriveHaloWait 0 \
    -PerfRecorderSeconds 120 || return $?

  # P2: New, light, Reveal — mix 40 s with a 20 s trace inside it
  gate20 P2 || return 9; say "== P2 new light"
  ( sleep 15; trace p2-new-light 20 ) & BGPIDS+=($!)
  drive p2-new-light 200 -MapRenderer new -appearance.override light -goodflow.map.orbs reveal -MapPhoneDrive mix -MapPhoneDriveSeconds 40 \
    -PerfRecorderSeconds 330 || return $?
  waitbg

  # P3: Today, dark, Flat — the control
  gate20 P3 || return 9; say "== P3 today dark"
  ( sleep 15; trace p3-today-dark 20 ) & BGPIDS+=($!)
  drive p3-today-dark 200 -MapRenderer today -appearance.override dark -goodflow.map.orbs flat -MapPhoneDrive mix -MapPhoneDriveSeconds 40 \
    -PerfRecorderSeconds 330 || return $?
  waitbg

  # P4: New, dark, Reveal — heat (5 min of motion), cards, then the rest after the launch's halo is gone
  gate20 P4 || return 9; say "== P4 heat"
  dev_pull Library/Caches/phone-drive.json $TMP/pd-p4-before.json
  p4trace & BGPIDS+=($!)
  drive p4-heat $((MIX4 + 120 + 300 + 180)) -MapRenderer new -appearance.override dark -goodflow.map.orbs reveal \
    -MapPhoneDrive cool,fill,cards,mix,rest -MapPhoneDriveSeconds $MIX4 -PerfRecorderSeconds $((MIX4 + 300)) || return $?
  waitbg
  return 0
}
# the P4 traces at 0:30 and 4:30 of the mix: cool ≤ 120 + fill ~20 + cards ~40 s come first, so they are timed from the mix's
# start mark, read from the driver's lines as they are pulled
p4trace() {      # the mix starts right after the cards case's line lands; traces at its 0:30 and 4:30
  local t0=$SECONDS tm=0
  while (( SECONDS - t0 < 420 )); do
    sleep 3; dev_pull Library/Caches/phone-drive.json $TMP/pd4.json || continue
    (( $(cnt '"case":"cards"' $TMP/pd4.json) > $(cnt '"case":"cards"' $TMP/pd-p4-before.json) )) && { tm=$SECONDS; break }
  done
  (( tm )) || { say "  P4: the mix's start was not seen; no traces"; return }
  sleep 30; trace p4-heat-0m30 20
  if (( MIX4 >= 300 )); then local w=$(( tm + 270 - SECONDS )); (( w > 0 )) && sleep $w; trace p4-heat-4m30 20; fi
}

scripted; SRC=$?
stop_bg   # a stopped case's trace job (and its xctrace): stopped, its partial trace deleted
case $SRC in
  0) say "the scripted part: every case ran" ;;
  9) say "the scripted part: stopped at the 20-minute question" ;;
  6) say "the scripted part: P0 ran but the storage line was never read: no hand step (the app is not proven to be on the bench scratch)" ;;
  *) say "the scripted part STOPPED (a failed step, code $SRC; crash logs read above); moving on to T's hand" ;;
esac

# ---- T's hand (§6): the bench on the New Map, Pro, the recorder shown, "Tilt light" on (PHONEBENCH: -MapBenchTiltLight) -------
if (( HAND && STORAGE_OK )) && gate20 "T's hand"; then
  say "== T's hand"
  if dev_launch hand -UITestLibrary -UITestSampleLibrary -OpenMap $CALLOUTS -MapRenderer new -perf.recorder.shown YES -perf.recorder.on YES \
      -ProUnlocked YES -PerfRecorderSeconds 60 -MapBenchTiltLight YES; then
    say "T's hand: Map Bench is open on the New Map (~7 min, design §6). When T is done: touch $OUT/hand-done$( [[ -t 0 ]] && echo ' (or Return here)') (at most 15 min)"
    if (( ! DRY )); then
      ht=$SECONDS
      while (( SECONDS - ht < 900 )); do
        [[ -e $OUT/hand-done ]] && break
        if [[ -t 0 ]]; then read -t 5 -r _ && break; else sleep 5; fi
      done
      (( SECONDS - ht < 900 )) || say "T's hand: 15 min without hand-done: going on"
    fi
    dev_pull Library/Caches/PerfRecordings $OUT/hand-recordings && say "hand recordings: $(ls $OUT/hand-recordings | wc -l | tr -d ' ') file(s)"
  else say "hand launch failed"; crashlogs; fi
elif (( HAND )); then say "no hand step ($( (( STORAGE_OK )) && echo 'stopped at the 20-minute question' || echo 'the storage line was not read'))"
fi
cleanup   # the uninstall, confirmed: T can unplug

# ---- the reading (the Mac alone, after the uninstall: review L-3) --------------------------------------------------------------
say "== the reading (Mac only)"
read_traces
runs=(); for d in p0-seed p1-base p2-new-light p3-today-dark p4-heat; do [[ -f $OUT/$d/recording.json ]] && runs+=($OUT/$d); done
timeout 300 python3 scripts/map/phone/read_phone.py --table $runs > $OUT/table.md 2>&1
say "the read table ($OUT/table.md):"; cat $OUT/table.md | tee -a $LOG > /dev/null
python3 -I - $OUT <<'PY' | tee -a $LOG
import json, os, sys
def rest(d):   # the rest case's footprint at its window's start (the driver's row)
    p = os.path.join(sys.argv[1], d, "phone-drive.json")
    if not os.path.exists(p): return None
    r = [json.loads(l) for l in open(p) if '"case":"rest"' in l.replace(" ", "")]
    return r[-1].get("fpBaseline") if r else None
b, a = rest("p1-base"), rest("p4-heat")
d = round(a - b, 1) if a is not None and b is not None else None
print(f"memory: baseline (P1, a relaunch, no still made) {b and round(b, 1)} MB · after fill (P4's rest, after the heat run) "
      f"{a and round(a, 1)} MB · Δ {d} MB (stop rule > 48 MB: {'FIRED' if d is not None and d > 48 else 'not fired' if d is not None else 'not read'})")
PY
for d in p0-seed p1-base p2-new-light p3-today-dark p4-heat; do
  [[ -f $OUT/$d/phone-drive.json ]] && say "  $d: $(python3 -I -c "import json,sys; print(' '.join(l['case']+':'+l['status'] for l in map(json.loads,open(sys.argv[1])) if 'case' in l))" $OUT/$d/phone-drive.json)"
done
say "done: $OUT"
(( SRC == 0 || SRC == 9 )) || exit 3   # a stopped scripted part: the exit says so (the reading still ran)
