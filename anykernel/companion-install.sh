## Companion module (power plans, kernel settings, logs, issue reports; its
## WebUI opens from the root manager): installs the root module
## a325x_aigis_najip_companion (folder companion/ of this zip) straight into
## /data/adb/modules. A module the user turned off stays off, one marked for
## removal in the manager is not put back, and a newer one installed by hand
## is kept. The module keeps its settings outside its own folder
## (/data/adb/a325x_companion), so replacing it loses nothing.
## Works the same when this zip is flashed in Android from the root manager
## (hot install): the module has nothing that is mounted or loaded at boot,
## so its files can be replaced while it runs, and it is usable at once.
companion_install() {
  local id=a325x_aigis_najip_companion;
  local mod=/data/adb/modules/$id new= old= off=0 hot=0;
  [ "$BOOTMODE" = true ] && hot=1;
  ps -A 2>/dev/null | grep zygote | grep -v grep >/dev/null && hot=1;
  mountpoint -q /data 2>/dev/null || mount /data 2>/dev/null;
  ui_print " " "Installing the companion module...";
  if [ ! -d /data/adb ]; then
    ui_print "! /data/adb not found (data not mounted or decrypted)." "! Kernel is installed, the companion module is not: install its ZIP from the root manager.";
    return 0;
  fi;
  new=$(sed -n 's/^versionCode=//p' $AKHOME/companion/module.prop);
  old=$(sed -n 's/^versionCode=//p' $mod/module.prop 2>/dev/null);
  if [ -n "$old" ] && [ -n "$new" ] && [ "$old" -gt "$new" ] 2>/dev/null; then
    ui_print "A newer companion module is installed already: kept.";
    return 0;
  fi;
  if [ -e $mod/remove ]; then
    ui_print "Companion module is marked for removal in the manager: not installed.";
    return 0;
  fi;
  [ -e $mod/disable ] && off=1;
  rm -rf $mod /data/adb/modules_update/$id;
  mkdir -p $mod;
  cp -rf $AKHOME/companion/. $mod/;
  [ $off = 1 ] && touch $mod/disable;
  chown -R 0:0 $mod;
  find $mod -type d -exec chmod 755 {} \;;
  find $mod -type f -exec chmod 644 {} \;;
  chmod 755 $mod/companion.sh $mod/service.sh $mod/uninstall.sh $mod/action.sh;
  [ -f $mod/bin/zhs ] && chmod 755 $mod/bin/zhs;
  chcon -R u:object_r:system_file:s0 $mod 2>/dev/null;
  ui_print "Companion module $(sed -n 's/^version=//p' $mod/module.prop) installed$([ $off = 1 ] && echo ' (still turned off, as before)').";
  if [ $hot = 1 ]; then
    if [ $off != 1 ]; then
      sh $mod/companion.sh scrub boot >/dev/null 2>&1;
      # Loops of the version before end, this version's start: the heat guard
      # (if the plan in use has one) and the loop for the companion app's
      # requests (only on a kernel with the app control).
      sh $mod/companion.sh heatguard restart >/dev/null 2>&1;
      sh $mod/companion.sh ctl restart >/dev/null 2>&1;
    fi;
    ui_print " " "How to open it: in your root manager, find this module" "(A325X Aigis Najip Companion) and tap its WebUI (globe / Open)." "There you pick a power plan and turn the zygote heap scrub on/off" "(it is on by default). Ready now, no reboot needed for the module.";
  else
    ui_print " " "How to open it: reboot, then in your root manager find this" "module (A325X Aigis Najip Companion) and tap its WebUI (globe / Open)." "There you pick a power plan and manage the zygote heap scrub.";
  fi;
}
companion_install;
