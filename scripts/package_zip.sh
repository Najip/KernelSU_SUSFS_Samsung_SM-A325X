#!/usr/bin/env bash
# Makes the flashable AnyKernel3 ZIP and build-info.txt.
#
#   KERNEL_DIR, OUT_DIR, INFO_DIR  same as the other scripts (required)
#   PACKAGE_DIR  where the ZIP and txt files go (required)
#   NM_ZIP       root kernels: the NoMount module built for this kernel
#                (scripts/build_nomount.sh); the ZIP installs it when flashed
# Prints nothing special; writes $PACKAGE_DIR/zip-name.txt with the ZIP name.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
. "$ROOT/scripts/sources.conf"
: "${KERNEL_DIR:?}" "${OUT_DIR:?}" "${INFO_DIR:?}" "${PACKAGE_DIR:?}"
IMAGE="$OUT_DIR/arch/arm64/boot/Image"
test -s "$IMAGE"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
ak3="$work/AnyKernel3"
if [[ -n "${AK3_FROM_TREE:-}" ]]; then
  # The kernel tree's own AnyKernel folder (its anykernel.sh, tools and
  # device names), as the Aigis CI packages it: only Image is added.
  [[ -f "$KERNEL_DIR/$AK3_FROM_TREE/anykernel.sh" ]] || { echo "No $AK3_FROM_TREE/anykernel.sh in the kernel tree" >&2; exit 1; }
  cp -a "$KERNEL_DIR/$AK3_FROM_TREE" "$ak3"
  rm -rf -- "$ak3/.git" "$ak3/.github" "$ak3"/Image* "$ak3"/zImage* "$ak3/dtbo.img" "$ak3/README.md"
  ak3_line="$AK3_FROM_TREE folder of the kernel tree (Image only)"
else
  echo "AK3_FROM_TREE is not set (the Aigis kernel packs with its own AnyKernel folder)" >&2; exit 1
fi

read_json() { python3 -c "import json,sys; d=json.load(open('$INFO_DIR/sources.json')); print(d$1)"; }
# The "No root" flavor (aigis-noroot): no root module and no SUSFS, so
# sources.json has neither, and the ZIP installs no root modules.
NOROOT=false
[[ "$ROOT_FLAVOR" == noroot ]] && NOROOT=true
if [[ "$NOROOT" == true ]]; then
  [[ "$(read_json '.get("flavor", "")')" == noroot ]] || { echo "sources.json is not of a no-root build" >&2; exit 1; }
  susfs= ksu_tag= ksu_ver=
else
  susfs=$(read_json '["susfs"]["version"]')
  ksu_tag=$(read_json '["ksu"].get("tag", "")')
  ksu_ver=$(read_json '["ksu"].get("ksu_version", "")')
fi
if [[ "$NOROOT" == true ]]; then
  root_ver=
elif [[ -n "$ksu_tag" && "$ksu_tag" != none && "$ksu_tag" != unknown ]]; then
  # v3.3.1-mojito-20261124-a6e6d9b6 -> v3.3.1-mojito, so the banner fits 42 columns.
  root_ver=$(sed -E 's/-[0-9]{8}-[0-9a-f]{7,}$//' <<<"$ksu_tag")
elif [[ -n "$ksu_ver" ]]; then
  root_ver="r${ksu_ver}"
else
  root_ver="Inline"
fi
kshort=$(read_json '["kernel"]["commit"][:8]')
# Root module (BakaSU or xxKSU): its short commit, b<sha> / x<sha> in the name.
# (The sources.json key "ksu" means the root module of the kernel.)
if [[ "$NOROOT" == true ]]; then
  xshort=; rletter=n
else
  xshort=$(read_json '["ksu"]["commit"][:8]')
  if [[ "$ROOT_FLAVOR" == xxksu ]]; then rletter=x; else rletter=b; fi
