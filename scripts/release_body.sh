#!/usr/bin/env bash
# Writes the release notes of a release into <out.md>.
#
#   release_body.sh <release folder> <tag prefix> <type> <this tag> <out.md>
#
# <release folder> has sources.json, build-info.txt (the first kernel, usually
# Aigis with BakaSU), sources-<kernel>.json + build-info-<kernel>.txt for the
# second root flavor (Aigis with xxKSU) when it was built, and files named
# like the release ZIPs (only the names are used).
# <type> Release: "what's new" since the previous full Release.
# <type> Pre-release: since the previous release of any kind.
# The previous release must use the same kernel repo, otherwise it is a first release.
set -euo pipefail
dir=$1 prefix=$2 type=$3 this=$4 out=$5
here=$(cd "$(dirname "$0")" && pwd)
if [[ "$type" == Release ]]; then only='select(.isPrerelease | not) |'; else only=; fi
prev=$(gh release list --repo "$GITHUB_REPOSITORY" --exclude-drafts --limit 100 --json tagName,isPrerelease \
  --jq "[.[] | $only .tagName | select(test(\"^$prefix-[0-9]{8}-[0-9]+\$\")) | select(. != \"$this\")][0] // \"\"")
prev_json=-
tmp=$(mktemp -d)
if [[ -n "$prev" ]] && gh release download "$prev" --repo "$GITHUB_REPOSITORY" --pattern sources.json --dir "$tmp" 2>/dev/null; then
  echo "Previous ${type/Pre-release/release}: $prev"
  prev_json=$tmp/sources.json
  if ! python3 -c 'import json,sys; k=lambda s: s.get("source") or ("aigis" if "aigis" in s["kernel"]["repo"].lower() else "mzggr"); a,b=(k(json.load(open(p))) for p in sys.argv[1:]); sys.exit(a!=b)' "$dir/sources.json" "$prev_json"; then
    echo "The previous release used another kernel; this is the first one with this kernel."
    prev_json=-
  fi
else
  echo "No previous release with sources.json; this is the first one."
