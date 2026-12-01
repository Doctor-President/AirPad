#!/bin/zsh
# guard.sh <posted 0|1> — after a run: wait 45 s posting nothing, then idle / STOP / front app / disk. Exit 7 = stop.
POSTED=${1:-1}
[[ -f ~/Developer/Ops/meta/relay/STOP ]] && { echo "GUARD STOP file $(date +%H:%M)"; exit 7 }
(( POSTED )) && sleep 45
idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1e9); exit}')
front=$(lsappinfo info -only bundleID "$(lsappinfo front)" | sed -n 's/.*bundleID="\(.*\)".*/\1/p' | head -1)
echo "GUARD $(date +%H:%M:%S) idle $idle front $front disk $(df -g / | awk 'NR==2{print $4}')G"
[[ $front == com.doctorpresident.airpad ]] && { echo "GUARD T's AirPad front"; exit 7 }
(( idle < 40 )) && { echo "GUARD T came back at $(date +%H:%M)"; exit 7 }
(( $(df -g / | awk 'NR==2{print $4}') < 15 )) && { echo "GUARD disk"; exit 7 }
exit 0