fi
repo_sha=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)
release=$(cat "$OUT_DIR/include/config/kernel.release")
# Kernel ID: the same for every build of this exact kernel; the NoMount module
# built for it carries the same ID (see scripts/kernel_id.sh).
kernel_id=$(bash "$ROOT/scripts/kernel_id.sh" "$OUT_DIR")
date=$(date -u +%Y%m%d)
suffix=
[[ "${VALHALL_GPU:-false}" == true ]] && suffix=$suffix-vgpu
[[ "${KERNEL_SOURCE%-*}" == aigis && "$KERNEL_TOOLCHAIN" == aosp ]] && suffix=$suffix-aospclang
# NoMount is built into every root kernel (the separate LKM is gone).
NOMOUNT_MODE=${NOMOUNT_MODE:-integrate}
[[ "$NOROOT" == true ]] && NOMOUNT_MODE=no
case "$NOMOUNT_MODE" in integrate|no) ;; *) echo "NOMOUNT_MODE=$NOMOUNT_MODE: NoMount is only built into the kernel now (integrate)" >&2; exit 1 ;; esac
# A build with test fixes is another kernel than the normal build of the same
# commits: its ZIP name says so.
test_names=$(python3 "$ROOT/scripts/test_fixes.py" "${TEST_FIXES:-}" 2>/dev/null || echo "${TEST_FIXES:-}")
[[ -n "${test_names// /}" ]] && suffix=$suffix-test
nm_line=
if [[ "$NOMOUNT_MODE" == integrate ]]; then
  nomount_line="built into the kernel ($(read_json '["nomount"]["release"]') @ $(read_json '["nomount"]["commit"]'))"
  nomount_short="built-in ($(read_json '["nomount"]["release"]') @ $(read_json '["nomount"]["commit"][:8]'))"
  # The NoMount module (nm tool, scripts, WebUI) made for this kernel: it must
  # be from the commit built into the kernel and carry this kernel's ID.
  [[ -s "${NM_ZIP:-}" ]] || { echo "NM_ZIP: the NoMount module for this kernel is missing (scripts/build_nomount.sh)" >&2; exit 1; }
  mkdir "$work/nomount"
  unzip -q "$NM_ZIP" -d "$work/nomount"
  nm_id=$(sed -n 's/^kernelId=//p' "$work/nomount/module.prop" | head -n1 | tr -d '\r ')
  [[ "$nm_id" == "$kernel_id" ]] || { echo "NoMount module $(basename "$NM_ZIP") is for kernel ID ${nm_id:-none}, not $kernel_id" >&2; exit 1; }
  nm_commit=$(read_json '["nomount"]["commit"]')
  [[ "$(basename "$NM_ZIP")" == *"-n${nm_commit:0:8}.zip" ]] || { echo "NoMount module $(basename "$NM_ZIP") is not from the NoMount commit in the kernel (${nm_commit:0:8})" >&2; exit 1; }
  # v2.3.1 (786-6849f00a, built-in) on the banner.
  nomount_short=$(sed -n 's/^version=//p' "$work/nomount/module.prop" | tr -d "\r'" | head -n1)
  nm_line="NoMount module in this ZIP (installed when you flash): $(basename "$NM_ZIP")"
else
  nomount_line="not included"
  nomount_short="not included"
fi
if [[ "$NOROOT" == true ]]; then
  # No SUSFS version and no root module commit to name.
  name="${KERNEL_LABEL}-${ROOT_NAME}-${date}-k${kshort}${suffix}"
  kernel_string="${KERNEL_LABEL} ${release} no-root${suffix}"
else
  name="${KERNEL_LABEL}-${ROOT_NAME}-SUSFS-${susfs}-${date}-k${kshort}-${rletter}${xshort}${suffix}"
  kernel_string="${KERNEL_LABEL} ${release} ${ROOT_NAME} SUSFS ${susfs}${suffix}"
fi

