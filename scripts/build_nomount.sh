#!/usr/bin/env bash
# Builds the NoMount module for a kernel that has NoMount built in.
#
# NoMount has two parts: the driver in the kernel and the module (the "nm"
# tool, the boot scripts and the WebUI) that tells the driver what to do. The
# driver is compiled into the kernel (CONFIG_NOMOUNT=y, see prepare_sources.sh);
# this script makes the module that goes with it: no .ko and no loader, and
# from the same NoMount commit as the driver, so the "nm" tool and the driver
# always speak the same version. The kernel ZIP carries it (package_zip.sh,
# NM_ZIP) and installs it when it is flashed (anykernel/nomount-check.sh).
#
# Run after the kernel is compiled: reads the NoMount commit from
# $INFO_DIR/sources.json and the kernel ID from $OUT_DIR. Needs zig (as the C
# compiler for the nm tool).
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

command -v zig >/dev/null || { echo "zig is not installed" >&2; exit 1; }
read_nm() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['nomount'][sys.argv[2]])" "$INFO_DIR/sources.json" "$1"; }
repo=$(read_nm repo) || { echo "sources.json has no NoMount entry: is NoMount built into this kernel?" >&2; exit 1; }
sha=$(read_nm commit)
branch=$(read_nm branch)
grep -q '^CONFIG_NOMOUNT=y' "$OUT_DIR/.config" || { echo "NoMount is not built into this kernel" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
up=$work/nomount
git clone -q "$repo" "$up"
git -C "$up" checkout -q "$sha"
[[ "$(git -C "$up" rev-parse HEAD)" == "$sha" ]]
count=$(git -C "$up" rev-list --count HEAD)
[[ -f "$up/module/module.prop" && -f "$up/userspace/src/nm.c" ]] \
  || { echo "NoMount $sha has no module/module.prop or userspace/src/nm.c" >&2; exit 1; }
echo "NoMount module for the built-in driver: $repo $branch @ $sha ($count commits)"

# The nm tool, the same way NoMount's own CI builds it.
bin=$work/bin
mkdir -p "$bin"
cd "$up/userspace/src"
if grep -q '#include <unistd.h>' nm.h; then
  zig cc -target aarch64-linux -Oz -mcmodel=tiny -static -ffreestanding -fno-unwind-tables -fno-ident \
    -Wno-invalid-noreturn -mllvm -enable-machine-outliner=always nm.c -o "$bin/nm-arm64"
  zig cc -target arm-linux -Oz -static -ffreestanding -fno-unwind-tables -fno-ident -Wno-invalid-noreturn \
    -ffunction-sections -fdata-sections -Wl,--gc-sections nm.c -o "$bin/nm-arm"
else
  zig cc -target aarch64-linux -Oz -mcmodel=tiny -static -nostdlib -ffreestanding -fno-unwind-tables \
    -fno-ident -Wno-invalid-noreturn -mllvm -enable-machine-outliner=always -Wl,--entry=_start nm.c -o "$bin/nm-arm64"
  zig cc -target arm-linux -Oz -static -nostdlib -ffreestanding -fno-unwind-tables -fno-ident -Wno-invalid-noreturn \
    -ffunction-sections -fdata-sections -Wl,--gc-sections -Wl,--entry=_start nm.c -o "$bin/nm-arm"
fi

mod=$work/module
cp -a "$up/module" "$mod"
mkdir -p "$mod/bin"
cp "$bin"/nm-arm64 "$bin"/nm-arm "$mod/bin/"
# Nothing of the loadable driver: no .ko, no loader.
rm -rf "$mod/lkm"
rm -f "$mod"/bin/lkmloader-*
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
base_ver=$(sed -n 's/^version=//p' "$mod/module.prop" | tr -d '\r ' | head -n1)
sed -i "s/^versionCode=.*/versionCode=${count}/" "$mod/module.prop"
sed -i "s/^version=.*/version=${base_ver} (${count}-${nshort}, built-in)/" "$mod/module.prop"
sed -i "s/^description=.*/& For the A325X kernel with NoMount built in, kernel ID ${kernel_id}./" "$mod/module.prop"
# No update check of its own: the "nm" tool must stay the version of the driver
# in the kernel, so NoMount is updated together with the kernel (a new kernel
# ZIP brings the module that matches it).
sed -i '/^updateJson=/d; /^kernelId=/d' "$mod/module.prop"
echo "kernelId=$kernel_id" >> "$mod/module.prop"

name="NoMount-${base_ver}-${branch}-builtin-${KVER}-${KERNEL_SOURCE}-k${kshort}-n${nshort}"
{
  echo "NoMount module for the A325X kernel with NoMount built in"
  echo "NoMount: $repo branch $branch @ $sha ($count commits)"
  echo "The driver is part of the kernel; this module has no .ko and no loader."
  echo "Built for kernel release: $(cat "$OUT_DIR/include/config/kernel.release")"
  echo "Built for kernel ID: $kernel_id"
  [[ -n "${GITHUB_RUN_ID:-}" ]] && echo "Workflow run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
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
