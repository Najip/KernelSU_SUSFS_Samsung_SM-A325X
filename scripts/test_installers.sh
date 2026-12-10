#!/usr/bin/env bash
# Tests for the installer snippets the kernel ZIP runs on the phone
# (anykernel/app-install.sh, anykernel/noroot-install.sh,
# anykernel/nomount-check.sh). They are run here
# in a sandbox folder: every phone path (/data, /sdcard, /system/bin) is
# moved into it, and the recovery's own commands are small stand-ins.
#
#   scripts/test_installers.sh            runs with sh, and with busybox ash
#                                         and mksh too when they are installed
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
APP_FILE=A325X-Companion-App-test.apk
fails=0; checks=0
ok() { checks=$((checks + 1)); }
bad() { checks=$((checks + 1)); fails=$((fails + 1)); echo "FAIL [$SHELL_NAME] $*"; }
want() { if grep -qF -- "$2" <<<"$1"; then ok; else bad "$3: expected '$2' in: $(tr '\n' '|' <<<"$1")"; fi; }
wantnot() { if grep -qF -- "$2" <<<"$1"; then bad "$3: unexpected '$2'"; else ok; fi; }
isfile() { if [[ -f "$1" ]]; then ok; else bad "$2: no file $1"; fi; }
nofile() { if [[ -e "$1" ]]; then bad "$2: $1 should not exist"; else ok; fi; }

