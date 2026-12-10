#!/usr/bin/env python3
"""Resolve upstream commits, or save them as the verified pins.

  resolve_commits.py resolve
    COMMIT_MODE=Latest|Verified|Promoted
    Writes kernel_ref, ksu_ref, susfs_ref, the matching *_branch values and
    commit_mode to $GITHUB_OUTPUT (and to stdout), and for the root kernels
    nomount_ref / nomount_release: NoMount is built into them from a NoMount
    release (NOMOUNT_RELEASE: a tag, or latest = the newest release), so the
    release and its commit are among the kernel's sources
    (scripts/nomount_release.py).

    KERNEL_SOURCE=aigis-bakasu (the default), aigis-xxksu, or aigis-noroot
    (older pins: mzggr, aigis). aigis-noroot has no root module and no SUSFS:
    only kernel_ref is resolved, the other refs are empty.
    Latest and Promoted use the branch tips in scripts/sources.conf. xxKSU
    (Najip/xxKSU) uses its newest release instead (scripts/xxksu_release.py),
    so the manager APK of that release matches; ksu_fallback_ref = the commit
    of its Latest (stable) release when that differs, used when the newest
    does not build.
    Verified uses configs/verified.json and fails if a pin is missing: the
    "aigis-bakasu" entry ("ksu" there = the root module, BakaSU).

  resolve_commits.py promote <configs/verified.json> <sources.json>...
    Rewrites the verified pins from the commits that were actually built.
    Each sources.json updates the pins of its own kernel (found by its kernel
    repo, or its "source" field); the pins of a kernel that was not built stay
    as they were.
"""
import json
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# key in sources.json, repo variable, branch variable in sources.conf
SOURCES = (
    ("kernel", "KERNEL_REPO", "KERNEL_REF", "kernel_ref", "kernel_branch"),
    ("ksu", "KSU_REPO", "KSU_REF", "ksu_ref", "ksu_branch"),
    ("susfs", "SUSFS_REPO", "SUSFS_REF", "susfs_ref", "susfs_branch"),
)


# Kernels whose pins are a nested entry of verified.json (mzggr = top level).
NESTED = {"aigis": "Aigis", "aigis-bakasu": "Aigis BakaSU", "aigis-xxksu": "Aigis xxKSU"}


def load_sources(path):
    """A sources.json or a pins entry; builds before 24 Nov 2026 named the
    root module "xxksu"."""
    data = json.loads(Path(path).read_text())
    if "ksu" not in data and "xxksu" in data:
        data["ksu"] = data.pop("xxksu")
    return data


def kernel_of(src):
    """Which kernel a sources.json is for: its "source" field (newer builds),
    else by kernel repo (older builds: aigis or mzggr)."""
    if src.get("source"):
        return src["source"]
    repo = ((src.get("kernel") or {}).get("repo") or "").lower()
    return "aigis" if "aigis" in repo else "mzggr"


def fail(message):
    print(f"::error::{message}", file=sys.stderr)
    print(message, file=sys.stderr)
    sys.exit(1)


def load_conf(source=None):
    env = dict(os.environ)
    if source:
        env["KERNEL_SOURCE"] = source
    script = (
        'set -a; . "$1"; set +a; '
        'python3 -c "import json,os,sys; keys=sys.argv[1:]; '
        'print(json.dumps({k: os.environ.get(k, \"\") for k in keys}))" '
        + " ".join(name for _, repo, ref, _, _ in SOURCES for name in (repo, ref))
        + " SUSFS_PATCH XXKSU_STABLE_REF NOMOUNT_REPO"
    )
    raw = subprocess.check_output(["bash", "-c", script, "bash", str(ROOT / "scripts/sources.conf")], text=True, env=env)
    return json.loads(raw)


def tip(repo, branch):
    out = subprocess.check_output(["git", "ls-remote", repo, f"refs/heads/{branch}"], text=True).strip()
    if not out:
        fail(f"No branch {branch} in {repo}")
    return out.split()[0]


def emit(pairs):
    lines = "".join(f"{key}={value}\n" for key, value in pairs.items())
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(lines)
    print(lines, end="")


