#!/bin/zsh
# 2d · stage 2 · 2.6 — the new Map's offscreen bench (design §6) and its control, on the Mac's isolated Debug copy built -O.
#   newmap_bench.sh <isolated AirPadMacA.app> <out_dir>      (ONLY="new210 new5235 today210 today5235" picks)
# new*   : -MapRenderer new -NewMapBench — offscreen 2878 × 2054 px (T's 1439 × 1027 pt), the 12 pt circle + a zoom sweep
#          2.0 → 0.55 → 2.0, 600 frames × 2 rounds per case: blur on (target readable = framebufferOnly off), blur off with
#          framebufferOnly on, blur off with framebufferOnly off. Rows: CPU (phases + upload + encode) and GPU p50 / p95.
# today* : the control in the same launch family: -MapRenderer today -MapGPUBench (the `all` case, 600 frames × 2 rounds,
#          SKRenderer offscreen at the view's pixel size, the same 12 pt circle).
# Headless (offscreen: works with the screen locked). Sample Library fresh scratch only; 5235 = -MapSyntheticEntries 5235.
# One launch at a time; nothing else may build or run beside it.
set -uo pipefail
APP=${1:?app}; APP=${APP:A}; OUT=${2:?out}; OUT=${OUT:A}; mkdir -p $OUT
R=${0:A:h:h:h}
CACHES=~/Library/Containers/com.doctorpresident.airpad.macA/Data/Library/Caches
BASE=(-ApplePersistenceIgnoreState YES -UITestLibrary -UITestSampleLibrary -UITestLibraryFresh -EmbedCPUOnly -OpenMap -NoMapDebugHUD
      -MacWindowSize 1200x800 -mac.layout.sidebarWidth.v1 232 -MacSidebar on -MacLibrarian closed -MacPanelFloat off)
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do BASE+=(-com.airpad.callouts.$k YES); done
run() {   # run <name> <done-pattern> <file in Caches> <args…>
  local N=$1 PAT=$2 F=$3; shift 3
  [[ -n ${ONLY:-} && " $ONLY " != *" $N "* ]] && return
  pkill -f "$APP/Contents/MacOS/AirPad"; sleep 2   # 2d · 4.5 — only this copy (never another AirPadMacA)
  rm -f $CACHES/$F
  local LOG=$OUT/$N.log; : > $LOG
  local PID=$(zsh $R/scripts/mac/kit/openapp.sh $APP $LOG $BASE "$@") || { echo "$N: launch failed"; return }
  for i in {1..600}; do grep -q "$PAT" $LOG 2>/dev/null && break; kill -0 $PID 2>/dev/null || break; sleep 1; done
  sleep 1; kill $PID 2>/dev/null; for i in {1..20}; do kill -0 $PID 2>/dev/null || break; sleep 0.5; done
  cp $CACHES/$F $OUT/$N.txt 2>/dev/null || grep -h "\[NEWMAPBENCH\]\|\[MAPBENCH\]" $LOG | sed 's/.*\]\ //' > $OUT/$N.txt
  echo "== $N"; cat $OUT/$N.txt
}
# 2d · stage 3 · 3.1 — the bench's cases A (dark, wells + ground) and B (light, a Pro gradient ground): Gravity on, the heat
# guard held normal, Pro unlocked and the light side's ground a gradient (`-MapGroundDebug`, base64 JSON; the dark side
# stays today's ground). NEWBENCH_ARGS adds more.
# 3.5 — cases C (dark, "Orbs" = "Reveal", live paced fills: every frame an input frame, one still a tick within the GPU
# budget, the pool emptied at each round's start) and D ("All Good Flow", the upper bound) in the same launch, with a
# second table: ticks with a fill, fill GPU per tick, frame + fill (and ticks > 4.0 ms), stills, fills/s at 120 Hz, pool
# MB, revealed / shown, per still by tier. -NewMapBenchCases A,B,C,D picks (in NEWBENCH_ARGS: commas, since it is split on
# spaces). 3.6 — fill GPU = the buffer's own (what it adds after its frame's end), frame + fill = the tick's span (frame start
# → the later end); E / F also print the buffer's raw span; P = the fill probe (draw / blit / control, per tier).
GROUND_LIGHT=$(python3 -c 'import json,base64;d=dict(custom=False,color="111115",gradient=False,color2="1D1D26",angle=90,dot="FFFFFF",dotOpacity=0.809,dotEdited=False);l=dict(custom=True,color="FFEEED",gradient=True,color2="E4EEF8",angle=60,dot="3B362F",dotOpacity=0.805,dotEdited=False);print(base64.b64encode(json.dumps(dict(dark=d,light=l)).encode()).decode())')
# 2d · stage 3 · 3.7a — PACED=120: both benches tick once per 1/120 s (-NewMapBenchPaced / -MapGPUBenchPaced) instead of back
# to back, so the GPU sits in the performance state it picks on screen; the New bench adds case Z (a 4-byte blit: the
# timing's control). TODAY_WIN (default 1200x800) sizes the Today control's window (its SKView's pixel size is the bench's).
PACE_NEW=(); PACE_TODAY=(); [[ -n ${PACED:-} ]] && { PACE_NEW=(-NewMapBenchPaced $PACED); PACE_TODAY=(-MapGPUBenchPaced $PACED) }
NEWB=(-MapRenderer new -NewMapBench $PACE_NEW -MapHeatSim normal -map.gravityWells.v1 YES -ProUnlocked YES -MapGroundDebug $GROUND_LIGHT ${=NEWBENCH_ARGS:-})
run new210    "\[NEWMAPBENCH\] done" newmapbench.txt $NEWB
run new5235   "\[NEWMAPBENCH\] done" newmapbench.txt $NEWB -MapSyntheticEntries 5235
run today210  "\[MAPBENCH\] r2 all"  mapgpubench.txt $PACE_TODAY -MacWindowSize ${TODAY_WIN:-1200x800} -MapRenderer today -MapGPUBench -MapGPUBenchCases all -MapGPUBenchFrames 600 -MapGPUBenchDelay 12
run today5235 "\[MAPBENCH\] r2 all"  mapgpubench.txt $PACE_TODAY -MacWindowSize ${TODAY_WIN:-1200x800} -MapRenderer today -MapGPUBench -MapGPUBenchCases all -MapGPUBenchFrames 600 -MapGPUBenchDelay 20 -MapSyntheticEntries 5235
