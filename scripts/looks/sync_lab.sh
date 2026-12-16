#!/bin/zsh
# sync_lab.sh — copy the look's source of truth (blobs.wgsl, blobs.json) to the Lab's folder in Ops (byte-identical).
set -eu
ROOT=${0:A:h:h:h}; LAB=${OPS:-$HOME/Developer/Ops}/design-refs/lab/looks/blobs
mkdir -p $LAB; cp $ROOT/AirPad/Looks/blobs/blobs.wgsl $ROOT/AirPad/Looks/blobs/blobs.json $LAB/
echo "sync_lab: blobs.wgsl + blobs.json → $LAB"
