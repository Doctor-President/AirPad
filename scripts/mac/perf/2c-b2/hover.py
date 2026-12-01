# hover.py <run dir> — mean |diff| (0–255) per card region between stills: live = pairs differ, still = ~0
import sys
from PIL import Image, ImageChops, ImageStat
d = sys.argv[1] + "/shots/"
cards = {"A(#1)": (455, 149, 202, 282), "B(#2)": (666, 149, 202, 282)}
def region(n, r):
    im = Image.open(d + n + ".png").convert("RGB"); x, y, w, h = r; y -= 40
    return im.crop((x * 2, y * 2, (x + w) * 2, (y + h) * 2))
def diff(a, b, r):
    return sum(ImageStat.Stat(ImageChops.difference(region(a, r), region(b, r))).mean) / 3
for a, b, what in [("rest", "h1-early", "rest → first frame of A live (jump?)"), ("h1-a", "h1-b", "A hovered: a vs b"),
                   ("h2-a", "h2-b", "B hovered: a vs b"), ("left-a", "left-b", "pointer on empty space: a vs b"),
                   ("rest", "left-b", "rest vs after leaving"), ("l5-a", "l5-b", "after a scroll over A: a vs b")]:
    try: print(f"{what:42s} " + "  ".join(f"{k} {diff(a, b, r):6.2f}" for k, r in cards.items()))
    except Exception as e: print(what, "n/a", e)
