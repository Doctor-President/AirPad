#!/usr/bin/env python3
"""2d stage 0 — contact sheet of the 28 look cells for one framing of a stills run.
  contact_sheet.py <stills_dir> <framing: overview|zoom> <out.png> [--width 220] [--title "…"]
Rows: dark then light; columns: Flat, Glass, then Aura/Wash, Riso, Gradient, Outline × Subtle/Medium/Strong.
"""
import sys, os, json, argparse
from PIL import Image, ImageDraw

ap = argparse.ArgumentParser()
ap.add_argument("dir"); ap.add_argument("framing"); ap.add_argument("out")
ap.add_argument("--width", type=int, default=200); ap.add_argument("--title", default="")
a = ap.parse_args()
recs = [json.loads(l) for l in open(os.path.join(a.dir, "manifest.jsonl")) if l.strip()][1:]
recs = [r for r in recs if r["framing"] == a.framing]
rows = {}
for r in recs:
    rows.setdefault(r["dark"], []).append(r)
first = Image.open(os.path.join(a.dir, recs[0]["file"]))
W = a.width; H = int(first.height * W / first.width); lab = 16; head = 26 if a.title else 0
per_row = 7   # 14 cells per appearance → 2 rows of 7
nrows = sum((len(v) + per_row - 1) // per_row for v in rows.values())
sheet = Image.new("RGB", (per_row * (W + 4) + 4, head + nrows * (H + lab + 4) + 4), (128, 128, 128))
d = ImageDraw.Draw(sheet)
if a.title: d.text((6, 6), a.title, fill=(0, 0, 0))
y = head + 4
for dark in (True, False):
    cells = rows.get(dark, [])
    for i in range(0, len(cells), per_row):
        x = 4
        for r in cells[i:i + per_row]:
            im = Image.open(os.path.join(a.dir, r["file"])).convert("RGB").resize((W, H), Image.LANCZOS)
            sheet.paste(im, (x, y + lab))
            d.text((x + 2, y + 2), r["cell"], fill=(0, 0, 0))
            x += W + 4
        y += H + lab + 4
sheet.save(a.out, optimize=True)
print(a.out, sheet.size, os.path.getsize(a.out) // 1024, "KB")
