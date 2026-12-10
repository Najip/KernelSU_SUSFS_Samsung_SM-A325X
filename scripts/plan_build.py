#!/usr/bin/env python3
"""Plan a Build Kernel run: which kernels are built, with which commits.

  plan_build.py

Environment (set by the workflow's pick job):
  ROOT_FLAVOR    the "Root flavor" choice: "Both (BakaSU + xxKSU)", BakaSU,
                 xxKSU, or "No root" (source aigis-noroot: the plain kernel,
                 no root module, no SUSFS, no NoMount; release type CI only)
  COMMIT_MODE    Latest, Verified or Promoted
  NM_ONLY        true = NoMount module only
  REUSE          (Upstream check) JSON, per kernel {"mode": kernel|nomount|reuse,
                 "run": <run id or run link>}: kernel = build it; nomount = keep
                 the kernel files of that run and build only NoMount (from its
                 kernel kit); reuse = keep all its files.
                 By hand also just a run link or number (= auto: keep the
                 kernel, and keep its NoMount module too when it has one from
                 the chosen NoMount branch, else build one), "nomount <run link>"
                 (always build a new NoMount) or "all <run link>" (= auto).
  NOMOUNT_MODE, NOMOUNT_REF, NETWORK_FIX,
  TEST_FIXES     fixes not yet proven on a phone: fix names, "all", or a
                 commit (SHA, short SHA or link) that added one, see
                 test_fixes.py; only with release type CI
  VALHALL_GPU, AIGIS_COMPILER, BRANCH

Writes to $GITHUB_OUTPUT:
  app           true when the companion app is built and bundled: a kernel
                built now has the control it talks to (test fix app-control)
  matrix        JSON list for the build job, one entry per kernel that has
                work to do (source, commits, hook "inline", network fix,
                kit_id, kernel_release, build_nomount, first)
  build_any     true when the build job has anything to do
  build_kernel  true when kernel ZIPs are built (not Promoted / NoMount only)
  promote_ok    true for a Promoted run that found a Latest build
  sources       the kernels of this run: "aigis-bakasu"
  bakasu_ref, bakasu_branch  BakaSU commit / branch of Aigis BakaSU (empty
                when it is not in this run): its manager APK must match it
  xxksu_ref, xxksu_fallback_ref  xxKSU commit of a kernel built now and the
                last good xxKSU used when it does not build (empty = none)
  source_run, source_url, checkout_sha  (Promoted)
  collect_sources, collect_runs  kernels whose files come from an earlier run
                (Promoted, reuse) and that run per kernel (JSON)
"""
import json
import re
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import test_fixes


def bad(rid):
    """Why run rid must never be used again (configs/bad-runs.txt), or ''.
    A run that built fine can still give a kernel that does not boot."""
    for base in (Path.cwd(), Path(__file__).resolve().parents[1]):
        path = base / "configs" / "bad-runs.txt"
        if path.exists():
            for line in path.read_text(encoding="utf-8").splitlines():
                num, _, why = line.split("#", 1)[0].strip().partition(" ")
                if num == str(rid):
                    return why.strip() or "marked bad"
            return ""
    return ""

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
REF_KEYS = ("kernel_ref", "ksu_ref", "susfs_ref", "kernel_branch", "ksu_branch", "susfs_branch")


def fail(message):
    print(f"::error::{message}", file=sys.stderr)
    sys.exit(1)


def run(args, **env):
    """Runs a helper script and returns what it wrote to $GITHUB_OUTPUT."""
    with tempfile.NamedTemporaryFile("r", delete=False) as out:
        path = out.name
    full = dict(os.environ, **{k: str(v) for k, v in env.items()}, GITHUB_OUTPUT=path)
    code = subprocess.call([sys.executable, str(SCRIPTS / args[0]), *args[1:]], env=full)
    text = Path(path).read_text()
    os.unlink(path)
    if code:
        sys.exit(code)
    return dict(line.split("=", 1) for line in text.splitlines() if "=" in line)


def emit(pairs):
    lines = "".join(f"{k}={v}\n" for k, v in pairs.items())
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(lines)
    print(lines, end="")


def summary(text):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(text + "\n")


RUN_RE = re.compile(r"(?:github\.com/([^/\s]+/[^/\s]+)/actions/runs/)?(\d{6,})")


