#!/bin/zsh
# 2d · stage 7 · 7.0 — the iPhone Simulator's Map self-tests, on Today AND on New: every Map self-test whose dispatch in
# ContentView is not Mac-only, each launched once per Map ("-MapRenderer today" / "-MapRenderer new") with the arguments its
# own stage ran it with, through scripts/map/ios_selftests.sh (the ONE Simulator "CC 2d", Sample Library fresh scratch, the
# Debug build; clear_map_keys.sh ios before each launch). Mac-only (not run here): MapMorphCadenceSelfTest, BandLookProbe,
# MapA11ySpike, MapKeysSelfTest, MapPinchReplaySelfTest, MapSelectionSelfTest, MapHoverStillsSelfTest, MapModelSelfTest, every
# Mac* test. Not tests (benches / stills): NewMapBench, NewMapGroundStills, MapAliasSweep.
# Tests that need one launch Map run once, on it: launched on Today and comparing both Maps through a live flip
# (MapFlipSelfTest, MapRingsSelfTest, MapCardMorphSelfTest, MapHapticsSelfTest), today's scene only (MapReattachSelfTest), or
# New's own (NewMapGapSelfTest, NewMapRestSelfTest, MapBubbleLiveSelfTest, MapLookPickSelfTest, MapA11yLookSelfTest,
# MapPillBlurSelfTest); the summary line says "(both Maps, via a flip)" / "(Today only)" / "(New only)".
#   scripts/map/ios_suite.sh <out_dir>     (MAPS="today new"; ONLY="T1 T2" picks; the touch rule is held before every launch)
#   → <out>/suite.txt: one line per (Map, test), "today|new <test> :: <first line>"; exit 1 when any line is not PASS
set -uo pipefail
OUT=${1:?out}; OUT=${OUT:A}; mkdir -p $OUT; : > $OUT/suite.txt
R=${0:A:h:h:h}
# test → its extra arguments (both Maps)
typeset -A X
X=(
  MapPointerSelfTest        ""
  EntryMenuSelfTest         ""
  MapPauseSelfTest          ""
  MapReattachSelfTest       ""
  MapCardHoverSelfTest      ""
  NewMapGapSelfTest         ""
  NewMapRestSelfTest        "-ProUnlocked YES -mapLook.v1 flat"
  MapFlipSelfTest           ""
  MapWellsSelfTest          "-MapHeatSim normal"
  MapRevealSelfTest         "-MapHeatSim normal -goodflow.map.orbs reveal"
  MapRingsSelfTest          "-ProUnlocked YES"
  MapCardMorphSelfTest      "-MapNewMapConfig today"
  MapHapticsSelfTest        ""
  MapBubbleLiveSelfTest     ""
  MapLookFallbackSelfTest   "-ProUnlocked YES -mapLook.v1 riso"
  MapLookPickSelfTest       "-ProUnlocked YES -appearance.override light -mapLook.v1 glass"
  MapA11ySelfTest           ""
  MapA11yLookSelfTest       ""
  MapPillBlurSelfTest       "-MapHeatSim normal"
  MapCardPictureSelfTest    "-MapHeatSim normal"
)
typeset -A ON
ON=(MapFlipSelfTest today MapRingsSelfTest today MapCardMorphSelfTest today MapHapticsSelfTest today
    MapReattachSelfTest today
    NewMapGapSelfTest new NewMapRestSelfTest new MapBubbleLiveSelfTest new MapLookPickSelfTest new
    MapA11yLookSelfTest new MapPillBlurSelfTest new)
ORDER=(MapPointerSelfTest EntryMenuSelfTest MapPauseSelfTest MapReattachSelfTest MapCardHoverSelfTest NewMapGapSelfTest
       NewMapRestSelfTest MapFlipSelfTest MapWellsSelfTest MapRevealSelfTest MapRingsSelfTest MapCardMorphSelfTest
       MapHapticsSelfTest MapBubbleLiveSelfTest MapLookFallbackSelfTest MapLookPickSelfTest MapA11ySelfTest
       MapA11yLookSelfTest MapPillBlurSelfTest MapCardPictureSelfTest)
hold() {   # the touch rule: wait while any touch-*-start has no answers (checked before every launch)
  setopt localoptions nullglob; local f live
  while true; do
    live=0; for f in ~/Developer/Ops/meta/relay/touch-*-start; do [[ -f ${f%-start}-answers.md ]] || live=1; done
    (( live )) || return 0; sleep 60
  done
}
FAIL=0
for M in ${=MAPS:-today new}; do
  for T in $ORDER; do
    [[ -n ${ONLY:-} && " $ONLY " != *" $T "* ]] && continue
    [[ -n ${ON[$T]:-} && ${ON[$T]} != $M ]] && continue
    note=""; [[ ${ON[$T]:-} == today ]] && note=" (both Maps, via a flip)"; [[ ${ON[$T]:-} == new ]] && note=" (New only)"
    [[ $T == MapReattachSelfTest ]] && note=" (Today only)"
    hold
    TESTS=$T EXTRA="-MapRenderer $M ${X[$T]}" zsh $R/scripts/map/ios_selftests.sh $OUT/$M-$T > /dev/null 2>&1
    line=$(head -1 $OUT/$M-$T/$T.txt 2>/dev/null); [[ -z $line ]] && line="[$T] FAIL — no result"
    echo "$M $T$note :: $line" >> $OUT/suite.txt
    [[ $line == *"] PASS"* ]] || FAIL=1
  done
done
zsh $R/scripts/map/clear_map_keys.sh ios > /dev/null
cat $OUT/suite.txt
exit $FAIL
