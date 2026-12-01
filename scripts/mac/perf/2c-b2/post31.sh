C=~/Library/Containers/com.doctorpresident.airpad.macA/Data; ID=$(cat $OUT/docid.txt)
(cd $C/Documents/AirPad/nodes/$ID 2>/dev/null && find . -type f | sort | xargs shasum) > $OUT/hash-after.txt
cmp -s $OUT/hash-before.txt $OUT/hash-after.txt && echo "C1 hashes equal ($(wc -l < $OUT/hash-before.txt) files)" > $OUT/c1.txt || echo "C1 HASHES DIFFER" > $OUT/c1.txt
ls -la $W/build/s3c-savecopy > $OUT/savecopy-ls.txt; ls -la $W/build/s3c-dragout > $OUT/dragout-ls.txt
$W/build/runs/b2/fwin close s3c-dragout >> $OUT/c1.txt; $W/build/runs/b2/fwin close s3c-savecopy >> $OUT/c1.txt
