
## Companion app (the APK in app/ of this zip): installed while flashing where
## that is possible, the way Magisk installs its own app.
##  - Android is running (root manager, kernel flasher app): this script runs
##    as root there, so the app is installed at once ("cmd package install", what pm runs).
##  - Recovery, root kernel: Android is not running. The APK is left in
##    /data/adb/a325x_companion/app with a one-time script in
##    /data/adb/service.d. The root manager runs that script at the next boot;
##    it installs the app and removes itself and the APK.
##  - Recovery, no-root kernel: nothing on the phone may install an app at
##    boot, so the APK is copied to the Download folder to be tapped once.
## The same copy is made whenever an install does not work.
## Not wanted: make the empty file /data/adb/a325x_companion/no_app (root
## kernels), and the app is neither installed nor copied.
## The APK's file name and whether this kernel has root (the two words in
## @ signs below) are filled in by scripts/package_zip.sh.
app_to_download() {
  local d= hot=$2;
  for d in $([ "$hot" = 1 ] && echo /sdcard/Download /data/media/0/Download || echo /data/media/0/Download /sdcard/Download); do
    [ -d "$d" ] || continue;
    # What is there under that name goes first: a link left there would
    # otherwise be followed, and this runs as root.
    rm -f "$d/@APP_FILE@" 2>/dev/null;
    cp -f "$1" "$d/@APP_FILE@" 2>/dev/null || continue;
    case "$d" in
      /data/media/*)
        # Written around Android's storage layer: give it the owner, mode
        # and label that layer gives a downloaded file.
        chown 1023:1023 "$d/@APP_FILE@" 2>/dev/null;
        chmod 664 "$d/@APP_FILE@" 2>/dev/null;
        chcon u:object_r:media_rw_data_file:s0 "$d/@APP_FILE@" 2>/dev/null;;
    esac;
    APP_DEST="your Download folder";
    return 0;
  done;
  # No internal storage to write to (not decrypted in this recovery): next
  # to this ZIP, when that is a real folder (SD card, USB stick).
  d=$(dirname "$ZIPFILE" 2>/dev/null);
  case "$d" in ""|.|/|/sideload|/tmp|/tmp/*|/dev/*|/data/local/tmp*) return 1;; esac;
  rm -f "$d/@APP_FILE@" 2>/dev/null;
  cp -f "$1" "$d/@APP_FILE@" 2>/dev/null || return 1;
  APP_DEST="the folder this ZIP is in ($d)";
  return 0;
}
app_install() {
  local apk=$AKHOME/app/@APP_FILE@ root=@APP_ROOT@ hot=0 out= stage=/data/adb/a325x_companion/app;
  [ -f "$apk" ] || return 0;
  [ "$BOOTMODE" = true ] && hot=1;
  ps -A 2>/dev/null | grep zygote | grep -v grep >/dev/null && hot=1;
  mountpoint -q /data 2>/dev/null || mount /data 2>/dev/null;
  ui_print " " "Companion app...";
  if [ -e /data/adb/a325x_companion/no_app ]; then
    ui_print "Not installed: you turned that off (/data/adb/a325x_companion/no_app).";
    return 0;
  fi;
  if [ $hot = 1 ]; then
    # The APK goes to the package manager through a pipe, so it does not
    # matter where this ZIP was unpacked or how that folder is labelled.
    out=$(cat "$apk" | /system/bin/cmd package install -r -S "$(stat -c %s "$apk")" 2>&1);
    case "$out" in
      *Success*)
        rm -f /data/adb/service.d/a325x-companion-app.sh /data/adb/a325x_companion/app/companion.apk 2>/dev/null;
        ui_print "Companion app installed. Find it in your app list:" "A325X Companion.";
        return 0;;
      *VERSION_DOWNGRADE*)
        ui_print "A newer companion app is installed already: kept.";
        return 0;;
      *UPDATE_INCOMPATIBLE*)
        ui_print "! The installed companion app was signed with another key, so this" "! one cannot replace it. Uninstall the old one, then install the APK.";;
      *)
        ui_print "! The app could not be installed now:" "! $(echo "$out" | tail -n 1)";;
    esac;
  elif [ "$root" = 1 ] && [ -d /data/adb ]; then
    mkdir -p $stage /data/adb/service.d;
    if cp -f "$apk" $stage/companion.apk; then
      cat > /data/adb/service.d/a325x-companion-app.sh <<'A325X_APP_EOF'
#!/system/bin/sh
# One-time: installs the A325X companion app that the kernel ZIP left on the
# phone when it was flashed in recovery, then removes itself and the APK.
# Written by the kernel ZIP (anykernel/app-install.sh in its build repo).
(
  n=0
  until [ "$(/system/bin/getprop sys.boot_completed)" = 1 ]; do
    sleep 5
    n=$((n + 1))
    # Not booted after 10 minutes: leave everything for the next boot.
    [ $n -ge 120 ] && exit 0
  done
  sleep 15
  apk=/data/adb/a325x_companion/app/companion.apk
  if [ -f $apk ] && [ ! -e /data/adb/a325x_companion/no_app ]; then
    out=$(cat $apk | /system/bin/cmd package install -r -S "$(stat -c %s $apk)" 2>&1)
    /system/bin/log -t a325x_companion "app install: $out"
    case "$out" in
      *Success*|*VERSION_DOWNGRADE*) ;;
      *)
        # Could not be installed (for example another signing key): put the
        # APK where it can be found and installed by hand.
        rm -f "/sdcard/Download/@APP_FILE@" 2>/dev/null
        cp -f $apk "/sdcard/Download/@APP_FILE@" 2>/dev/null \
          && /system/bin/log -t a325x_companion "app not installed; APK copied to Download" ;;
    esac
  fi
  rm -f /data/adb/a325x_companion/app/companion.apk /data/adb/service.d/a325x-companion-app.sh
) &
A325X_APP_EOF
      chown 0:0 /data/adb/service.d/a325x-companion-app.sh $stage/companion.apk;
      chmod 755 /data/adb/service.d/a325x-companion-app.sh;
      chmod 600 $stage/companion.apk;
      ui_print "The companion app installs itself after the next boot" "(about half a minute after the lock screen shows).";
      return 0;
    fi;
    ui_print "! The app could not be left for the next boot.";
  elif [ "$root" != 1 ]; then
    ui_print "Without root, an app cannot be installed while flashing.";
  else
    ui_print "! /data/adb not found (data not mounted or decrypted).";
  fi;
  if app_to_download "$apk" $hot; then
    ui_print "Its APK is now in $APP_DEST:" "@APP_FILE@" "After booting, open My Files, tap it and choose Install.";
  else
    ui_print "! The APK could not be copied to the phone's storage either." "! Take it from this ZIP (folder app/) or from the build's page.";
  fi;
}
app_install;
