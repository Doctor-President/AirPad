#!/bin/zsh
# phone_run.sh <tag> KEY=VAL ...   — one walk-away run on T's iPhone (the TestFlight AirPad; this runner installs no AirPad)
# Captures the phone's system log for the run's minutes (raw stays in the job's tmp; only the filtered copy may go to Ops),
# prints the runner's RUNNER/APPLOG lines.
set -u
TAG=$1; shift
R=/Users/thomasjurgensen/.claude/jobs/b5382f22/tmp/runner
P=/Users/thomasjurgensen/.claude/jobs/b5382f22/tmp/phone/$TAG; mkdir -p $P
UDID=00008150-001E58283A8B401C
xcrun devicectl device info details --device $UDID >/dev/null 2>&1   # wake the tunnel
# The phone's log, live, for the processes that matter (raw; filtered below).
/Users/thomasjurgensen/.claude/jobs/b5382f22/tmp/pmd/bin/pymobiledevice3 syslog live --udid $UDID \
  -ei 'airpad|nsurlsessiond|dasd|BGTask|ContinuedProcessing|BackgroundTask|usernoted|UserNotifications|FoundationModels|generativeexperiences|modelmanager|TGOnDevice|runningboardd|NetworkExtension|tailscale|com\.apple\.network' \
  > $P/syslog-raw.txt 2>$P/syslog-err.txt &
SL=$!
echo "$(date +%T) start $TAG $*" | tee $P/timeline.txt
$R/run.sh device testWalkAway "$@" 2>&1 | tee $P/runner.txt
echo "$(date +%T) end" >> $P/timeline.txt
kill $SL 2>/dev/null; sleep 1; kill -9 $SL 2>/dev/null
# Filter: only lines about AirPad or its background work (other apps' lines dropped).
grep -iE 'airpad|com\.doctorpresident|walkaway' $P/syslog-raw.txt > $P/syslog-airpad.txt 2>/dev/null
wc -l $P/syslog-raw.txt $P/syslog-airpad.txt | tail -3
