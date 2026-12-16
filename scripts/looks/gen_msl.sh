#!/bin/zsh
# gen_msl.sh [--check] — the Today blobs look: AirPad/Looks/blobs/blobs.wgsl → AirPad/Looks/blobs/BlobsLook.generated.metal
# (blob pilot, 2026-12-16). naga is PINNED: the committed .metal is what naga 31.0.1 makes from the committed .wgsl; any
# other naga version refuses to write (install: `brew install naga-cli`, the 31.0.1 bottle).
#   --check : regenerate into a temp file and fail if the committed .metal differs (the Xcode build phase runs this when
#             naga 31.0.1 is installed; without naga the build uses the committed file and says so).
# Two fixed post-steps, both deterministic:
#   1. naga's CLI has no MSL binding map, so the uniform buffer comes out as `[[user(fake0)]]`: it becomes [[buffer(0)]].
#   2. naga's helpers have external linkage; every .metal file links into one metallib, so they become `static`
#      (the entry points blobs_vs / blobs_fs stay external).
set -euo pipefail
PIN=31.0.1
ROOT=${0:A:h:h:h}; SRC=$ROOT/AirPad/Looks/blobs/blobs.wgsl; OUT=$ROOT/AirPad/Looks/blobs/BlobsLook.generated.metal
command -v naga >/dev/null || { echo "gen_msl: naga not installed (brew install naga-cli, $PIN)" >&2; exit 3 }
V=$(naga --version | awk '{print $NF}')
[[ $V == $PIN ]] || { echo "gen_msl: naga $V installed, $PIN pinned: not regenerating" >&2; exit 4 }
TMP=$(mktemp -d); trap 'rm -rf $TMP' EXIT
naga --metal-version 2.4 $SRC $TMP/raw.metal
python3 - $TMP/raw.metal $TMP/out.metal $PIN $SRC <<'PY'
import re, sys, hashlib
src, dst, pin, wgsl_path = sys.argv[1:5]
s = open(src).read()
n_fake = s.count('[[user(fake0)]]')
assert n_fake == 1, f"expected one fake binding, found {n_fake}"
s = s.replace('[[user(fake0)]]', '[[buffer(0)]]')
# a top-level function: column 0, `<type> <name>(` at the end of the line, not an entry point
s, n = re.subn(r'^(?!vertex |fragment |kernel |struct |static |using |#)([A-Za-z_][\w:<>]*) ([A-Za-z_]\w*)\(\n', r'static \1 \2(\n', s, flags=re.M)
# naga's one-line helpers (`int naga_f2i32(float value) {`) too (fresh review #8)
s, n2 = re.subn(r'^(?!vertex |fragment |kernel |struct |static |using |#)([A-Za-z_][\w:<>]*) ([A-Za-z_]\w*)\((.*)\) \{$', r'static \1 \2(\3) {', s, flags=re.M)
n += n2
sha = hashlib.sha256(open(wgsl_path, 'rb').read()).hexdigest()
head = ("// GENERATED — do not edit. Source: AirPad/Looks/blobs/blobs.wgsl, by scripts/looks/gen_msl.sh (naga %s,\n"
        "// --metal-version 2.4; [[user(fake0)]] → [[buffer(0)]]; %d helpers made static).\n"
        "// wgsl-sha256: %s\n" % (pin, n, sha))
open(dst, 'w').write(head + s)
PY
if [[ ${1:-} == --check ]]; then
  cmp -s $TMP/out.metal $OUT && { echo "gen_msl: BlobsLook.generated.metal is current"; exit 0 }
  echo "gen_msl: BlobsLook.generated.metal is STALE: run scripts/looks/gen_msl.sh" >&2; exit 1
fi
cp $TMP/out.metal $OUT; echo "gen_msl: wrote ${OUT#$ROOT/}"
