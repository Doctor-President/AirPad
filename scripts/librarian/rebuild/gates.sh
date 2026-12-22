#!/bin/zsh
# Librarian rebuild — every Librarian gate, headless, against one Debug Simulator build. Simulator only, CC's own
# servers only (Ollama 127.0.0.1:11500, scratch Host 127.0.0.1:8799, the Claude stand-in 8790-8793).
#
#   zsh scripts/librarian/rebuild/gates.sh <AirPad.app | worktree> [options]
#
#   <AirPad.app>    a Debug-iphonesimulator AirPad.app
#   <worktree>      an AirPad checkout: uses <worktree>/build/DerivedData/Build/Products/Debug-iphonesimulator/AirPad.app
#                   (--build builds it first, Debug, into that DerivedData)
# Options:
#   --gates g1,g2   any of: gauntlet, bench, selftests, stopgap   (default: all; stopgap reads the bench runs)
#   --routes r,..   bench routes: apple, 4b, 9b, claude            (default: all four)
#   --sets s,..     bench sets: bench, sample, fixture-gk          (default: all three)
#   --out DIR       results dir (default <harness>/build/rebuild-gates/<stamp>)
#   --build         build the worktree's Debug Simulator app first
#   --keep-sim      don't delete the "CC rebuild gates" Simulator at the end
#   --keep-raw      don't prune raw logs / stand-in bodies
#   --compare DIR   after the run, print per-gate deltas against an earlier results dir (e.g. the baseline)
#   --resume        with --out of an earlier run: skip what already has a gate.json / graded.json
# Parallel runs (another session, its own Simulator via GATES_SIM_NAME): CC's Ollama (11500) and the stand-in
# (8790-8793) are SHARED (reused if already up, never started twice); the scratch Host port 8799 is SERIALISED (a run
# waits until 8799 is free). Each run registers in /tmp/cc-rebuild-gates; at the end a run stops only servers it
# started and only when no other registered run is alive, else it prints their PIDs and leaves them up.
# Env: GATES_OLLAMA_BIN, GATES_OLLAMA_MODELS (CC's scratch Ollama + its model store), GATES_SIM_NAME,
#      GATES_GAUNTLET_MODEL (qwen3.5:4b), GATES_SMALL (qwen3.5:4b), GATES_MID (qwen3.5:9b), GATES_FIXTURE,
#      GATES_BENCH_ONLY (case IDs for bench.sh --only, a smoke run), GATES_GAUNTLET_ONLY (-GauntletOnly value),
#      GATES_EXTRA_ARGS (more launch args for every bench route, e.g. "-PlanCardAuto readAll").
#
# The harness (bench.sh, bench.py, gauntlet_routes.sh, standin.py, scratch_host.sh, the cases) is the checkout this
# script lives in, so copying it into the rebuild worktree measures that worktree's cases too.
# Never: port 11434 / 8787 / 1234, T's Host app, the Mac app, a real device. Raw dirs hold fixture answers: they stay
# under build/ (gitignored); summary.md holds IDs and numbers only.
set -u
zmodload zsh/datetime
H=${0:A:h:h:h:h}                               # harness repo root
RB=${0:A:h}
TARGET=""; GATES=gauntlet,bench,selftests,stopgap; ROUTES=apple,4b,9b,claude; SETS=bench,sample,fixture-gk
OUT=""; BUILD=0; KEEPSIM=0; KEEPRAW=0; COMPARE=""; RESUME=0
while (( $# )); do
  case $1 in
    --gates) GATES=$2; shift ;; --routes) ROUTES=$2; shift ;; --sets) SETS=$2; shift ;; --out) OUT=$2; shift ;;
    --build) BUILD=1 ;; --keep-sim) KEEPSIM=1 ;; --keep-raw) KEEPRAW=1 ;; --compare) COMPARE=${2:A}; shift ;; --resume) RESUME=1 ;;
    -h|--help) sed -n 2,31p $0; exit 0 ;;
    *) TARGET=${1:A} ;;
  esac
  shift
