## No-root kernel: this ZIP installs a plain kernel (no KernelSU, no SUSFS, no
## NoMount) and no root module, because nothing on such a phone could load
## one. Two parts, placed by scripts/package_zip.sh (these first lines and
## the two marker lines are not copied into the ZIP):
##  - noroot_precheck runs before the kernel is written and can still stop
##    the install with the boot partition untouched;
##  - noroot_note runs after it and says what the missing modules mean here.
## @VALHALL@ is 1 when the kernel is built for the Valhall r32p1 GPU drivers.
## ---- before the kernel is written
## No-root kernel, check before flashing: a Valhall GPU kernel needs the
## r32p1 GPU drivers in the ROM. The root ZIPs install them as a module; this
## one cannot, so it stops when the ROM (read by rom_check) lacks them.
## A ZIP renamed to end in -force.zip is flashed anyway.
noroot_precheck() {
  local force=0;
  case "$(basename "$ZIPFILE" .zip)" in *-force) force=1;; esac;
  rom_check;
  [ "@VALHALL@" = 1 ] || return 0;
  if [ "$ROM_VENDOR_OK" = 1 ] && [ "$ROM_VALHALL" != 1 ]; then
    if [ $force = 1 ]; then
      ui_print " " "! This ROM has no Valhall r32p1 GPU drivers. Flashing anyway (-force).";
      return 0;
    fi;
    abort "! This kernel needs the Valhall r32p1 GPU drivers in the ROM" "! (LumiROM 9.0.4 and newer have them). This ROM does not, and" "! without root they cannot be added: the screen could stay black." "! Nothing was changed. Use a build made with Valhall GPU unticked," "! or a root kernel. To flash anyway, rename this ZIP so that its" "! name ends in -force.zip.";
  fi;
  [ "$ROM_VENDOR_OK" = 1 ] || ui_print "! The ROM's GPU drivers could not be checked. This kernel needs the" "! Valhall r32p1 drivers in the ROM (LumiROM 9.0.4 and newer have them).";
}
noroot_precheck;
## ---- after the kernel is written

## No-root kernel: what is (not) installed with it.
noroot_note() {
  ui_print " " "No-root kernel: no KernelSU, no SUSFS, no NoMount." "Root modules are not installed (nothing could load them).";
  if [ "$ROM_VENDOR_OK" = 1 ] && [ "$ROM_JPEG" != 1 ]; then
    ui_print "! This ROM has no JPEG fix of its own: photos may show blank in" "! some apps (Telegram and others). The fix needs root, or a ROM that" "! has it.";
  fi;
  if [ -d /data/adb/modules ] && [ -n "$(ls /data/adb/modules 2>/dev/null)" ]; then
    ui_print "Root modules of an earlier root kernel are still on the phone:" "they are left alone and do nothing on this kernel.";
  fi;
}
noroot_note;