def run_of(value, repo):
    """Run id from a run number or a pasted run link (.../actions/runs/<id>[/job/...])."""
    m = RUN_RE.search(str(value))
    if not m:
        fail(f"reuse: '{value}' is not a run link or run number.")
    if m.group(1) and repo and m.group(1).lower() != repo.lower():
        fail(f"reuse: that run is from {m.group(1)}, not {repo}.")
    return m.group(2)


def parse_reuse(text, sources, repo):
    """The reuse box: JSON (Upstream check), or a run link / number by hand."""
    text = text.strip()
    if not text:
        return {}
    if text.startswith("{"):
        plan = json.loads(text)
        for v in plan.values():
            if v.get("run"):
                v["run"] = run_of(v["run"], repo)
        return plan
    mode = "auto"
    word = text.split()[0].lower()
    if word in ("all", "reuse", "auto", "nomount"):
        mode = "nomount" if word == "nomount" else "auto"
        text = text[len(word):]
    rid = run_of(text, repo)
    summary(f"reuse: keep the kernel of run {rid}, " + ("build a new NoMount module" if mode == "nomount"
            else "and its NoMount module when it fits (else build one)"))
    return {src: {"mode": mode, "run": rid} for src in sources}


def main():
    e = os.environ
    flavor = e.get("ROOT_FLAVOR", "Both (BakaSU + xxKSU)")
    noroot = flavor == "No root"
    if noroot:
        # The plain kernel. Not published yet and never mixed with the root
        # kernels: its files stay on the run page until it is proven.
        if e.get("RELEASE_TYPE", "CI") != "CI":
            fail("No root is a new flavor: use release type CI (its files stay on the run page).")
        if e.get("COMMIT_MODE", "Latest") != "Latest":
            fail("No root has no verified commits yet: use commit mode Latest.")
        if e.get("NM_ONLY") == "true" or e.get("REUSE", "").strip():
            fail("No root has no NoMount module and keeps no earlier files: untick NoMount only and leave the reuse box empty.")
        sources = ["aigis-noroot"]
    elif e.get("RELEASE_TYPE") == "Release" or flavor.startswith("Both"):
        sources = ["aigis-bakasu", "aigis-xxksu"]
    elif flavor == "xxKSU":
        sources = ["aigis-xxksu"]
    else:
        sources = ["aigis-bakasu"]
    mode = e.get("COMMIT_MODE", "Latest")
    nm_only = e.get("NM_ONLY") == "true"
    # Names, "all" or commits are turned into fix names here, once; the build
    # job gets the names (matrix test_fixes). A typing mistake stops the run:
    # it would otherwise give a normal kernel that looks tested.
    try:
        test, test_notes = test_fixes.resolve(e.get("TEST_FIXES", ""))
    except test_fixes.BadTestFix as err:
        fail(f"test_fixes: {err}")
    os.environ["TEST_FIXES"] = " ".join(test)
    if test and e.get("RELEASE_TYPE", "CI") != "CI":
        fail("test_fixes builds a kernel that may not boot: use release type CI (files stay on the run page).")
    if test and (mode == "Promoted" or e.get("REUSE", "").strip()):
        fail("test_fixes needs a new kernel build: not with Promoted or the reuse box.")
    if test:
        summary(f"### TEST BUILD\nFixes not yet proven on a phone: {' '.join(test)}. Keep a working kernel ZIP ready in recovery.\n")
    for note in test_notes:
        print(f"test_fixes: {note}")
        summary(f"- {note}")
    nomount_mode = e.get("NOMOUNT_MODE", "lkm")
    nomount_ref = e.get("NOMOUNT_REF", "master")
    out = {"sources": " ".join(sources), "promote_ok": "false", "source_run": "", "source_url": "", "app": "false",
           "checkout_sha": e.get("GITHUB_SHA", ""), "build_kernel": "false",
           "collect_sources": "", "collect_runs": "{}"}
    entries = []
    reuse = parse_reuse(e.get("REUSE", ""), sources, e.get("GITHUB_REPOSITORY", ""))

    if mode == "Promoted":
        found = run(["promoted_source.py", "find"], SOURCES=" ".join(sources))
        if found.get("found") != "true":
            # find already printed the warning; nothing else runs.
            emit(dict(out, matrix="[]", build_any="false"))
            return
        out.update(promote_ok="true", source_run=found["source_run"], source_url=found["source_url"],
                   collect_sources=" ".join(sources),
                   collect_runs=json.dumps({s: str(found["source_run"]) for s in sources}, separators=(",", ":")))
        summary(f"### Promoted from {found['source_url']}\n{found.get('source_title', '')}\n")
        subprocess.check_call([sys.executable, str(SCRIPTS / "promoted_source.py"), "download",
                               found["source_run"], "source"])
        for src in sources:
            info = run(["promoted_source.py", "inspect", f"source/{src}"])
            out["checkout_sha"] = info.get("build_sha") or out["checkout_sha"]
            # Reuse the module of the Latest run when it was built from the chosen branch.
            build_nm = nomount_mode == "lkm" and info.get("nomount_branch") != nomount_ref
            kit = ""
            if build_nm:
                kit = run(["kernel_kit.py", "in-run", found["source_run"]], KERNEL_SOURCE=src).get("kit_id", "")
            entries.append({
                "source": src, **{k: info.get(k, "") for k in REF_KEYS},
                "ksu_hook": info.get("hook", "manual"), "perf_tuning": info.get("tuning", "false"),
                "network_fix": info.get("network_fix", "true"), "kernel_release": info.get("kernel_release", ""),
                "test_fixes": info.get("test_fixes", ""),
                "valhall_gpu": info.get("valhall_gpu", "false"),
                "kernel_tag": info.get("kernel_tag", ""),
                "kit_id": kit, "build_nomount": str(build_nm).lower(), "build_kernel": "false",
            })
            summary(f"{src}: NoMount {'built now' + (' from the saved kernel kit' if kit else '') if build_nm else ('not included' if nomount_mode == 'no' else 'taken from that run')}")
    else:
        kernel = not nm_only
        out["build_kernel"] = str(kernel).lower()
        if nm_only:
            # Tree ids for the kit key.
            subprocess.call(["git", "-C", str(ROOT), "fetch", "-q", "--depth=1", "origin", e.get("GITHUB_SHA", "HEAD")])
        kept = {}
        for src in sources:
            want = reuse.get(src, {"mode": "kernel"})
            if want["mode"] in ("nomount", "reuse", "auto"):
                # Upstream check: this kernel had no update; keep its files.
                rid = str(want["run"])
                if bad(rid):
                    fail(f"Run {rid} is marked bad ({bad(rid)}): its kernel is not reused.")
                subprocess.check_call([sys.executable, str(SCRIPTS / "promoted_source.py"), "download", rid, f"source-{src}"],
                                      env=dict(os.environ, ONLY=src))
                info = run(["promoted_source.py", "inspect", f"source-{src}/{src}"])
                if not info.get("kernel_release"):
                    fail(f"Run {rid} has no {src} kernel files left; build it instead.")
                if info.get("test_fixes") and e.get("RELEASE_TYPE", "CI") != "CI":
                    fail(f"Run {rid} is a test build ({info['test_fixes']}): it is not published.")
                build_nm = want["mode"] == "nomount"
                if want["mode"] == "auto":
                    # Keep the run's NoMount module when it has one from the chosen branch.
                    has = info.get("has_nomount") == "true" and info.get("nomount_branch") == nomount_ref
                    build_nm = nomount_mode == "lkm" and not has
                    summary(f"{src}: run {rid} " + (f"has a NoMount {nomount_ref} module, kept" if has else
                            f"has no NoMount {nomount_ref} module (it has: {info.get('nomount_branch') or 'none'}), building one"))
                kit = run(["kernel_kit.py", "in-run", rid], KERNEL_SOURCE=src).get("kit_id", "") if build_nm else ""
                kept[src] = rid
                entries.append({
                    "source": src, **{k: info.get(k, "") for k in REF_KEYS},
                    "ksu_hook": info.get("hook", "manual"), "perf_tuning": info.get("tuning", "false"),
                    "network_fix": info.get("network_fix", "true"), "kernel_release": info.get("kernel_release", ""),
                "test_fixes": info.get("test_fixes", ""),
                    "valhall_gpu": info.get("valhall_gpu", "false"), "kernel_tag": info.get("kernel_tag", ""),
                    "kit_id": kit, "build_nomount": str(build_nm).lower(), "build_kernel": "false",
                    "checkout_sha": info.get("build_sha", ""),
                })
                summary(f"{src}: no update, kernel files kept from run {rid}; NoMount "
                        + ("built now" + (" from its kernel kit" if kit else "") if build_nm else "kept too"))
                continue
            refs = run(["resolve_commits.py", "resolve"], KERNEL_SOURCE=src)
            kit = ""
            hook = "inline" if src == "aigis-bakasu" else "manual"
            if nm_only:
                key_env = dict(KERNEL_SOURCE=src, NOMOUNT_PART="separate", KSU_HOOK=hook,
                               KERNEL_REF=refs["kernel_ref"], KSU_REF=refs["ksu_ref"], SUSFS_REF=refs["susfs_ref"])
                full = dict(os.environ, **key_env)
                k = subprocess.check_output([sys.executable, str(SCRIPTS / "kernel_kit.py"), "key"],
                                            env=full, text=True).strip()
                print(f"{src} kit key: {k}")
                kit = run(["kernel_kit.py", "find", k]).get("kit_id", "")
                summary(f"{src}: NoMount " + ("built from the saved kernel kit (no kernel compile)." if kit
                                              else "no kernel kit found, the kernel is compiled once to match it."))
            entries.append({
                "source": src, **{k: refs.get(k, "") for k in REF_KEYS},
                # xxKSU: its last good (stable) release, used when the newest does not build.
                "ksu_fallback_ref": refs.get("ksu_fallback_ref", ""),
                "ksu_hook": hook, "perf_tuning": "false",
                "network_fix": e.get("NETWORK_FIX", "true"), "kernel_release": "",
                "valhall_gpu": e.get("VALHALL_GPU", "false"),
                "kernel_tag": e.get("KERNEL_TAG", ""),
                # No root: nothing could load a NoMount module.
                "kit_id": kit, "build_nomount": str(nomount_mode == "lkm" and src != "aigis-noroot").lower(),
                "build_kernel": str(kernel).lower(),
                "test_fixes": " ".join(test),
            })
        if kept:
            out.update(collect_sources=" ".join(kept), collect_runs=json.dumps(kept, separators=(",", ":")))

    for x in entries:
        x["ksu_hook"] = {"aigis-bakasu": "inline", "aigis-noroot": "none"}.get(x["source"], "manual")
        # Kept kernels: the test fixes that kernel was built with (its kit key).
        x.setdefault("test_fixes", "")
    matrix = [x for x in entries if x["build_kernel"] == "true" or x["build_nomount"] == "true"]
    for i, x in enumerate(matrix):
        x["first"] = "true" if i == 0 else "false"
        print(f"{x['source']}: kernel ZIP {x['build_kernel']}, NoMount LKM build {x['build_nomount']}, "
              f"kernel kit {x['kit_id'] or 'none'}")
    # Manager apps of this run: BakaSU (from same commit) and/or xxKSU (from Najip/xxKSU latest release).
    out["bakasu_ref"] = next((x["ksu_ref"] for x in entries if x["source"] == "aigis-bakasu"), "")
    out["bakasu_branch"] = next((x["ksu_branch"] for x in entries if x["source"] == "aigis-bakasu"), "")
    out["xxksu_manager"] = str(any(x["source"] == "aigis-xxksu" for x in entries)).lower()
    # xxKSU commit of the build (empty for kept files: their manager is the latest release)
    # and its fallback; the manager job gets the APK of both releases.
    xx = next((x for x in entries if x["source"] == "aigis-xxksu"), {})
    out["xxksu_ref"] = xx.get("ksu_ref", "") if xx.get("build_kernel") == "true" else ""
    out["xxksu_fallback_ref"] = xx.get("ksu_fallback_ref", "") if out["xxksu_ref"] else ""
    # The companion app is built and put into the kernel ZIPs when a kernel
    # built now has the control it talks to (test fix "app-control").
    out["app"] = str(any(x["build_kernel"] == "true" and "app-control" in x.get("test_fixes", "").split()
                         for x in entries)).lower()
    out["matrix"] = json.dumps(matrix, separators=(",", ":"))
    out["build_any"] = str(bool(matrix)).lower()
    emit(out)


if __name__ == "__main__":
    main()