def is_sha(value):
    return bool(value) and len(value) >= 7 and all(c in "0123456789abcdef" for c in value.lower())


def resolve():
    mode = os.environ.get("COMMIT_MODE", "")
    if mode not in ("Latest", "Verified", "Promoted"):
        fail(f"Unknown commit mode '{mode}'. Use Latest, Verified or Promoted.")
    conf = load_conf()
    out = {"commit_mode": mode}
    if os.environ.get("KERNEL_SOURCE") == "aigis-noroot":
        # The no-root kernel: only the kernel itself is a source (no root
        # module, no SUSFS). Always its newest commit; nothing is pinned yet.
        if mode != "Latest":
            fail("The no-root kernel has no verified commits: use commit mode Latest.")
        branch = os.environ.get("KERNEL_REF", "").strip() or conf["KERNEL_REF"]
        out.update(kernel_ref=branch if is_sha(branch) and len(branch) == 40 else tip(conf["KERNEL_REPO"], branch),
                   kernel_branch=os.environ.get("KERNEL_BRANCH", "").strip() or conf["KERNEL_REF"],
                   ksu_ref="", ksu_branch="", susfs_ref="", susfs_branch="")
        emit(out)
        return
    # A caller already chose the exact commits (the release's NoMount build).
    preset = {}
    for _, _, _, ref_out, branch_out in SOURCES:
        ref = os.environ.get(ref_out.upper(), "").strip()
        if ref:
            preset[ref_out] = ref
            preset[branch_out] = os.environ.get(branch_out.upper(), "").strip()
    if preset:
        missing = [ref_out for _, _, _, ref_out, _ in SOURCES if ref_out not in preset]
        if missing:
            fail("Preset commits are missing for " + ", ".join(missing))
        out.update(preset)
        emit(out)
        return
    if mode == "Verified":
        path = ROOT / "configs/verified.json"
        if not path.exists():
            fail("No verified commits yet. Run a build with commit mode Promoted after one you have tested.")
        data = json.loads(path.read_text())
        source = os.environ.get("KERNEL_SOURCE", "aigis-bakasu")
        if source in NESTED:
            data = data.get(source) or {}
            if not data:
                fail(f"No verified {NESTED[source]} commits yet. Run a Latest build, then Promoted.")
        missing = []
        for key, repo_var, ref_var, ref_out, branch_out in SOURCES:
            item = data.get(key) or {}
            commit = (item.get("commit") or "").strip()
            repo = (item.get("repo") or "").rstrip("/")
            expected = conf[repo_var].rstrip("/")
            if not is_sha(commit):
                missing.append(key)
                continue
            if repo and repo != expected:
                fail(f"Verified {key} repo is {repo}, but sources.conf has {expected}. Run Promoted again.")
            out[ref_out] = commit
            out[branch_out] = item.get("branch") or conf[ref_var]
        # NoMount is built into the kernel: its release is pinned with the others.
        item = data.get("nomount") or {}
        if is_sha((item.get("commit") or "").strip()) and item.get("release"):
            out["nomount_ref"] = item["commit"].strip()
            out["nomount_release"] = item["release"]
        else:
            missing.append("nomount (a NoMount release)")
        if missing:
            fail(
                "No verified commits yet for "
                + ", ".join(missing)
                + ". Run a build with commit mode Promoted after one you have tested."
            )
    else:
        for _, repo_var, ref_var, ref_out, branch_out in SOURCES:
            branch = conf[ref_var]
            out[branch_out] = branch
            if ref_out == "ksu_ref" and is_xxksu(conf[repo_var]) and not is_sha(branch):
                newest, stable = xxksu_releases(conf[repo_var])
                out[ref_out] = newest["commit"]
                # A promoted release is on the stable branch, a pre-release on the staging branch.
                if not newest.get("prerelease") and conf.get("XXKSU_STABLE_REF"):
                    out[branch_out] = conf["XXKSU_STABLE_REF"]
                print(f"xxKSU: newest release {newest['tag']} ({newest['commit'][:12]}), "
                      f"stable {stable['tag']} ({stable['commit'][:12]})", file=sys.stderr)
                if stable["commit"] and stable["commit"] != newest["commit"]:
                    out["ksu_fallback_ref"] = stable["commit"]
                continue
            out[ref_out] = tip(conf[repo_var], branch)
        # NoMount is built into the kernel from a NoMount release (the newest
        # one, or the tag asked for); the kernel ZIP carries that release's module.
        sys.path.insert(0, str(ROOT / "scripts"))
        import nomount_release
        rel = nomount_release.resolve(os.environ.get("NOMOUNT_RELEASE", "").strip() or "latest",
                                      conf["NOMOUNT_REPO"])
        print(f"NoMount: release {rel['tag']} ({rel['commit'][:12]}, {rel['asset']})", file=sys.stderr)
        out["nomount_release"] = rel["tag"]
        out["nomount_ref"] = rel["commit"]
    emit(out)


