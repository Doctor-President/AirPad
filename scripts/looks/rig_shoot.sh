#!/bin/zsh
# rig_shoot.sh <app> <outdir> [tag] — the blob parity rig (DEBUG -BlobParity) on the iPhone Simulator: pages 0 and 1, light and
# dark, time frozen, a fresh install's Sample Library. → <out>/<tag>-<look>-p<page>[-e<entry>].png
#   ENTRIES="0 3 7" (default "0"): which photo-less entries · ENGINE=old|new: one engine in both columns · SIM=<udid>
set -u
APP=${1:?app}; OUT=${2:?out}; TAG=${3:-rig}; SIM=${SIM:-CC2D6B5F-A6C2-494F-AC5E-555F8FF3C73A}; ID=com.doctorpresident.airpad; S=${S:-8}
mkdir -p $OUT
xcrun simctl boot $SIM 2>/dev/null; xcrun simctl bootstatus $SIM -b >/dev/null 2>&1
xcrun simctl status_bar $SIM override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl terminate $SIM $ID 2>/dev/null; xcrun simctl uninstall $SIM $ID 2>/dev/null; xcrun simctl install $SIM $APP || exit 2
BASE=(-UITestLibrary -UITestSampleLibrary -EmbedCPUOnly -GlassFreezeTime 5 -BlobParity)
[[ -n ${ENGINE:-} ]] && BASE+=(-BlobParityEngine $ENGINE)
xcrun simctl launch --terminate-running-process $SIM $ID $BASE >/dev/null; sleep 20   # seed once
for LOOK in ${=LOOKS:-dark light}; do
  xcrun simctl ui $SIM appearance $LOOK
  for E in ${=ENTRIES:-0}; do for PG in ${=PAGES:-0 1}; do
    xcrun simctl launch --terminate-running-process $SIM $ID $BASE -BlobParityPage $PG -BlobParityEntry $E -appearance.override $LOOK ${=EXTRA:-} >/dev/null
    sleep $S
    N=$OUT/$TAG-$LOOK-p$PG; [[ $E != 0 ]] && N=$N-e$E
    xcrun simctl io $SIM screenshot --type=png $N.png >/dev/null 2>&1
  done; done
done
xcrun simctl terminate $SIM $ID 2>/dev/null; xcrun simctl ui $SIM appearance light
ls $OUT/$TAG-*.png | wc -l
