#!/system/bin/sh
# kernel_update.sh — download and (BakaSU) flash a new kernel build for the WebUI
# "Kernel" tab. The WebUI does the GitHub lookup itself (fetch); this script does
# the parts that need root and a real HTTPS download on the phone.
#
# Subcommands (the WebUI calls these):
#   vars                      KEY=VALUE lines: variant, ksud, flash support, installed build
#   fetch <url> <sha256> <dest>   download <url> to <dest>, verify sha256, sanity-check the zip
#   flash <zip>               BakaSU only: ksud anykernel3 <zip> (writes the kernel to boot)
#   reboot                    reboot now
#   progress                  print the live progress file (the WebUI polls this)
#
# Download, verify and flash write human lines to update.progress (the WebUI shows
# them live) and a final KU_RESULT=/KU_APPLY=/KU_ZIP= line to stdout.
#
# How it flashes (BakaSU): ksud has a built-in AnyKernel3 installer —
# `ksud anykernel3 <zip>` runs the zip's own AnyKernel3 installer the same way
# recovery does. That path never treats the zip as a module, so a kernel zip that
# also bundles NoMount/companion is still flashed as a kernel.
# xxKSU builds are download-only: the WebUI points fetch at the Download folder.

ADB=${KU_TEST_ADB:-/data/adb}
MODDIR=${KU_TEST_MODDIR:-$ADB/modules/a325x_aigis_najip_companion}
DATA=$ADB/a325x_companion
HOME_DIR=$DATA/update
PROG=$HOME_DIR/update.progress
BUILD_ID=$MODDIR/build_id          # stamped into the module by the kernel packager
DL_JAR=$MODDIR/bin/dl.jar
DL_APP=${KU_TEST_APP:-/system/bin/app_process}
TOKEN_FILE=$DATA/update_token      # optional GitHub token (CI channel), mode 0600

mkdir -p "$HOME_DIR" 2>/dev/null; chmod 0700 "$DATA" "$HOME_DIR" 2>/dev/null

# --------------------------------------------------------------- build identity
# The running build, recorded at flash time. Format: KEY=VALUE lines
#   flavor=bakasu|xxksu   date=YYYYMMDD   kernel=<8hex>   ksu=<8hex>   tag=<...>
bid() { [ -f "$BUILD_ID" ] && sed -n "s/^$1=//p" "$BUILD_ID" 2>/dev/null; }

# Installed variant: the flavor recorded at flash time, else a best-effort guess.
variant() {
  f=$(bid flavor)
  [ -n "$f" ] && { echo "$f"; return; }
  # Fallback from the KSU userspace version: BakaSU is 4.x (…-rc…), KernelSU-xx is
  # 3.x / "-xx". When unsure, xxksu — the safe default never flashes on a guess.
  k=$(ksud_bin); v=""; [ -n "$k" ] && v=$("$k" --version 2>/dev/null)
  case "$v" in
    *-xx*|*" xx"*|*3.3.*|*3.1.*) echo xxksu ;;
    *rc*|*" 4."*|*-4.*) echo bakasu ;;
    *) echo xxksu ;;
  esac
}

ksud_bin() {
  for c in "$ADB/ksud" "$ADB/ksu/bin/ksud" "$(command -v ksud 2>/dev/null)"; do
    [ -n "$c" ] && [ -x "$c" ] && { echo "$c"; return; }
  done
}

# Does this ksud have the `anykernel3` subcommand? (help only, nothing is flashed.)
ksud_can_flash() {
  k=$(ksud_bin); [ -n "$k" ] || return 1
  [ -n "${KU_TEST_FLASH:-}" ] && { [ "$KU_TEST_FLASH" = 1 ]; return; }
  "$k" anykernel3 --help >/dev/null 2>&1
}

# ------------------------------------------------------------------ downloaders
# Stock Android has no curl/wget for scripts, so prefer our own dl.jar (uses the
# phone's own HTTPS stack), then curl, then the root manager's busybox wget.
dl_tools() {
  [ -f "$DL_JAR" ] && [ -x "$DL_APP" ] && echo dex
  command -v curl >/dev/null 2>&1 && echo curl
  for b in "$ADB/ksu/bin/busybox" "$ADB/ap/bin/busybox" "$ADB/magisk/busybox" "$(command -v busybox 2>/dev/null)"; do
    [ -x "$b" ] && echo "$b"
  done
  command -v wget >/dev/null 2>&1 && echo wget
}