sed -i "s|^kernel\.string=.*|kernel.string=${kernel_string}|" "$ak3/anykernel.sh"
# Banner. The ASCII phone art is only legible in a monospace log (recovery/TWRP).
# The root manager's in-app log is not monospace, so the art breaks there and a
# plain info box (banner-app) is shown instead. The switch goes into the kernel
# tree's update-binary: it prints "banner" before anything else and knows
# BOOTMODE. anykernel.sh cannot do it, it runs in a shell of its own where
# BOOTMODE is not set and ui_print only exists after ak3-core.sh is sourced.
if [[ -f "$ROOT/anykernel/banner" ]]; then
  kver=${release%% *}
  if [[ "$NOROOT" == true ]]; then
    banner_root=" No root | no KernelSU, no SUSFS"
    banner_nm=" Root modules: none (use the companion app)"
  else
    banner_root=" ${ROOT_NAME} ${root_ver} | SUSFS ${susfs}"
    banner_nm=" NoMount: ${nomount_short}"
  fi
  sed -e "s|@KVER@|${kver}|g" -e "s#^ @ROOT@ @ROOTVER@ .*#${banner_root}#" \
    -e "s#^ NoMount: @NOMOUNT@.*#${banner_nm}#" \
    "$ROOT/anykernel/banner" > "$ak3/banner"
  if grep -q '@[A-Z]*@' "$ak3/banner"; then echo "banner: a placeholder was not filled in" >&2; exit 1; fi
  printf '%s\n' \
    "==========================================" \
    " A32 4G (SM-A325F/M/N) | MT6768 | ${kver}" \
    "$banner_root" \
    "$banner_nm" \
    "==========================================" > "$ak3/banner-app"
  python3 - "$ak3/META-INF/com/google/android/update-binary" <<'PY2' || rm -f "$ak3/banner-app"
import sys
p = sys.argv[1]
s = open(p).read()
line = "if [ -f banner ]; then\n"
if s.count(line) != 1:
    sys.exit("update-binary: no single 'if [ -f banner ]' line; the manager shows the ASCII banner too")
