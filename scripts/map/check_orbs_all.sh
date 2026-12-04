#!/bin/zsh
# 2d · amend k · k.2 — the structural proof that "All Good Flow" is Debug only: the `case all` declaration and every non-comment use of `GoodFlowMapOrbs.all`
# (`.all` on a line that names GoodFlowMapOrbs, `mode == .all`, `orbs = .all`, `orbs: .all`, `case .all` in MapOrbStills.swift,
# `[.all, …]`) and every "All Good Flow" string literal in the app's Swift sits inside `#if DEBUG` (a file that starts with
# `#if DEBUG`, or an open `#if DEBUG` block). Prints each use with its verdict; exit 1 if any is outside.
#   scripts/map/check_orbs_all.sh [root]      (root: another tree to scan, e.g. the positive control's mutated copy)
R=${1:-${0:A:h:h:h}}; cd $R
python3 - <<'PY'
import re, sys, glob
files = sorted(glob.glob("AirPad/**/*.swift", recursive=True))
pat = re.compile(r'(^\s*case (flat, reveal, )?all\s*$|mode\s*==\s*\.all\b|orbs\s*[:=]\s*\.all\b|\[\s*\.all\s*,|\bGoodFlowMapOrbs\.all\b|"All Good Flow"|case \.all:\s*return "all")')
bad = n = 0
for f in files:
    lines = open(f, encoding="utf-8").read().split("\n")
    stack = []   # each open #if: True if it is a DEBUG-only branch
    for i, l in enumerate(lines, 1):
        t = l.strip()
        if t.startswith("#if"):
            stack.append(t == "#if DEBUG" or t.startswith("#if DEBUG &&")); continue
        if t.startswith("#elseif") or t.startswith("#else"):
            if stack: stack[-1] = False
            continue
        if t.startswith("#endif"):
            if stack: stack.pop()
            continue
        code = l.split("//")[0] if '"' not in l.split("//")[0] or l.count('"') % 2 == 0 else l
        code = re.sub(r'^\s*///?.*', '', code)
        if not pat.search(code): continue
        if not f.endswith("MapOrbStills.swift") and re.search(r"^\s*case (flat, reveal, )?all", code): continue
        if not f.endswith("MapOrbStills.swift") and "orbs" not in code and "All Good Flow" not in code and "GoodFlowMapOrbs" not in code and "mode" not in code: continue
        n += 1
        ok = any(stack)
        if not ok: bad += 1
        print(f"{'ok ' if ok else 'OUT'} {f}:{i}: {t[:110]}")
print(f"{n} uses · {bad} outside #if DEBUG")
sys.exit(1 if bad else 0)
PY
