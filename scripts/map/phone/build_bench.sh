#!/bin/zsh
# 2d · stage 7 · 7.3 — the "Map Bench" app: AirPad's Release + PERFLOG + PANBENCH + PHONEBENCH for a generic iOS device,
# re-signed OFFLINE as a separate app that cannot reach T's library (design-refs/sweep-2d/stage7-design.md §2a).
#
#   scripts/map/phone/build_bench.sh [out dir]                 build, then re-sign + verify   (default build/runs/2d-s7-bench)
#   scripts/map/phone/build_bench.sh --resign <app> [out dir]  re-sign + verify an iOS device .app built elsewhere (the spike)
#   scripts/map/phone/build_bench.sh --verify <app>            verify only (exit 0 = every check passed)
#
# The app: bundle id com.doctorpresident.mapbench, display name "Map Bench"; PlugIns / Extensions / AppClips / Watch and
# Metadata.appintents removed (the widget + share extensions carry AirPad's ids; no Shortcuts under the bench); the URL scheme
# and NSUbiquitousContainers removed from Info.plist; the executable renamed MapBench (7.7, review L-5: the process is
# "MapBench", so no log, trace or crash-log filter can mistake it for T's AirPad); the local wildcard
# "iOS Team Provisioning Profile: *" embedded;
# entitlements = application-identifier, team-identifier, get-task-allow, keychain group ONLY (no iCloud, no app group).
# Signing: nested code first, then the app, with the local "Apple Development" identity whose certificate the profile
# lists, --timestamp=none, under a sandbox that denies the network (offline by construction).
# NEVER: -allowProvisioningUpdates, App Store Connect, devicectl, an install. Flags on the command line only (never project.yml).
# The touch rule (an Ops touch-*-start without its -answers.md) is checked before the build.
set -u
ROOT=${0:A:h:h:h:h}; cd $ROOT
BID=com.doctorpresident.mapbench; NAME="Map Bench"; EXE=MapBench; TEAM=8XM4B5F42Y; UDID=00008150-001E58283A8B401C
PROFILE_NAME="iOS Team Provisioning Profile: *"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
NOSEND='(version 1)(allow default)(deny network*)'

hold() {   # the touch rule
  setopt localoptions nullglob; local R=~/Developer/Ops/meta/relay f live
  while true; do
    live=0; for f in $R/touch-*-start; do [[ -f ${f%-start}-answers.md ]] || live=1; done
    (( live )) || return 0
    echo "touch rule: hold $(date +%T)" >&2; sleep 60
  done
}

MODE=build; SRC=""
case ${1:-} in
  --resign) MODE=resign; SRC=${2:?app}; shift 2 ;;
  --verify) MODE=verify; SRC=${2:?app}; shift 2 ;;
esac
OUT=${1:-$ROOT/build/runs/2d-s7-bench}; mkdir -p $OUT; touch $OUT/.keep
APP=$OUT/MapBench.app
V=$OUT/verify.txt