# sandbox <dir>: an empty fake phone.
sandbox() {
  rm -rf "$1"; mkdir -p "$1/bin" "$1/ak/app" "$1/tmp"
  printf 'PK-fake-apk-%s' "$(date +%s%N)" > "$1/ak/app/$APP_FILE"
  # Stand-in for /system/bin/cmd: "package install -r -S <size>" reads the
  # APK from the pipe, checks the size and answers what $F/pm_answer says.
  cat > "$1/bin/cmd" <<'EOF'
#!/bin/sh
dir=$(dirname "$0")
[ "$1" = package ] && [ "$2" = install ] || { echo "cmd: bad call: $*"; exit 1; }
size=; while [ $# -gt 0 ]; do [ "$1" = -S ] && size=$2; shift; done
got=$(wc -c | tr -d ' ')
[ "$got" = "$size" ] || { echo "Failure [size $got, said $size]"; exit 1; }
echo "$got" > "$dir/../installed_size"
cat "$dir/../pm_answer" 2>/dev/null || echo Success
EOF
  printf '#!/bin/sh\necho "${BOOT_COMPLETED:-1}"\n' > "$1/bin/getprop"
  printf '#!/bin/sh\nshift 2; echo "$*" >> "$(dirname "$0")/../logcat"\n' > "$1/bin/log"
  chmod +x "$1/bin/cmd" "$1/bin/getprop" "$1/bin/log"
}

# snippet <file> <sandbox> <root 0|1> [valhall 0|1]: the snippet as the ZIP
# has it, with the phone paths moved into the sandbox.
snippet() {
  sed -e "s|@APP_FILE@|$APP_FILE|g" -e "s|@APP_ROOT@|$3|g" -e "s|@VALHALL@|${4:-0}|g" "$1" \
    | sed -e "s|/data/|$2/data/|g" -e "s|/data |$2/data |g" -e "s|/data;|$2/data;|g" \
          -e "s|/sdcard/|$2/sdcard/|g" -e "s|/system/bin/|$2/bin/|g"
}

# run <sandbox> <zygote 0|1> <script text>: runs installer text with the
# recovery's helpers replaced. Prints what the user would see.
run() {
  local f=$1 zygote=$2 body=$3
  cat > "$f/run.sh" <<EOF
ui_print() { for a in "\$@"; do echo "UI: \$a"; done; }
abort() { ui_print " " "\$@"; exit 1; }
mountpoint() { return 0; }
mount() { return 0; }
chown() { return 0; }
chcon() { echo "chcon \$*" >> "$f/calls"; return 0; }
ps() { [ "$zygote" = 1 ] && echo "root 1 zygote"; return 0; }
sleep() { return 0; }
AKHOME=$f/ak
ZIPFILE=\${ZIPFILE:-$f/tmp/kernel.zip}
rom_check() { return 0; }
$body
EOF
  ( cd "$f" && "${SH[@]}" "$f/run.sh" 2>&1 ) || true
}

one_shell() {
  local f=$TMP/phone out app noroot
  app=$ROOT/anykernel/app-install.sh
  noroot=$ROOT/anykernel/noroot-install.sh

  # 1. Android running, root: installed at once; leftovers of an earlier
  #    recovery flash are cleared.
  sandbox "$f"; mkdir -p "$f/data/adb/service.d" "$f/data/adb/a325x_companion/app" "$f/sdcard/Download"
  touch "$f/data/adb/service.d/a325x-companion-app.sh" "$f/data/adb/a325x_companion/app/companion.apk"
  out=$(run "$f" 1 "$(snippet "$app" "$f" 1)")
  want "$out" "Companion app installed" "hot install"
  isfile "$f/installed_size" "hot install reached the package manager"
  nofile "$f/data/adb/service.d/a325x-companion-app.sh" "hot install clears the staged script"
  nofile "$f/sdcard/Download/$APP_FILE" "hot install makes no copy"

  # 2. Android running, the package manager refuses (other signing key):
  #    said so, and the APK is in Download.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/sdcard/Download"
  echo "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match]" > "$f/pm_answer"
  out=$(run "$f" 1 "$(snippet "$app" "$f" 1)")
  want "$out" "signed with another key" "hot install, other key"
  want "$out" "Its APK is now in your Download folder" "hot install, other key: copy"
  isfile "$f/sdcard/Download/$APP_FILE" "hot install, other key: APK in Download"

  # 3. Android running, a newer app is installed: kept, no copy.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/sdcard/Download"
  echo "Failure [INSTALL_FAILED_VERSION_DOWNGRADE]" > "$f/pm_answer"
  out=$(run "$f" 1 "$(snippet "$app" "$f" 1)")
  want "$out" "newer companion app is installed already" "hot install, newer installed"
  nofile "$f/sdcard/Download/$APP_FILE" "hot install, newer installed: no copy"

  # 4. Recovery, root kernel: APK and one-time script are left for the boot.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/sdcard/Download"
  out=$(run "$f" 0 "$(snippet "$app" "$f" 1)")
  want "$out" "installs itself after the next boot" "recovery, root"
  isfile "$f/data/adb/a325x_companion/app/companion.apk" "recovery, root: APK staged"
  isfile "$f/data/adb/service.d/a325x-companion-app.sh" "recovery, root: one-time script"
  nofile "$f/installed_size" "recovery: nothing is installed yet"
  if [[ -x "$f/data/adb/service.d/a325x-companion-app.sh" ]]; then ok; else bad "one-time script is not executable"; fi
  if "${SH[@]}" -n "$f/data/adb/service.d/a325x-companion-app.sh" 2>/dev/null; then ok; else bad "one-time script has a syntax error"; fi
  wantnot "$(cat "$f/data/adb/service.d/a325x-companion-app.sh")" "@APP" "one-time script: placeholders filled in"
  #    ...and at the next boot the script installs it and removes both.
  printf 'sleep() { return 0; }\n. "%s"\nwait\n' "$f/data/adb/service.d/a325x-companion-app.sh" > "$f/boot.sh"
  ( cd "$f" && "${SH[@]}" "$f/boot.sh" >/dev/null 2>&1 ) || true
  isfile "$f/installed_size" "boot script installs the app"
  nofile "$f/data/adb/a325x_companion/app/companion.apk" "boot script removes the APK"
  nofile "$f/data/adb/service.d/a325x-companion-app.sh" "boot script removes itself"
  want "$(cat "$f/logcat" 2>/dev/null)" "app install: Success" "boot script logs the result"

  # 5. The same, but the package manager refuses at boot: APK in Download.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/sdcard/Download"
  run "$f" 0 "$(snippet "$app" "$f" 1)" >/dev/null
  echo "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]" > "$f/pm_answer"
  printf 'sleep() { return 0; }\n. "%s"\nwait\n' "$f/data/adb/service.d/a325x-companion-app.sh" > "$f/boot.sh"
  ( cd "$f" && "${SH[@]}" "$f/boot.sh" >/dev/null 2>&1 ) || true
  isfile "$f/sdcard/Download/$APP_FILE" "boot script, refused: APK in Download"
  nofile "$f/data/adb/service.d/a325x-companion-app.sh" "boot script, refused: still one-time"

  # 6. The phone has not finished booting after 10 minutes: nothing is
  #    removed, so the next boot tries again.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/sdcard/Download"
  run "$f" 0 "$(snippet "$app" "$f" 1)" >/dev/null
  printf 'sleep() { return 0; }\n. "%s"\nwait\n' "$f/data/adb/service.d/a325x-companion-app.sh" > "$f/boot.sh"
  ( cd "$f" && BOOT_COMPLETED=0 "${SH[@]}" "$f/boot.sh" >/dev/null 2>&1 ) || true
  isfile "$f/data/adb/service.d/a325x-companion-app.sh" "boot script waits for another boot"
  nofile "$f/installed_size" "boot script installs nothing before boot is complete"

  # 7. Recovery, no-root kernel: the APK goes to Download, with the owner
  #    and label of a downloaded file.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/data/media/0/Download"
  out=$(run "$f" 0 "$(snippet "$app" "$f" 0)")
  want "$out" "Without root, an app cannot be installed while flashing" "recovery, no root"
  want "$out" "Its APK is now in your Download folder" "recovery, no root: copy"
  isfile "$f/data/media/0/Download/$APP_FILE" "recovery, no root: APK in Download"
  nofile "$f/data/adb/service.d/a325x-companion-app.sh" "recovery, no root: no boot script"
  want "$(cat "$f/calls" 2>/dev/null)" "media_rw_data_file" "recovery, no root: storage label"
  #    A link left in Download under the APK's name is replaced, not
  #    followed: the file it points to stays as it was.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/data/media/0/Download"
  echo keep > "$f/victim"; ln -s "$f/victim" "$f/data/media/0/Download/$APP_FILE"
  run "$f" 0 "$(snippet "$app" "$f" 0)" >/dev/null
  if [[ "$(cat "$f/victim")" == keep ]]; then ok; else bad "a link in Download was followed"; fi
  if [[ -f "$f/data/media/0/Download/$APP_FILE" && ! -L "$f/data/media/0/Download/$APP_FILE" ]]; then ok; else bad "a link in Download was not replaced by the APK"; fi
  #    The same for the copy the boot script makes when the install fails.
  sandbox "$f"; mkdir -p "$f/data/adb" "$f/sdcard/Download"
  run "$f" 0 "$(snippet "$app" "$f" 1)" >/dev/null
  echo "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]" > "$f/pm_answer"
  echo keep > "$f/victim"; ln -s "$f/victim" "$f/sdcard/Download/$APP_FILE"
  printf 'sleep() { return 0; }\n. "%s"\nwait\n' "$f/data/adb/service.d/a325x-companion-app.sh" > "$f/boot.sh"
  ( cd "$f" && "${SH[@]}" "$f/boot.sh" >/dev/null 2>&1 ) || true
  if [[ "$(cat "$f/victim")" == keep && ! -L "$f/sdcard/Download/$APP_FILE" ]]; then ok; else bad "boot script followed a link in Download"; fi

  # 8. Recovery, no root, storage not readable (not decrypted): next to the
  #    ZIP when that is a real folder; else the user is told where to get it.
  sandbox "$f"; mkdir -p "$f/ext/kernels"
  out=$(ZIPFILE="$f/ext/kernels/kernel.zip" run "$f" 0 "$(snippet "$app" "$f" 0)")
  want "$out" "the folder this ZIP is in" "recovery, no storage: next to the ZIP"
  isfile "$f/ext/kernels/$APP_FILE" "recovery, no storage: APK next to the ZIP"
  sandbox "$f"
  out=$(ZIPFILE=/sideload/package.zip run "$f" 0 "$(snippet "$app" "$f" 0)")
  want "$out" "could not be copied" "recovery, sideload: told where to get it"

  # 9. Turned off by the user.
  sandbox "$f"; mkdir -p "$f/data/adb/a325x_companion" "$f/sdcard/Download"; touch "$f/data/adb/a325x_companion/no_app"
  out=$(run "$f" 1 "$(snippet "$app" "$f" 1)")
  want "$out" "you turned that off" "no_app"
  nofile "$f/installed_size" "no_app: nothing installed"

  # 10. No APK in the ZIP: silent.
  sandbox "$f"; rm -f "$f/ak/app/$APP_FILE"
  out=$(run "$f" 1 "$(snippet "$app" "$f" 1)")
  wantnot "$out" "Companion app" "no APK: silent"

  # No-root ZIP, before flashing: a Valhall kernel on a ROM without the
  # drivers stops; -force goes on; an unreadable ROM only warns.
  local pre post
  pre=$(awk '/^## ---- before the kernel is written$/ {p = 1; next} /^## ---- after the kernel is written$/ {p = 0} p' "$noroot")
  post=$(awk '/^## ---- after the kernel is written$/ {p = 1; next} p' "$noroot")
  sandbox "$f"
  out=$(run "$f" 0 "ROM_VENDOR_OK=1; ROM_VALHALL=0
$(sed 's|@VALHALL@|1|g' <<<"$pre")
echo REACHED_FLASH")
  want "$out" "needs the Valhall r32p1 GPU drivers" "no-root precheck stops"
  wantnot "$out" "REACHED_FLASH" "no-root precheck stops before flashing"
  out=$(ZIPFILE="$f/tmp/kernel-force.zip" run "$f" 0 "ROM_VENDOR_OK=1; ROM_VALHALL=0
$(sed 's|@VALHALL@|1|g' <<<"$pre")
echo REACHED_FLASH")
  want "$out" "Flashing anyway" "no-root precheck, -force"
  want "$out" "REACHED_FLASH" "no-root precheck, -force goes on"
  out=$(run "$f" 0 "ROM_VENDOR_OK=0; ROM_VALHALL=0
$(sed 's|@VALHALL@|1|g' <<<"$pre")
echo REACHED_FLASH")
  want "$out" "could not be checked" "no-root precheck, ROM not readable"
  want "$out" "REACHED_FLASH" "no-root precheck, ROM not readable goes on"
  out=$(run "$f" 0 "ROM_VENDOR_OK=1; ROM_VALHALL=1
$(sed 's|@VALHALL@|1|g' <<<"$pre")
echo REACHED_FLASH")
  wantnot "$out" "!" "no-root precheck, ROM has the drivers: silent"
  want "$out" "REACHED_FLASH" "no-root precheck, ROM has the drivers goes on"
  out=$(run "$f" 0 "ROM_VENDOR_OK=1; ROM_VALHALL=0
$(sed 's|@VALHALL@|0|g' <<<"$pre")
echo REACHED_FLASH")
  want "$out" "REACHED_FLASH" "no-root precheck, stock GPU kernel: nothing to check"
  wantnot "$out" "Valhall" "no-root precheck, stock GPU kernel: silent"

  # No-root ZIP, after flashing: says what it is, and warns about the JPEG
  # fix only when the ROM was read and lacks it.
  sandbox "$f"
  out=$(run "$f" 0 "ROM_VENDOR_OK=1; ROM_JPEG=0
$(snippet <(echo "$post") "$f" 0)")
  want "$out" "No-root kernel: no KernelSU, no SUSFS, no NoMount." "no-root note"
  want "$out" "no JPEG fix of its own" "no-root note, ROM without the JPEG fix"
  out=$(run "$f" 0 "ROM_VENDOR_OK=1; ROM_JPEG=1
$(snippet <(echo "$post") "$f" 0)")
  wantnot "$out" "JPEG" "no-root note, ROM with the JPEG fix"
  out=$(run "$f" 0 "ROM_VENDOR_OK=0; ROM_JPEG=0
$(snippet <(echo "$post") "$f" 0)")
  wantnot "$out" "JPEG" "no-root note, ROM not readable"
  mkdir -p "$f/data/adb/modules/some_module"
  out=$(run "$f" 0 "ROM_VENDOR_OK=1; ROM_JPEG=1
$(snippet <(echo "$post") "$f" 0)")
  want "$out" "left alone" "no-root note, modules of an earlier root kernel"

  # NoMount module (NoMount is built into the kernel; the ZIP carries the
  # module made for it, kernel ID KID1).
  local nmc m
  nmc=$(sed 's|@KERNEL_ID@|KID1|g' "$ROOT/anykernel/nomount-check.sh")
  nm_zip_module() {  # the module as the kernel ZIP carries it
    mkdir -p "$f/ak/nomount/bin" "$f/ak/nomount/webroot"
    printf 'id=nomount\nmetamodule=true\nversion=v2.3.1 (786-6849f00a, built-in)\nkernelId=%s\n' "${1:-KID1}" > "$f/ak/nomount/module.prop"
    echo ELF64 > "$f/ak/nomount/bin/nm-arm64"; echo ELF32 > "$f/ak/nomount/bin/nm-arm"
    for x in customize.sh post-fs-data.sh service.sh metamount.sh common.sh; do echo "# $x" > "$f/ak/nomount/$x"; done
  }
  old_lkm_module() {  # an installed module of the LKM time
    mkdir -p "$f/data/adb/modules/nomount/lkm" "$f/data/adb/modules/nomount/bin"
    printf 'id=nomount\nmetamodule=true\nversion=v2.2.0 (700-aaaa, LKM 4.14)\nkernelId=%s\n' "${1:-OLDID}" > "$f/data/adb/modules/nomount/module.prop"
    echo KO > "$f/data/adb/modules/nomount/lkm/nomount.ko"; echo LDR > "$f/data/adb/modules/nomount/lkm/lkmloader"
    echo OLDNM > "$f/data/adb/modules/nomount/bin/nm"
  }
  m=$f/data/adb/modules/nomount
  #  TWRP, no module yet: installed, the nm tool in place, no driver files.
  sandbox "$f"; mkdir -p "$f/data/adb/modules"; nm_zip_module
  out=$(run "$f" 0 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "NoMount module installed" "nomount, TWRP, fresh"
  want "$(cat "$m/bin/nm" 2>/dev/null)" "ELF64" "nomount, TWRP: the 64-bit nm tool"
  nofile "$m/bin/nm-arm" "nomount, TWRP: other nm builds removed"
  nofile "$m/customize.sh" "nomount, TWRP: no installer left"
  nofile "$m/lkm" "nomount, TWRP: no lkm folder"
  want "$(readlink "$f/data/adb/metamodule")" "data/adb/modules/nomount" "nomount, TWRP: metamodule link"
  want "$(readlink "$f/data/adb/ksu/bin/nm")" "data/adb/modules/nomount/bin/nm" "nomount, TWRP: nm on the manager's path"
  #  TWRP, the LKM module of an older kernel: replaced, its driver files gone.
  sandbox "$f"; nm_zip_module; old_lkm_module
  out=$(run "$f" 0 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "was not made for this kernel" "nomount, TWRP, old LKM module: noticed"
  want "$(cat "$m/module.prop")" "kernelId=KID1" "nomount, TWRP, old LKM module: replaced"
  nofile "$m/lkm/nomount.ko" "nomount, TWRP, old LKM module: no .ko left"
  want "$(cat "$m/bin/nm")" "ELF64" "nomount, TWRP, old LKM module: new nm tool"
  #  The module made for this kernel is installed: left as it is.
  sandbox "$f"; nm_zip_module; old_lkm_module KID1; touch "$m/keepme"
  out=$(run "$f" 0 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "matches this kernel" "nomount, same kernel ID"
  isfile "$m/keepme" "nomount, same kernel ID: untouched"
  #  Android running: staged for the next boot, the running one kept.
  sandbox "$f"; nm_zip_module; old_lkm_module
  out=$(run "$f" 1 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "NoMount module staged" "nomount, Android: staged"
  want "$(cat "$f/data/adb/modules_update/nomount/module.prop" 2>/dev/null)" "kernelId=KID1" "nomount, Android: new module staged"
  isfile "$m/update" "nomount, Android: update marker for the manager"
  isfile "$m/lkm/nomount.ko" "nomount, Android: running module not touched"
  nofile "$f/data/adb/modules_update/nomount/lkm" "nomount, Android: staged module has no lkm folder"
  #  Marked for removal in the manager: left alone.
  sandbox "$f"; nm_zip_module; old_lkm_module; touch "$m/remove"
  out=$(run "$f" 0 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "marked for removal" "nomount, marked for removal"
  want "$(cat "$m/module.prop")" "kernelId=OLDID" "nomount, marked for removal: not replaced"
  #  Another metamodule installed: nothing installed.
  sandbox "$f"; nm_zip_module; mkdir -p "$f/data/adb/modules/meta_overlay"
  printf 'id=meta_overlay\nmetamodule=1\n' > "$f/data/adb/modules/meta_overlay/module.prop"
  out=$(run "$f" 0 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "Another metamodule is installed (meta_overlay)" "nomount, other metamodule"
  nofile "$m" "nomount, other metamodule: nothing installed"
  #  A module in the ZIP for another kernel (packaging mistake): refused.
  sandbox "$f"; mkdir -p "$f/data/adb/modules"; nm_zip_module OTHER
  out=$(run "$f" 0 "$(snippet <(echo "$nmc") "$f" 1)")
  want "$out" "is for kernel ID OTHER, not KID1" "nomount, wrong module in the ZIP"
  nofile "$m" "nomount, wrong module in the ZIP: nothing installed"
}

# Not under /tmp: the installer never copies the APK next to a ZIP in /tmp.
TMP=$(mktemp -d -p /var/tmp)
trap 'rm -rf -- "$TMP"' EXIT
shells=("sh")
command -v busybox >/dev/null 2>&1 && shells+=("busybox ash")
command -v mksh >/dev/null 2>&1 && shells+=("mksh")
for SHELL_NAME in "${shells[@]}"; do
  read -r -a SH <<<"$SHELL_NAME"
  one_shell
done
echo "installer tests: $checks checks with ${shells[*]}, $fails failed"
[[ $fails == 0 ]]
