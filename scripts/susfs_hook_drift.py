#!/usr/bin/env python3
"""Report SUSFS hook drift between Jack's 4.14 patch and this kernel tree.

Jack's susfs_patch_to_4.14.patch carries two things: the SUSFS core
(fs/susfs.c and its two headers), which this build takes from him on every
run, and the hooks in the rest of the kernel (fs/namei.c, fs/proc/fd.c, ...),
which this build does NOT take from him: the tree keeps its own copy of the
hooks, added by patches/base/. So when Jack fixes or adds a hook, nothing
here notices, and the tree silently stays on the old code. That is how the
four bugs fixed by patches/susfs/0002-fix-4.14-port.patch got in.

This script lists every line Jack's patch adds outside the core files that
is not found in the tree. Most of those are harmless (this tree has newer
backports, so some hooks are written differently); the harmless ones are
kept in a baseline file. Only lines that are NOT in the baseline are
reported: they are new or changed hooks in Jack's patch that somebody
should look at and either port or accept.

  susfs_hook_drift.py <jack.patch> <kernel tree> <baseline> <report> [--update]

--update rewrites the baseline with what is missing now (after a review).
The exit code is always 0: drift is a warning, never a failed build.
"""
import os
import sys

CORE = {"fs/susfs.c", "include/linux/susfs.h", "include/linux/susfs_def.h"}
# Lines that carry no meaning on their own.
NOISE = {"{", "}", "#else", "#endif", "/*", "*/", "*"}


def jack_hook_lines(patch):
    """file -> the stripped lines Jack's patch adds to it (core files left out)."""
    added, cur = {}, None
    with open(patch, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if line.startswith("diff --git "):
                cur = line.split()[2][2:]
                continue
            if cur is None or cur in CORE:
                continue
            if line.startswith("+") and not line.startswith("+++"):
                text = line[1:].strip()
                if text and text not in NOISE and len(text) > 3:
                    added.setdefault(cur, []).append(text)
    return added


def missing_lines(added, tree):
    """The (file, line) pairs of Jack's hooks that the tree does not have."""
    missing = set()
    for path, lines in added.items():
        full = os.path.join(tree, path)
        if not os.path.exists(full):
            missing.add((path, "<file not in the tree>"))
            continue
        with open(full, encoding="utf-8", errors="replace") as fh:
            have = {l.strip() for l in fh}
        for text in lines:
            if text not in have:
                missing.add((path, text))
    return missing


def read_baseline(path):
    known = set()
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.rstrip("\n")
                if line and not line.startswith("#") and "\t" in line:
                    f, text = line.split("\t", 1)
                    known.add((f, text))
    return known


def main():
    args = [a for a in sys.argv[1:] if a != "--update"]
    update = "--update" in sys.argv[1:]
    if len(args) != 4:
        print(__doc__)
        return 0
    patch, tree, baseline_path, report_path = args

    missing = missing_lines(jack_hook_lines(patch), tree)
    known = read_baseline(baseline_path)

    if update:
        # Keep lines accepted for the other root flavor too: the two base
        # patches differ a little, and one baseline serves both.
        keep = known | missing
        with open(baseline_path, "w", encoding="utf-8") as fh:
            fh.write("# Hook lines of Jack's susfs_patch_to_4.14.patch that this tree does not\n")
            fh.write("# have word for word, reviewed and accepted (the tree does the same thing\n")
            fh.write("# another way). Written by scripts/susfs_hook_drift.py --update.\n")
            fh.write("# Format: file<TAB>line\n")
            for f, text in sorted(keep):
                fh.write(f"{f}\t{text}\n")
        print(f"SUSFS hook baseline updated: {len(keep)} accepted lines")
        return 0

    new = sorted(missing - known)
    with open(report_path, "w", encoding="utf-8") as fh:
        fh.write(f"Jack's hook lines not in the tree: {len(missing)} "
                 f"({len(missing) - len(new)} accepted, {len(new)} new)\n")
        for f, text in new:
            fh.write(f"NEW  {f}: {text}\n")
    if new:
        files = sorted({f for f, _ in new})
        # ::warning:: shows up on the GitHub Actions run page.
        print(f"::warning::SUSFS hook drift: Jack's patch has {len(new)} hook line(s) "
              f"this tree lacks, in {', '.join(files)}. See susfs-hook-drift.txt.")
        for f, text in new[:40]:
            print(f"  NEW  {f}: {text}")
        if len(new) > 40:
            print(f"  ... and {len(new) - 40} more (full list in the report)")
    else:
        print(f"SUSFS hooks: no drift from Jack's patch ({len(missing)} accepted differences)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
