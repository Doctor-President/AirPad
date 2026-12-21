#!/bin/zsh
# run.sh <device|sim> <test: testSnapshot|testWalkAway|testRestore> [KEY=VAL ...]
# Runs one runner test with env vars, attachments OFF (no screenshots), diagnostics never; prints RUNNER/APPLOG lines;
# deletes the result bundle afterwards.
set -u
WHERE=$1; TEST=$2; shift 2
R=/Users/thomasjurgensen/.claude/jobs/b5382f22/tmp/runner
if [[ $WHERE == device ]]; then
  SRC=$(ls $R/dd/Build/Products/WalkAwayRunner_*.xctestrun); DEST="platform=iOS,id=00008150-001E58283A8B401C"
else
  SRC=$(ls $R/ddsim/Build/Products/WalkAwayRunner_*.xctestrun); DEST="platform=iOS Simulator,id=$(cat $R/../wa/udid)"
fi
RUN=$(dirname $SRC)/current.xctestrun
/usr/bin/python3 - "$SRC" "$RUN" "$@" <<'EOF'
import plistlib, sys
src, out, kv = sys.argv[1], sys.argv[2], sys.argv[3:]
p = plistlib.load(open(src, 'rb'))
env = dict(a.split('=', 1) for a in kv)
def fix(t):
    t['TestingEnvironmentVariables'] = {**t.get('TestingEnvironmentVariables', {}), **env}
    t['SystemAttachmentLifetime'] = 'keepNever'
    t['UserAttachmentLifetime'] = 'keepNever'
    t['PreferredScreenCaptureFormat'] = 'screenshots'
for k, v in p.items():
    if isinstance(v, dict) and 'TestBundlePath' in v: fix(v)
for c in p.get('TestConfigurations', []):
    for t in c.get('TestTargets', []): fix(t)
plistlib.dump(p, open(out, 'wb'))
EOF
RB=$R/results/$(date +%H%M%S).xcresult; mkdir -p $R/results
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test-without-building -xctestrun $RUN -destination "$DEST" \
  -only-testing:WalkAwayRunnerTests/WalkAwayRun/$TEST -collect-test-diagnostics never -resultBundlePath $RB 2>&1 \
  | grep -E "^RUNNER |^APPLOG |error|Test Case .* (passed|failed)|XCTAssert|Failed|\*\* TEST"
rm -rf $RB
