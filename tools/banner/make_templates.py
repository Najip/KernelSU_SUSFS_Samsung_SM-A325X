#!/usr/bin/env python3
"""One-time tool: turns the finished banners into templates for scripts/banners.py.

For every version on a banner (SUSFS title, Linux line, SUSFS chip) it:
  - finds the version text in the picture (Montserrat at the measured weight and size),
  - paints it out (OpenCV inpainting), together with the text after it on the
    same line, which is kept as a transparent sprite so it can move when the
    version gets longer or shorter,
  - writes the template PNG, the sprites and layout.json (positions, fonts,
    colours) into assets/banner/.

Run it again only after a banner is redrawn (new picture in assets/), with the
versions that picture shows:
  pip install pillow numpy opencv-python-headless
  python3 tools/banner/make_templates.py --susfs 2.4.0 --linux 4.14.357
"""
import argparse
import json
import os

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ASSETS = os.path.join(ROOT, "assets")
OUT = os.path.join(ASSETS, "banner")
FONTS = os.path.join(OUT, "fonts")

# Measured on the banners (font weight and size give the best match there).
# box = the whole text line (x0, y0, x1, y1); prefix = text before the version
# (stays as it is, used to find the version); version = the part that changes;
# tail = text after it on the line that has to move with it.
BANNERS = {
    "banner-xda.png": [
        dict(name="susfs_title", box=(70, 278, 379, 309), prefix="+ SUSFS ", version="{susfs}",
             font="Montserrat-ExtraBold.ttf", size=44),
        dict(name="linux", box=(69, 331, 708, 348), prefix="Linux ", version="{linux}", tail=True,
             font="Montserrat-SemiBold.ttf", size=23),
        dict(name="susfs_chip", box=(455, 403, 574, 425), prefix="SUSFS ", version="v{susfs}",
             font="Montserrat-Bold.ttf", size=18, max_right=578),
    ],
    "banner-telegram.png": [
        dict(name="susfs_title", box=(68, 334, 475, 375), prefix="+ SUSFS ", version="{susfs}", gradient=True,
             font="Montserrat-ExtraBold.ttf", size=58),
        dict(name="linux", box=(66, 410, 492, 428), prefix="Linux ", version="{linux}", tail=True,
             font="Montserrat-SemiBold.ttf", size=25),
        dict(name="susfs_chip", box=(101, 535, 250, 556), prefix="SUSFS ", version="v{susfs}",
             font="Montserrat-Bold.ttf", size=20, max_right=326),
    ],
}


