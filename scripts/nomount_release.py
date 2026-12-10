#!/usr/bin/env python3
"""NoMount releases (NOMOUNT_REPO, maxsteeel/nomount).

NoMount is built into the root kernels from the commit of a NoMount release,
and the kernel ZIP carries that release's own module ZIP (the nm tool, boot
scripts and WebUI, as NoMount's CI built them) with the .ko files and the
loader left out (build_nomount.sh). So nothing of NoMount is compiled here
except the driver inside the kernel, and the driver and the nm tool are
always from the same release.

NoMount makes its releases from its master branch (a "bump the version"
commit there), so the newest release is the newest finished NoMount.

  nomount_release.py resolve <latest|tag> [repo]
    Prints JSON: tag, commit (the commit the tag points to), asset (the
    module ZIP's name), url (its download link), digest ("sha256:..." when
    GitHub gives one). "latest" = the newest release that is not a
    pre-release. Uses GH_TOKEN or GITHUB_TOKEN when set.
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

DEFAULT_REPO = "https://github.com/maxsteeel/nomount"
ASSET = re.compile(r"^NoMount-.*\.zip$")


def slug(repo):
    s = repo.rstrip("/").removesuffix(".git")
    return s.split("github.com/", 1)[1] if "github.com/" in s else s


def api(path):
    """GET https://api.github.com/<path> as JSON (3 tries)."""
    req = urllib.request.Request(f"https://api.github.com/{path}",
                                 headers={"Accept": "application/vnd.github+json",
                                          "User-Agent": "a325x-kernel-build"})
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                return json.load(resp)
        except urllib.error.HTTPError as err:
            if err.code == 404 or attempt == 2:
                raise
        except urllib.error.URLError:
            if attempt == 2:
                raise
        time.sleep(5 * (attempt + 1))
    raise RuntimeError("unreachable")


def tag_commit(repo, tag):
    """The commit a tag points to (the peeled commit for an annotated tag)."""
    out = subprocess.check_output(["git", "ls-remote", repo, f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}"],
                                  text=True)
    refs = dict(reversed(line.split("\t", 1)) for line in out.splitlines() if "\t" in line)
    sha = refs.get(f"refs/tags/{tag}^{{}}") or refs.get(f"refs/tags/{tag}")
    if not sha:
        raise SystemExit(f"NoMount: no tag {tag} in {repo}")
    return sha


def pick(release, repo):
    """The fields we use from one GitHub release object."""
    tag = release.get("tag_name") or ""
    if not tag:
        raise SystemExit("NoMount: the release has no tag")
    zips = [a for a in release.get("assets", []) if ASSET.match(a.get("name", ""))]
    if len(zips) != 1:
        names = ", ".join(a.get("name", "?") for a in release.get("assets", [])) or "none"
        raise SystemExit(f"NoMount {tag}: expected one NoMount-*.zip in the release, found: {names}")
    a = zips[0]
    return {"tag": tag, "commit": tag_commit(repo, tag), "asset": a["name"],
            "url": a["browser_download_url"], "digest": a.get("digest") or ""}


def resolve(which="latest", repo=DEFAULT_REPO):
    which = (which or "latest").strip()
    s = slug(repo)
    try:
        rel = api(f"repos/{s}/releases/latest" if which == "latest" else f"repos/{s}/releases/tags/{which}")
    except urllib.error.HTTPError as err:
        if err.code == 404:
            raise SystemExit(f"NoMount: no release '{which}' in {s} "
                             "(give a release tag like v2.3.1, or latest)") from None
        raise
    return pick(rel, repo)


def main(argv):
    if len(argv) < 2 or argv[0] != "resolve":
        sys.exit(__doc__)
    print(json.dumps(resolve(argv[1], argv[2] if len(argv) > 2 else os.environ.get("NOMOUNT_REPO", DEFAULT_REPO))))


if __name__ == "__main__":
    main(sys.argv[1:])
