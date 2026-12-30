#!/bin/zsh
# run_share.sh <count> <name> [extra env…] — fix-up 3 (1.1): Photos → Share → AirPad with <count> photos through the REAL
# share extension (AirPadUITests/ShareFiftyPhotosUI), then prints the extension's memory (DEBUG `[ShareMem]` lines from
# AirPad/share-mem.log in the App Group) and the staged inbox records.
# Setup once: python3 -I scripts/share/make_fixtures.py <dir> (50 synthetic 12-MP photos; convert some to HEIC with sips),
#   xcrun simctl addmedia $SIM <dir>/FX3-*; build-for-testing (Debug) and `simctl install` the app (test-without-building
#   does NOT reinstall a changed app). Order check: python3 -I scripts/share/check_order.py <inbox record> <fixtures as JPEG>.
# SIM=<udid> (required). xcodebuild can hang after the suite ends: it is stopped once the suite line is in.
set -u
U=${SIM:?SIM=<simulator udid>}; N=$1; NAME=$2; shift 2
ROOT=${0:A:h:h:h}; cd $ROOT
G=$(xcrun simctl get_app_container $U com.doctorpresident.airpad group.com.doctorpresident.airpad)
rm -f $G/AirPad/share-mem.log; rm -rf build/xcr/$NAME.xcresult
env TEST_RUNNER_SHARE_COUNT=$N "$@" DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer timeout 1500 xcodebuild -project AirPad.xcodeproj -scheme AirPad -configuration Debug -destination "id=$U" -derivedDataPath build/DerivedData test-without-building -only-testing:AirPadUITests/ShareFiftyPhotosUI -resultBundlePath build/xcr/$NAME.xcresult > /tmp/share-$NAME.log 2>&1 &
XP=$!
until grep -q "Test Suite 'Selected tests' \(passed\|failed\)" /tmp/share-$NAME.log 2>/dev/null || ! kill -0 $XP 2>/dev/null; do sleep 5; done
sleep 20; kill $XP 2>/dev/null
grep -E "ShareFifty\]|error:|Test Case .*(passed|failed)" /tmp/share-$NAME.log | grep -v "photo .* not found"
echo "--- share-mem.log"; cat $G/AirPad/share-mem.log 2>/dev/null
echo "--- inbox"; for d in $G/AirPad/inbox/*(N/); do echo "$d: $(ls $d/items 2>/dev/null | wc -l) staged files, node.json=$([ -f $d/node.json ] && echo yes || echo no)"; done
