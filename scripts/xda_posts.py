#!/usr/bin/env python3
"""Make the XDA thread title and posts #2 (changelog) and #3 (updates) for a full Release, in BBCode.

  xda_posts.py <notes.md> <release-tag> <release-url> <out-folder>  (used by the workflow)
  xda_posts.py --release <tag> [out-folder]                       (by hand, needs gh)

Post #2 = the changelog: this release in full (from its release notes),
then a short list of the older full Releases with links.
Post #3 = the updates post: the text in docs/xda-updates.txt.
Each goes in its own file: XDA-post2-changelog-<tag>.txt and
XDA-post3-updates-<tag>.txt (title + OP banner: XDA-title-banner-<tag>.txt).
Open a file and replace the whole post on XDA with it.
Post #1 (OP) and the title are in docs/xda-thread.txt and are pasted by hand.
"""
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from xda_changelog import convert  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.environ.get("GITHUB_REPOSITORY", "Najip/KernelSU_SUSFS_Samsung_SM-A325X")
RELEASES = f"https://github.com/{REPO}/releases"
XDA_BANNER = f"https://raw.githubusercontent.com/{REPO}/main/assets/banner-xda.png"


def banner_url():
    """XDA keeps its own copy of every image link, so a changed banner under
    the same link still shows the old picture. ?v=<file hash> changes the link
    whenever assets/banner-xda.png changes."""
    import hashlib
    try:
        with open(os.path.join(ROOT, "assets", "banner-xda.png"), "rb") as f:
            return f"{XDA_BANNER}?v={hashlib.sha256(f.read()).hexdigest()[:10]}"
    except OSError:
        return XDA_BANNER
TAG_RE = re.compile(r"^build-\d{8}-\d+$")


def gh_json(args):
    return json.loads(subprocess.check_output(["gh", *args, "--repo", REPO], text=True))


def older_releases(tag):
    """Full Releases of main (newest first), without this one."""
    try:
        rels = gh_json(["release", "list", "--exclude-pre-releases", "--exclude-drafts",
                        "--limit", "100", "--json", "tagName,publishedAt"])
    except (subprocess.CalledProcessError, FileNotFoundError, ValueError):
        print("::warning::Could not list older releases; post #2 has only this one.")
        return []
    return [(r["tagName"], r["publishedAt"][:10]) for r in rels
            if r["tagName"] != tag and TAG_RE.match(r["tagName"])]


def updates_text():
    lines = open(os.path.join(ROOT, "docs", "xda-updates.txt"), encoding="utf-8").read().splitlines()
    return "\n".join(l for l in lines if not l.startswith(">>")).strip()


def short_tag(t):
    """v3.3.1-mojito-20261124-a6e6d9b6 -> v3.3.1-mojito (date and commit dropped)."""
    return re.sub(r"-\d{8}-[0-9a-f]{7,}$", "", t)


def root_version(md, name):
    """Version of a root flavor from its build-info line in the notes:
    '<name>: <repo> @ <sha> (KSU_VERSION n, latest tag t)'."""
    m = re.search(rf"^{name}:.*?\blatest tag\s+([^\s,)]+)", md, re.M)
    if m and m.group(1).lower() not in ("none", "unknown"):
        return short_tag(m.group(1))
    m = re.search(rf"^{name}:.*?\bKSU_VERSION\s+(\d+)", md, re.M)
    return f"r{m.group(1)}" if m else ""


def parse_versions(md):
    """Extract BakaSU, xxKSU, SUSFS, and NoMount versions from release notes (notes.md).
    A root flavor that is not in the release is left empty."""
    has = lambda name: re.search(rf"^{name}:", md, re.M) or re.search(rf"-Aigis-{name}-", md)
    bakasu = root_version(md, "BakaSU") if has("BakaSU") else ""
    xxksu = root_version(md, "xxKSU") if has("xxKSU") else ""
    roots = [n for n in ("BakaSU", "xxKSU") if has(n)] or ["BakaSU"]

    susfs = ""
    m = re.search(r"^SUSFS:\s*(v?\d[^\s]*)", md, re.M)
    if m:
        susfs = m.group(1)

    nomount = ""
    m = re.search(r"\bNoMount-(v?\d+(?:\.\d+)+[A-Za-z0-9._]*?)-(?:master|dev|main|lkm|release|[0-9a-f]{7,})", md)
    if not m:
        m = re.search(r"\bNoMount-(v?\d+(?:\.\d+)+)", md)
    if m:
        nomount = m.group(1)
    elif re.search(r"^NoMount:\s*built into the kernel", md, re.M):
        nomount = "built-in"

    return {"roots": roots, "bakasu": bakasu, "xxksu": xxksu, "susfs": susfs, "nomount": nomount}


