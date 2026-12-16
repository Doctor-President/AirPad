#!/usr/bin/env python3
"""lab_parity.py <lab looks/blobs dir> — Lab / App parity for the Today blobs (blob pilot, 2026-12-16).

Serves the Lab folder on 127.0.0.1, opens parity.html?post=1 in a HEADLESS Chrome with its own throwaway profile (never the
person's browser or profile; started through `open -n`, stopped by its own pid), receives the raw RGBA WebGPU wrote for every
app still, and compares it with the app's PNG byte for byte (no colour management on either side: both are the values the
shader wrote, Display P3-encoded). Writes parity-results.json next to parity.html and prints a summary.
Exit 0 when every still is within the threshold (mean |Δ| ≤ 0.5/255 and max ≤ 8/255), else 1.
"""
import sys, os, json, time, threading, subprocess, tempfile, signal
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from functools import partial
import numpy as np
from PIL import Image

MEAN_MAX, PIX_MAX = 0.5, 8
root = os.path.abspath(sys.argv[1])
raws, done = {}, {}


class H(SimpleHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_POST(self):
        n = int(self.headers.get('Content-Length', 0)); body = self.rfile.read(n)
        if self.path.startswith('/raw/'): raws[self.path[5:]] = body
        elif self.path == '/done': done['msg'] = body.decode('utf-8', 'replace')
        self.send_response(204); self.end_headers()


srv = ThreadingHTTPServer(('127.0.0.1', 0), partial(H, directory=root))
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
profile = tempfile.mkdtemp(prefix='blobs-lab-chrome-')
url = f'http://127.0.0.1:{port}/parity.html?post=1'
subprocess.run(['/usr/bin/open', '-n', '-a', 'Google Chrome', '--args', '--headless=new', f'--user-data-dir={profile}',
                '--enable-unsafe-webgpu', '--no-first-run', '--no-default-browser-check', '--disable-extensions', url], check=True)
t0 = time.time()
while 'msg' not in done and time.time() - t0 < 180: time.sleep(0.5)
# stop OUR instance only: the processes whose command line carries this run's profile directory
pids = subprocess.run(['/usr/bin/pgrep', '-f', profile], capture_output=True, text=True).stdout.split()
for p in pids:
    try: os.kill(int(p), signal.SIGTERM)
    except Exception: pass
srv.shutdown()
msg = done.get('msg', 'timeout (no /done in 180 s)')
print('chrome:', msg[:160])
meta = json.load(open(os.path.join(root, 'app-stills', 'values.json')))
res, worst, fails = {}, 0.0, 0
for s in meta['stills']:
    f = s['file']; w, h = int(s['values']['resX']), int(s['values']['resY'])
    raw = raws.get(f.replace('.png', '.raw'))
    if raw is None or len(raw) != w * h * 4:
        res[f] = {'mean': 999.0, 'max': 255, 'note': 'no WebGPU picture'}; fails += 1; continue
    lab = np.frombuffer(raw, np.uint8).reshape(h, w, 4)[..., :3].astype(int)
    app = np.asarray(Image.open(os.path.join(root, 'app-stills', f)).convert('RGB')).astype(int)
    d = np.abs(lab - app)
    m, mx = float(d.mean()), int(d.max())
    res[f] = {'mean': round(m, 3), 'max': mx, 'over2': round(float((d.max(2) > 2).mean() * 100), 3)}
    worst = max(worst, m)
    if m > MEAN_MAX or mx > PIX_MAX: fails += 1
summary = f'{len(res) - fails}/{len(res)} within (mean ≤ {MEAN_MAX}, max ≤ {PIX_MAX}); worst mean {worst:.3f}/255'
json.dump({'summary': summary, 'browser': msg, 'thresholds': {'mean': MEAN_MAX, 'max': PIX_MAX}, 'stills': res},
          open(os.path.join(root, 'parity-results.json'), 'w'), indent=1, sort_keys=True)
print(summary)
for f, r in sorted(res.items(), key=lambda kv: -kv[1]['mean'])[:6]: print(f'  {f}: mean {r["mean"]} max {r["max"]}')
sys.exit(0 if fails == 0 else 1)
