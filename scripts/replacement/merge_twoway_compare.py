#!/usr/bin/env python3
"""Sweep 2c · 3.3 — read merge_twoway.sh's three library copies for the probe entry. Counts and ids only.
Usage: merge_twoway_compare.py <out-dir> <entry id>"""
import json, os, sys, glob, hashlib
out, nid = sys.argv[1], sys.argv[2]
libs = [("1.0 wrote it", "lib-10-wrote"), ("this build merged", "lib-merged"), ("1.0 opened it ×2", "lib-10-after")]
def load(d):
    p = os.path.join(out, d, "nodes", nid, "node.json")
    raw = open(p, "rb").read() if os.path.exists(p) else b""
    return (json.loads(raw) if raw else None), raw
def files(d):
    return sorted(os.listdir(os.path.join(out, d, "nodes", nid, "items"))) if os.path.isdir(os.path.join(out, d, "nodes", nid, "items")) else []
print("| library | entries | probe items (gallery/doc/link/note) | photos · docs · links | note text | items/ files | node.json sha |")
print("|---|---|---|---|---|---|---|")
rows = {}
for label, d in libs:
    n, raw = load(d); count = len(glob.glob(os.path.join(out, d, "nodes", "*", "node.json")))
    if not n: print(f"| {label} | {count} | MISSING | | | | |"); continue
    its = n["items"]; k = lambda t: sum(1 for i in its if i["type"] == t)
    media = sum(len(i.get("media_items") or []) for i in its); docs = sum(len(i.get("document_items") or []) for i in its)
    links = sum(len(i.get("link_items") or []) for i in its)
    notes = [i.get("content", "") for i in its if i["type"] == "text"]
    note = "two notes" if len(notes) == 2 else ("joined: " + str(notes[0].count("MERGEPROBE note")) + " probe lines" if notes else "none")
    fs = files(d); rows[d] = (raw, fs, n)
    print(f"| {label} | {count} | {k('image_video')}/{k('document')}/{k('link')}/{k('text')} | {media} · {docs} · {links} | {note} | {len(fs)} | {hashlib.sha256(raw).hexdigest()[:12]} |")
if "lib-merged" in rows and "lib-10-after" in rows:
    print(f"\n- node.json byte-identical after 1.0 opened the merged entry twice: {'YES' if rows['lib-merged'][0] == rows['lib-10-after'][0] else 'NO'}")
    print(f"- items/ files the same in all three: {'YES' if len({tuple(v[1]) for v in rows.values()}) == 1 else 'NO'}")
    m = rows["lib-merged"][2]
    paths = [g["file"] for i in m["items"] for g in (i.get("media_items") or [])] + [d["file_path"] for i in m["items"] for d in (i.get("document_items") or [])]
    print(f"- every merged attachment path points at a file that exists: {all(os.path.basename(p) in rows['lib-10-after'][1] for p in paths)} ({len(paths)} paths)")
    def keys(o, out):   # field names, nested; `sync_revision`'s own inside is a stamp keyed by ids, not walked
        if isinstance(o, dict):
            for k, v in o.items():
                out.add(k)
                if k != "sync_revision": keys(v, out)
        elif isinstance(o, list):
            for v in o: keys(v, out)
        return out
    new = keys(rows["lib-merged"][2], set()) - keys(rows["lib-10-wrote"][2], set())
    print(f"- field names in the merged node.json that 1.0's own write of it didn't use: {sorted(new) or 'none'}")