done
[[ -z $TARGET ]] && { sed -n 2,31p $0; exit 2 }
WS=~/Developer/AirPad/.claude/worktrees/ws-mac
OLLAMA_BIN=${GATES_OLLAMA_BIN:-$WS/build/scratch-ollama/ollama}
MODELS=${GATES_OLLAMA_MODELS:-$WS/build/scratch-models}
SIMNAME=${GATES_SIM_NAME:-CC rebuild gates}
GMODEL=${GATES_GAUNTLET_MODEL:-qwen3.5:4b}; SMALL=${GATES_SMALL:-qwen3.5:4b}; MID=${GATES_MID:-qwen3.5:9b}
export BENCH_FIXTURE=${GATES_FIXTURE:-$HOME/Developer/fixtures/tom-corpus-2026-09-21}
OLL=http://127.0.0.1:11500; BID=com.doctorpresident.airpad
STANDIN_ARGS=(-DebugAnthropicBaseURL http://127.0.0.1:8790 -DebugAnthropicKey sk-ant-standin-ok)
has() { [[ ,$1, == *,$2,* ]] }

# ── the app ───────────────────────────────────────────────────────────────────────────────────────────────────────
if [[ $TARGET == *.app ]]; then APP=$TARGET
else
  APP=$TARGET/build/DerivedData/Build/Products/Debug-iphonesimulator/AirPad.app
fi
[[ -z $OUT ]] && OUT=$H/build/rebuild-gates/$(strftime %Y%m%d-%H%M $EPOCHSECONDS)
mkdir -p $OUT; OUT=${OUT:A}
LOG=$OUT/gates.log
say() { print -r -- "$(strftime %H:%M:%S $EPOCHSECONDS) $*" | tee -a $LOG }
T0=$EPOCHSECONDS
say "gates: $GATES · routes $ROUTES · sets $SETS · out $OUT · free $(df -g / | awk 'NR==2{print $4}') GiB"

# ── the Simulator (our own, by name; created if missing, deleted at the end) ────────────────────────────────────────
UDID=$(xcrun simctl list devices -j | python3 -c "import json,sys;n=sys.argv[1];print(next((d['udid'] for r,ds in json.load(sys.stdin)['devices'].items() if 'iOS-27' in r for d in ds if d['name']==n),''))" "$SIMNAME")
if [[ -z $UDID ]]; then
  UDID=$(xcrun simctl create "$SIMNAME" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0) || exit 1
  say "created Simulator '$SIMNAME' $UDID"
fi
xcrun simctl boot $UDID 2>/dev/null; xcrun simctl bootstatus $UDID -b >/dev/null
if (( BUILD )); then
  say "building Debug into $TARGET/build/DerivedData"
  (cd $TARGET && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project AirPad.xcodeproj -scheme AirPad \
     -configuration Debug -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData build > $OUT/xcodebuild.log 2>&1) \
    || { say "BUILD FAILED (see $OUT/xcodebuild.log)"; exit 1 }
fi
[[ -d $APP ]] || { say "no app at $APP"; exit 2 }
say "app $APP ($(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' $APP/Info.plist 2>/dev/null)) · sim $UDID"
print -r -- $APP > $OUT/app.txt

REG=/tmp/cc-rebuild-gates; mkdir -p $REG; print -r -- $OUT > $REG/$$
others_alive() { local f; for f in $REG/<->(N); do [[ ${f:t} != $$ ]] && kill -0 ${f:t} 2>/dev/null && return 0; done; return 1 }
SLOG=$REG/standin-requests.jsonl
# ── servers we start (and only those get stopped) ────────────────────────────────────────────────────────────────
STARTED_OLLAMA=0; STANDIN_PIDS=(); HOST_PID=""
cleanup() {
  [[ -n $HOST_PID ]] && { kill $HOST_PID 2>/dev/null; HOST_PID="" }
  xcrun simctl terminate $UDID $BID >/dev/null 2>&1
  (( CLEANED )) && return; CLEANED=1
  rm -f $REG/$$
  if others_alive; then
    say "another gates run is alive: leaving shared servers up: Ollama 11500 pid $(lsof -t -iTCP:11500 -sTCP:LISTEN | tr '\n' ' ')· stand-in pids $(lsof -t -iTCP:8790 -iTCP:8791 -iTCP:8792 -iTCP:8793 -sTCP:LISTEN | sort -u | tr '\n' ' ')· scratch Host 8799 pid $(lsof -t -iTCP:8799 -sTCP:LISTEN | tr '\n' ' ')"
    return
  fi
  (( ${#STANDIN_PIDS} )) && { kill $STANDIN_PIDS 2>/dev/null; (( KEEPRAW )) || rm -f $SLOG }
  if (( STARTED_OLLAMA )); then lsof -t -iTCP:11500 -sTCP:LISTEN | xargs kill 2>/dev/null; fi
  local left=$(lsof -t -iTCP:11500 -iTCP:8790 -iTCP:8799 -sTCP:LISTEN | sort -u | tr '\n' ' ')
  [[ -n $left ]] && say "not started by this run, left up: pids $left (11500 / 8790 / 8799)"
}
CLEANED=0
trap 'exit 130' INT TERM
trap cleanup EXIT
need_ollama() {
  curl -s -m 3 $OLL/api/version >/dev/null && return 0
  [[ -x $OLLAMA_BIN && -d $MODELS ]] || { say "no scratch Ollama ($OLLAMA_BIN) or model store ($MODELS)"; return 1 }
  OLLAMA_HOST=127.0.0.1:11500 OLLAMA_MODELS=$MODELS $OLLAMA_BIN serve > $OUT/ollama11500.log 2>&1 &
  STARTED_OLLAMA=1
  for i in {1..30}; do curl -s -m 2 $OLL/api/version >/dev/null && break; sleep 1; done
  curl -s -m 3 $OLL/api/version >/dev/null || { say "CC's Ollama never came up on 11500"; return 1 }
  say "CC's Ollama up on 11500 ($(curl -s $OLL/api/version | python3 -c 'import json,sys;print(json.load(sys.stdin)["version"])')); models: $(curl -s $OLL/api/tags | python3 -c 'import json,sys;print(" ".join(m["name"] for m in json.load(sys.stdin)["models"]))')"
}
need_standin() {
  (( ${#STANDIN_PIDS} )) && return 0
  mkdir -p $OUT/standin
  if curl -s -m 2 http://127.0.0.1:8790/v1/models -H 'x-api-key: sk-ant-standin-ok' >/dev/null; then
    say "stand-in already up on 8790 (another run's): reusing it"; return 0
  fi
  python3 $H/scripts/cloud/standin.py --port 8790 --log $SLOG > $OUT/standin/8790.log 2>&1 & STANDIN_PIDS+=($!)
  python3 $H/scripts/cloud/standin.py --port 8791 --openai sees  > $OUT/standin/8791.log 2>&1 & STANDIN_PIDS+=($!)
  python3 $H/scripts/cloud/standin.py --port 8792 --openai blind > $OUT/standin/8792.log 2>&1 & STANDIN_PIDS+=($!)
  python3 $H/scripts/cloud/standin.py --port 8793 --openai hang  > $OUT/standin/8793.log 2>&1 & STANDIN_PIDS+=($!)
  for i in {1..20}; do curl -s -m 2 http://127.0.0.1:8790/v1/models -H 'x-api-key: sk-ant-standin-ok' >/dev/null && break; sleep 0.5; done
  say "stand-in up on 8790 (Messages) + 8791-8793 (OpenAI sees/blind/hang)"
}
standin_count() { local n=0; [[ -f $SLOG ]] && n=$(grep -c '"/v1/messages' $SLOG); print -r -- ${n:-0} }   # shared log: a parallel run's Claude turns count too
wait_8799() {   # the scratch Host port is one per Mac: wait for a parallel run's Host to finish
  local t=$EPOCHSECONDS
  while lsof -t -iTCP:8799 -sTCP:LISTEN >/dev/null; do
    (( EPOCHSECONDS - t > 5400 )) && { say "8799 still busy after 90 min"; return 1 }
    (( (EPOCHSECONDS - t) % 300 < 10 )) && say "waiting for :8799 (another run's scratch Host)"; sleep 10
  done
}
fresh_app() { xcrun simctl terminate $UDID $BID >/dev/null 2>&1; xcrun simctl uninstall $UDID $BID >/dev/null 2>&1; xcrun simctl install $UDID $APP }

# ── 1. -LibrarianGauntlet through a scratch Host from source → CC's Ollama ───────────────────────────────────────
if has $GATES gauntlet && { ! (( RESUME )) || [[ ! -f $OUT/gauntlet/gate.json ]] }; then
  need_ollama || exit 1; wait_8799 || exit 1
  say "GATE gauntlet: host route, $GMODEL (scratch Host from ~/Developer/airpad-host $(git -C ~/Developer/airpad-host rev-parse --short HEAD))"
  fresh_app || exit 1
  mkdir -p $OUT/gauntlet/tmp
  t=$EPOCHSECONDS
  TMPDIR=$OUT/gauntlet/tmp GAUNTLET_OLLAMA=$OLL zsh $H/scripts/server/gauntlet_routes.sh host $GMODEL $UDID $APP $OUT/gauntlet \
    -dev.airpadHost.enabled YES ${GATES_GAUNTLET_ONLY:+-GauntletOnly} ${GATES_GAUNTLET_ONLY:-} > $OUT/gauntlet/run.log 2>&1
  print -r -- $(( EPOCHSECONDS - t )) > $OUT/gauntlet/seconds
  grep -E "^(scratch Host|warm:|OLLAMA|elapsed)" $OUT/gauntlet/run.log | sed 's/^/  /' | tee -a $LOG
  python3 $RB/gates.py gauntlet $OUT/gauntlet | tee -a $LOG
fi

# ── 2. bench.sh × {bench, sample, fixture-gk} × {Apple, 4B, 9B, Claude stand-in} ─────────────────────────────────
if has $GATES bench; then
  B=$H/scripts/librarian/benchmark; mkdir -p $OUT/bench
  for r in ${(s:,:)ROUTES}; do
    case $r in
      apple)  route=apple;  model=-;      extra=() ;;
      4b)     route=server; model=$SMALL; extra=(); need_ollama || exit 1 ;;
      9b)     route=server; model=$MID;   extra=(); need_ollama || exit 1 ;;
      claude) route=apple;  model=-;      extra=(-CloudStandinRoute YES $STANDIN_ARGS); need_standin ;;
      *) say "unknown route $r"; continue ;;
    esac
    extra+=(${=GATES_EXTRA_ARGS:-})   # e.g. GATES_EXTRA_ARGS="-PlanCardAuto readAll" (step 4: the card's Read them all)
    fresh_app || exit 1   # route state persists in UserDefaults: a clean container per route
    for s in ${(s:,:)SETS}; do
      d=$OUT/bench/$s-$r
      (( RESUME )) && [[ -f $d/gate.json ]] && { say "resume: $s-$r already graded"; continue }
      priv=(); [[ $s == fixture-gk ]] && priv=(--private)
      before=$(standin_count); t=$EPOCHSECONDS
      say "GATE bench: $s on $r ($model)"
      BENCH_SIM=$UDID BENCH_APP=$APP BENCH_TIMEOUT=5400 zsh $H/scripts/librarian/bench.sh $route $model $B/cases-$s.json $d --fresh ${GATES_BENCH_ONLY:+--only} ${GATES_BENCH_ONLY:-} -- $extra \
        > $d.run.log 2>&1
      print -r -- $(( EPOCHSECONDS - t )) > $d/seconds
      grep -E "TIMEOUT|EXITED|ABORT" $d.run.log | sed 's/^/  /' | tee -a $LOG
      [[ $r == claude ]] && print -r -- $(( $(standin_count) - before )) > $d/standin-requests
      if [[ -f $d/results.json ]]; then
        python3 $H/scripts/librarian/bench.py grade $B/cases-$s.json $d/results.json --json $d/graded.json --md $d/graded.md $priv > /dev/null
        python3 $RB/gates.py bench-one $d | tee -a $LOG
      else
        say "  no results.json"
      fi
    done
  done
fi

# ── 3. -CloudKeysSelfTest and -VisionSelfTest (stand-in, CC's Ollama, scratch Host for Vision's host part) ────────
selftest() {   # name tag timeout args...
  local name=$1 tag=$2 lim=$3; shift 3
  fresh_app || return 1
  local f=$OUT/selftests/$tag.log t=$EPOCHSECONDS
  xcrun simctl launch --console-pty --terminate-running-process $UDID $BID "$@" > $f 2>&1 &
  local L=$!
  while (( EPOCHSECONDS - t < lim )); do
    sleep 5
    grep -qE "\[$name\] (PASS|FAIL) — " $f && break
    kill -0 $L 2>/dev/null || break
  done
  sleep 3; kill $L 2>/dev/null; xcrun simctl terminate $UDID $BID >/dev/null 2>&1
  print -r -- $(( EPOCHSECONDS - t )) > $OUT/selftests/$tag.seconds
}
if has $GATES selftests && { ! (( RESUME )) || [[ ! -f $OUT/selftests/gate.json ]] }; then
  need_ollama || exit 1; need_standin; mkdir -p $OUT/selftests
  say "GATE selftests: -CloudKeysSelfTest"
  selftest CloudKeysSelfTest cloudkeys 1800 -SampleSeedDemo -EmbedCPUOnly $STANDIN_ARGS -CloudKeysSelfTest
  say "GATE selftests: -VisionSelfTest (all parts; host part through a scratch Host on :8799 serving $SMALL)"
  mkdir -p $OUT/selftests/host; wait_8799 || exit 1
  zsh $H/scripts/librarian/scratch_host.sh $SMALL $OUT/selftests/host 8799 > $OUT/selftests/host/run.log 2>&1 &
  for i in {1..120}; do [[ -f $OUT/selftests/host/env ]] && break; sleep 1; done
  if [[ -f $OUT/selftests/host/env ]]; then
    source $OUT/selftests/host/env; HOST_PID=$BENCH_HOST_PID
    hostargs=(-dev.airpadHost.enabled YES -DebugHostURL $BENCH_HOST_URL -DebugHostSecret $BENCH_HOST_SECRET -DebugHostPubKey $BENCH_HOST_PUBKEY)
  else
    say "  scratch Host didn't come up: the host part will fail"; hostargs=()
  fi
  selftest VisionSelfTest vision 1800 -SampleSeedDemo -EmbedCPUOnly $STANDIN_ARGS $hostargs -VisionSelfTest
  [[ -n $HOST_PID ]] && { kill $HOST_PID 2>/dev/null; HOST_PID="" }
  python3 $RB/gates.py selftests $OUT/selftests | tee -a $LOG
fi

# ── 4. the stopgap bar's purpose: with nothing sent, the model must not describe entries (reads the bench runs) ──
if has $GATES stopgap; then
  say "GATE stopgap: nothing-sent Library turns that describe an entry (bench runs in $OUT/bench)"
  python3 $RB/gates.py stopgap $OUT/bench | tee -a $LOG
fi

# ── summary, compare, stop, prune ─────────────────────────────────────────────────────────────────────────────────
cleanup
python3 $RB/gates.py summary $OUT > $OUT/summary.md
[[ -n $COMPARE ]] && python3 $RB/gates.py compare $COMPARE $OUT | tee $OUT/compare.md
if (( ! KEEPRAW )); then
  rm -rf $OUT/gauntlet/tmp $OUT/selftests/host/airpad-host $OUT/gauntlet/ps.log
  find $OUT -name 'app.raw' -o -name 'app.log' -o -name '*.log' -size +2M | xargs gzip -f 2>/dev/null
fi
if (( ! KEEPSIM )); then
  xcrun simctl shutdown $UDID >/dev/null 2>&1; xcrun simctl delete $UDID && say "deleted Simulator '$SIMNAME'"
fi
say "done in $(( (EPOCHSECONDS - T0) / 60 )) min · free $(df -g / | awk 'NR==2{print $4}') GiB · $OUT/summary.md"
cat $OUT/summary.md
