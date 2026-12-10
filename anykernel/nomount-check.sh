## NoMount module. NoMount is built into this kernel; the module (the nm tool,
## its boot scripts and WebUI) tells the driver what to do and must be the
## same NoMount version as the driver. The one in this zip (folder nomount/)
## was made for this kernel: same NoMount commit, same kernel ID.
##  - An installed NoMount module made for this kernel (same kernel ID) is
##    left as it is.
##  - Any other NoMount module (an older one, or the LKM one of older kernels)
##    is replaced by the one in this zip:
##      TWRP (recovery): installed into /data/adb/modules/nomount right away.
##      Android (root manager, kernel flasher apps): the running module cannot
##      be swapped, so the new one is staged in /data/adb/modules_update/nomount
##      the way the manager installs modules; at the next boot the root manager
##      (ksud) puts it in place before any module runs.
##  - No NoMount module installed: the one in this zip is installed (or staged).
##  - Marked for removal in the manager: left alone, nothing is installed.
##  - Another metamodule installed (only one can be active): nothing installed.
nm_in_recovery() {
  [ "$BOOTMODE" = true ] && return 1;
  ps 2>/dev/null | grep zygote | grep -v grep >/dev/null && return 1;
  ps -A 2>/dev/null | grep zygote | grep -v grep >/dev/null && return 1;
  return 0;
}

nm_install() {
  # nm_install <kernel ID> <true = TWRP, false = Android (staged for the next boot)>
  local want_id=$1 rec=$2 src=$AKHOME/nomount mod=/data/adb/modules/nomount dest= p= t= id=;
  [ -f $src/module.prop ] || return 1;
  id=$(sed -n 's/^kernelId=//p' $src/module.prop | head -n1 | tr -d '\r ');
  if [ "$id" != "$want_id" ]; then
    ui_print "! NoMount module in this zip is for kernel ID ${id:-none}, not $want_id: not installed.";
    return 1;
  fi;
  # Only one metamodule can be active.
  for p in /data/adb/modules/*/module.prop /data/adb/modules_update/*/module.prop; do
    [ -f "$p" ] || continue;
    case "$p" in */nomount/module.prop) continue;; esac;
    [ -f "${p%/module.prop}/remove" ] && continue;
    if grep -qiE '^metamodule=(1|true)' "$p"; then
      t=${p%/module.prop};
      ui_print "! Another metamodule is installed (${t##*/}): NoMount module not installed." "! Remove it in the manager, reboot, then flash this zip again.";
      return 1;
    fi;
  done;
  if $rec; then
    ui_print "Installing the NoMount module made for this kernel...";
    dest=$mod;
    rm -rf $mod /data/adb/modules_update/nomount;
  else
    ui_print "Staging the NoMount module made for this kernel (next boot)...";
    dest=/data/adb/modules_update/nomount;
    rm -rf $dest;
  fi;
  mkdir -p $dest;
  cp -rf $src/. $dest/;
  # What the module's own installer does (it needs the new kernel running).
  # The driver is in the kernel: no .ko and no loader to set up.
  mv -f $dest/bin/nm-arm64 $dest/bin/nm;
  rm -f $dest/bin/nm-* $dest/customize.sh;
  rm -rf $dest/lkm;
  if [ ! -f $dest/bin/nm ]; then
    ui_print "! NoMount module files missing in this zip: not installed.";
    rm -rf $dest;
    return 1;
  fi;
  chown -R 0:0 $dest;
  find $dest -type d -exec chmod 755 {} +;
  find $dest -type f -exec chmod 644 {} +;
  chmod 755 $dest/bin/nm $dest/*.sh;
  chcon -R u:object_r:system_file:s0 $dest 2>/dev/null;
  if ! $rec; then
    # Same as the manager: the module.prop and an "update" marker in
    # modules/nomount; at boot ksud moves modules_update/nomount over it.
    mkdir -p $mod;
    cp -f $dest/module.prop $mod/module.prop;
    touch $mod/update;
    chcon u:object_r:system_file:s0 $mod $mod/module.prop $mod/update 2>/dev/null;
  fi;
  rm -f /data/adb/metamodule;
  ln -s /data/adb/modules/nomount /data/adb/metamodule;
  mkdir -p /data/adb/nomount;
  $rec && rm -f /data/adb/nomount/.booting;
  mkdir -p /data/adb/ksu/bin;
  ln -sf /data/adb/modules/nomount/bin/nm /data/adb/ksu/bin/nm;
  if $rec; then
    ui_print "NoMount module installed ($mod, kernel ID $want_id).";
  else
    ui_print "NoMount module staged (kernel ID $want_id). It replaces the" "installed one when you reboot into this kernel.";
  fi;
  return 0;
}

nomount_check() {
  local want_id=@KERNEL_ID@ d= id= rec=false;
  nm_in_recovery && rec=true;
  mountpoint -q /data 2>/dev/null || mount /data 2>/dev/null;
  if [ ! -d /data/adb ]; then
    ui_print " " "! /data not mounted or decrypted: NoMount module not installed." "! Flash this zip again once /data can be read.";
    return 0;
  fi;
  ui_print " ";
  # A module staged for the next boot counts first: it is what will run.
  for d in /data/adb/modules_update/nomount /data/adb/modules/nomount; do
    [ -f $d/module.prop ] && break;
    d=;
  done;
  # Marked for removal in the manager: leave it, and do not install one.
  if [ -n "$d" ] && [ -f /data/adb/modules/nomount/remove ] && [ ! -d /data/adb/modules_update/nomount ]; then
    ui_print "NoMount module is marked for removal: left as it is (the driver in the kernel stays idle).";
    return 0;
  fi;
  if [ -n "$d" ]; then
    id=$(sed -n 's/^kernelId=//p' $d/module.prop | head -n1 | tr -d '\r ');
    if [ "$id" = "$want_id" ]; then
      ui_print "NoMount module matches this kernel (kernel ID $want_id).";
      return 0;
    fi;
    ui_print "Installed NoMount module was not made for this kernel (kernel ID ${id:-none}): replacing it.";
  fi;
  nm_install "$want_id" $rec && return 0;
  ui_print "! NoMount module not installed. Flash this zip again after fixing the" "! message above; the driver in the kernel does nothing without it.";
}
nomount_check;
