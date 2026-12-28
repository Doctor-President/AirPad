#!/bin/bash
# usage: bash scripts/cloud/selftest_sim.sh <TestName> <timeout-s> [launch args...]
# Boots the Simulator (SELFTEST_SIM, default "CC sweep2a"), installs build/DerivedData's Debug app, launches with the args,
# waits for "[<TestName>] … PASS|FAIL". Full rows: Documents/selftest/<TestName>.txt in the app's data container
# (`xcrun simctl get_app_container $SIM com.doctorpresident.airpad data`) for tests logged through SelfTestOut.
# Run it from bash (zsh doesn't split an unquoted $ARGS). Chat remembers: -CloudKeysSelfTest needs
# `python3 scripts/cloud/standin.py --port 8790 --log <file>` and -DebugAnthropicBaseURL http://127.0.0.1:8790 -DebugAnthropicKey sk-ant-standin-ok.
NAME=$1; TO=$2; shift 2
SIM=${SELFTEST_SIM:-D1B51F26-FCEC-4AA1-9BD1-F599E11172BA}
W=~/Developer/AirPad/.claude/worktrees/ws-librarian-rebuild
APP=${SELFTEST_APP:-$W/build/DerivedData/Build/Products/Debug-iphonesimulator/AirPad.app}
OUT=${SELFTEST_OUT:-${CLAUDE_JOB_DIR:-/tmp}/tmp}/$NAME.$(date +%H%M%S).log
xcrun simctl boot $SIM 2>/dev/null; xcrun simctl bootstatus $SIM >/dev/null 2>&1
xcrun simctl terminate $SIM com.doctorpresident.airpad 2>/dev/null
xcrun simctl install $SIM "$APP" || exit 3
xcrun simctl spawn $SIM log stream --style compact --level debug --predicate "eventMessage CONTAINS \"[$NAME]\"" > "$OUT" 2>&1 &
LP=$!
/bin/sleep 3
# -EmbedCPUOnly always (as scripts/inventory/selftests.py does): without it the Simulator's embedder returns zero vectors,
# every web passage scores 0 and news questions read as an empty search (s67: AppleWeb 39/44 from a launch without it).
case " $* " in *" -EmbedCPUOnly "*) EMB=() ;; *) EMB=(-EmbedCPUOnly) ;; esac
xcrun simctl launch $SIM com.doctorpresident.airpad "$@" "${EMB[@]}" >/dev/null 2>&1
end=$((SECONDS+TO))
while [ $SECONDS -lt $end ]; do
  if grep -qE "\[$NAME\].*\b(PASS|FAIL)\b" "$OUT"; then /bin/sleep 3; break; fi
  /bin/sleep 5
done
kill $LP 2>/dev/null
xcrun simctl terminate $SIM com.doctorpresident.airpad 2>/dev/null
echo "LOG: $OUT"
grep -oE "\[$NAME\].*\b(PASS|FAIL)\b.*" "$OUT" | head -2
grep -E "(^|[^A-Z])(FAIL|INFO) " "$OUT" | sed -E 's/.*(FAIL|INFO) /\1 /' | head -60
