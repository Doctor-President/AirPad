#!/bin/zsh
# Fix-up 3 (builder "server") — Fx3ServerUI, one test per call, on CC's own servers only (never 11434, never T's machines).
#   fx3_server_ui.sh <sim-udid> <derived-data> <test> <out-dir>
#   test: stand (1.5 on the LM Studio stand-in) · answer (1.5, off during an answer) · ollama (1.5 on CC's Ollama 11500) ·
#         s6 (a choice survives a relaunch) · s5 (an explicit search on a model set to write its own)
# Needs a `build-for-testing` in <derived-data>. Stills are exported from the result bundle into <out-dir>.
set -u
SIM=$1; DD=${2:A}; T=$3; OUT=${4:A}; mkdir -p $OUT
HERE=${0:A:h}; ROOT=${HERE:h:h:h}
OLL=http://127.0.0.1:11500
[[ $OLL == *:11434* ]] && exit 2
port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()' }
envs=(); pids=()
trap 'for p in $pids; do kill $p 2>/dev/null; done' EXIT
case $T in
  stand|answer)
    P=$(port); D=$OUT/standin-$T; mkdir -p $D; rm -f $D/requests.jsonl
    # alpha loaded (AirPad's earlier pick), beta loaded by the user "in LM Studio" (a load straight to the server), gamma not.
    # answer: 4 words/s, 160 words, 3 s before the first: the answer runs ~40 s.
    if [[ $T == answer ]]; then rate=4; words=160; ttft=3; else rate=40; words=40; ttft=0; fi
    STANDIN_MODELS=fx3/alpha-4b,fx3/beta-9b,fx3/gamma-27b python3 $HERE/lmstudio_standin.py $P $D $rate $words $ttft & pids+=($!)
    sleep 1
    curl -s -X POST http://127.0.0.1:$P/api/v1/models/load -d '{"model":"fx3/beta-9b"}' > /dev/null
    envs+=(TEST_RUNNER_FX3_STANDIN=http://127.0.0.1:$P)
    test=$([[ $T == stand ]] && echo testEjectLMStudio || echo testEjectOffDuringAnswer) ;;
  ollama)
    # The model this test ejects is one the script loads itself (the 4B); nothing else on the server is touched.
    curl -s $OLL/api/generate -d '{"model":"qwen3.5:4b","prompt":"","keep_alive":"10m"}' > /dev/null
    curl -s $OLL/api/ps | python3 -c 'import json,sys;print("before: /api/ps", [m["name"] for m in json.load(sys.stdin)["models"]])' | tee $OUT/ollama-ps.txt
    envs+=(TEST_RUNNER_FX3_OLLAMA=$OLL TEST_RUNNER_FX3_OLLAMA_EJECT=qwen3.5:4b); test=testEjectOllama ;;
  s6) envs+=(TEST_RUNNER_FX3_OLLAMA=$OLL); test=testS6ChoiceSurvivesRelaunch ;;
  s5)
    P=$(port)
    python3 $ROOT/scripts/librarian/partj/fixed_search_stub.py --port $P --log $OUT/stub-s5.jsonl --echo-other > $OUT/stub-s5.out 2>&1 & pids+=($!)
    sleep 1
    envs+=(TEST_RUNNER_FX3_OLLAMA=$OLL TEST_RUNNER_FX3_SEARCH=http://127.0.0.1:$P TEST_RUNNER_FX3_SMALL=qwen3.5:4b); test=testS5ExplicitSearchOnModelWrites ;;
  *) echo "test: stand | answer | ollama | s6 | s5"; exit 2 ;;
esac
RB=$OUT/$T.xcresult; rm -rf $RB
env $envs DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project $ROOT/AirPad.xcodeproj -scheme AirPad -configuration Debug -destination "platform=iOS Simulator,id=$SIM" \
  -derivedDataPath $DD -resultBundlePath $RB test-without-building -only-testing:AirPadUITests/Fx3ServerUI/$test 2>&1 \
  | grep -E "Test Case|error:|\[Fx3UI\]|XCTAssert|Executed" | tail -30
if [[ $T == ollama ]]; then
  curl -s $OLL/api/ps | python3 -c 'import json,sys;print("after: /api/ps", [m["name"] for m in json.load(sys.stdin)["models"]])' | tee -a $OUT/ollama-ps.txt
fi
[[ $T == stand || $T == answer ]] && grep -E '"event": "(load|unload)"' $OUT/standin-$T/requests.jsonl
xcrun xcresulttool export attachments --path $RB --output-path $OUT/att-$T > /dev/null 2>&1 && ls $OUT/att-$T | head -20
