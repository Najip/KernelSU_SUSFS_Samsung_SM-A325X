#!/usr/bin/env python3
"""One-time tool: turns the finished banners into templates for scripts/banners.py.

What changes on a banner is painted out (OpenCV inpainting) and described in
assets/banner/layout.json, so scripts/banners.py can write it in again:
  - text slots: a version in a line of text (SUSFS title, Linux line) or the
    whole text of a fixed chip. Text after the version on the same line is kept
    as a transparent sprite and moves when the version gets longer or shorter.
  - a chip row (XDA): every chip is kept as a picture; its left part (border and
    icon), one column of its middle and its right end are put together again at
    the width the new text needs, and the row is laid out again.

Run it again only after a banner picture itself is redrawn (new picture in
assets/), with the versions that picture shows:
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

# Measured on the banners. Text slots: box = the text line (x0, y0, x1, y1);
# prefix = text before the part that changes (kept, used to find it); orig =
# what the picture shows there; text = what banners.py writes ({susfs}, {linux},
# {bakasu}, {xxksu}); tail = text after it on the line moves with it.
BANNERS = {
    "banner-xda.png": {
        "slots": [
            dict(name="susfs_title", box=(70, 278, 379, 309), prefix="+ SUSFS ", orig="{susfs}", text="{susfs}",
                 font="Montserrat-ExtraBold.ttf", size=44),
            dict(name="linux", box=(69, 331, 708, 348), prefix="Linux ", orig="{linux}", text="{linux}", tail=True,
                 font="Montserrat-SemiBold.ttf", size=23),
        ],
        # Chip boxes (x0, x1) and their rows; max_right: the row may grow up to
        # here (the circuit picture starts at about x=870), else the chip text
        # gets smaller.
        "chips": dict(rows=(392, 436), max_right=852, font="Montserrat-Bold.ttf", size=18, chips=[
            dict(name="bakasu", box=(67, 262), orig="BakaSU Inline", text="BakaSU v{bakasu}"),
            dict(name="xxksu", box=(272, 396), orig="xxKSU", text="xxKSU v{xxksu}"),
            dict(name="susfs", box=(406, 592), orig="SUSFS v{susfs}", text="SUSFS v{susfs}"),
            dict(name="nomount", box=(602, 801), orig="NoMount LKM", text="NoMount LKM"),
        ]),
    },
    "banner-telegram.png": {
        "slots": [
            dict(name="susfs_title", box=(68, 334, 475, 375), prefix="+ SUSFS ", orig="{susfs}", text="{susfs}",
                 gradient=True, font="Montserrat-ExtraBold.ttf", size=58),
            dict(name="linux", box=(66, 410, 492, 428), prefix="Linux ", orig="{linux}", text="{linux}", tail=True,
                 font="Montserrat-SemiBold.ttf", size=25),
            # 2x2 chips of fixed width: the whole chip text is written again.
            dict(name="bakasu_chip", box=(110, 472, 330, 498), prefix="", orig="BakaSU Inline", text="BakaSU v{bakasu}",
                 font="Montserrat-Bold.ttf", size=20, max_right=326),
            dict(name="xxksu_chip", box=(404, 472, 624, 498), prefix="", orig="xxKSU Manual", text="xxKSU v{xxksu}",
                 font="Montserrat-Bold.ttf", size=20, max_right=620),
            dict(name="susfs_chip", box=(110, 534, 330, 560), prefix="", orig="SUSFS v{susfs}", text="SUSFS v{susfs}",
                 font="Montserrat-Bold.ttf", size=20, max_right=326),
        ],
    },
}


def text_mask(font, text):
    """Rendered text as a float mask, and the draw origin inside it."""
    l, t, r, b = font.getbbox(text)
    im = Image.new("L", (r - l + 8, b - t + 8), 0)
    origin = (4 - l, 4 - t)
    ImageDraw.Draw(im).text(origin, text, font=font, fill=255)
    return np.asarray(im).astype(np.float32) / 255, origin


def find_text(lum, box, font, text, what):
    """Pen origin (x, y) of text inside box, and the soft text mask of the box."""
    x0, y0, x1, y1 = box
    crop = lum[y0 - 8:y1 + 9, x0 - 8:x1 + 9]
    bg, fg = np.percentile(crop, 30), np.percentile(crop, 99.5)
    m = np.clip((crop - bg) / (fg - bg), 0, 1).astype(np.float32)
    tm, (ox, oy) = text_mask(font, text)
    res = cv2.matchTemplate(m, tm, cv2.TM_CCORR_NORMED)
    _, score, _, loc = cv2.minMaxLoc(res)
    print(f"{what}: '{text}' match {score:.4f}")
    if score < 0.9:
        raise SystemExit(f"{what}: '{text}' not found (match {score:.3f}); wrong versions or font?")
    return (x0 - 8 + loc[0] + ox, y0 - 8 + loc[1] + oy), m


def core_colour(img, box, m):
    x0, y0, x1, y1 = box
    core = m > 0.9
    return img[y0 - 8:y1 + 9, x0 - 8:x1 + 9][core], np.nonzero(core)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--susfs", required=True, help="SUSFS version the pictures show, e.g. 2.4.0")
    ap.add_argument("--linux", required=True, help="Linux version the pictures show, e.g. 4.14.357")
    args = ap.parse_args()
    values = {"susfs": args.susfs, "linux": args.linux}
    os.makedirs(OUT, exist_ok=True)
    layout = {"banners": {}}
    for png, spec in BANNERS.items():
        name = png.replace("banner-", "").replace(".png", "")
        img = np.asarray(Image.open(os.path.join(ASSETS, png)).convert("RGB")).astype(np.float32)
        lum = img @ np.array([0.299, 0.587, 0.114], np.float32)
        erase = np.zeros(lum.shape, np.uint8)
        found = []
        for s in spec["slots"]:
            x0, y0, x1, y1 = s["box"]
            font = ImageFont.truetype(os.path.join(FONTS, s["font"]), s["size"])
            orig = s["orig"].format(**values)
            (px, py), m = find_text(lum, s["box"], font, s["prefix"] + orig, f"{png} {s['name']}")
            origin = [px + round(font.getlength(s["prefix"])), py]
            end = origin[0] + font.getlength(orig)
            # Pixels of the changing part (and the tail), with the faint edge,
            # grown by 2 px but never left of it, so the prefix stays.
            line = (m > 0.015).astype(np.uint8)
            vx0 = origin[0] - 1 - (x0 - 8)
            right = x1 + 9 - (x0 - 8) if s.get("tail") else int(end) + 3 - (x0 - 8)
            part = np.zeros_like(line)
            part[:, vx0:right] = line[:, vx0:right]
            part = cv2.dilate(part, np.ones((5, 5), np.uint8))
            part[:, :max(vx0 - 1, 0)] = 0
            erase[y0 - 8:y1 + 9, x0 - 8:x1 + 9] |= part
            cols, (ys, xs) = core_colour(img, s["box"], m)
            slot = dict(name=s["name"], text=s["text"], font=s["font"], size=s["size"], origin=origin)
            if s.get("gradient"):
                ax = xs + x0 - 8
                g = {"x0": int(ax.min()), "x1": int(ax.max()), "c0": [], "c1": []}
                for c in range(3):
                    k, b = np.polyfit(ax, cols[:, c], 1)
                    g["c0"].append(int(round(k * ax.min() + b)))
                    g["c1"].append(int(round(k * ax.max() + b)))
                slot["gradient"] = g
            else:
                slot["color"] = [int(round(v)) for v in np.median(cols, axis=0)]
            if s.get("max_right"):
                slot["max_right"] = s["max_right"]
            found.append((s, slot, end))

        chips_out = None
        if spec.get("chips"):
            c = spec["chips"]
            cy0, cy1 = c["rows"]
            font = ImageFont.truetype(os.path.join(FONTS, c["font"]), c["size"])
            chips_out = dict(font=c["font"], size=c["size"], max_right=c["max_right"], y=cy0 - 1, chips=[])
            boxes = [ch["box"] for ch in c["chips"]]
            chips_out["spacing"] = (boxes[1][0] - 1) - (boxes[0][1] + 1) - 1
            chips_out["x"] = boxes[0][0] - 1
            right_w = 14   # rounded end and border
            for ch in c["chips"]:
                bx0, bx1 = ch["box"]
                orig = ch["orig"].format(**values)
                box = (bx0 + 30, cy0 + 4, bx1 - 4, cy1 - 4)
                (px, py), m = find_text(lum, box, font, orig, f"{png} chip {ch['name']}")
                cols, _ = core_colour(img, box, m)
                crop = img[cy0 - 1:cy1 + 2, bx0 - 1:bx1 + 2]
                left_w = px - (bx0 - 1)
                te = px + font.getlength(orig)
                mid_end = crop.shape[1] - right_w           # first column of the right end
                right_gap = round(mid_end - (te - (bx0 - 1)))
                if right_gap < 3:
                    raise SystemExit(f"{png} chip {ch['name']}: text runs into the chip end")
                sprite = f"chip-{name}-{ch['name']}.png"
                Image.fromarray(np.clip(crop, 0, 255).astype(np.uint8)).save(os.path.join(OUT, sprite), optimize=True)
                chips_out["chips"].append(dict(
                    name=ch["name"], text=ch["text"], sprite=sprite, left_w=int(left_w), right_w=right_w,
                    mid_x=int(mid_end - 1), right_gap=int(right_gap), text_y=int(py - (cy0 - 1)),
                    color=[int(round(v)) for v in np.median(cols, axis=0)]))
            # Same baseline for every chip (the match is off by a pixel at times).
            ty = int(np.median([ch["text_y"] for ch in chips_out["chips"]]))
            for ch in chips_out["chips"]:
                ch["text_y"] = ty
            # The row is drawn again from scratch: paint it out completely
            # (between the clean rows above and below, column by column).
            ry0, ry1 = cy0 - 3, cy1 + 3
            rx0, rx1 = boxes[0][0] - 3, boxes[-1][1] + 3
            top, bot = img[ry0, rx0:rx1 + 1].copy(), img[ry1, rx0:rx1 + 1].copy()
            for i, yy in enumerate(range(ry0, ry1 + 1)):
                t = i / (ry1 - ry0)
                img[yy, rx0:rx1 + 1] = top * (1 - t) + bot * t

        bgimg = cv2.inpaint(np.clip(img, 0, 255).astype(np.uint8), erase, 5, cv2.INPAINT_TELEA).astype(np.float32)
        for s, slot, end in found:
            if not s.get("tail"):
                continue
            # Tail sprite: alpha from original = a*colour + (1-a)*background.
            x0, y0, x1, y1 = s["box"]
            tx0 = int(end) + 2
            col = np.array(slot["color"], np.float32)
            o = img[y0 - 6:y1 + 7, tx0:x1 + 6]
            b = bgimg[y0 - 6:y1 + 7, tx0:x1 + 6]
            d = col - b
            a = np.clip(((o - b) * d).sum(2) / np.maximum((d * d).sum(2), 1), 0, 1)
            a[a < 0.03] = 0
            cols = np.nonzero(a.max(0) > 0)[0]
            a = a[:, cols.min():cols.max() + 1]
            sx = tx0 + int(cols.min())
            rgba = np.dstack([np.broadcast_to(col, a.shape + (3,)), a * 255]).round().astype(np.uint8)
            sprite = f"tail-{name}-{s['name']}.png"
            Image.fromarray(rgba, "RGBA").save(os.path.join(OUT, sprite), optimize=True)
            slot["tail"] = {"sprite": sprite, "gap": round(sx - end, 2), "y": y0 - 6}
        tpl = f"template-{name}.png"
        Image.fromarray(np.clip(bgimg, 0, 255).astype(np.uint8)).save(os.path.join(OUT, tpl), optimize=True)
        entry = {"template": tpl, "slots": [f[1] for f in found]}
        if chips_out:
            entry["chips"] = chips_out
        layout["banners"][png] = entry
    with open(os.path.join(OUT, "layout.json"), "w") as f:
        json.dump(layout, f, indent=2)
        f.write("\n")
    print("Templates written to", OUT)
    print("versions.json is not touched: it must name what the committed banners show.")


if __name__ == "__main__":
    main()
