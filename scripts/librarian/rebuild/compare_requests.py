#!/usr/bin/env python3
"""compare_requests.py <base graded.json> <new graded.json> [<base2 graded.json>]
Per turn: did the REQUEST change (routing decision, entries sent, prompt tokens)? Same-request pass/fail flips are the
model's sampling (noise); only changed requests count for or against a step. With a second baseline run, also prints the
baseline's own same-request flip count (the noise floor)."""
import json, sys
def rows(p):
    g = json.load(open(p)); r = g.get('turns') or g.get('rows') or g
    return {x['id']: x for x in r}
def key(x): return (x.get('decision'), x.get('sent'))   # prompt size also moves with earlier answers' wording (sampling)
B, N = rows(sys.argv[1]), rows(sys.argv[2])
changed, noise_flip, same = [], 0, 0
for k, n in N.items():
    b = B.get(k)
    if b is None: continue
    if key(b) != key(n): changed.append((k, b, n))
    else:
        same += 1
        if b.get('pass') != n.get('pass'): noise_flip += 1
print(f"same request: {same} of {len(N)} · of those, pass/fail flipped (sampling): {noise_flip}")
print(f"changed request: {len(changed)} · now passing {sum(1 for _,_,n in changed if n.get('pass'))}, before passing {sum(1 for _,b,_ in changed if b.get('pass'))}")
for k, b, n in changed:
    print(f"  {k:6} {b.get('decision')}/{b.get('promptTokens')} {'PASS' if b.get('pass') else 'fail'}  ->  {n.get('decision')}/{n.get('promptTokens')} {'PASS' if n.get('pass') else 'fail'}  {n.get('fails') or ''}")
if len(sys.argv) > 3:
    B2 = rows(sys.argv[3]); fl = sum(1 for k in B if k in B2 and key(B[k]) == key(B2[k]) and B[k].get('pass') != B2[k].get('pass'))
    print(f"baseline vs its own rerun: {fl} same-request flips of {len(B)}")
