#!/bin/zsh
# 2d · 1.1 — the Map self-tests that also run on the iPhone Simulator (their dispatch in ContentView is DEBUG, not
# Mac-only): -MapPointerSelfTest (pinch/scroll/keyboard zoom, hover ring + title, rest) and -EntryMenuSelfTest (the orb's
# entry menu: hit-test on/off orbs) and -MapPauseSelfTest (a pause mid-glide). On the ONE Simulator "CC 2d", Sample Library fresh scratch, the Debug build.
#   scripts/map/ios_selftests.sh <out_dir>        (APP= the Debug .app; ONLY="A B" picks)   → <out>/summary.txt
set -uo pipefail
OUT=${1:?out}; OUT=${OUT:A}; mkdir -p $OUT; : > $OUT/summary.txt
R=${0:A:h:h:h}; APPID=com.doctorpresident.airpad
APP=${APP:-$R/build/dd-ios-debug/Build/Products/Debug-iphonesimulator/AirPad.app}
SIM=$(xcrun simctl list devices | awk -F'[()]' '/ CC 2d \(/{print $2; exit}')
[[ -z $SIM ]] && { echo "no CC 2d simulator"; exit 1; }
xcrun simctl bootstatus $SIM -b >/dev/null 2>&1
ARGS=(-UITestLibrary -UITestSampleLibrary -UITestLibraryFresh -EmbedCPUOnly -OpenMap -NoMapDebugHUD)
for k in view.buttons map.intro librarian.intro librarian.sample librarian.mode librarian.model entry.intro capture.title; do ARGS+=(-com.airpad.callouts.$k YES); done
FAIL=0
[[ -n ${EXTRA:-} ]] && ARGS+=(${=EXTRA})   # 2d · 2.5: EXTRA="-MapRenderer new" runs them on the new Map
for T in ${=TESTS:-MapPointerSelfTest EntryMenuSelfTest MapPauseSelfTest MapReattachSelfTest MapCardHoverSelfTest}; do
  [[ -n ${ONLY:-} && " $ONLY " != *" $T "* ]] && continue
  xcrun simctl terminate $SIM $APPID >/dev/null 2>&1
  xcrun simctl install $SIM $APP || exit 1
  zsh $R/scripts/map/clear_map_keys.sh ios > /dev/null   # amend k · k.5b — no stored goodflow.map.* key from an earlier test
  LOG=$OUT/$T.log; : > $LOG
  xcrun simctl launch --console-pty $SIM $APPID $ARGS -$T > $LOG 2>&1 &
  LP=$!
  for i in {1..300}; do grep -q "\[$T\] \(PASS\|FAIL\|INVALID\)" $LOG 2>/dev/null && break; sleep 1; done
  sleep 2; xcrun simctl terminate $SIM $APPID >/dev/null 2>&1; kill $LP 2>/dev/null
  sed 's/^[0-9-]* [0-9:.]* AirPad\[[0-9:a-f]*\] //' $LOG | sed -n "/\[$T\] [PFI][AN]/,\$p" | grep -v "^\[AI\]\|^\[FM\]\|^\[Embed" > $OUT/$T.txt
  line=$(head -1 $OUT/$T.txt); [[ -z $line ]] && line="[$T] FAIL — no result in 300 s"
  echo "ios $T :: $line" >> $OUT/summary.txt
  [[ $line == *"] PASS"* ]] || FAIL=1
done
cat $OUT/summary.txt
exit $FAIL
