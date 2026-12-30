# check_order.py <inbox record dir or entry dir with node.json-like item list> <fixtures dir> — which fixture each staged image is.
import json, os, sys, hashlib
from PIL import Image
import numpy as np
rec, fx = sys.argv[1], sys.argv[2]
files = sys.argv[3:] if len(sys.argv) > 3 else [os.path.join(rec, i['file']) for i in json.load(open(os.path.join(rec, 'node.json')))['items']]
def small(p):
    im = Image.open(p); im.draft('RGB', (252, 189)); return np.asarray(im.convert('RGB').resize((64, 48)), dtype=np.float32)
fixt = {}
for k in range(1, 51):
    p = next(os.path.join(fx, f) for f in os.listdir(fx) if f.startswith('FX3-%02d.' % k))
    fixt[k] = (small(p), hashlib.sha1(open(p, 'rb').read()).hexdigest())
got, same = [], 0
for f in files:
    s = small(f); h = hashlib.sha1(open(f, 'rb').read()).hexdigest()
    best = min(fixt, key=lambda k: float(np.abs(fixt[k][0] - s).mean()))
    got.append(best); same += (h == fixt[best][1])
print('staged order (fixture index):', got)
print('in order 1..N:', got == list(range(1, len(got) + 1)), '| byte-identical to the fixture:', same, 'of', len(got))
