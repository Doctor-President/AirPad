#!/bin/zsh
# 2d · amend k · k.5b — before a launch: remove every `goodflow.map.*` key the app stored (a test's "Orbs" / dial write can
# outlive a kill: the app is terminated before UserDefaults flushes its removal; builder W's Sim gate read 68 false flags from a
# stored "reveal"). Only the isolated Mac copy's container (com.doctorpresident.airpad.macA) or the app on the ONE Simulator
# "CC 2d" — never T's. Launch arguments are untouched (the argument domain still sets any key a run asks for).
#   scripts/map/clear_map_keys.sh <mac|ios>      (prints one line per key removed; exit 0 always)
case ${1:?mac|ios} in
  mac)
    P=~/Library/Containers/com.doctorpresident.airpad.macA/Data/Library/Preferences/com.doctorpresident.airpad.macA.plist
    [[ -f $P ]] || exit 0
    for k in $(defaults read $P 2>/dev/null | sed -n 's/^ *"\{0,1\}\(goodflow\.map\.[^" ]*\)"\{0,1\} = .*/\1/p'); do
      defaults delete $P $k 2>/dev/null && echo "clear_map_keys mac: $k"
    done ;;
  ios)
    SIM=$(xcrun simctl list devices | awk -F'[()]' '/ CC 2d \(/{print $2; exit}')
    [[ -n $SIM ]] || exit 0
    D=$(xcrun simctl get_app_container $SIM com.doctorpresident.airpad data 2>/dev/null) || exit 0
    P=$D/Library/Preferences/com.doctorpresident.airpad.plist
    [[ -f $P ]] || exit 0
    for k in $(xcrun simctl spawn $SIM defaults read $P 2>/dev/null | sed -n 's/^ *"\{0,1\}\(goodflow\.map\.[^" ]*\)"\{0,1\} = .*/\1/p'); do
      xcrun simctl spawn $SIM defaults delete $P $k 2>/dev/null && echo "clear_map_keys ios: $k"
    done ;;
esac
exit 0
