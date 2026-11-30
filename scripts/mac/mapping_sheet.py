#!/usr/bin/env python3
"""Sweep 2c · 5.2 amend e — measure the Good Flow mapping stills and lay out the contact sheets.

    python3 -I scripts/mac/mapping_sheet.py <gf-mapping dir (Caches/gf-mapping of the isolated copy)> <out dir>

Reads manifest.json + <theme>/<role>__<surface>__<mapping>.png (written by `-GoodFlowMappingStills`) and writes
<out>/sheet-light.png, sheet-dark.png and shares.json. Per tile:
  coloured  = the share of the measured area whose OKLab chroma is >= CHROMA (the rest is bare paper / page);
  orb hue   = of the coloured pixels, the share within 20 deg (OKLab hue) of the region's colour as the orb shows it
              (its RegionPalette colour; an entry with no region has none: its picture's fixed amber, vivid(hue));
  own hue   = the same, around the hue the region's pool actually RENDERS at: the shader's pigment exponent
              (pow(em, ~1.9-2.5)) and grade move warm hues ~30-40 deg redder, so an amber region's pool comes out orange
              and "orb hue" reads 0 there. Worked out by `rendered_hue` (a CPU port of the pool's colour at full cover);
  counter   = the share around the rendered hue of today's counter-colour pool (signal hue + 204 deg).
Measured areas: band = the whole band; card = its image zone (top 52 %); orb = the 120 pt disc (mapping C: with a
3 pt ring in the region colour, drawn here). The flat orb (today's Map) is the region colour, so 100 % by construction.
"""
import json, math, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFont

CHROMA = 0.04
WINDOW = 20.0
MAPPINGS = ["today", "A", "B", "C"]
NAMES = {"today": "Today", "A": "A · one leading colour", "B": "B · one family (40°)", "C": "C · region frame"}


def srgb_to_lin(c):
    c = np.asarray(c, dtype=np.float64)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def lin_to_oklab(rgb):
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l, m, s = np.cbrt(l), np.cbrt(m), np.cbrt(s)
    L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
    a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
    bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    return np.stack([L, a, bb], axis=-1)


def oklab_to_lin(c):  # the shader's oklab2lin
    L, a, b = c
    l_ = L + 0.3963377774 * a + 0.2158037573 * b
    m_ = L - 0.1055613458 * a - 0.0638541728 * b
    s_ = L - 0.0894841775 * a - 1.2914855480 * b
    l, m, s = l_ ** 3, m_ ** 3, s_ ** 3
    return np.array([4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                     -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                     -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s])


def vivid(hdeg):  # GoodFlow.metal vivid(): the colour a pool paints for a hue
    h = math.radians(hdeg)
    c = oklab_to_lin((0.66, 0.11 * math.cos(h), 0.11 * math.sin(h)))
    c = c - min(c) * 0.93
    c = c / max(max(c), 1e-4)
    return c * (0.45 / max(float(np.dot(c, [0.2126, 0.7152, 0.0722])), 0.03)) ** 0.22


POWER, SAT, CONTRAST = 0.76, 0.87, 0.34   # GoodFlowLook dials


def rendered_hue(hdeg, patina, theme):
    """The OKLab hue of a pool painting vivid(hdeg) at full cover, through the shader's pigment, ground and grade."""
    em = np.minimum(vivid(hdeg), 1.0)
    em = em + 0.7 * (em / max(em.max(), 1e-3) - em)
    pig = em ** ((0.45 + (2.4 - 0.45) * POWER) * (1 + 0.3 * patina))
    if theme == "light":
        paper = np.array([0.90, 0.90, 0.885])
        col = paper + (pig - paper) * (0.55 + 0.45 * POWER)
    else:
        c = np.maximum(pig * (0.6 + 2.0 * POWER), 0); m = max(c.max(), 1e-5)
        col = c * ((1 - math.exp(-m)) / m) * 0.6 + (1 - np.exp(-c)) * 0.4
    g = np.clip(col, 0, 1) ** (1 / 2.2)
    l = float(np.dot(g, [0.2126, 0.7152, 0.0722]))
    g = np.clip(l + (g - l) * SAT, 0, 1)
    g = g + (g * g * (3 - 2 * g) - g) * CONTRAST
    return hue_of_lin(g ** 2.2)