add = "if $BOOTMODE && [ -f banner-app ]; then mv -f banner-app banner; fi; # in-app: plain banner\n"
open(p, "w").write(s.replace(line, add + line, 1))
PY2
fi
# Root managers sort a ZIP opened with "Open with" by its files: any file named
# module.prop makes it a module ZIP (BakaSU then offers to install the bundled
# NoMount or companion module instead of flashing the kernel). So the bundled
# modules carry module.prop.in in the ZIP (hide_module_props, before zipping),
# and the first line of anykernel.sh renames them back before any installer runs.
{
  echo 'for _mp in "${AKHOME:-$PWD}"/*/module.prop.in; do [ -f "$_mp" ] && mv -f "$_mp" "${_mp%.in}"; done; unset _mp; ## module.prop restore'
  cat "$ak3/anykernel.sh"
} > "$ak3/anykernel.sh.new"
mv "$ak3/anykernel.sh.new" "$ak3/anykernel.sh"
hide_module_props() {
  local f
  for f in "$1"/*/module.prop; do [[ -f "$f" ]] && mv -- "$f" "$f.in"; done
  if [[ -n "$(find "$1" -name module.prop)" ]]; then
    echo "A module.prop deeper than one folder in $1: the ZIP would open as a module" >&2; return 1
  fi
}
cp "$IMAGE" "$ak3/Image"

# Flasher additions, run after the kernel is written:
#  - every root zip: the NoMount module made for this kernel is installed or
#    replaced (anykernel/nomount-check.sh)
add_after_boot() {
  python3 - "$ak3/anykernel.sh" "$1" <<'PY'
import sys
p, add = sys.argv[1], open(sys.argv[2]).read()
s = open(p).read()
for marker in ("## end boot install", "## end install"):
    if s.count(marker) == 1:
        open(p, "w").write(s.replace(marker, marker + "\n" + add, 1))
        break
else:
    sys.exit("anykernel.sh: no single '## end boot install' or '## end install' line")
PY
}
# add_before_boot <file>: put a snippet right before the kernel is unpacked
# and written (the one "dump_boot;" line that is not commented out), so it can
# still stop the install with the boot partition untouched.
add_before_boot() {
  python3 - "$ak3/anykernel.sh" "$1" <<'PY'
import re, sys
p, add = sys.argv[1], open(sys.argv[2]).read()
s = open(p).read()
hits = re.findall(r"(?m)^dump_boot;.*$", s)
if len(hits) != 1:
    sys.exit("anykernel.sh: no single 'dump_boot;' line")
open(p, "w").write(s.replace(hits[0], add.strip("\n") + "\n" + hits[0], 1))
PY
}
# Each add_after_boot puts its snippet right after the marker, so the snippet
# added first runs last. The companion app comes last of all: it is added
# first (see "Companion app" below for what it does).
app_line="not included"
rm -rf "$PACKAGE_DIR/app"
if [[ -n "${APP_APK:-}" ]]; then
  [[ -s "$APP_APK" ]] || { echo "APP_APK=$APP_APK: no such file" >&2; exit 1; }
  # Not "grep -q": it stops reading at the first match, unzip then dies while
  # still writing, and with pipefail a good file is called bad now and then.
  unzip -l "$APP_APK" | grep 'AndroidManifest.xml' >/dev/null || { echo "$APP_APK is not an Android app" >&2; exit 1; }
  app_file=$(basename "$APP_APK")
  [[ "$app_file" =~ ^[A-Za-z0-9._-]+\.apk$ ]] || { echo "APK name '$app_file': letters, digits and . _ - only" >&2; exit 1; }
  mkdir "$ak3/app"
  cp "$APP_APK" "$ak3/app/$app_file"
  sed -e "s|@APP_FILE@|$app_file|g" -e "s|@APP_ROOT@|$([[ "$NOROOT" == true ]] && echo 0 || echo 1)|g" \
    "$ROOT/anykernel/app-install.sh" > "$work/app-install.sh"
  if grep -q '@[A-Z_]*@' "$work/app-install.sh"; then echo "app-install.sh: a placeholder was not filled in" >&2; exit 1; fi
  add_after_boot "$work/app-install.sh"
  grep -q '^app_install;' "$ak3/anykernel.sh"
  mkdir -p "$PACKAGE_DIR/app"
  cp "$APP_APK" "$PACKAGE_DIR/app/$app_file"
  app_line="$app_file, installed while flashing when Android runs or a root manager is there; else copied to the Download folder"
fi
if [[ "$NOROOT" == true ]]; then
  # No root: nothing could load a root module, so none is installed (no
  # NoMount check, no JPEG + BBR fix module, no companion module). The ZIP
  # tells the user so and what that means on this ROM.
  sed -e "s|@VALHALL@|$([[ "${VALHALL_GPU:-false}" == true ]] && echo 1 || echo 0)|g" \
    "$ROOT/anykernel/noroot-install.sh" > "$work/noroot-install.sh"
  awk '/^## ---- before the kernel is written$/ {part = "pre"; next}
       /^## ---- after the kernel is written$/ {part = "post"; next}
       part == "pre" {print > pre} part == "post" {print > post}' \
    pre="$work/noroot-pre.sh" post="$work/noroot-post.sh" "$work/noroot-install.sh"
  [[ -s "$work/noroot-pre.sh" && -s "$work/noroot-post.sh" ]]
  add_after_boot "$work/noroot-post.sh"
  grep -q '^noroot_note;' "$ak3/anykernel.sh"
else
sed -e "s|@KERNEL_ID@|$kernel_id|" "$ROOT/anykernel/nomount-check.sh" > "$work/nomount-check.sh"
if grep -q '@[A-Z_]*@' "$work/nomount-check.sh"; then echo "nomount-check.sh: a placeholder was not filled in" >&2; exit 1; fi
add_after_boot "$work/nomount-check.sh"
cp -a "$work/nomount" "$ak3/nomount"
fi
if [[ "$NOROOT" == true ]]; then
  # The ROM check and the no-root check that uses it run before the kernel
  # is written (snippets added with add_before_boot run in the order added).
  add_before_boot "$ROOT/anykernel/rom-check.sh"
  add_before_boot "$work/noroot-pre.sh"
  grep -q '^noroot_precheck;' "$ak3/anykernel.sh"
else
# ROM check used by the module installers below. Put before the
# "## end boot install" line, so it comes before every installer added after it.
python3 - "$ak3/anykernel.sh" "$ROOT/anykernel/rom-check.sh" <<'PY'
import sys
p, add = sys.argv[1], open(sys.argv[2]).read()
s = open(p).read()
for marker in ("## end boot install", "## end install"):
    if s.count(marker) == 1:
        open(p, "w").write(s.replace(marker, add.strip("\n") + "\n" + marker, 1))
        break
else:
    sys.exit("anykernel.sh: no single '## end boot install' or '## end install' line")
PY
grep -q '^nomount_check;' "$ak3/anykernel.sh"
# Every root zip: the JPEG + BBR fix module (mtk_mm access for apps; BBR by Juan, LumiROM).
cp -r "$ROOT/anykernel/jpeg-bbr" "$ak3/jpeg-bbr"
add_after_boot "$ROOT/anykernel/jpeg-bbr-install.sh"
grep -q '^jpeg_bbr_install;' "$ak3/anykernel.sh"
fi
grep -q '^rom_check() {' "$ak3/anykernel.sh"
# Companion module (power plans, settings, logs; WebUI in the root manager):
# inside every kernel ZIP unless COMPANION=false, and next to it as a module
# ZIP of its own for the root manager. The copy in the kernel ZIP has no
# installer files (META-INF, customize.sh): anykernel/companion-install.sh
# puts it into /data/adb/modules itself.
companion_line="not included"
[[ "$NOROOT" == true ]] && companion_line="not included (a root module; this kernel has no root)"
rm -rf "$PACKAGE_DIR/companion"
if [[ "${COMPANION:-true}" == true && "$NOROOT" != true ]]; then
  cver=$(sed -n 's/^version=//p' "$ROOT/anykernel/companion/module.prop")
  [[ -n "$cver" ]]
  mkdir "$ak3/companion"
  cp -r "$ROOT/anykernel/companion/." "$ak3/companion/"
  rm -rf "$ak3/companion/META-INF" "$ak3/companion/customize.sh" "$ak3/companion/SOURCE"
  # Stamp the build identity so the companion's kernel updater knows which build
  # is running and which channel asset to compare against. The standalone module
  # ZIP has no build_id, so there the updater shows the installed build as unknown.
  case "$rletter" in b) cflavor=bakasu ;; x) cflavor=xxksu ;; *) cflavor= ;; esac
  {
    echo "flavor=$cflavor"
    echo "date=$date"
    echo "kernel=$kshort"
    echo "ksu=$xshort"
    echo "name=${name}.zip"
    echo "susfs=$susfs"
  } > "$ak3/companion/build_id"
  add_after_boot "$ROOT/anykernel/companion-install.sh"
  grep -q '^companion_install;' "$ak3/anykernel.sh"
  czip=$(bash "$ROOT/scripts/package_companion.sh" "$PACKAGE_DIR/companion")
  companion_line="$cver, installed to /data/adb/modules/a325x_aigis_najip_companion (its own ZIP, $(basename "$czip"), is in the build's Actions artifacts)"
fi
dtb_line="not included (the phone's current dtb is kept)"
if [[ -n "${AK3_DTB_BOOTIMG:-}" ]]; then
  bootimg="$work/dtb-source-boot.img"
  curl -fsSL --retry 3 -o "$bootimg" "$AK3_DTB_BOOTIMG"
  echo "$AK3_DTB_BOOTIMG_SHA256  $bootimg" | sha256sum -c --quiet - \
    || { echo "dtb source boot image checksum changed: $AK3_DTB_BOOTIMG" >&2; exit 1; }
  python3 "$ROOT/scripts/bootimg_dtb.py" "$bootimg" "$ak3/dtb"
  echo "$AK3_DTB_SHA256  $ak3/dtb" | sha256sum -c --quiet -
  dtb_line="$(basename "$AK3_DTB_BOOTIMG") (sha256 ${AK3_DTB_SHA256:0:16}...), written to the boot partition with the kernel"
fi
[[ -z "${AK3_FROM_TREE:-}" ]] && gzip -n -9 -c "$IMAGE" > "$ak3/Image.gz"

{
  if [[ "$NOROOT" == true ]]; then
    echo "${KERNEL_LABEL} no-root kernel (no KernelSU, no SUSFS, no NoMount)"
  else
    echo "${KERNEL_LABEL} ${ROOT_NAME} + SUSFS kernel"
  fi
  echo "Built: $(date -u '+%Y-%m-%d %H:%M UTC')"
  echo "Kernel release: $release"
  echo "Kernel ID (NoMount match): $kernel_id"
  echo "uname tag: ${KERNEL_TAG:-none}"
  echo "Kernel source: $(read_json '["kernel"]["repo"]') @ $(read_json '["kernel"]["commit"]') ($(read_json '["kernel"]["ref"]'))"
  if [[ "$NOROOT" == true ]]; then
    echo "Root: none. No KernelSU, SUSFS or NoMount option is in the config and none of their symbols is in the kernel (checked by scripts/build_kernel.sh)"
  else
  echo "$ROOT_NAME: $(read_json '["ksu"]["repo"]') @ $(read_json '["ksu"]["commit"]') (KSU_VERSION $(read_json '["ksu"]["ksu_version"]'), latest tag $(read_json '["ksu"]["tag"]'))"
  fb=$(read_json '["ksu"].get("fallback_from", {}).get("commit", "")')
  if [[ -n "$fb" ]]; then
    fbtag=$(read_json '["ksu"]["fallback_from"].get("tag", "")')
    echo "$ROOT_NAME fallback: the newest $ROOT_NAME ${fbtag:-$fb} did not build, this kernel uses the last good $ROOT_NAME (above)"
  fi
  echo "SUSFS: $susfs from $(read_json '["susfs"]["repo"]') @ $(read_json '["susfs"]["commit"]') ($(read_json '["susfs"]["path"]'))"
  fi
  echo "Build repo commit: $repo_sha"
  if [[ "${KERNEL_TOOLCHAIN:-aosp}" == zyc ]]; then
    echo "Toolchain: $(grep -m1 "clang version" "$OUT_DIR/toolchain-source.txt") (ZyC, Aigis CI setup: gcc wrappers, no LLVM=1, -w -pipe -O3, linker: ${KERNEL_LINKER:-lld})"
  else
    echo "Toolchain: $(grep -m1 "clang version" "$OUT_DIR/toolchain-source.txt") + ld.lld + GNU as (no LTO)"
  fi
  echo "AnyKernel3: $ak3_line"
  echo "GPU: $([[ "${VALHALL_GPU:-false}" == true ]] && echo 'Aigis Valhall r32p1 with Aigis GPU tuning' || echo 'stock A32 Bifrost r25p0')"
  echo "dtb: $dtb_line"
  if [[ "$NOROOT" == true ]]; then
    [[ "${VALHALL_GPU:-false}" != true ]] || echo "Valhall GPU drivers: must be in the ROM already (LumiROM 9.0.4 and newer); without root this ZIP cannot add them and stops before flashing when the ROM lacks them"
    echo "Root modules: none installed (no root). The JPEG fix and BBR work only when the ROM has them itself"
  else
  [[ -n "${VALHALL_DRIVERS_URL:-}" ]] && echo "Valhall GPU drivers module (only if your vendor lacks them): $VALHALL_DRIVERS_URL"
  echo "JPEG + BBR fix module $(sed -n 's/^version=//p' "$ROOT/anykernel/jpeg-bbr/module.prop") (apps get access to /dev/dma_heap/mtk_mm; BBR by Juan, LumiROM): installed to /data/adb/modules/a32-jpeg-bbr"
  fi
  echo "Network fix (UDP GSO): $([[ "${NETWORK_FIX:-true}" == true ]] && echo applied || echo 'not applied')"
  if [[ -n "${test_names// /}" ]]; then echo "TEST BUILD, fixes not yet proven on a phone: $test_names"; fi
  [[ "$NOROOT" == true ]] || echo "BakaSU hook style: SUSFS inline hooks (compile-time calls inside the kernel functions)"
  echo "NoMount: $nomount_line"
  [[ -z "$nm_line" ]] || echo "$nm_line"
  echo "Companion module: $companion_line"
  echo "Companion app: $app_line"
  echo "Patches applied:"
  sed 's/^/  - /' "$INFO_DIR/applied-patches.txt"
  [[ -n "${GITHUB_RUN_ID:-}" ]] && echo "Workflow run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
  echo "Image SHA256: $(sha256sum "$IMAGE" | cut -d' ' -f1)"
} > "$work/build-info.txt"
cp "$work/build-info.txt" "$ak3/build-info.txt"

mkdir -p "$PACKAGE_DIR"
zip_path="$PACKAGE_DIR/$name.zip"
rm -f "$zip_path"
hide_module_props "$ak3"
(cd "$ak3" && zip -qr9 "$zip_path" . -x '*.zip' '*~')
unzip -tq "$zip_path"
unzip -p "$zip_path" Image | cmp - "$IMAGE"
[[ -z "${AK3_DTB_BOOTIMG:-}" ]] || unzip -p "$zip_path" dtb | sha256sum | grep "^$AK3_DTB_SHA256 " >/dev/null
[[ -n "${AK3_FROM_TREE:-}" ]] || unzip -p "$zip_path" Image.gz | gzip -dc | cmp - "$IMAGE"
unzip -l "$zip_path" | grep 'META-INF/com/google/android/update-binary' >/dev/null
unzip -l "$zip_path" | grep 'tools/ak3-core.sh' >/dev/null
unzip -p "$zip_path" anykernel.sh | sed -n 1p | grep -q '## module.prop restore$'
if unzip -Z1 "$zip_path" | grep 'module\.prop$'; then echo "$zip_path has a module.prop: it would open as a module" >&2; exit 1; fi
[[ ! -f "$ak3/banner" ]] || unzip -l "$zip_path" | grep ' banner$' >/dev/null
if [[ "$NOROOT" == true ]]; then
  # No root module of any kind in the no-root ZIP.
  if unzip -Z1 "$zip_path" | grep -E '^(jpeg-bbr|companion|nomount|valhall)/|module\.prop'; then
    echo "$zip_path: a no-root ZIP must not carry a root module (above)" >&2; exit 1
  fi
  unzip -p "$zip_path" anykernel.sh | grep '^noroot_precheck;' >/dev/null
  unzip -p "$zip_path" anykernel.sh | grep '^noroot_note;' >/dev/null
else
  unzip -l "$zip_path" | grep 'jpeg-bbr/module.prop.in' >/dev/null
  unzip -l "$zip_path" | grep 'jpeg-bbr/service.sh' >/dev/null
  # NoMount: the module for the built-in driver, with no driver files.
  nm_list=$(unzip -Z1 "$zip_path" | grep '^nomount/' || true)
  grep -qx 'nomount/module.prop.in' <<<"$nm_list" && grep -qx 'nomount/bin/nm-arm64' <<<"$nm_list" \
    || { echo "$zip_path: the NoMount module is missing" >&2; exit 1; }
  if grep -E '\.ko$|lkmloader' <<<"$nm_list"; then echo "$zip_path: NoMount driver files in the ZIP (above): the driver is in the kernel" >&2; exit 1; fi
  unzip -p "$zip_path" anykernel.sh | grep '^nomount_check;' >/dev/null
  [[ "${COMPANION:-true}" != true ]] || unzip -l "$zip_path" | grep 'companion/webroot/index.html' >/dev/null
fi
[[ -z "${APP_APK:-}" ]] || unzip -p "$zip_path" "app/$app_file" | cmp - "$APP_APK"
# The install script must still be a valid shell script after all additions.
unzip -p "$zip_path" anykernel.sh > "$work/anykernel-final.sh"
sh -n "$work/anykernel-final.sh" || { echo "anykernel.sh in the ZIP has a syntax error" >&2; exit 1; }

# Valhall GPU: the ZIP is replaced by the bundle, the same kernel + the Valhall
# GPU drivers module installed into /data/adb/modules by the zip itself (one
# flash). There is no kernel-only ZIP for Valhall builds.
rm -f "$PACKAGE_DIR"/*-valhall.zip "$PACKAGE_DIR/zip-name-valhall.txt"
# (Not for the no-root flavor: the drivers come as a root module.)
if [[ -n "${VALHALL_DRIVERS_URL:-}" && "$NOROOT" != true ]]; then
  vzip="$work/valhall-module.zip"
  curl -fsSL --retry 3 -o "$vzip" "$VALHALL_DRIVERS_URL"
  echo "$VALHALL_DRIVERS_SHA256  $vzip" | sha256sum -c --quiet - \
    || { echo "Valhall drivers module checksum changed: $VALHALL_DRIVERS_URL" >&2; exit 1; }
  vak3="$work/AnyKernel3-valhall"
  cp -a "$ak3" "$vak3"
  mkdir "$vak3/valhall"
  unzip -q "$vzip" -d "$vak3/valhall"
  grep -q '^id=a32-gpu-upgrade$' "$vak3/valhall/module.prop"
  # Run after write_boot, so the kernel is flashed first.
  python3 - "$vak3/anykernel.sh" "$ROOT/anykernel/valhall-install.sh" <<'PY'
import sys
p, add = sys.argv[1], open(sys.argv[2]).read()
s = open(p).read()
marker = "## end boot install"
assert s.count(marker) == 1, "anykernel.sh: no single '## end boot install' line"
open(p, "w").write(s.replace(marker, marker + "\n" + add, 1))
PY
  sed -i "s|^kernel\.string=.*|& + Valhall drivers|" "$vak3/anykernel.sh"
  sed -i "s|^Valhall GPU drivers module.*|Valhall GPU drivers module: included in this zip (installed to /data/adb/modules/a32-gpu-upgrade): $VALHALL_DRIVERS_URL|" "$work/build-info.txt" "$vak3/build-info.txt"
  vzip_path=$zip_path
  rm -f "$vzip_path"
  hide_module_props "$vak3"
  (cd "$vak3" && zip -qr9 "$vzip_path" . -x '*~')
  unzip -tq "$vzip_path"
  if unzip -Z1 "$vzip_path" | grep 'module\.prop$'; then echo "$vzip_path has a module.prop: it would open as a module" >&2; exit 1; fi
  unzip -l "$vzip_path" | grep 'valhall/module.prop.in' >/dev/null
  unzip -p "$vzip_path" Image | cmp - "$IMAGE"
  unzip -p "$vzip_path" valhall/system/vendor/lib64/egl/libGLES_mali.so | cmp - "$vak3/valhall/system/vendor/lib64/egl/libGLES_mali.so"
  unzip -p "$vzip_path" anykernel.sh | grep '^valhall_install;' >/dev/null
  unzip -p "$vzip_path" anykernel.sh | grep '^jpeg_bbr_install;' >/dev/null
  unzip -p "$vzip_path" anykernel.sh | grep '^rom_check() {' >/dev/null
  unzip -l "$vzip_path" | grep 'META-INF/com/google/android/update-binary' >/dev/null
fi

cp "$work/build-info.txt" "$PACKAGE_DIR/build-info.txt"
cp "$INFO_DIR/sources.json" "$PACKAGE_DIR/sources.json"
(cd "$PACKAGE_DIR" && sha256sum "$name".zip > SHA256SUMS.txt)
grep -q " $name.zip$" "$PACKAGE_DIR/SHA256SUMS.txt"
echo "$name" > "$PACKAGE_DIR/zip-name.txt"
cat "$PACKAGE_DIR/build-info.txt"
echo "Created flashable ZIP: $zip_path$([[ -n "${VALHALL_DRIVERS_URL:-}" && "$NOROOT" != true ]] && echo ' (kernel + Valhall GPU drivers module)')"
exit 0
