#!/system/bin/sh
# Installer. The module only knows the knobs of one kernel, so installing it
# anywhere else is refused here, before anything is copied. In recovery
# /proc/version is the recovery's own kernel and says nothing about the phone,
# so the check only runs when installing from a root manager; companion.sh
# checks again every time it is asked to change something.

REPO_URL=https://github.com/Najip/KernelSU_SUSFS_Samsung_SM-A325X

if [ "$BOOTMODE" = true ]; then
  ver=$(cat /proc/version 2>/dev/null)
  ok=0
  case "$ver" in
    *Aigis*gh.Najip*) ok=1 ;;
    *Aigis*) [ -e /sys/module/ged/parameters/gpu_min_floor_khz ] && ok=1 ;;
  esac
  if [ "$ok" != 1 ]; then
    ui_print "*********************************************"
    ui_print " This module is for the A325X Aigis kernel"
    ui_print " by Najip only. This phone runs another one:"
    ui_print " $(echo "$ver" | cut -d' ' -f3)"
    ui_print " Kernel: $REPO_URL"
    ui_print "*********************************************"
    abort " Nothing was installed."
  fi
fi

ui_print "- A325X Aigis Najip Companion"
ui_print "- Open its WebUI in your root manager to pick a power plan."
ui_print "- Until you pick one, the module changes nothing."

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/companion.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
