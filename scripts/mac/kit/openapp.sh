#!/bin/zsh
# openapp.sh <isolated .app> <log file> [launch args…] — start the isolated copy THROUGH LaunchServices and print its pid.
# Sweep 2c (2026-11-29): from a Claude Code BACKGROUND session, exec'ing the app binary directly (`$APP/Contents/MacOS/AirPad &`)
# was followed both times by the Claude daemon being signalled ~3 s after the app exited, which killed every background
# session (sessions 10 and 11). An app started by `open` has launchd as its parent and is outside the daemon's tree: a
# control launch that way left the daemon alone. So every kit script launches through here. Quit it with `kill <pid>`.
set -u
APP=${1:?app}; LOG=${2:?log}; shift 2
APP=${APP:A}
[[ $APP == *AirPadMacA.app ]] || { echo "openapp: not the isolated copy: $APP" >&2; exit 2 }
mkdir -p ${LOG:h}; : >> $LOG
ENVARGS=(); for e in ${=OPEN_ENV:-}; do ENVARGS+=(--env $e); done   # OPEN_ENV="K=V …": environment for the app (2d stage 0)
/usr/bin/open -n $ENVARGS --stdout $LOG --stderr $LOG $APP --args "$@" || exit 1
for i in $(seq 1 40); do
  P=$(pgrep -n -f "$APP/Contents/MacOS/AirPad")
  [[ -n $P ]] && { echo $P; exit 0 }
  sleep 0.25
done
echo "openapp: no pid for $APP" >&2; exit 1
