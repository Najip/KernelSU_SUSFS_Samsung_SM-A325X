#!/system/bin/sh
# Installer. The module only knows the knobs of one kernel, so installing it
# anywhere else is refused here, before anything is copied. In recovery
# /proc/version is the recovery's own kernel and says nothing about the phone,
# so the check only runs when installing from a root manager; companion.sh
# checks again every time it is asked to change something.

REPO_URL=https://github.com/Najip/KernelSU_SUSFS_Samsung_SM-A325X
# COMPANION_ROOT is a test hook (tests/run.sh), as in companion.sh.
R=${COMPANION_ROOT:-}
LIVE_DIR=$R/data/adb/modules/a325x_aigis_najip_companion

if [ "$BOOTMODE" = true ]; then
  ver=$(cat "$R/proc/version" 2>/dev/null)
  ok=0
  case "$ver" in
    *Aigis*gh.Najip*) ok=1 ;;
    *Aigis*) [ -e "$R/sys/module/ged/parameters/gpu_min_floor_khz" ] && ok=1 ;;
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
ui_print "- Open its WebUI in your root manager to pick a power plan"
ui_print "-   (until you do, plans change nothing)."
ui_print "- The zygote heap scrub runs by default; toggle it in the WebUI."

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/companion.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
[ -f "$MODPATH/bin/zhs" ] && set_perm "$MODPATH/bin/zhs" 0 0 0755

# Hot install. The root manager unpacks a module into modules_update/<id> and
# only moves it into place at the next boot. This module has nothing that the
# system mounts or loads at boot (only scripts and the WebUI), so the same
# files are also put into the live folder now, and the "update" marker that
# the manager leaves is taken away afterwards: the module works at once and
# the manager does not ask for a reboot. First installs and updates alike.
# Not in recovery (nothing is running there), and if any step fails the
# normal install stays as it is and a reboot finishes it.
hot_install() {
  [ "$BOOTMODE" = true ] || return 1
  [ "$MODPATH" != "$LIVE_DIR" ] || return 1
  mkdir -p "$LIVE_DIR" || return 1
  for f in module.prop companion.sh heat_check.sh app_ctl.sh service.sh uninstall.sh action.sh; do
    cp -f "$MODPATH/$f" "$LIVE_DIR/$f" || return 1
  done
  for f in icon.png kernel_update.sh build_id lumi9_apps.txt; do
    [ -f "$MODPATH/$f" ] && cp -f "$MODPATH/$f" "$LIVE_DIR/$f"
  done
  # The scrubber binary (only present when CI built it into this ZIP).
  if [ -f "$MODPATH/bin/zhs" ]; then
    mkdir -p "$LIVE_DIR/bin" && cp -f "$MODPATH/bin/zhs" "$LIVE_DIR/bin/zhs" || return 1
  fi
  # The kernel updater's downloader (also only in CI-built ZIPs).
  if [ -f "$MODPATH/bin/dl.jar" ]; then
    mkdir -p "$LIVE_DIR/bin" && cp -f "$MODPATH/bin/dl.jar" "$LIVE_DIR/bin/dl.jar" || return 1
  fi
  # The WebUI is swapped through a new folder: if the copy fails, the old
  # one stays instead of being deleted first.
  rm -rf "$LIVE_DIR/webroot.new"
  cp -rf "$MODPATH/webroot" "$LIVE_DIR/webroot.new" || return 1
  [ -s "$LIVE_DIR/webroot.new/index.html" ] || { rm -rf "$LIVE_DIR/webroot.new"; return 1; }
  rm -rf "$LIVE_DIR/webroot"
  mv "$LIVE_DIR/webroot.new" "$LIVE_DIR/webroot" || return 1
  # Installing again takes back an uninstall asked for earlier. A module that
  # was turned off stays off ("disable" is not touched).
  rm -f "$LIVE_DIR/remove"
  set_perm_recursive "$LIVE_DIR" 0 0 0755 0644
  set_perm "$LIVE_DIR/companion.sh" 0 0 0755
  set_perm "$LIVE_DIR/service.sh" 0 0 0755
  set_perm "$LIVE_DIR/uninstall.sh" 0 0 0755
  set_perm "$LIVE_DIR/action.sh" 0 0 0755
  [ -f "$LIVE_DIR/bin/zhs" ] && set_perm "$LIVE_DIR/bin/zhs" 0 0 0755
  return 0
}

if hot_install; then
  # The manager writes its "update" marker after this script ends: clear it
  # then (twice, in case the manager is slow), with the staged copy.
  (
    sleep 1
    rm -f "$LIVE_DIR/update"
    rm -rf "$MODPATH"
    sleep 2
    rm -f "$LIVE_DIR/update"
  ) >/dev/null 2>&1 &
  # Start the zygote heap scrubber now (if enabled and built into this ZIP), so
  # it works without a reboot, like the rest of the module.
  sh "$LIVE_DIR/companion.sh" scrub boot >/dev/null 2>&1
  # The heat guard: a loop of the version before ends, this version's starts
  # (if the plan in use has one).
  sh "$LIVE_DIR/companion.sh" heatguard restart >/dev/null 2>&1
  # The same for the loop that carries out the companion app's requests
  # (does nothing on a kernel without the app control).
  sh "$LIVE_DIR/companion.sh" ctl restart >/dev/null 2>&1
  ui_print "- Ready now, no reboot needed."
elif [ "$BOOTMODE" = true ]; then
  ui_print "- Reboot to finish the install."
fi
