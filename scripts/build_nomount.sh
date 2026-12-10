#!/usr/bin/env bash
# Makes the NoMount module for a kernel that has NoMount built in.
#
# NoMount has two parts: the driver in the kernel and the module (the "nm"
# tool, the boot scripts and the WebUI) that tells the driver what to do. The
# driver is compiled into the kernel from the commit of a NoMount release
# (CONFIG_NOMOUNT=y, see prepare_sources.sh). The module is that same
# release's own module ZIP, downloaded from NoMount's releases (built by
# NoMount's CI, so nothing is compiled here), with the .ko files and the
# loader taken out: the "nm" tool and the driver are always the same release.
# The kernel ZIP carries it (package_zip.sh, NM_ZIP) and installs it when it
# is flashed (anykernel/nomount-check.sh).
#
# Run after the kernel is compiled: reads the NoMount release from
# $INFO_DIR/sources.json and the kernel ID from $OUT_DIR. Needs network
# (GitHub API: GH_TOKEN or GITHUB_TOKEN is used when set).
#
#   build_nomount.sh <output folder>
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=sources.conf
. "$ROOT/scripts/sources.conf"
dest=${1:?give the output folder}
mkdir -p "$dest"
dest=$(cd -- "$dest" && pwd)
: "${INFO_DIR:?}" "${OUT_DIR:?}" "${KERNEL_SOURCE:?}"
KVER=4.14

read_nm() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['nomount'].get(sys.argv[2]) or '')" "$INFO_DIR/sources.json" "$1"; }
repo=$(read_nm repo) || { echo "sources.json has no NoMount entry: is NoMount built into this kernel?" >&2; exit 1; }
sha=$(read_nm commit)
tag=$(read_nm release)
[[ -n "$tag" ]] || { echo "sources.json has no NoMount release" >&2; exit 1; }
grep -q '^CONFIG_NOMOUNT=y' "$OUT_DIR/.config" || { echo "NoMount is not built into this kernel" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
rel=$(python3 "$ROOT/scripts/nomount_release.py" resolve "$tag" "$repo")
field() { python3 -c 'import json,sys;print(json.loads(sys.argv[1])[sys.argv[2]])' "$rel" "$1"; }
[[ "$(field commit)" == "$sha" ]] \
  || { echo "NoMount release $tag is now at $(field commit), but the driver in this kernel is from $sha" >&2; exit 1; }
asset=$(field asset)
echo "NoMount module for the built-in driver: release $tag ($asset), $repo @ $sha"
curl -fsSL --retry 3 --retry-delay 5 -o "$work/release.zip" "$(field url)"
got=$(sha256sum "$work/release.zip" | cut -d' ' -f1)
want=$(field digest)
if [[ -n "$want" ]]; then
  [[ "$want" == "sha256:$got" ]] || { echo "NoMount $asset: sha256 $got, GitHub says $want" >&2; exit 1; }
  echo "NoMount $asset: sha256 $got (matches GitHub)"
else
  echo "NoMount $asset: sha256 $got (GitHub gave no digest to compare)"
fi
mod=$work/module
mkdir -p "$mod"
unzip -q "$work/release.zip" -d "$mod"
[[ -f "$mod/module.prop" && -f "$mod/bin/nm-arm64" ]] \
  || { echo "NoMount $asset has no module.prop or bin/nm-arm64" >&2; exit 1; }
grep -qx 'id=nomount' "$mod/module.prop" || { echo "NoMount $asset: module id is not nomount" >&2; exit 1; }
base_ver=$(sed -n 's/^version=//p' "$mod/module.prop" | tr -d '\r' | head -n1 | cut -d' ' -f1)
[[ "$base_ver" == "$tag" ]] || { echo "NoMount $asset: module.prop says $base_ver, release is $tag" >&2; exit 1; }
count=$(sed -n 's/^versionCode=//p' "$mod/module.prop" | tr -d '\r ' | head -n1)

# Nothing of the loadable driver: no .ko, no loader. Only the ARM nm tools.
rm -rf "$mod/lkm"
rm -f "$mod"/bin/lkmloader-* "$mod"/bin/nm-x86*
# Installed from the manager, NoMount's own installer finds the driver in the
# kernel and removes its lkm folder; only its loader move would complain that
# there is no loader. Make that move happen only when a loader is there.
sed -i 's|^mv "\$MODPATH/bin/lkmloader-\$ARCH_BIN" "\$MODPATH/lkm/lkmloader"$|[ -f "$MODPATH/bin/lkmloader-$ARCH_BIN" ] \&\& mkdir -p "$MODPATH/lkm" \&\& mv "$MODPATH/bin/lkmloader-$ARCH_BIN" "$MODPATH/lkm/lkmloader"|' "$mod/customize.sh"
sed -i 's|^set_perm "\$MODPATH/lkm/lkmloader" 0 0 0755$|[ -f "$MODPATH/lkm/lkmloader" ] \&\& set_perm "$MODPATH/lkm/lkmloader" 0 0 0755|' "$mod/customize.sh"
if grep -nE '^(mv|set_perm) .*lkmloader' "$mod/customize.sh"; then
  echo "::warning::NoMount's customize.sh still moves the loader unconditionally (lines above): installing this module from the manager prints a harmless error."
fi

kernel_id=$(bash "$ROOT/scripts/kernel_id.sh" "$OUT_DIR")
kshort=$(python3 -c "import json;print(json.load(open('$INFO_DIR/sources.json'))['kernel']['commit'][:8])")
nshort=${sha:0:8}
sed -i "s/^version=.*/version=${tag} (${count}-${nshort}, built-in)/" "$mod/module.prop"
sed -i "s/^description=.*/& For the A325X kernel with NoMount built in, kernel ID ${kernel_id}./" "$mod/module.prop"
# No update check of its own: the "nm" tool must stay the version of the driver
# in the kernel, so NoMount is updated together with the kernel (a new kernel
# ZIP brings the module that matches it).
sed -i '/^updateJson=/d; /^kernelId=/d' "$mod/module.prop"
echo "kernelId=$kernel_id" >> "$mod/module.prop"

name="NoMount-${tag}-release-builtin-${KVER}-${KERNEL_SOURCE}-k${kshort}-n${nshort}"
{
  echo "NoMount module for the A325X kernel with NoMount built in"
  echo "NoMount: $repo release $tag @ $sha ($count commits)"
  echo "From the release file: $asset (sha256 $got), .ko files and loader removed."
  echo "The driver is part of the kernel; this module has no .ko and no loader."
  echo "Built for kernel release: $(cat "$OUT_DIR/include/config/kernel.release")"
  echo "Built for kernel ID: $kernel_id"
  if [[ -n "${GITHUB_RUN_ID:-}" ]]; then echo "Workflow run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"; fi
} > "$mod/build-info.txt"
(cd "$mod" && zip -qr9 "$dest/$name.zip" .)
unzip -tq "$dest/$name.zip"
# Not "grep -q": see the note at the APK check in package_zip.sh.
list=$(unzip -Z1 "$dest/$name.zip")
for f in module.prop bin/nm-arm64 post-fs-data.sh metamount.sh; do
  grep -qx "$f" <<<"$list" || { echo "NoMount module has no $f" >&2; exit 1; }
done
if grep -E '\.ko$|lkmloader' <<<"$list"; then
  echo "NoMount module still has driver files (above): it must have none" >&2; exit 1
fi
echo "NoMount module: $dest/$name.zip"