# dl_get <url> <out> [auth-bearer]: 0 when the file arrived and is not empty.
dl_get() {
  DL_ERR=""; _tok=$3
  for t in $(dl_tools); do
    rm -f "$2"
    echo "  trying ${t##*/}..." >> "$PROG"
    case "$t" in
      dex)  e=$(CLASSPATH="$DL_JAR" "$DL_APP" /system/bin najip.dl.Main "$1" "$2" "*/*" ${_tok:+"$_tok"} 2>&1) ;;
      curl) e=$(curl -fsSL --connect-timeout 15 --max-time 600 ${_tok:+-H "Authorization: Bearer $_tok"} -o "$2" "$1" 2>&1) ;;
      wget) e=$(wget -q -T 60 -O "$2" "$1" 2>&1) ;;
      *)    e=$("$t" wget -q -T 60 -O "$2" "$1" 2>&1) ;;
    esac
    [ -s "$2" ] && { echo "  ${t##*/}: ok" >> "$PROG"; return 0; }
    DL_ERR="$DL_ERR${DL_ERR:+; }${t##*/}: $(printf '%s' "$e" | grep -v '^DL_OK' | tail -n1 | cut -c1-80)"
    echo "  ${t##*/} failed" >> "$PROG"
  done
  rm -f "$2"; [ -n "$DL_ERR" ] || DL_ERR="no downloader on this phone"; return 1
}

