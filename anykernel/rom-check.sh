
## ROM check: looks at the ROM that is on the phone right now (also a ROM
## flashed just before this zip in the same recovery session) and tells the
## module installers below what the ROM already has itself:
##   ROM_VALHALL=1  vendor GPU library is Mali r32p1 (LumiROM 9.0.4 and newer)
##   ROM_JPEG=1     the ROM gives apps access to /dev/dma_heap/mtk_mm
##   ROM_BBR=1      the ROM sets TCP to BBR
##   ROM_VENDOR_OK=1  the vendor partition could be read (when 0, the three
##                    values above are unknown, not "no")
## The vendor and odm partitions are mounted read-only in a folder of their
## own, so a module that is mounted over /vendor (booted phone) can never be
## mistaken for the ROM. If a partition can't be read, everything stays 0:
## the root ZIPs then install their modules, the no-root ZIP only warns.
rom_mount() {
  local name=$1 dir=$2 blk=;
  for blk in /dev/block/mapper/$name /dev/block/bootdevice/by-name/$name /dev/block/by-name/$name; do
    [ -b "$blk" ] || continue;
    mkdir -p $dir;
    mount -o ro $blk $dir 2>/dev/null && return 0;
    mount -t ext4 -o ro $blk $dir 2>/dev/null && return 0;
    mount -t erofs -o ro $blk $dir 2>/dev/null && return 0;
  done;
  return 1;
}

rom_check() {
  [ "$ROM_CHECKED" = 1 ] && return 0;
  ROM_CHECKED=1; ROM_VALHALL=0; ROM_JPEG=0; ROM_BBR=0; ROM_VENDOR_OK=0;
  local base=/tmp/a32-rom-check vendor= odm= f= rc= booted=false;
  [ "$BOOTMODE" = true ] && booted=true;
  ps -A 2>/dev/null | grep zygote | grep -v grep >/dev/null && booted=true;
  rm -rf $base; mkdir -p $base;
  if rom_mount vendor $base/vendor; then
    vendor=$base/vendor;
  elif ! $booted && [ -d /vendor/lib64 ]; then
    # Recovery: nothing is mounted over /vendor here.
    vendor=/vendor;
  fi;
  if rom_mount odm $base/odm; then
    odm=$base/odm;
  elif [ -n "$vendor" ] && [ -d $vendor/odm/etc ]; then
    odm=$vendor/odm;
  elif ! $booted && [ -d /odm/etc ]; then
    odm=/odm;
  fi;
  if [ -z "$vendor" ]; then
    ui_print " " "ROM check: vendor not readable, so what the ROM has itself is not known.";
    return 0;
  fi;
  ROM_VENDOR_OK=1;
  f=$vendor/lib64/egl/libGLES_mali.so;
  [ -f $f ] && grep -aq 'r32p1-' $f && ROM_VALHALL=1;
  rc="$(for f in $odm/etc/init/*.rc $vendor/etc/init/*.rc $odm/ueventd.rc $vendor/ueventd.rc $vendor/etc/ueventd.rc; do
    [ -f "$f" ] && grep -v '^[[:space:]]*#' "$f";
  done 2>/dev/null)";
  echo "$rc" | grep -q 'mtk_mm' && ROM_JPEG=1;
  echo "$rc" | grep 'tcp_congestion_control' | grep -qw bbr && ROM_BBR=1;
  for f in $base/odm $base/vendor; do
    mountpoint -q $f 2>/dev/null && umount $f 2>/dev/null;
  done;
  ui_print " " "ROM check: Valhall r32p1 GPU $([ $ROM_VALHALL = 1 ] && echo yes || echo no), JPEG fix $([ $ROM_JPEG = 1 ] && echo yes || echo no), BBR $([ $ROM_BBR = 1 ] && echo yes || echo no)";
}
