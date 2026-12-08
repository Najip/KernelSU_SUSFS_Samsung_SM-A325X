#!/system/bin/sh
# Runs at the boot that removes the module. Kernel settings are already back
# to normal after that reboot. What stays by itself is put back once Android
# is up (pm and settings need it): apps the LumiROM tab turned off, the
# animation speed and blur setting it changed, and fully compiled apps.
DATA=/data/adb/a325x_companion
CFG=$DATA/cfg
(
  n=0
  until [ "$(getprop sys.boot_completed)" = 1 ] || [ $n -ge 300 ]; do sleep 2; n=$((n + 2)); done
  for p in $(cat "$CFG/lumi_off" 2>/dev/null); do pm enable "$p" >/dev/null 2>&1; done
  for k in window_animation_scale transition_animation_scale animator_duration_scale; do
    [ -f "$CFG/lumi_orig_$k" ] || continue
    v=$(cat "$CFG/lumi_orig_$k")
    if [ -z "$v" ] || [ "$v" = null ]; then settings delete global "$k" >/dev/null 2>&1
    else settings put global "$k" "$v" >/dev/null 2>&1; fi
  done
  if [ -f "$CFG/lumi_orig_blur" ]; then
    v=$(cat "$CFG/lumi_orig_blur"); [ -z "$v" ] || [ "$v" = null ] && v=0
    for ns in secure system global; do
      for k in accessibility_reduce_transparency reduce_transparency; do
        settings list "$ns" 2>/dev/null | grep -q "^$k=" && settings put "$ns" "$k" "$v" >/dev/null 2>&1
      done
    done
  fi
  if [ -f "$CFG/lumi_compiled" ]; then
    for p in com.android.systemui com.sec.android.app.launcher com.android.settings; do
      cmd package compile -m speed-profile -f "$p" >/dev/null 2>&1
    done
  fi
  rm -rf "$DATA"
) &
