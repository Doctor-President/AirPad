# Synthetic 12-MP photos for the fx3 50-photo share test: a gradient, a big index, grain. No real content.
import sys, numpy as np
from PIL import Image, ImageDraw, ImageFont
out = sys.argv[1]
W, H = 4032, 3024
rng = np.random.default_rng(7)
yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
for i in range(1, 51):
    r = (xx / W * 200 + i * 5) % 256
    g = (yy / H * 180 + i * 11) % 256
    b = ((xx + yy) / (W + H) * 220 + i * 3) % 256
    img = np.stack([r, g, b], -1) + rng.normal(0, 9, (H, W, 3))
    im = Image.fromarray(np.clip(img, 0, 255).astype(np.uint8))
    d = ImageDraw.Draw(im)
    try: f = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 900)
    except Exception: f = ImageFont.load_default()
    d.text((W // 2, H // 2), f"{i:02d}", fill=(255, 255, 255), anchor="mm", font=f, stroke_width=20, stroke_fill=(0, 0, 0))
    exif = Image.Exif()
    stamp = f"2026:12:01 10:{i:02d}:00"
    exif[0x0132] = stamp
    exif.get_ifd(0x8769)[0x9003] = stamp   # DateTimeOriginal
    exif.get_ifd(0x8769)[0x9004] = stamp
    im.save(f"{out}/FX3-{i:02d}.jpg", "JPEG", quality=92, exif=exif.tobytes())
    print(i, flush=True)
