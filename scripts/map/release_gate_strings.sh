#!/bin/zsh
# 2d · stage 7 · 7.7 (review L-1) — the Release strings gate: what an App Store build (no DEVSWITCHES) and a TestFlight build
# (DEVSWITCHES) must and must not contain, each with a positive control on a build that must contain it.
#
#   scripts/map/release_gate_strings.sh <with-DEVSWITCHES binary> <without binary> [<Map Bench binary>] [<Debug dylib>]
#
# `strings` only sees a Swift string literal of ≥ 16 bytes: a shorter one is a small-string immediate in the code (memory
# airpad-devtuner-on-testflight). So the "Map (testing)" panel is gated on its 17-byte identifier `mapRendererPicker`
# (MapRendererChoice.swift, MapRendererTestingPanel only), never on its 13-byte title "Map (testing)": the title's line below
# shows it reads 0 even in the build that has the panel (the one hit of the substring is "Good Flow on the Map (testing)").
# Exit 0 = every gate held and every control read > 0.
set -u
DEV=${1:?with-DEVSWITCHES binary}; STORE=${2:?without-DEVSWITCHES binary}; BENCH=${3:-}; DBG=${4:-}
T=$(mktemp -d); trap 'rm -rf $T' EXIT
for k in DEV STORE BENCH DBG; do
  b=${(P)k}; if [[ -n $b && -f $b ]]; then timeout 120 strings -a $b > $T/$k 2>/dev/null; else rm -f $T/$k; fi
done
n() { [[ -f $T/$2 ]] || { echo "–"; return }; local c; c=$(grep -c -- "$1" $T/$2); echo ${c:-0} }    # grep -c prints 0 AND exits 1
nx() { [[ -f $T/$2 ]] || { echo "–"; return }; local c; c=$(grep -c -x -- "$1" $T/$2); echo ${c:-0} }
fail=0
row() {   # row <name> <dev must be: 0|+> <bench control: +|.> <debug control: +|.> <counts…>
  local name=$1 devrule=$2 brule=$3 drule=$4 d=$5 s=$6 b=$7 g=$8 ok=1
  [[ $s == 0 ]] || ok=0
  [[ $devrule == + ]] && { [[ $d != 0 && $d != – ]] || ok=0 }
  [[ $devrule == 0 ]] && { [[ $d == 0 ]] || ok=0 }
  [[ $brule == + && $b != – ]] && { [[ $b != 0 ]] || ok=0 }
  [[ $drule == + && $g != – ]] && { [[ $g != 0 ]] || ok=0 }
  (( ok )) || fail=1
  printf '%-4s %-28s with DEVSWITCHES %-3s · without %-3s · bench %-3s · debug %s\n' $( (( ok )) && echo PASS || echo FAIL ) "\"$name\"" $d $s $b $g
}
echo "binaries: with $DEV · without $STORE · bench ${BENCH:-–} · debug ${DBG:-–}"
# the switch panel ("Map (testing)" › Map: Today | New): in TestFlight builds, never in App Store builds
row mapRendererPicker + + . $(n mapRendererPicker DEV) $(n mapRendererPicker STORE) $(n mapRendererPicker BENCH) $(n mapRendererPicker DBG)
# DEBUG / PANBENCH / PHONEBENCH only: in neither shipping build; the bench is the control
for s in MapPhoneDrive PhoneBench MapBenchTiltLight MapPhoneDrivePath; do
  row $s 0 + . $(n $s DEV) $(n $s STORE) $(n $s BENCH) $(n $s DBG)
done
# DEBUG only: the self-tests; the Debug dylib is the control
for s in MapGlassTiltSelfTest MapPhoneStepsSelfTest MapPresentedStampSelfTest MapHapticsRecord MapStillFillLog; do
  row $s 0 . + $(n $s DEV) $(n $s STORE) $(n $s BENCH) $(n $s DBG)
done
# INFO (not a gate): the 13-byte title is invisible to strings even where the panel is compiled in
echo "INFO \"Map (testing)\" as a whole line: with $(nx 'Map (testing)' DEV) · without $(nx 'Map (testing)' STORE) · bench $(nx 'Map (testing)' BENCH) · debug $(nx 'Map (testing)' DBG)  (13 bytes: a small-string immediate; the substring's hits: $(grep -h -- 'Map (testing)' $T/DEV 2>/dev/null | sort -u | tr '\n' '|'))"
(( fail )) && echo "RELEASE GATE FAIL" || echo "RELEASE GATE PASS"
exit $fail