def version_parts(v):
    """(root, susfs, nomount) labels. root is e.g. 'BakaSU v4.2.0-rc3 / xxKSU v3.3.1-mojito'."""
    roots = v.get("roots") or ["BakaSU"]
    r = " / ".join(f"{n} {v.get(n.lower())}".strip() for n in roots)
    s = f"SUSFS {v['susfs']}" if v.get("susfs") else "SUSFS"
    n = f"NoMount {v['nomount']}" if v.get("nomount") else "NoMount"
    return r, s, n


def xda_title(v):
    root_p, susfs_p, nomount_p = version_parts(v)
    return f"[KERNEL][A325F/M/N][STABLE] KernelSU ({root_p}) + {susfs_p} + {nomount_p}"


def make(md, tag, url, date):
    v = parse_versions(md)
    root_p, susfs_p, nomount_p = version_parts(v)
    title = xda_title(v)
    post2 = [
        "[CENTER][SIZE=6][B]Changelog[/B][/SIZE][/CENTER]",
        f"Newest first. Full details for each version are on its [URL='{RELEASES}']GitHub release[/URL] page.",
        "",
        f"[SIZE=6][B]{tag}[/B][/SIZE] ({date})",
        f"[B]Versions:[/B] {root_p} | {susfs_p} | {nomount_p}",
        f"[B]Download:[/B] [URL='{url}']GitHub release {tag}[/URL]",
        "",
        convert(md),
    ]
    older = older_releases(tag)
    if older:
        post2 += ["", "[SIZE=5][B]Older versions[/B][/SIZE]", "[LIST]"]
        post2 += [f"[*][URL='{RELEASES}/tag/{t}']{t}[/URL] ({d})" for t, d in older]
        post2 += ["[/LIST]"]
    post3 = [
        "[CENTER][SIZE=6][B]Updates and announcements[/B][/SIZE][/CENTER]",
        f"News, plans and known issues are posted here. Newest stable release: [URL='{url}']{tag}[/URL] ({date}) — {root_p}, {susfs_p}, {nomount_p}.",
        "",
        updates_text(),
    ]
    note = 'Lines starting with ">>" are notes, do not paste them.'
    text2 = "\n".join([
        f"XDA POST #2 (CHANGELOG) FOR {tag} (BBCode)", note,
        "On XDA: edit post #2 and replace all of it with the text below.", "",
        *post2, "",
    ])
    text3 = "\n".join([
        f"XDA POST #3 (UPDATES) FOR {tag} (BBCode)", note,
        "On XDA: edit post #3 and replace all of it with the text below.", "",
        *post3, "",
    ])
    return text2, text3


def make_title_banner(md, tag):
    v = parse_versions(md)
    root_p, susfs_p, nomount_p = version_parts(v)
    title = xda_title(v)
    return "\n".join([
        f"XDA TITLE & OP BANNER FOR {tag} (BBCode)",
        'Lines starting with ">>" are notes, do not paste them.',
        "",
        ">> ==================== THREAD TITLE ====================",
        "",
        title,
        "",
        ">> ==================== POST #1 (OP) BANNER & HEADER ====================",
        "",
        f"[CENTER][IMG]{banner_url()}[/IMG]",
        "",
        f"[SIZE=7][B]KernelSU ({root_p}) + {susfs_p} + {nomount_p}[/B][/SIZE]",
        "[SIZE=5]Samsung Galaxy A32 4G (SM-A325F / A325M / A325N, MT6768)[/SIZE][/CENTER]",
        "",
    ])


def main(argv):
    if len(argv) >= 2 and argv[0] == "--release":
        tag = argv[1]
        out = argv[2] if len(argv) > 2 else "."
        rel = gh_json(["release", "view", tag, "--json", "body,url,publishedAt"])
        md, url, date = rel["body"], rel["url"], (rel.get("publishedAt") or "")[:10]
    elif len(argv) == 4:
        notes, tag, url, out = argv
        md = open(notes, encoding="utf-8").read()
        date = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    else:
        sys.exit(__doc__)
    # out: a folder, or (older callers) a file path whose folder is used.
    d = out if os.path.isdir(out) or not out.endswith(".txt") else os.path.dirname(out)
    os.makedirs(d or ".", exist_ok=True)
    text2, text3 = make(md, tag, url, date or datetime.now(timezone.utc).strftime("%Y-%m-%d"))
    for name, text in ((f"XDA-post2-changelog-{tag}.txt", text2), (f"XDA-post3-updates-{tag}.txt", text3)):
        with open(os.path.join(d, name), "w", encoding="utf-8") as f:
            f.write(text)
        print(f"XDA {name.split('-')[1]}: {os.path.join(d, name)}")
    banner_out = os.path.join(d, f"XDA-title-banner-{tag}.txt")
    with open(banner_out, "w", encoding="utf-8") as f:
        f.write(make_title_banner(md, tag))
    print(f"XDA title & banner: {banner_out}")


if __name__ == "__main__":
    main(sys.argv[1:])
