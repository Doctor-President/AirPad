#!/bin/zsh
# Sweep 2c block 3 driver (speed proofs, real input, c24perf). Every event-posting run through axrun.sh; guard after each.
W=/Users/thomasjurgensen/Developer/AirPad/.claude/worktrees/ws-mac; APP=$W/build/runs/c24perf/AirPadMacA.app
SW1=/Users/thomasjurgensen/Developer/AirPad/.claude/worktrees/sw1-0027/build/runs/sw1-perf/AirPadMacA.app
O=$W/build/runs/b3; AX=~/Developer/Ops/meta/relay/bin/axrun.sh; G=$O/guard.sh; S=$W/scripts/mac/perf
PREFD=~/Library/Containers/com.doctorpresident.airpad.macA/Data/Library/Preferences
ONLY=${ONLY:-1 2 3 4 5 6}
CAF=
pre() { # before each run: STOP, lock, T idle, caffeinate -d held (start our own if none)
  [[ -f ~/Developer/Ops/meta/relay/STOP ]] && { echo "PRE STOP file"; exit 7 }
  [[ $(~/Developer/AirPad/.claude/worktrees/ws-mac/build/kit/locked) == "locked 1"* ]] && { echo "PRE LOCKED $(date +%T)"; exit 3 }
  pgrep -f "caffeinate -d" >/dev/null || { caffeinate -d -u -i & CAF=$!; echo "PRE started own caffeinate $CAF $(date +%T)" }
  local idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1e9); exit}')
  (( idle < 40 )) && { echo "PRE idle $idle: T active? $(date +%T)"; exit 7 }
  echo "PRE ok $(date +%T) caffeinate $(pgrep -f 'caffeinate -d' | tr '\n' ' ')idle $idle" }
trap '[[ -n $CAF ]] && kill $CAF' EXIT
width() { defaults write $PREFD/com.doctorpresident.airpad.macA mac.cards.width.v1 -float 210; defaults write $PREFD/com.airpad.quiet mac.cards.width.v1 -float 210 }
ax() { local rc=90 k; for k in 1 2 3 4 5 6; do $AX "$1" ${2:-900} > $3 2>&1; rc=$?; (( rc == 90 )) || break; sleep 3; done
  (( rc == 90 )) && { echo "HELPER DEAD $(date +%T)"; exit 90 }; return $rc }
sess() { # tag "W H" extra steps [app] [posted]
  local tag=$1 size=$2 extra=$3 steps=$4 app=${5:-$APP}
  [[ -f $O/$tag/explain.txt ]] && { echo "skip $tag"; return }
  pre; echo "=== $tag $(date +%T)"; width
  ax "cd $W && WIN='$size' WINY=40 EXTRA='$extra' TAIL=3 zsh scripts/mac/perf/run.sh $app $O/$tag $steps ${ROUNDS:-1}" 1500 $O/$tag.out
  local want=${size/ /×}; [[ $want == "1728×1028" ]] && want="1728×10"
  if ! grep -q "$want" $O/$tag/setup.txt 2>/dev/null; then echo "WINDOW not $size: $(head -1 $O/$tag/setup.txt) — once more"; zsh $G 1 || exit 7; mv $O/$tag $O/$tag-badwin-$(date +%H%M%S); pre
    ax "cd $W && WIN='$size' WINY=40 EXTRA='$extra' TAIL=3 zsh scripts/mac/perf/run.sh $app $O/$tag $steps ${ROUNDS:-1}" 1500 $O/$tag.out; fi
  tail -4 $O/$tag.out | cut -c1-220; zsh $G 1 || { echo "CHAIN STOP after $tag"; exit 7 } }
floor() { # tag posted env-and-args…
  local tag=$1 posted=$2; shift 2
  [[ -f $O/$tag/floor.txt ]] && { echo "skip $tag"; return }
  pre; echo "=== $tag $(date +%T)"; width
  ax "cd $W && $*" 300 $O/$tag.out; tail -3 $O/$tag.out | cut -c1-200
  zsh $G $posted || { echo "CHAIN STOP after $tag"; exit 7 } }
