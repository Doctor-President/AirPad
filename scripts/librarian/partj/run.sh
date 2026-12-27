#!/bin/zsh
# Chat remembers · Part J — T's two questions on CC's own server (Ollama 11500), the fixed-results stand-in search.
#   zsh scripts/librarian/partj/run.sh <model> <out-dir> <first-search: on|off> [cases.json] [-- extra launch args]
# Env: BENCH_SIM, BENCH_APP (as bench.sh). Never a real provider or key; never port 11434.
set -u
H=${0:A:h:h:h:h}; cd $H
model=$1; out=${2:A}; pf=$3; shift 3
cases=${0:A:h}/cases-partj.json
[[ $# -gt 0 && $1 != -- ]] && { cases=${1:A}; shift }
[[ ${1:-} == -- ]] && shift
mkdir -p $out; rm -f $out/stub.jsonl
PORT=18480
python3 ${0:A:h}/fixed_search_stub.py --port $PORT --log $out/stub.jsonl ${=STUB_ARGS:-} > $out/stub.out 2>&1 & stub=$!
sleep 1
B=com.doctorpresident.airpad
DATA=$(xcrun simctl get_app_container $BENCH_SIM $B data 2>/dev/null); [[ -n $DATA ]] && rm -f $DATA/tmp/webtrace.jsonl
extra=(-WebTrace YES -webSearchEnabled YES -webSearchProvider brave -BraveTestKey stub-key -WebSearchBaseURL http://127.0.0.1:$PORT)
[[ $pf == off ]] && extra+=(-GeneralPrefetch off)
BENCH_TIMEOUT=${BENCH_TIMEOUT:-5400} zsh scripts/librarian/bench.sh server $model $cases $out -- $extra "$@"
DATA=$(xcrun simctl get_app_container $BENCH_SIM $B data 2>/dev/null)
cp $DATA/tmp/webtrace.jsonl $out/webtrace.jsonl 2>/dev/null || echo "no web trace"
kill $stub 2>/dev/null
python3 ${0:A:h}/grade.py $out > $out/graded.md; cat $out/graded.md | head -40
