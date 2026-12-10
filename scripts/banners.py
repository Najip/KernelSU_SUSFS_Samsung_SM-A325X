#!/usr/bin/env python3
"""Keeps the versions on the banners (assets/banner-*.png) up to date:
SUSFS, BakaSU, xxKSU and NoMount. The Linux version (4.14.357) is part of the picture:
4.14 gets no more updates for this phone.

The banners are drawn from templates (assets/banner/, made once by
tools/banner/make_templates.py) with the versions left blank; this script
writes the versions in. assets/banner/versions.json holds the versions the
banners show now, so nothing is redrawn (or committed) while they stay the same.

  banners.py check  --sources release/sources*.json --build-info release/build-info.txt
      prints changed=true or changed=false (no Pillow needed)
  banners.py update --sources ... --build-info ...
      (or --susfs 2.4.0 --bakasu 4.2.0-rc3 --xxksu 3.3.1 --nomount 2.3.1)
      redraws the banners when a version changed (--force: always), saves
      versions.json and the version in the README banner text; prints changed=...
      (and message=<commit message> when it drew them)
  banners.py render --susfs 2.5.0 --bakasu 4.3.0 --xxksu 3.4.0 --nomount 2.4.0 --out /tmp/preview
      only draws the banners into another folder (to look at them)
A version that is not given and not in the release files keeps the value in
versions.json.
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
KEYS = ("susfs", "bakasu", "xxksu", "nomount")
VERSION_RE = re.compile(r"^\d+(\.\d+){1,3}$")
# Root versions may have a suffix such as -rc3.
ROOT_RE = re.compile(r"^\d+(\.\d+){1,3}(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$")


def root_version(tag, name):
    """v4.2.0-rc3 -> 4.2.0-rc3; v3.3.1-xx-20261207-42423a37 -> 3.3.1 (the date
    and commit change with every build, -xx only repeats the name)."""
    v = re.sub(r"-\d{8}-[0-9a-f]{7,}$", "", str(tag or "").strip()).lstrip("v")
    if name == "xxksu":
        v = re.sub(r"-xx$", "", v)
    return v if ROOT_RE.match(v) else ""


def versions_from(args, state):
    """Versions from a release's sources*.json (SUSFS and the root of every
    kernel in it) and build-info.txt (the NoMount module bundled in the kernel
    ZIP); --susfs, --bakasu, --xxksu and --nomount override them. Anything still
    missing (e.g. NoMount built into the kernel) keeps its value from versions.json."""
    v = {}
    for path in args.sources or []:
        with open(path) as f:
            d = json.load(f)
        v.setdefault("susfs", str(d.get("susfs", {}).get("version", "")).lstrip("v"))
        ksu = d.get("ksu", {})
        name = str(ksu.get("name", "")).lower()
        if name in ("bakasu", "xxksu"):
            rv = root_version(ksu.get("tag"), name)
            if rv:
                v[name] = rv
    if args.build_info:
        # "NoMount module in this ZIP (...): NoMount-v2.3.1-release-builtin-4.14-....zip"
        # (older builds: ...-master-lkm-4.14-....zip)
        with open(args.build_info) as f:
            for line in f:
                m = re.search(r"\bNoMount-v(\d+(?:\.\d+){1,3})-", line)
                if line.startswith("NoMount module in this ZIP") and m:
                    v["nomount"] = m.group(1)
                    break
    for k in KEYS:
        given = getattr(args, k)
        if given:
            v[k] = given.lstrip("v")
        if not v.get(k) and state.get(k):
            v[k] = state[k]
    for k in KEYS:
        rx = ROOT_RE if k in ("bakasu", "xxksu", "nomount") else VERSION_RE
        if not rx.match(v.get(k, "")):
            sys.exit(f"{k} version '{v.get(k, '')}' missing or not a version (e.g. 2.4.0); "
                     "give --sources and --build-info, or --susfs, --bakasu, --xxksu and --nomount")
    return {k: v[k] for k in KEYS}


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
        if spec.get("chips"):
            draw_chips(im, spec["chips"], values)
        im.convert("RGB").save(os.path.join(out_dir, png), optimize=True)
        print(f"drew {png}: " + ", ".join(f"{k} {v}" for k, v in values.items()))


def draw_chips(im, row, values):
    """A row of chips (XDA banner), each as wide as its text: the left part of
    the chip picture (border, icon), its middle column stretched, its right end.
    When the row would run into the circuit picture, all chip text gets smaller."""
    from PIL import Image, ImageDraw, ImageFont
    path = os.path.join(BANNER, "fonts", row["font"])
    texts = [c["text"].format(**values) for c in row["chips"]]
    size = row["size"]
    while True:
        font = ImageFont.truetype(path, size)
        widths = [c["left_w"] + round(font.getlength(t)) + c["right_gap"] + c["right_w"]
                  for c, t in zip(row["chips"], texts)]
        right = row["x"] + sum(widths) + row["spacing"] * (len(widths) - 1)
        if right <= row["max_right"] or size <= 12:
            break
        size -= 1
    # Keep the text centred in the chip at a smaller size: same middle of "H".
    full = ImageFont.truetype(path, row["size"])
    ft, fb = full.getbbox("H")[1::2]
    nt, nb = font.getbbox("H")[1::2]
    dy = round((ft + fb) / 2 - (nt + nb) / 2)
    x = row["x"]
    for c, text, w in zip(row["chips"], texts, widths):
        pic = Image.open(os.path.join(BANNER, c["sprite"])).convert("RGBA")
        h = pic.height
        mid = w - c["left_w"] - c["right_w"]
        im.alpha_composite(pic.crop((0, 0, c["left_w"], h)), (x, row["y"]))
        im.alpha_composite(pic.crop((c["mid_x"], 0, c["mid_x"] + 1, h)).resize((mid, h)), (x + c["left_w"], row["y"]))
        im.alpha_composite(pic.crop((pic.width - c["right_w"], 0, pic.width, h)), (x + c["left_w"] + mid, row["y"]))
        ImageDraw.Draw(im).text((x + c["left_w"], row["y"] + c["text_y"] + dy), text, font=font, fill=tuple(c["color"]))
        x += w + row["spacing"]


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
    ap.add_argument("--sources", nargs="+", help="sources.json of each kernel in the release")
    ap.add_argument("--build-info", help="build-info.txt of the release (NoMount version)")
    ap.add_argument("--susfs")
    ap.add_argument("--bakasu")
    ap.add_argument("--xxksu")
    ap.add_argument("--nomount")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--out", help="render: folder for the pictures")
    args = ap.parse_args()
    state = load_state()
    values = versions_from(args, state)
    if args.action == "render":
        render(values, args.out or os.path.join(ROOT, "banner-preview"))
        return
    changed = args.force or {k: state.get(k) for k in values} != values
    if args.action == "update" and changed:
        render(values, ASSETS)
        with open(STATE, "w") as f:
            json.dump(values, f, indent=2)
            f.write("\n")
        update_readme(values)
        print(f"message=Banners: SUSFS {values['susfs']}, BakaSU {values['bakasu']}, "
              f"xxKSU {values['xxksu']}, NoMount {values['nomount']}")
    elif not changed:
        print("Banners already show " + ", ".join(f"{k} {v}" for k, v in values.items()) + ".")
    print(f"changed={'true' if changed else 'false'}")


if __name__ == "__main__":
    main()
