#!/bin/zsh
# Every Mac launch-arg self-test on a DEBUG isolated copy.  selftests.sh <app> <out>   ONLY="A B" to pick
# MapPointer runs on a fresh Sample scratch (a drifted shared scratch left 3 orbs: "no orb on screen", sweep 2b verifier).
source ${0:A:h}/env.sh; cd $ROOT; A=$1; O=$2; mkdir -p $O
PREF=~/Library/Containers/com.doctorpresident.airpad.macA/Data/Library/Preferences/com.doctorpresident.airpad.macA
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do defaults write $PREF com.airpad.callouts.$k -bool true; done
TESTS=("MacClickSelfTest -UITestSeedChats -MacWindowSize 1350x840 -MacClickVia window -MacLibrarian open -MacSidebar on"
  "MacResizeSelfTest -MacWindowSize 1350x840 -MacLibrarian open -MacSidebar on" "MacZoomFitSelfTest -OpenMap -MacWindowSize 1350x840"
  "MacChatsPanelSelfTest -UITestSeedChats -MacWindowSize 1350x840" "MacLayoutSelfTest -OpenMap -MacWindowSize 1350x840"
  "MacMenuSelfTest -OpenMap" "MacSettingsSelfTest" "EditorRoundTripSelfTest" "MapPointerSelfTest -OpenMap -UITestLibraryFresh"
  "MacBatchESelfTest -MacWindowSize 1350x840 -MacLibrarian open -MacSidebar on"
  "MacFixupSelfTest -MacWindowSize 1350x840 -MacLibrarian open -MacSidebar on" "MacCardSizeSelfTest -OpenMap -MacWindowSize 1350x840"
  "CaptureClickSelfTest" "EntryMenuSelfTest -OpenMap" "Sweep2bFixupSelfTest"
  "MacCollectionSelfTest -MacWindowSize 1350x840" "MacSelectionSelfTest -MacWindowSize 1350x840 -MacSelLog YES"
  "Sweep2cStep2SelfTest -MacWindowSize 1350x840 -MacSidebar on" "Sweep2cStep3SelfTest -MacWindowSize 1350x840 -MacSidebar on"
  "MacHoverAliveSelfTest -MacWindowSize 1350x840" "AppCommandDeliverySelfTest -MacWindowSize 1350x840 -MacSidebar on"
  "MapHoverStillsSelfTest -OpenMap -UITestLibraryFresh"   # 2d · 1.1 — was run by no script (scene hooks + SKRenderer; no real events)
  "MapModelSelfTest -OpenMap -UITestLibraryFresh"   # 2d · 1.11 — the MapModel alone (timing: gated only on an -O build)
  "MapPauseSelfTest -OpenMap -UITestLibraryFresh"   # 2d · stage 1 review fix — a pause mid-glide (harness clock)
  "MapReattachSelfTest -OpenMap -UITestLibraryFresh"   # 2d · stage 2 · 2.2 — the scene detached + re-attached draws the same
  "NewMapGapSelfTest -OpenMap -UITestLibraryFresh -MapRenderer new"   # 2d · 2.5 — the new Map's pills / ring on their orbs
  "NewMapRestSelfTest -OpenMap -UITestLibraryFresh -MapRenderer new"   # 2d · 2.6 — the new Map's rest rule (needs the screen awake)
  "MapFlipSelfTest -OpenMap -UITestLibraryFresh -MapRenderer today"   # 2d · 2.6 — Today → New → Today mid-glide
  "MapCardHoverSelfTest -OpenMap -UITestLibraryFresh -MacWindowSize 1350x840"   # 2d · stage 2 fix-ups — card / hover bugs (Today: control; EXTRA="-MapRenderer new": fixed)
  "MapWellsSelfTest -OpenMap -UITestLibraryFresh -MapHeatSim normal"   # 2d · stage 3 — the wells' shared field (EXTRA="-MapRenderer new" too)
  "MapRevealSelfTest -OpenMap -UITestLibraryFresh -MapHeatSim normal")   # 2d · stage 3 · 3.2–3.3 — EXTRA="-MapRenderer new -goodflow.map.orbs all" (Debug only since amend k · k.2) or "… reveal" (or today + reveal: row 8)
for T in $TESTS; do
  set -- ${=T}; N=$1; shift
  [[ -n ${ONLY:-} && " $ONLY " != *" $N "* ]] && continue
  WAIT=300 zsh scripts/mac/selftest_mac.sh $A $N $O "$@" ${=EXTRA:-} > /dev/null 2>&1   # 2d · 2.5: EXTRA="-MapRenderer new"
  echo "$N $* :: $(head -1 $O/$N.txt 2>/dev/null) · $($KIT/locked | cut -d' ' -f1-2)" >> $O/summary.txt
done
echo DONE >> $O/summary.txt
