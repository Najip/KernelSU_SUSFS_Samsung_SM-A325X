#!/usr/bin/env python3
"""Keeps the versions on the banners (assets/banner-*.png) up to date.

The banners are drawn from templates (assets/banner/, made once by
tools/banner/make_templates.py) with the versions left blank; this script
writes the versions in. assets/banner/versions.json holds the versions the
banners show now, so nothing is redrawn (or committed) while they stay the same.

  banners.py check  --build-info release/build-info.txt --sources release/sources.json
      prints changed=true or changed=false (no Pillow needed)
  banners.py update --build-info ... --sources ...    (or --susfs 2.4.0 --linux 4.14.357)
      redraws the banners when a version changed (--force: always), saves
      versions.json and the version in the README banner text; prints changed=...
      (and message=<commit message> when it drew them)
  banners.py render --susfs 2.5.0 --linux 4.14.360 --out /tmp/preview
      only draws the banners into another folder (to look at them)
"""
import argparse
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "assets")
BANNER = os.path.join(ASSETS, "banner")
STATE = os.path.join(BANNER, "versions.json")
VERSION_RE = re.compile(r"^\d+(\.\d+){1,3}$")


def versions_from(args):
    """Versions from a release's build-info.txt and sources.json; --susfs and
    --linux override them (or are enough on their own)."""
    v = {"susfs": "", "linux": ""}
    if args.sources:
        with open(args.sources) as f:
            v["susfs"] = str(json.load(f)["susfs"]["version"])
    if args.build_info:
        with open(args.build_info) as f:
            for line in f:
                m = re.match(r"^Kernel release: (\d+\.\d+\.\d+)", line)
                if m:
                    v["linux"] = m.group(1)
                    break
    if args.susfs:
        v["susfs"] = args.susfs
    if args.linux:
        v["linux"] = args.linux
    v["susfs"] = v["susfs"].lstrip("v")
    for k, val in v.items():
        if not VERSION_RE.match(val):
            sys.exit(f"{k} version '{val}' missing or not a version (e.g. 2.4.0); "
                     "give --build-info and --sources, or --susfs and --linux")
    return v


def load_state():
    try:
        with open(STATE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def render(values, out_dir):
    from PIL import Image, ImageDraw, ImageFont
    with open(os.path.join(BANNER, "layout.json")) as f:
        layout = json.load(f)
    os.makedirs(out_dir, exist_ok=True)
    for png, spec in layout["banners"].items():
        im = Image.open(os.path.join(BANNER, spec["template"])).convert("RGBA")
        for slot in spec["slots"]:
            text = slot["text"].format(**values)
            x, y = slot["origin"]
            path = os.path.join(BANNER, "fonts", slot["font"])
            size = slot["size"]
            font = ImageFont.truetype(path, size)
            ascent = font.getmetrics()[0]
            # Chips have a fixed width: a longer version gets a smaller font, on
            # the same baseline.
            while slot.get("max_right") and x + font.getlength(text) > slot["max_right"] and size > 8:
                size -= 1
                font = ImageFont.truetype(path, size)
            ty = y + ascent - font.getmetrics()[0]
            mask = Image.new("L", im.size, 0)
            ImageDraw.Draw(mask).text((x, ty), text, font=font, fill=255)
            if "gradient" in slot:
                g = slot["gradient"]
                ramp = Image.new("RGB", (im.width, 1))
                span = max(g["x1"] - g["x0"], 1)
                for px in range(im.width):
                    t = min(max((px - g["x0"]) / span, 0.0), 1.0)
                    ramp.putpixel((px, 0), tuple(round(a + (b - a) * t) for a, b in zip(g["c0"], g["c1"])))
                colour = ramp.resize(im.size, Image.NEAREST)
            else:
                colour = Image.new("RGB", im.size, tuple(slot["color"]))
            im.paste(colour, (0, 0), mask)
            tail = slot.get("tail")
            if tail:
                sprite = Image.open(os.path.join(BANNER, tail["sprite"])).convert("RGBA")
                tx = round(x + font.getlength(text) + tail["gap"])
                im.alpha_composite(sprite, (tx, tail["y"]))
        im.convert("RGB").save(os.path.join(out_dir, png), optimize=True)
        print(f"drew {png}: " + ", ".join(f"{k} {v}" for k, v in values.items()))


def update_readme(values):
    """The README banner text (alt text) names the SUSFS version too."""
    p = os.path.join(ROOT, "README.md")
    try:
        s = open(p).read()
    except OSError:
        return
    new = re.sub(r"(!\[[^\]]*SUSFS )\d+(?:\.\d+){1,3}([^\]]*\]\(assets/banner-xda\.png\))",
                 lambda m: m.group(1) + values["susfs"] + m.group(2), s, count=1)
    if new != s:
        open(p, "w").write(new)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("action", choices=["check", "update", "render"])
    ap.add_argument("--build-info")
    ap.add_argument("--sources")
    ap.add_argument("--susfs")
    ap.add_argument("--linux")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--out", help="render: folder for the pictures")
    args = ap.parse_args()
    values = versions_from(args)
    if args.action == "render":
        render(values, args.out or os.path.join(ROOT, "banner-preview"))
        return
    state = load_state()
    changed = args.force or {k: state.get(k) for k in values} != values
    if args.action == "update" and changed:
        render(values, ASSETS)
        with open(STATE, "w") as f:
            json.dump(values, f, indent=2)
            f.write("\n")
        update_readme(values)
        print(f"message=Banners: SUSFS {values['susfs']}, Linux {values['linux']}")
    elif not changed:
        print("Banners already show " + ", ".join(f"{k} {v}" for k, v in values.items()) + ".")
    print(f"changed={'true' if changed else 'false'}")


if __name__ == "__main__":
    main()
