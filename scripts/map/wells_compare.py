#!/usr/bin/env python3
"""2d · stage 3 · 3.1 — `-MapWellsSelfTest` row (2): New = Today, the wells' field byte for byte at rest.
  wells_compare.py <today MapWellsSelfTest.txt> <new MapWellsSelfTest.txt>
For each appearance at the zoom framing: the field the shared builder gives AFRESH on New's model at rest must equal the field
it gives afresh on Today's model at rest (Today itself holds a field built before its frame's grow / push-apart: its
one-frame lag, logged as INFO by the self-test). Since 3.1b New HOLDS a GPU-drawn field; its parity with the CPU builder
(<= 1 LSB) is the self-test's row (1b). NEW_HELD=1 compares New's held field instead (3.1, CPU-built). Exit 0 = PASS.
"""
import os, re, sys

def fields(path):
    out = {}
    for line in open(path, encoding="utf-8", errors="replace"):
        m = re.search(r"INFO (overview|zoom) (dark|light) .* field held (\S+) afresh (\S+)", line)
        if m: out[(m.group(1), m.group(2))] = (m.group(3), m.group(4))
    return out

today, new = fields(sys.argv[1]), fields(sys.argv[2])
ok = True
for g in ("dark", "light"):
    t, n = today.get(("zoom", g)), new.get(("zoom", g))
    if not t or not n:
        print(f"FAIL (2) {g} zoom: New held = Today afresh — missing rows"); ok = False; continue
    k = 0 if os.environ.get("NEW_HELD") == "1" else 1
    same = n[k] == t[1] and n[k] != "-"
    ok &= same
    what = "held" if k == 0 else "afresh"
    print(f"{'PASS' if same else 'FAIL'} (2) {g} zoom: New {what} = Today afresh — New {n[k]} · Today afresh {t[1]} · Today held {t[0]}")
print("== PASS ==" if ok else "== FAIL ==")
sys.exit(0 if ok else 1)