# ---- the profile: the local wildcard, unexpired, listing T's phone ----------------------------------------------------
find_profile() {
  local f n a
  for f in ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision(N) ~/Library/MobileDevice/Provisioning\ Profiles/*.mobileprovision(N); do
    security cms -D -i "$f" > $OUT/.p.plist 2>/dev/null || continue
    n=$(/usr/libexec/PlistBuddy -c "Print :Name" $OUT/.p.plist 2>/dev/null)
    a=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:application-identifier" $OUT/.p.plist 2>/dev/null)
    [[ $n == $PROFILE_NAME && $a == "$TEAM.*" ]] && { echo $f; return 0 }
  done
  return 1
}

# ---- verify (also the end of build / resign) ----------------------------------------------------------------------------
verify() {
  local app=$1 fail=0 ent prof
  : > $V
  say() { echo "$*" | tee -a $V }
  check() { if eval "$2"; then say "PASS  $1"; else say "FAIL  $1"; fail=1; fi }
  say "verify $app  $(date '+%F %T')"
  timeout 120 codesign --verify --deep --strict --verbose=2 $app > $OUT/.cs.txt 2>&1; local cs=$?
  cat $OUT/.cs.txt >> $V
  check "codesign --verify --deep --strict" "(( cs == 0 ))"
  timeout 60 codesign -d --entitlements - --xml $app 2>/dev/null > $OUT/entitlements.plist
  plutil -p $OUT/entitlements.plist >> $V 2>&1
  ent=$(plutil -p $OUT/entitlements.plist 2>/dev/null)
  check "entitlements readable (application-identifier present)" "[[ \$ent == *application-identifier* ]]"
  local hits; hits=$(grep -oiE 'icloud|ubiquity|application-groups' $OUT/entitlements.plist | wc -l | tr -d ' ')
  check "no icloud / ubiquity / application-groups key ($hits hits)" "(( hits == 0 ))"
  check "application-identifier = $TEAM.$BID" "[[ \$(/usr/libexec/PlistBuddy -c 'Print :application-identifier' $OUT/entitlements.plist 2>/dev/null) == $TEAM.$BID ]]"
  check "only the 4 allowed keys" "[[ \$(plutil -convert json -o - $OUT/entitlements.plist | python3 -c 'import json,sys; print(\",\".join(sorted(json.load(sys.stdin))))') == application-identifier,com.apple.developer.team-identifier,get-task-allow,keychain-access-groups ]]"
  check "Info.plist CFBundleIdentifier = $BID" "[[ \$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' $app/Info.plist) == $BID ]]"
  check "Info.plist CFBundleDisplayName = $NAME" "[[ \$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' $app/Info.plist) == '$NAME' ]]"
  check "CFBundleExecutable = $EXE, the binary is $EXE, no binary named AirPad" "[[ \$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' $app/Info.plist) == $EXE && -f $app/$EXE && ! -e $app/AirPad ]]"
  check "no URL scheme, no NSUbiquitousContainers in Info.plist" "! /usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes' $app/Info.plist >/dev/null 2>&1 && ! /usr/libexec/PlistBuddy -c 'Print :NSUbiquitousContainers' $app/Info.plist >/dev/null 2>&1"
  check "no PlugIns / Extensions / AppClips / Watch / Metadata.appintents" "[[ ! -e $app/PlugIns && ! -e $app/Extensions && ! -e $app/AppClips && ! -e $app/Watch && ! -e $app/Metadata.appintents ]]"
  security cms -D -i $app/embedded.mobileprovision > $OUT/embedded.plist 2>/dev/null
  prof=$OUT/embedded.plist
  check "embedded profile = '$PROFILE_NAME'" "[[ \$(/usr/libexec/PlistBuddy -c 'Print :Name' $prof) == '$PROFILE_NAME' ]]"
  check "profile app id $TEAM.* covers $TEAM.$BID" "[[ $TEAM.$BID == \$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' $prof | sed 's/\\*\$//')* ]]"
  check "profile lists T's phone ($UDID)" "/usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' $prof | grep -q $UDID"
  check "profile get-task-allow = true (development)" "[[ \$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:get-task-allow' $prof) == true ]]"
  local exp; exp=$(python3 -c "import plistlib,datetime;p=plistlib.load(open('$prof','rb'));print(int((p['ExpirationDate']-datetime.datetime.now()).days))")
  check "profile not expired ($exp days left)" "(( exp > 0 ))"
  # the signing certificate is one the profile lists
  local leaf; leaf=$(timeout 60 codesign -d --extract-certificates=$OUT/.cert $app >/dev/null 2>&1; openssl x509 -inform DER -in $OUT/.cert0 -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//; s/://g')
  local listed; listed=$(python3 -c "import plistlib,hashlib;p=plistlib.load(open('$prof','rb'));print(' '.join(hashlib.sha1(c).hexdigest().upper() for c in p['DeveloperCertificates']))")
  check "signing certificate ($leaf) is in the profile" "[[ -n \$leaf && \" \$listed \" == *\" \$leaf \"* ]]"
  # the app's entitlements are a subset of the profile's
  python3 - $OUT/entitlements.plist $prof > $OUT/.sub.txt 2>&1 <<'EOF'
import plistlib, sys, fnmatch
e = plistlib.load(open(sys.argv[1], 'rb')); p = plistlib.load(open(sys.argv[2], 'rb'))['Entitlements']
bad = []
for k, v in e.items():
    if k not in p: bad.append(k); continue
    pv = p[k]
    if isinstance(v, list): ok = all(any(fnmatch.fnmatch(x, y) for y in pv) for x in v)
    elif isinstance(v, str): ok = fnmatch.fnmatch(v, pv)
    else: ok = v == pv
    if not ok: bad.append(k)
print("not covered:", bad)
sys.exit(1 if bad else 0)
EOF
  local sub=$?; cat $OUT/.sub.txt >> $V
  check "every entitlement is covered by the profile" "(( sub == 0 ))"
  check "nested code signed (Frameworks)" "[[ ! -d $app/Frameworks ]] || for f in $app/Frameworks/*(N); do timeout 60 codesign --verify --strict \$f || exit 1; done"
  rm -f $OUT/.cert* $OUT/.cs.txt $OUT/.sub.txt $OUT/.p.plist
  (( fail == 0 )) && say "VERIFY PASS" || say "VERIFY FAIL"
  return $fail
}

if [[ $MODE == verify ]]; then verify $SRC; exit $?; fi

# ---- build ------------------------------------------------------------------------------------------------------------
if [[ $MODE == build ]]; then
  hold
  DD=$ROOT/build/dd-bench
  echo "build: Release generic iOS, -D PERFLOG -D PANBENCH -D PHONEBENCH, unsigned → $DD ($(date +%T))"
  timeout 3000 xcodebuild -project AirPad.xcodeproj -scheme AirPad -configuration Release -destination "generic/platform=iOS" \
    -derivedDataPath $DD CODE_SIGNING_ALLOWED=NO \
    OTHER_SWIFT_FLAGS='$(inherited) -Xcc -DACCELERATE_NEW_LAPACK -D PERFLOG -D PANBENCH -D PHONEBENCH' build > $OUT/build.log 2>&1; e=$?
  git checkout -- AirPad.xcodeproj/xcshareddata/xcschemes/AirPad.xcscheme 2>/dev/null
  echo "build exit $e ($(date +%T))"; grep -E "error:" $OUT/build.log | sort -u | head -5
  (( e == 0 )) || exit $e
  SRC=$DD/Build/Products/Release-iphoneos/AirPad.app
fi

# ---- re-sign ----------------------------------------------------------------------------------------------------------
[[ -d $SRC ]] || { echo "no app at $SRC"; exit 1 }
PROF=$(find_profile) || { echo "no local '$PROFILE_NAME' profile for $TEAM"; exit 1 }
security cms -D -i "$PROF" > $OUT/.prof.plist
CERTS=$(python3 -c "import plistlib,hashlib;p=plistlib.load(open('$OUT/.prof.plist','rb'));print(' '.join(hashlib.sha1(c).hexdigest().upper() for c in p['DeveloperCertificates']))")
ID=""
for h in $(security find-identity -v -p codesigning | awk '/Apple Development/{print $2}'); do
  [[ " $CERTS " == *" $h "* ]] && { ID=$h; break }
done
[[ -n $ID ]] || { echo "no local Apple Development identity the profile lists"; exit 1 }
echo "re-sign: $SRC → $APP (identity ${ID[1,8]}…, profile ${PROF:t})"
rm -rf $APP; ditto $SRC $APP
rm -rf $APP/PlugIns $APP/Extensions $APP/AppClips $APP/Watch $APP/Metadata.appintents $APP/_CodeSignature $APP/embedded.mobileprovision
P=$APP/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BID" $P
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $NAME" $P 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $NAME" $P
/usr/libexec/PlistBuddy -c "Set :CFBundleName MapBench" $P
OLDEXE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" $P)   # 7.7 (L-5): the executable → MapBench, before signing
if [[ $OLDEXE != $EXE ]]; then
  mv $APP/$OLDEXE $APP/$EXE || { echo "rename failed: $OLDEXE → $EXE"; exit 1 }
  /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXE" $P
fi
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" $P 2>/dev/null
/usr/libexec/PlistBuddy -c "Delete :NSUbiquitousContainers" $P 2>/dev/null
cp "$PROF" $APP/embedded.mobileprovision
cat > $OUT/bench.entitlements <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>application-identifier</key><string>$TEAM.$BID</string>
  <key>com.apple.developer.team-identifier</key><string>$TEAM</string>
  <key>get-task-allow</key><true/>
  <key>keychain-access-groups</key><array><string>$TEAM.$BID</string></array>
</dict></plist>
EOF
SIGN=(timeout 120 sandbox-exec -p $NOSEND codesign -f -s $ID --timestamp=none --generate-entitlement-der)
for f in $APP/Frameworks/*.framework(N) $APP/Frameworks/*.dylib(N); do
  $SIGN $f > /dev/null 2>&1 || { echo "sign failed: $f"; exit 1 }
done
for f in $APP/**/*.dylib(N); do [[ $f == $APP/Frameworks/* ]] || $SIGN $f > /dev/null 2>&1; done
$SIGN --entitlements $OUT/bench.entitlements $APP > $OUT/sign.log 2>&1 || { echo "sign failed: app"; cat $OUT/sign.log; exit 1 }
rm -f $OUT/.prof.plist
verify $APP; exit $?
