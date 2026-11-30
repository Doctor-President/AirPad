#!/bin/zsh
# check_no_exec.sh — fail if any script under scripts/ still starts the Mac app by exec'ing its binary
# (`…AirPadMacA.app/Contents/MacOS/AirPad …`). Every launch goes through kit/openapp.sh (`open -n`): a directly exec'd
# app's exit signalled the Claude daemon and killed every background session (sweep 2c, sessions 10 and 11).
# Reads scripts only (.sh .zsh .py .swift; docs may name the path). Allowed: the binary path inside a pgrep / pkill pattern (finding or quitting a copy by its path), and comment lines.
# Anything else naming the binary — a call, `&`, an assignment to call later — fails. Exit 0 = clean, 1 = offenders listed.
ROOT=${0:A:h:h:h:h}; cd $ROOT
BAD=$(grep -rnI --include='*.sh' --include='*.zsh' --include='*.py' --include='*.swift' --exclude=check_no_exec.sh 'Contents/MacOS/AirPad' scripts | python3 -I -c '
import re, sys
for line in sys.stdin:
    path, num, text = line.rstrip("\n").split(":", 2)
    if text.lstrip().startswith("#"): continue
    rest = re.sub(r"(pgrep|pkill)\b[^|;&)]*?Contents/MacOS/AirPad", "", text)
    if "Contents/MacOS/AirPad" in rest: print(f"{path}:{num}: {text.strip()[:160]}")
')
if [[ -n $BAD ]]; then
  echo "check_no_exec: FAIL — these lines start the Mac app binary directly; launch through scripts/mac/kit/openapp.sh:"
  echo $BAD; exit 1
fi
echo "check_no_exec: PASS — no script under scripts/ execs the Mac app binary ($(grep -rlI 'kit/openapp.sh\|OPENAPP' scripts | wc -l | tr -d ' ') scripts launch through openapp.sh)"