def text_mask(font, text):
    """Rendered text as a float mask, and the draw origin inside it."""
    l, t, r, b = font.getbbox(text)
    im = Image.new("L", (r - l + 8, b - t + 8), 0)
    origin = (4 - l, 4 - t)
    ImageDraw.Draw(im).text(origin, text, font=font, fill=255)
    return np.asarray(im).astype(np.float32) / 255, origin


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--susfs", required=True, help="SUSFS version the pictures show, e.g. 2.4.0")
    ap.add_argument("--linux", required=True, help="Linux version the pictures show, e.g. 4.14.357")
    args = ap.parse_args()
    values = {"susfs": args.susfs, "linux": args.linux}
    os.makedirs(OUT, exist_ok=True)
    layout = {"banners": {}}
    for png, slots in BANNERS.items():
        img = np.asarray(Image.open(os.path.join(ASSETS, png)).convert("RGB")).astype(np.float32)
        lum = img @ np.array([0.299, 0.587, 0.114], np.float32)
        erase = np.zeros(lum.shape, np.uint8)
        found = []
        for s in slots:
            x0, y0, x1, y1 = s["box"]
            font = ImageFont.truetype(os.path.join(FONTS, s["font"]), s["size"])
            ver = s["version"].format(**values)
            crop = lum[y0 - 8:y1 + 9, x0 - 8:x1 + 9]
            bg, fg = np.percentile(crop, 30), np.percentile(crop, 99.5)
            m = np.clip((crop - bg) / (fg - bg), 0, 1).astype(np.float32)
            # Find prefix + version (a lone short version matches poorly), then
            # the version starts where the prefix ends.
            tm, (ox, oy) = text_mask(font, s["prefix"] + ver)
            res = cv2.matchTemplate(m, tm, cv2.TM_CCORR_NORMED)
            _, score, _, loc = cv2.minMaxLoc(res)
            origin = [x0 - 8 + loc[0] + ox + round(font.getlength(s["prefix"])), y0 - 8 + loc[1] + oy]
            end = origin[0] + font.getlength(ver)
            print(f"{png} {s['name']}: '{s['prefix']}{ver}' match {score:.4f}, version drawn at {origin}")
            if score < 0.9:
                raise SystemExit(f"{png} {s['name']}: '{s['prefix']}{ver}' not found (match {score:.3f}); wrong versions or font?")
            # Text pixels of the version, plus the tail after it.
            # The faint anti-aliased edge counts too (else it stays as a ghost);
            # grown by 2 px, but never left of the version, so the prefix stays.
            line = (m > 0.015).astype(np.uint8)
            vx0 = origin[0] - 1 - (x0 - 8)
            right = x1 + 9 - (x0 - 8) if s.get("tail") else int(end) + 3 - (x0 - 8)
            part = np.zeros_like(line)
            part[:, vx0:right] = line[:, vx0:right]
            part = cv2.dilate(part, np.ones((5, 5), np.uint8))
            part[:, :vx0 - 1] = 0
            erase[y0 - 8:y1 + 9, x0 - 8:x1 + 9] |= part
            # Text colour from the glyph cores (whole line, for a gradient fit).
            core = m > 0.9
            ys, xs = np.nonzero(core)
            cols = img[y0 - 8:y1 + 9, x0 - 8:x1 + 9][core]
            slot = dict(name=s["name"], text=s["version"], font=s["font"], size=s["size"], origin=origin)
            if s.get("gradient"):
                ax = xs + x0 - 8
                slot["gradient"] = {"x0": int(ax.min()), "x1": int(ax.max()),
                                    "c0": [], "c1": []}
                for c in range(3):
                    k, b = np.polyfit(ax, cols[:, c], 1)
                    slot["gradient"]["c0"].append(int(round(k * ax.min() + b)))
                    slot["gradient"]["c1"].append(int(round(k * ax.max() + b)))
            else:
                slot["color"] = [int(round(v)) for v in np.median(cols, axis=0)]
            if s.get("max_right"):
                slot["max_right"] = s["max_right"]
            found.append((s, slot, end))
        bgimg = cv2.inpaint(np.clip(img, 0, 255).astype(np.uint8), erase, 5, cv2.INPAINT_TELEA).astype(np.float32)
        name = png.replace("banner-", "").replace(".png", "")
        for s, slot, end in found:
            if not s.get("tail"):
                continue
            # Tail sprite: alpha from original = a*colour + (1-a)*background.
            x0, y0, x1, y1 = s["box"]
            tx0 = int(end) + 2
            c = np.array(slot["color"], np.float32)
            o = img[y0 - 6:y1 + 7, tx0:x1 + 6]
            b = bgimg[y0 - 6:y1 + 7, tx0:x1 + 6]
            d = c - b
            a = np.clip(((o - b) * d).sum(2) / np.maximum((d * d).sum(2), 1), 0, 1)
            a[a < 0.03] = 0
            cols = np.nonzero(a.max(0) > 0)[0]
            a = a[:, cols.min():cols.max() + 1]
            sx = tx0 + int(cols.min())
            rgba = np.dstack([np.broadcast_to(c, a.shape + (3,)), a * 255]).round().astype(np.uint8)
            sprite = f"tail-{name}-{s['name']}.png"
            Image.fromarray(rgba, "RGBA").save(os.path.join(OUT, sprite), optimize=True)
            slot["tail"] = {"sprite": sprite, "gap": round(sx - end, 2), "y": y0 - 6}
        tpl = f"template-{name}.png"
        Image.fromarray(np.clip(bgimg, 0, 255).astype(np.uint8)).save(os.path.join(OUT, tpl), optimize=True)
        layout["banners"][png] = {"template": tpl, "slots": [f[1] for f in found]}
    with open(os.path.join(OUT, "layout.json"), "w") as f:
        json.dump(layout, f, indent=2)
        f.write("\n")
    with open(os.path.join(OUT, "versions.json"), "w") as f:
        json.dump(values, f, indent=2)
        f.write("\n")
    print("Templates written to", OUT)


if __name__ == "__main__":
    main()
