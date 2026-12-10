#!/usr/bin/env python3
"""The test fixes of this repo, and what the "Test fixes" box may contain.

A test fix is a change that has not booted on a real phone yet. It is in the
repo, but a build only has it when it is asked for (TEST_FIXES).

  test_fixes.py "<text of the Test fixes box>"   prints the fix names
  test_fixes.py --list                           prints the table

The box takes, separated by spaces or commas, any mix of:
  - a fix name:        app-control
  - all:               every fix that may be picked that way (see BY_NAME_ONLY)
  - a commit of this repo that added a fix, as
      full SHA         7c9d5223a09653192d1c00e7fdb5c7dd223d2ee0
      short SHA        7c9d522            (7 characters or more)
      commit link      https://github.com/<owner>/<repo>/commit/7c9d522...
    A commit stands for every fix it added.

When a new test fix is added to the repo, add it to FIXES with the commit
that added it (and later commits that changed it), or the commit forms will
not know it.
"""
import re
import sys

# name: (what it is, commits that added or changed it)
FIXES = {
    "kpti": ("KPTI on (Meltdown protection); hangs at boot",
             ["7c9d5223a09653192d1c00e7fdb5c7dd223d2ee0"]),
    "app-control": ("the kernel control the companion app talks to (/proc/<pid>/a325x_ctl)",
                    ["5241be28f92ccd3795230489e978a1a1ec536a83",
                     "cf87e8633abd8aa931119882efc0d474b05f8632"]),
}
# Fixes that have booted on a phone and are part of every build now. Their
# names and commits are still understood, so an old habit gives a note
# instead of an error.
PROVEN = {
    "ip-list": ("IPv4 list receive path delivers each packet once (build 171)",
                ["731da43b8f48e6aae6196464d8a3e02c1283617c"]),
    "wifi-gro": ("WiFi packets held for GRO are delivered when the throughput drops (run 173)",
                 ["731da43b8f48e6aae6196464d8a3e02c1283617c", "5cd6b10bf3ebc29aa269627afce4b574ed219879"]),
    "susfs-hooks": ("four SUSFS hooks that were not ported correctly to 4.14 (run 173)",
                    ["a22cf1e95659f1975ba663cca0c46d3c6a7c8d51"]),
    "config": ("nl80211 testmode on, nf_tables off, slab freelist hardening (run 173)",
               ["7c9d5223a09653192d1c00e7fdb5c7dd223d2ee0"]),
    "gpu-floor": ("GPU floor as a frequency, adjustable, Valhall build (run 173)",
                  ["f824f336e33d28889f841851a88b618f1f7f2400"]),
}
# Fixes that only their own name turns on: "all" and a commit leave them out.
# kpti: hangs at boot (see configs/test-kpti.config). Its commit also added
# "config", so that commit must not bring it along.
BY_NAME_ONLY = {"kpti": "it hangs at boot"}

ORDER = list(FIXES)
SHA_RE = re.compile(r"^[0-9a-f]{7,40}$")
URL_RE = re.compile(r"^https?://github\.com/[^/\s]+/[^/\s]+/commits?/([0-9a-fA-F]{7,40})(?:[/?#].*)?$")


class BadTestFix(ValueError):
    pass


def resolve(text):
    """(names in table order, notes) for the text of the Test fixes box."""
    names, notes = set(), []
    for token in re.split(r"[\s,;]+", (text or "").strip()):
        if not token:
            continue
        low = token.lower()
        if low in FIXES:
            names.add(low)
            continue
        if low in PROVEN:
            notes.append(f"{low} is in every build now, no need to ask for it.")
            continue
        if low == "all":
            names |= {n for n in FIXES if n not in BY_NAME_ONLY}
            for n, why in BY_NAME_ONLY.items():
                notes.append(f"all: {n} is left out ({why}); write {n} to add it.")
            continue
        m = URL_RE.match(token)
        sha = m.group(1).lower() if m else (low if SHA_RE.match(low) else "")
        if not sha:
            raise BadTestFix(f"'{token}' is not a fix name, a commit SHA or a commit link. "
                             f"Fix names: {' '.join(ORDER)} (or all).")
        everything = dict(PROVEN, **FIXES)
        full = sorted({c for _, commits in everything.values() for c in commits if c.startswith(sha)})
        if len(full) > 1:
            raise BadTestFix(f"commit '{sha}' fits more than one commit; write more characters.")
        if not full:
            known = ", ".join(f"{c[:7]} ({' '.join(n for n in ORDER if c in FIXES[n][1])})"
                              for c in dict.fromkeys(c for n in ORDER for c in FIXES[n][1]))
            raise BadTestFix(f"commit '{sha[:12]}' did not add a test fix. Commits that did: {known}.")
        added = [n for n in ORDER if full[0] in FIXES[n][1]]
        for n in PROVEN:
            if full[0] in PROVEN[n][1]:
                notes.append(f"commit {full[0][:7]}: {n} is in every build now.")
        for n in added:
            if n in BY_NAME_ONLY:
                notes.append(f"commit {full[0][:7]}: {n} is left out ({BY_NAME_ONLY[n]}); write {n} to add it.")
            else:
                names.add(n)
        notes.append(f"commit {full[0][:7]} = {' '.join(n for n in added if n not in BY_NAME_ONLY) or 'nothing'}")
    return [n for n in ORDER if n in names], notes


def main(argv):
    if argv[1:] == ["--list"]:
        print("Test fixes (only built on request):")
        for n in ORDER:
            what, commits = FIXES[n]
            mark = "  (by name only)" if n in BY_NAME_ONLY else ""
            print(f"  {n:12} {' '.join(c[:7] for c in commits):16} {what}{mark}")
        print("Proven, in every build:")
        for n, (what, commits) in PROVEN.items():
            print(f"  {n:12} {' '.join(c[:7] for c in commits):16} {what}")
        return 0
    try:
        names, notes = resolve(" ".join(argv[1:]))
    except BadTestFix as err:
        print(f"::error::test_fixes: {err}", file=sys.stderr)
        return 1
    for note in notes:
        print(f"test_fixes: {note}", file=sys.stderr)
    print(" ".join(names))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