def hue_of_lin(lin):
    lab = lin_to_oklab(np.clip(np.asarray(lin, dtype=np.float64), 0, None)[None, :])[0]
    return math.degrees(math.atan2(lab[2], lab[1])) % 360


def hue_of_hex(h):
    rgb = [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    return hue_of_lin(srgb_to_lin(rgb))


def measure(img, mask, region_hue, own_hue, counter_hue):
    a = np.asarray(img.convert("RGB"), dtype=np.float64) / 255
    lab = lin_to_oklab(srgb_to_lin(a))
    C = np.hypot(lab[..., 1], lab[..., 2])
    H = np.degrees(np.arctan2(lab[..., 2], lab[..., 1])) % 360
    area = mask.sum()
    col = (C >= CHROMA) & mask
    n = col.sum()
    def near(h):
        d = np.abs((H - h + 180) % 360 - 180)
        return ((d <= WINDOW) & col).sum() / n if n else 0.0
    return {"coloured": float(n / area), "region": float(near(region_hue)), "own": float(near(own_hue)),
            "counter": float(near(counter_hue))}


def disc_mask(w, h):
    yy, xx = np.mgrid[0:h, 0:w]
    r = min(w, h) / 2
    return (xx - (w - 1) / 2) ** 2 + (yy - (h - 1) / 2) ** 2 <= r * r


def main():
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    man = json.loads((src / "manifest.json").read_text())
    entries = man["entries"]
    shares = {}
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 15)
        small = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 13)
        big = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 20)
    except OSError:
        font = small = big = ImageFont.load_default()
    BAND, CARD, ORB = (360, 103), (78, 104), 92
    GROUP = BAND[0] + CARD[0] + ORB + 4 * 8
    LABEL, FLAT = 230, ORB + 16
    ROW = BAND[1] + 72
    W, Hh = LABEL + FLAT + len(MAPPINGS) * (GROUP + 16), 96 + len(entries) * ROW + 40
    for theme in ["light", "dark"]:
        bg = (246, 246, 242) if theme == "light" else (24, 24, 24)
        ink = (30, 30, 30) if theme == "light" else (225, 225, 225)
        dim = (110, 110, 110) if theme == "light" else (150, 150, 150)
        sheet = Image.new("RGB", (W, Hh), bg)
        d = ImageDraw.Draw(sheet)
        d.text((16, 14), f"Good Flow mapping stills · {theme} · Sample Library · measured", fill=ink, font=big)
        d.text((16, 44), f"under each group (band · card · orb), % of the coloured pixels within ±{WINDOW:.0f}° OKLab of: the orb's hue · the hue the region's pool renders at;"
               f" then the coloured share of the area (chroma ≥ {CHROMA})", fill=dim, font=small)
        x0 = LABEL + FLAT
        d.text((LABEL, 70), "flat orb", fill=ink, font=font)
        for k, m in enumerate(MAPPINGS):
            d.text((x0 + k * (GROUP + 16), 70), NAMES[m] + "  (band · card · orb)", fill=ink, font=font)
        for r, e in enumerate(entries):
            y = 96 + r * ROW
            reg_hex = e.get(f"region{theme.capitalize()}")
            region_hue = hue_of_hex(reg_hex) if reg_hex else hue_of_lin(vivid(e["hue"]))
            own_hue = rendered_hue(e["hue"], e["patina"], theme)
            counter_hue = rendered_hue(e["hue"] + man["spreadToday"], e["patina"], theme)
            e.setdefault("hues", {})[theme] = {"orb": round(region_hue, 1), "own": round(own_hue, 1), "counter": round(counter_hue, 1)}
            slot = e["slot"] if e["slot"] is not None else "none"
            d.text((16, y + 4), e["role"], fill=ink, font=font)
            d.text((16, y + 24), f"{e['title'][:26]}", fill=dim, font=small)
            d.text((16, y + 42), f"slot {slot} · {e['pieces']} piece(s)", fill=dim, font=small)
            d.text((16, y + 60), f"orb hue {region_hue:.0f}° · renders {own_hue:.0f}°", fill=dim, font=small)
            # today's Map orb: the region colour (no region: a neutral stand-in)
            fx = LABEL
            fill = tuple(int(reg_hex[i:i + 2], 16) for i in (1, 3, 5)) if reg_hex else (138, 138, 138)
            d.ellipse([fx, y, fx + ORB, y + ORB], fill=fill)
            if not reg_hex:
                d.text((fx, y + ORB + 4), "no region", fill=dim, font=small)
            for k, m in enumerate(MAPPINGS):
                gx = x0 + k * (GROUP + 16)
                for surface in ["band", "card", "orb"]:
                    img = Image.open(src / theme / f"{e['role']}__{surface}__{m}.png").convert("RGB")
                    w, h = img.size
                    if surface == "band":
                        mask = np.ones((h, w), bool)
                    elif surface == "card":
                        mask = np.zeros((h, w), bool); mask[: int(round(h * 0.52)), :] = True
                    else:
                        mask = disc_mask(w, h)
                        if m == "C" and reg_hex:  # the region ring (3 pt = 6 px at 2x)
                            dr = ImageDraw.Draw(img)
                            dr.ellipse([0, 0, w - 1, h - 1], outline=fill, width=6)
                    s = measure(img, mask, region_hue, own_hue, counter_hue)
                    shares.setdefault(theme, {}).setdefault(e["role"], {}).setdefault(m, {})[surface] = s
                    if surface == "band":
                        tile, tx = img.resize(BAND, Image.LANCZOS), gx
                    elif surface == "card":
                        tile, tx = img.resize(CARD, Image.LANCZOS), gx + BAND[0] + 8
                    else:
                        t = img.resize((ORB, ORB), Image.LANCZOS)
                        cm = Image.fromarray((disc_mask(ORB, ORB) * 255).astype(np.uint8))
                        tile = Image.new("RGB", (ORB, ORB), bg); tile.paste(t, (0, 0), cm)
                        tx = gx + BAND[0] + CARD[0] + 16
                    sheet.paste(tile, (tx, y))
                g = shares[theme][e["role"]][m]
                fmt = lambda k: " · ".join(f"{g[sf][k] * 100:.0f}" for sf in ["band", "card", "orb"])
                ly = y + BAND[1] + 6
                d.text((gx, ly), f"orb hue {fmt('region')} %", fill=ink, font=small)
                d.text((gx, ly + 16), f"own hue {fmt('own')} %", fill=ink, font=small)
                d.text((gx, ly + 32), f"coloured {fmt('coloured')} %", fill=dim, font=small)
        sheet.save(out / f"sheet-{theme}.png", optimize=True)
    (out / "shares.json").write_text(json.dumps({"chroma": CHROMA, "window": WINDOW, "entries": entries, "shares": shares},
                                                 indent=1, ensure_ascii=False))
    # a compact text table on stdout (README source)
    for theme in ["light", "dark"]:
        print(f"## {theme}")
        print("| entry | " + " | ".join(f"{m} band · card · orb" for m in MAPPINGS) + " |")
        for e in entries:
            row = shares[theme][e["role"]]
            cells = [" · ".join(f"{row[m][s]['region'] * 100:.0f}/{row[m][s]['own'] * 100:.0f}" for s in ["band", "card", "orb"]) for m in MAPPINGS]
            print(f"| {e['role']} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