sha_of() {
  for s in sha256sum "$ADB/ksu/bin/busybox" "$ADB/ap/bin/busybox" "$ADB/magisk/busybox"; do
    case "$s" in
      sha256sum) command -v sha256sum >/dev/null 2>&1 || continue; h=$(sha256sum "$1" 2>/dev/null) ;;
      *) [ -x "$s" ] || continue; h=$("$s" sha256sum "$1" 2>/dev/null) ;;
    esac
    h=${h%% *}; [ ${#h} -eq 64 ] && { echo "$h"; return 0; }
  done
  return 1
}

# A real AnyKernel3 kernel zip has the AK3 update-binary plus anykernel.sh, and
# ours is named A325X-Aigis-*. Checked before we ever hand it to ksud.
is_kernel_zip() {
  [ -f "$1" ] || return 1
  unzip -l "$1" 2>/dev/null | grep -q 'META-INF/com/google/android/update-binary' || return 1
  unzip -l "$1" 2>/dev/null | grep -qE 'anykernel\.sh|tools/ak3-core\.sh'
}

# ------------------------------------------------------------------------- fetch
fetch() {
  url=$1 want=$2 dest=$3
  case "$url" in https://github.com/Najip/*|https://objects.githubusercontent.com/*|https://*.githubusercontent.com/*|https://api.github.com/*) ;; *) echo "KU_RESULT=badurl"; return 1 ;; esac
  mkdir -p "$(dirname "$dest")" 2>/dev/null
  : > "$PROG"
  echo "- Downloading ${url##*/}" >> "$PROG"
  [ -n "$(dl_tools)" ] || { echo "! No downloader on this phone" >> "$PROG"; echo "KU_RESULT=nodownloader"; return 1; }
  tok=""; [ -f "$TOKEN_FILE" ] && case "$url" in *api.github.com*|*pipelines*|*actions*) tok=$(cat "$TOKEN_FILE" 2>/dev/null) ;; esac
  dl_get "$url" "$dest" "$tok" || { echo "! Download failed" >> "$PROG"; echo "KU_DETAIL=$DL_ERR"; echo "KU_RESULT=nodownload"; return 1; }
  echo "- Downloaded $(wc -c < "$dest" 2>/dev/null | tr -d ' ') bytes" >> "$PROG"
  want=$(printf '%s' "$want" | sed 's/^sha256://' | tr 'A-F' 'a-f')
  if [ ${#want} -eq 64 ] && [ -z "$(printf '%s' "$want" | tr -d '0-9a-f')" ]; then
    got=$(sha_of "$dest")
    if [ -z "$got" ]; then echo "  (no sha256 tool: checksum not verified)" >> "$PROG"
    elif [ "$got" = "$want" ]; then echo "- SHA-256 OK" >> "$PROG"
    else rm -f "$dest"; echo "! SHA-256 mismatch, file deleted" >> "$PROG"; echo "KU_RESULT=badhash"; return 1; fi
  fi
  if ! is_kernel_zip "$dest"; then
    # GitHub Actions wraps artifacts in an outer zip; unwrap the inner kernel zip.
    inner=$(unzip -l "$dest" 2>/dev/null | grep -oE 'A325X-Aigis-[^ ]*\.zip' | head -1)
    if [ -n "$inner" ]; then
      echo "- Unwrapping CI artifact ($inner)" >> "$PROG"
      d=$(dirname "$dest")
      unzip -o -j "$dest" "$inner" -d "$d" >/dev/null 2>&1
      mv -f "$d/$(basename "$inner")" "$dest" 2>/dev/null
    fi
  fi
  if is_kernel_zip "$dest"; then echo "- Looks like a kernel zip" >> "$PROG"
  else rm -f "$dest"; echo "! Not an AnyKernel3 kernel zip (wrong or damaged)" >> "$PROG"; echo "KU_RESULT=badzip"; return 1; fi
  echo "KU_ZIP=$dest"; echo "KU_RESULT=ok"
}

# ------------------------------------------------------------------------- flash
flash() {
  zip=$1
  [ "$(variant)" = bakasu ] || { echo "! Flashing is BakaSU only on this device" >> "$PROG"; echo "KU_RESULT=notbakasu"; return 1; }
  is_kernel_zip "$zip" || { echo "! Not a kernel zip" >> "$PROG"; echo "KU_RESULT=badzip"; return 1; }
  ksud_can_flash || { echo "! This ksud has no AnyKernel3 flasher; download only" >> "$PROG"; echo "KU_RESULT=noflasher"; return 1; }
  k=$(ksud_bin)
  echo "- Flashing the kernel with ksud anykernel3" >> "$PROG"
  echo "  (writes to the boot partition; reboot to run the new kernel)" >> "$PROG"
  if [ -n "${KU_TEST_FLASH:-}" ]; then echo "  [test] skipped real flash" >> "$PROG"; rc=0
  else { "$k" anykernel3 "$zip" 2>&1; echo $? > "$HOME_DIR/rc"; } | tee -a "$PROG" >/dev/null; rc=$(cat "$HOME_DIR/rc" 2>/dev/null); rm -f "$HOME_DIR/rc"; fi
  [ -n "$rc" ] || rc=1
  if [ "$rc" = 0 ]; then echo "- Flashed. Reboot to run the new kernel." >> "$PROG"; rm -f "$zip"; echo "KU_APPLY=reboot"; echo "KU_RESULT=ok"
  else echo "! Flash failed (exit $rc), see the lines above" >> "$PROG"; echo "KU_RESULT=failed"; return 1; fi
}

case "$1" in
  vars)
    echo "KU_VARIANT=$(variant)"
    k=$(ksud_bin); echo "KU_KSUD=${k:-}"
    ksud_can_flash && echo "KU_FLASH=1" || echo "KU_FLASH=0"
    [ -n "$(dl_tools)" ] && echo "KU_DL=1" || echo "KU_DL=0"
    echo "KU_FLAVOR=$(bid flavor)"
    echo "KU_DATE=$(bid date)"
    echo "KU_TAG=$(bid tag)"
    echo "KU_KERNEL=$(bid kernel)"
    echo "KU_KSUVER=$(bid ksu)"
    [ -f "$TOKEN_FILE" ] && echo "KU_TOKEN=1" || echo "KU_TOKEN=0"
    ;;
  token-set) mkdir -p "$DATA"; printf '%s' "$2" > "$TOKEN_FILE"; chmod 0600 "$TOKEN_FILE"; echo ok ;;
  token-clear) rm -f "$TOKEN_FILE"; echo ok ;;
  fetch)   fetch "$2" "$3" "$4" ;;
  flash)   flash "$2" ;;
  reboot)  sync; (/system/bin/svc power reboot || /system/bin/reboot) >/dev/null 2>&1 & echo ok ;;
  progress) cat "$PROG" 2>/dev/null ;;
  *) echo "usage: kernel_update.sh vars|fetch <url> <sha> <dest>|flash <zip>|reboot|progress" >&2; exit 1 ;;
esac