echo "CHAIN START $(date +%T) disk $(df -g / | awk 'NR==2{print $4}')G"
if [[ " $ONLY " == *" 1 "* ]]; then
  sess r1-new-1703 "1703 924" "" $S/2c-b3-13.steps
  sess r1-old-1703 "1703 924" "-MacCollectionViews old" $S/2c-b3-13.steps
  sess r1-new-1534 "1534 920" "" $S/2c-b3-13.steps
  sess r1-new-1728 "1728 1028" "" $S/2c-b3-13.steps
  for r in 1 2 3; do floor auto-new-1703-$r 0 POS=1 zsh scripts/mac/kit/floorrun.sh $APP $O/auto-new-1703-$r 1703x924 auto new; done
  floor auto-new-1534 0 POS=1 zsh scripts/mac/kit/floorrun.sh $APP $O/auto-new-1534 1534x920 auto new
  floor auto-new-1728 0 POS=1 zsh scripts/mac/kit/floorrun.sh $APP $O/auto-new-1728 1728x1028 auto new
  floor auto-old-1703 0 POS=1 zsh scripts/mac/kit/floorrun.sh $APP $O/auto-old-1703 1703x924 auto old
  for v in cards list recents; do
    p=1; [[ $v == cards ]] && p=0
    floor rest-$v-new-1703 $p POS=1 VIEW=$v zsh scripts/mac/kit/floorrun.sh $APP $O/rest-$v-new-1703 1703x924 rest new
    floor rest-$v-old-1703 $p POS=1 VIEW=$v zsh scripts/mac/kit/floorrun.sh $APP $O/rest-$v-old-1703 1703x924 rest old
  done
fi
if [[ " $ONLY " == *" 2 "* ]]; then
  sess r2-cmds-1703 "1703 924" "-MacSelLog YES" $S/2c-b3-cmds.steps
  sess r3-places-1703 "1703 924" "-MacSelLog YES" $S/2c-b3-places.steps
  sess r4-hover-today-1703 "1703 924" "-macFeelHoverAlive YES -hero.theme today" $S/2c-b3-hover.steps
  sess r4-hover-gf-1703 "1703 924" "-macFeelHoverAlive YES -hero.theme goodFlow" $S/2c-b3-hover.steps
fi
if [[ " $ONLY " == *" 5 "* ]]; then
  ROUNDS=5 sess r5-sess-c24 "1703 924" "" $S/2c-b3-session.steps
  ROUNDS=5 sess r5-sess-sw1 "1703 924" "" $S/2c-b3-session.steps $SW1
  sess r5-map-c24 "1703 924" "" $S/2c-b3-map.steps
  sess r5-map-sw1 "1703 924" "" $S/2c-b3-map.steps $SW1
fi
if [[ " $ONLY " == *" 6 "* ]]; then
  sess r6-gf-1703 "1703 924" "-hero.theme goodFlow" $S/2c-b3-gf1.steps
  sess r6-gf-1728 "1728 1028" "-hero.theme goodFlow" $S/2c-b3-gf1.steps
  for k in live glass tuner zoom posX posY fit tintDark tintLight partsFloor; do defaults delete $PREFD/com.doctorpresident.airpad.macA goodflow.$k 2>/dev/null; done
fi
if [[ " $ONLY " == *" 7 "* ]]; then
  sess r7-listdrag-1703 "1703 924" "" $S/2c-b3-listdrag.steps
  sess r7-zoomcols-1703 "1703 924" "" $S/2c-13-zoomcols.steps
fi
if [[ " $ONLY " == *" 8 "* ]]; then
  sess r8-gfpanel-1703 "1703 924" "-hero.theme goodFlow" $S/2c-b3-gf1panel.steps
  sess r8-gf-1728 "1728 1028" "-hero.theme goodFlow -MacWindowSize 1728x1028" $S/2c-b3-gf1.steps
  for k in live glass tuner zoom posX posY fit tintDark tintLight partsFloor; do defaults delete $PREFD/com.doctorpresident.airpad.macA goodflow.$k 2>/dev/null; done
fi
width
echo "CHAIN DONE $(date +%T) disk $(df -g / | awk 'NR==2{print $4}')G"
