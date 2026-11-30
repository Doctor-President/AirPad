#!/usr/bin/env python3
"""Sweep 2c · 3.3 — stage one entry for the merge two-way check in the App Group share inbox: two galleries (one photo
each), two document items (one .txt each), two link items, two notes, all real files, shaped like a Sample node (its
keys), new ids. The build under test imports it (so the entry is written by THAT build), then `-MergeTwoWay <id>` merges
each pair in the other build. Prints the id.   Usage: stage_merge_entry.py <library-root> <inbox-dir>"""
import json, os, sys, uuid, glob, datetime
lib, inbox = sys.argv[1], sys.argv[2]
node = json.load(open(sorted(glob.glob(os.path.join(lib, "nodes", "*", "node.json")))[0]))
U = lambda: str(uuid.uuid4()).upper()
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
nid = U(); d = os.path.join(inbox, nid); items_dir = os.path.join(d, "items"); os.makedirs(items_dir, exist_ok=True)
# A small real JPEG (JPEG_SRC; the picture does not matter here).
JPEG = open(os.environ["JPEG_SRC"], "rb").read()
items = []
for k in range(2):
    g = U(); open(os.path.join(items_dir, g + ".jpg"), "wb").write(JPEG)
    items.append({"id": U(), "type": "image_video", "created_at": now, "display_name": f"Gallery {k + 1}", "is_expanded": True,
                  "updated_at": now, "file": f"items/{g}.jpg",
                  "media_items": [{"id": g, "media_type": "image", "file": f"items/{g}.jpg", "aspect_ratio": 1.0, "captured_at": now}]})
for k in range(2):
    di = U(); open(os.path.join(items_dir, di + ".txt"), "w").write(f"MERGEPROBE document {k}")
    items.append({"id": di, "type": "document", "created_at": now, "is_expanded": True, "updated_at": now, "file": f"items/{di}.txt",
                  "document_items": [{"id": di, "file_path": f"items/{di}.txt", "file_name": f"Probe {k}.txt", "file_type": "txt",
                                      "captured_at": now}]})
for k in range(2):
    li = U(); url = f"https://example.invalid/merge-{k}"
    items.append({"id": li, "type": "link", "created_at": now, "is_expanded": True, "updated_at": now, "url": url,
                  "link_items": [{"id": li, "url": url, "captured_at": now}]})
for k in range(2):
    items.append({"id": U(), "type": "text", "created_at": now, "is_expanded": True, "updated_at": now,
                  "content": f"MERGEPROBE note {k}."})
node.update({"id": nid, "title": "Merge probe", "summary": "", "tags": [], "items": items, "created_at": now, "updated_at": now})
for k in ("cover_image_relative_path", "fold_index", "hero_crop"): node.pop(k, None)
json.dump(node, open(os.path.join(d, "node.json"), "w"))
print(nid)