fi
# info_of <kernel>: the build-info file of that kernel in this release.
info_of() {
  local f
  for f in "$dir"/sources*.json; do
    if [[ "$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(s.get("source") or ("aigis" if "aigis" in s["kernel"]["repo"].lower() else "mzggr"))' "$f")" == "$1" ]]; then
      b=$(basename "$f" .json); echo "build-info${b#sources}.txt"; return
    fi
  done
  echo build-info.txt
}
python3 "$here/release_notes.py" notes "$dir/sources.json" "$prev_json" "$dir/build-info.txt" "$out"
# Second root flavor (xxKSU): its own root section and build info, compared
# with the same flavor in the previous release.
for f in "$dir"/sources-*.json; do
  [[ -f "$f" ]] || continue
  b=$(basename "$f"); sfx=${b#sources}; sfx=${sfx%.json}
  pf=-
  if [[ "$prev_json" != - ]] && gh release download "$prev" --repo "$GITHUB_REPOSITORY" --pattern "$b" --dir "$tmp" 2>/dev/null; then
    pf=$tmp/$b
  fi
  python3 "$here/release_notes.py" flavor "$f" "$pf" "$dir/build-info$sfx.txt" "$out"
done
shopt -s nullglob
{
  echo
  echo "## Files in this release"
  if compgen -G "$dir/NoMount-*.zip" >/dev/null || compgen -G "$dir/*-Companion-*.zip" >/dev/null; then
    # A pre-release from before 2026-12-08 still has the module ZIPs.
    echo "The kernel ZIP already carries its NoMount module (installed or replaced when you flash, see docs/flashing.md)."
  else
    mods="the NoMount module made for it (NoMount itself is built into the kernel)"
    grep -qs '^Companion module: not included' "$dir/build-info.txt" || mods="$mods and the companion module"
    echo "Every kernel ZIP carries $mods, and installs them when you flash (see docs/flashing.md). The module ZIPs on their own are only in the Actions artifacts of the build."
  fi
  for z in "$dir"/*.zip; do
    n=$(basename "$z")
    case "$n" in
      NoMount-*) echo "- \`$n\`: the same NoMount module as a separate ZIP (for the manager)" ;;
      *-Companion-*) echo "- \`$n\`: the companion module (power plans, settings, logs; WebUI in the root manager). Every kernel ZIP installs it already; this is the same module as a separate ZIP" ;;
      *-xxKSU-*-vgpu*.zip) echo "- \`$n\`: Aigis kernel (SlamZDank) with xxKSU, Valhall GPU, drivers module included (details: $(info_of aigis-xxksu))" ;;
      *-xxKSU-*.zip) echo "- \`$n\`: Aigis kernel (SlamZDank) with xxKSU (details: $(info_of aigis-xxksu))" ;;
      *-vgpu*.zip) echo "- \`$n\`: Aigis kernel (SlamZDank) with BakaSU, Valhall GPU, drivers module included (details: $(info_of aigis-bakasu))" ;;
      *) echo "- \`$n\`: Aigis kernel (SlamZDank) with BakaSU (details: $(info_of aigis-bakasu))" ;;
    esac
  done
} >> "$out"
shopt -s nullglob
apks=("$dir"/*.apk)
if ((${#apks[@]})); then
  {
    echo
    echo "## Manager apps"
    if [[ -f "$dir/manager-bakasu.json" || -f "$dir/manager-xxksu.json" ]]; then
      python3 - "$dir" <<'PY2'
import json, os, sys
d = sys.argv[1]
if os.path.exists(os.path.join(d, "manager-bakasu.json")):
    m = json.load(open(os.path.join(d, "manager-bakasu.json")))
    print(f"- `{m['apk']}`: BakaSU manager, from the BakaSU build [{m['tag']}]({m['url']}) of the same BakaSU "
          f"commit `{m['commit'][:12]}` as the kernel. Install it to manage root.")
if os.path.exists(os.path.join(d, "manager-xxksu.json")):
    m = json.load(open(os.path.join(d, "manager-xxksu.json")))
    print(f"- `{m['apk']}`: xxKSU manager, from [{m['tag']}]({m['url']}). Install it to manage root on the xxKSU kernel.")
PY2
    else
      for a in "${apks[@]}"; do echo "- \`$(basename "$a")\`: KernelSU manager. Install it to manage root."; done
    fi
  } >> "$out"
fi
# GPL-2.0: say where the complete source of the kernels in this release is.
python3 - "$dir" >> "$out" <<'PY3'
import json, os, sys
d = sys.argv[1]
print("\n## Source code (GPL-2.0)")
print("The kernels are built from these exact commits, with the patches and build scripts of this repo at the commit below:")
seen = set()
labels = {
    "aigis": "Main kernel: Aigis",
    "aigis-bakasu": "Main kernel: Aigis (BakaSU)",
    "aigis-xxksu": "Main kernel: Aigis (xxKSU)",
    "mzggr": "Alt. kernel: mzggr",
}
for name in sorted(n for n in os.listdir(d) if n.startswith("sources") and n.endswith(".json")):
    s = json.load(open(os.path.join(d, name)))
    kernel = s.get("source") or ("aigis" if "aigis" in s["kernel"]["repo"].lower() else "mzggr")
    label = labels.get(kernel, kernel)
    parts = [(label, s["kernel"]), (s.get("root") or "Root module", s.get("ksu") or s.get("xxksu")), ("SUSFS patch", s["susfs"]), ("This repo (patches, build scripts)", s.get("build_repo"))]
    for what, x in parts:
        if not x or (what, x["commit"]) in seen:
            continue
        seen.add((what, x["commit"]))
        repo = x["repo"].removesuffix(".git").rstrip("/")
        print(f"- {what}: [{repo.split('github.com/')[-1]} @ `{x['commit'][:12]}`]({repo}/tree/{x['commit']})")
# NoMount commit: from the module named in build-info.txt ("...-n6849f00a.zip").
import re
nm = None
try:
    m = re.search(r"NoMount module in this ZIP.*?\bNoMount-\S*-n([0-9a-f]{7,})\.zip", open(os.path.join(d, "build-info.txt")).read())
    nm = m and m.group(1)
except OSError:
    pass
if nm:
    print(f"- NoMount: [maxsteeel/nomount @ `{nm}`](https://github.com/maxsteeel/nomount/tree/{nm})")
else:
    print("- NoMount: [maxsteeel/nomount](https://github.com/maxsteeel/nomount) (commit in build-info.txt)")
print(f"\nLicenses: see [docs/licenses.md](https://github.com/{os.environ.get('GITHUB_REPOSITORY') or 'Najip/KernelSU_SUSFS_Samsung_SM-A325X'}/blob/main/docs/licenses.md).")
PY3
rm -rf "$tmp"