def is_xxksu(repo):
    return repo.rstrip("/").removesuffix(".git").lower().endswith("/najip/xxksu")


def xxksu_releases(repo):
    sys.path.insert(0, str(ROOT / "scripts"))
    import xxksu_release
    return xxksu_release.release("newest", repo), xxksu_release.release("stable", repo)


def pins(src, conf):
    out = {}
    for key, repo_var, ref_var, _, _ in SOURCES:
        item = src.get(key)
        if not isinstance(item, dict):
            fail(f"sources.json has no {key}")
        commit = (item.get("commit") or "").strip()
        if not is_sha(commit):
            fail(f"Refusing to pin an empty commit for {key}")
        branch = item.get("branch") or item.get("ref") or conf[ref_var]
        if is_sha(branch):
            branch = conf[ref_var]
        entry = {"repo": item.get("repo") or conf[repo_var], "branch": branch, "commit": commit}
        if key == "susfs":
            entry["path"] = item.get("path") or conf.get("SUSFS_PATCH", "")
        out[key] = entry
    # A future root flavor added to sources.json is pinned too.
    for key, item in src.items():
        if key in out or key == "build_repo" or not isinstance(item, dict):
            continue
        commit = (item.get("commit") or "").strip()
        if is_sha(commit):
            out[key] = {"repo": item.get("repo", ""), "branch": item.get("branch") or item.get("ref", ""), "commit": commit}
            if item.get("release"):
                out[key]["release"] = item["release"]  # NoMount: the release it came from
    return out


def promote(verified_path, *sources_paths):
    old = {}
    if Path(verified_path).exists():
        old = json.loads(Path(verified_path).read_text())
    data = {
        "note": "Pinned by commit mode Promoted after a successful build. A full Release must use these commits.",
        "updated": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "run": "",
    }
    server = os.environ.get("GITHUB_SERVER_URL", "")
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    run_id = os.environ.get("GITHUB_RUN_ID", "")
    if server and repo and run_id:
        data["run"] = f"{server}/{repo}/actions/runs/{run_id}"
    # Promoted pins the commits of an earlier Latest run; point at that run.
    if os.environ.get("SOURCE_RUN_URL"):
        data["run"] = os.environ["SOURCE_RUN_URL"]
    # Keep the pins of the kernel that was not built this time.
    mzggr = {k: v for k, v in old.items() if k not in ("note", "updated", "run", *NESTED)}
    nested = {k: old[k] for k in NESTED if old.get(k)}
    for path in sources_paths:
        src = load_sources(path)
        source = kernel_of(src)
        if source in NESTED:
            nested[source] = pins(src, load_conf(source))
            nested[source]["run"] = data["run"]
        else:
            mzggr = pins(src, load_conf("mzggr"))
    data.update(mzggr)
    data.update(nested)
    Path(verified_path).write_text(json.dumps(data, indent=2) + "\n")
    print(json.dumps(data, indent=2))


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "resolve":
        resolve()
    elif len(sys.argv) >= 4 and sys.argv[1] == "promote":
        promote(sys.argv[2], *sys.argv[3:])
    else:
        sys.exit(__doc__)
