C=~/Library/Containers/com.doctorpresident.airpad.macA/Data
/usr/bin/open $W/build/s3c-dragout; sleep 2; $K/rfinder place s3c-dragout 1110 60 610 700 > $OUT/finder-place.txt 2>&1
for i in $(seq 1 40); do ID=$(grep -oE 'open document [0-9A-F-]{36}' $OUT/app.log | head -1 | awk '{print $3}'); [[ -n $ID ]] && break; sleep 1; done
echo $ID > $OUT/docid.txt; (cd $C/Documents/AirPad/nodes/$ID 2>/dev/null && find . -type f | sort | xargs shasum) > $OUT/hash-before.txt
