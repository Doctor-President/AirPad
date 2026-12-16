#!/bin/zsh
# lab_export.sh <app> <outdir> — run DEBUG -BlobLabExport in the iPhone Simulator (fresh install, Sample Library) and copy
# the app stills + values.json out. SIM=<udid>.
set -u
APP=${1:?app}; OUT=${2:?out}; SIM=${SIM:-CC2D6B5F-A6C2-494F-AC5E-555F8FF3C73A}; ID=com.doctorpresident.airpad
xcrun simctl boot $SIM 2>/dev/null; xcrun simctl bootstatus $SIM -b >/dev/null 2>&1
xcrun simctl terminate $SIM $ID 2>/dev/null; xcrun simctl uninstall $SIM $ID 2>/dev/null; xcrun simctl install $SIM $APP || exit 2
xcrun simctl launch $SIM $ID -UITestLibrary -UITestSampleLibrary -EmbedCPUOnly -BlobLabExport >/dev/null
D=$(xcrun simctl get_app_container $SIM $ID data)/Documents/BlobLabExport
for i in {1..90}; do [[ -f $D/values.json ]] && break; sleep 1; done
sleep 1; xcrun simctl terminate $SIM $ID 2>/dev/null
[[ -f $D/values.json ]] || { echo "lab_export: no values.json" >&2; exit 1 }
mkdir -p $OUT; rm -f $OUT/*.png(N); cp $D/*.png $D/values.json $OUT/
echo "lab_export: $(ls $OUT/*.png | wc -l | tr -d ' ') stills → $OUT"
