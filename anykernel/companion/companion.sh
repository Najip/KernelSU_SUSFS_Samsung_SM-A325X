#!/system/bin/sh
# A325X-Aigis-Najip-Companion: the engine. Everything the module does goes
# through this one script: the boot service, the WebUI and a terminal all
# call it the same way, so there is one place that knows the kernel's knobs.
#
#   companion.sh status            KEY=VALUE lines for the WebUI
#   companion.sh plan <name>       default | battery | balanced | performance | ultra
#   companion.sh set <key> <value> one Advanced setting (see adv_keys below)
#   companion.sh consent <name>    remember a confirmed warning (ultra | advanced)
#   companion.sh boot              called by service.sh once the phone is up
#   companion.sh diag              short report for the pre-filled GitHub issue
#   companion.sh logs              full log bundle into /sdcard/Download
#   companion.sh chargewatch       internal: loop for screen-on fast charging
#   companion.sh scrub <cmd>       zygote heap scrubber: on|off|once|status|...
#
# All values of the plans come from the knob inventory of a real SM-A325X on
# this kernel (2026-12-06): little cores 500-1800 MHz, big cores 850-2000 MHz,
# GPU table read from the kernel at run time (it differs between the stock and
# the Valhall build), MediaTek PPM for the CPU limits.
#
# COMPANION_ROOT is a test hook: with it set, every kernel/system path is
# looked up under that folder, so the script can be tested on a PC against a
# copy of the phone's files. It is never set on the phone.

MODID=a325x_aigis_najip_companion
R=${COMPANION_ROOT:-}
MODDIR=${COMPANION_MODDIR:-/data/adb/modules/$MODID}
DATA=$R/data/adb/a325x_companion
CFG=$DATA/cfg
LOG=$DATA/companion.log
REPO_URL=https://github.com/Najip/KernelSU_SUSFS_Samsung_SM-A325X

# Zygote heap scrubber (bin/zhs, built by CI). Its data lives under the module's
# own data dir so uninstall.sh clears it with everything else.
ZHS_BIN=$MODDIR/bin/zhs
SCRUB_DATA=$DATA/scrub
SCRUB_EXTRA=$SCRUB_DATA/extra_packages.txt
SCRUB_LOG=$SCRUB_DATA/runtime.log
SCRUB_OFF=$CFG/scrub_off

PPM=$R/proc/ppm/policy
GED_HAL=$R/sys/kernel/ged/hal
GED_PARAM=$R/sys/module/ged/parameters
BATT=$R/sys/class/power_supply/battery

mkdir -p "$CFG" 2>/dev/null

log() {
  echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
  # Keep the log small: it is only there to explain what the module did.
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 200000 ]; then
    tail -n 400 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
  fi
}

rd() { [ -r "$1" ] && head -n 1 "$1" 2>/dev/null; }

# wr <file> <value>: write a kernel knob. A missing file is not an error (the
# stock-GPU build has no GPU floor, another kernel version may drop a knob):
# it is logged and the rest goes on.
wr() {
  if [ ! -e "$1" ]; then log "skip (no such knob): $1"; return 1; fi
  if echo "$2" > "$1" 2>/dev/null; then return 0; fi
  log "write failed: $1 <- $2"
  return 1
}

cfg_get() { if [ -f "$CFG/$1" ]; then cat "$CFG/$1"; else echo "$2"; fi; }
cfg_set() { echo "$2" > "$CFG/$1"; }

# ---------------------------------------------------------------- kernel guard
# The module only knows this kernel's knobs, so it refuses to touch anything
# on another one. /proc/version is used instead of uname because SUSFS can
# spoof uname, but not /proc/version.
#
# This is a compatibility check and a credit notice, not a lock: the kernel is
# GPL-2.0, so a fork carries the same names. Telling official builds from
# forks needs a signature made by the official CI, which is planned.
kernel_reason=
kernel_ok() {
  ver=$(cat "$R/proc/version" 2>/dev/null)
  case "$ver" in
    *Aigis*) ;;
    *) kernel_reason="not the Aigis kernel"; return 1 ;;
  esac
  case "$ver" in
    *gh.Najip*) return 0 ;;
  esac
  # A build with the uname tag cleared still has this kernel's own knob.
  [ -e "$GED_PARAM/gpu_min_floor_khz" ] && return 0
  kernel_reason="an Aigis kernel, but not a build of $REPO_URL"
  return 1
}

# ------------------------------------------------------------------ GPU table
# Lines of /proc/gpufreq/gpufreq_opp_dump look like
#   [11] freq = 875000, volt = 95000, vsram = 85000, gpufreq_power = 1374
# Level 0 is the fastest. Prints "level khz" per line.
gpu_table() {
  sed -n 's/^\[\([0-9]*\)\] freq = \([0-9]*\),.*/\1 \2/p' "$R/proc/gpufreq/gpufreq_opp_dump" 2>/dev/null
}
# The fastest level that is not above <khz> (for a ceiling).
gpu_level_at_most() {
  gpu_table | while read -r lvl khz; do
    if [ "$khz" -le "$1" ]; then echo "$lvl"; break; fi
  done
}
gpu_last_level() { gpu_table | tail -n 1 | cut -d' ' -f1; }
gpu_khz_of_level() {
  gpu_table | while read -r lvl khz; do
    if [ "$lvl" = "$1" ]; then echo "$khz"; break; fi
  done
}

# --------------------------------------------------------- kernel's own values
# Taken once per boot, before the module changes anything, so "Default" can
# put back exactly what the kernel and the ROM had chosen.
snapshot_defaults() {
  boot=$(cat "$R/proc/sys/kernel/random/boot_id" 2>/dev/null)
  [ "$(cfg_get snap_boot none)" = "$boot" ] && return 0
  cfg_set snap_boot "$boot"
  cfg_set snap_gpu_ceil_level "$(rd "$GED_HAL/custom_upbound_gpu_freq" | cut -d' ' -f1)"
  cfg_set snap_gpu_floor "$(rd "$GED_PARAM/gpu_min_floor_khz")"
  cfg_set snap_tcp "$(rd "$R/proc/sys/net/ipv4/tcp_congestion_control")"
  cfg_set snap_iosched "$(sed -n 's/.*\[\([a-z-]*\)\].*/\1/p' "$R/sys/block/mmcblk0/queue/scheduler" 2>/dev/null)"
  cfg_set snap_swappiness "$(rd "$R/proc/sys/vm/swappiness")"
  cfg_set snap_schedstats "$(rd "$R/proc/sys/kernel/sched_schedstats")"
  log "kernel values saved for this boot"
}

# ----------------------------------------------------------------------- plans
# cpu_limits <little max> <big max> <little min> <big min>, kHz, -1 = no limit.
# MediaTek PPM "hard user limit": cluster 0 = six little cores, 1 = two big.
cpu_limits() {
  wr "$PPM/hard_userlimit_max_cpu_freq" "0 $1"
  wr "$PPM/hard_userlimit_max_cpu_freq" "1 $2"
  wr "$PPM/hard_userlimit_min_cpu_freq" "0 $3"
  wr "$PPM/hard_userlimit_min_cpu_freq" "1 $4"
}

# gpu_limits <ceiling kHz> <floor kHz>. Ceiling 0 = fastest level.
gpu_limits() {
  if [ "$1" = 0 ]; then lvl=0; else lvl=$(gpu_level_at_most "$1"); fi
  [ -n "$lvl" ] && wr "$GED_HAL/custom_upbound_gpu_freq" "$lvl"
  # The floor is this kernel's own knob (Valhall build). It is only read by
  # the kernel when the boost level is written, so write the slowest level
  # afterwards: the kernel raises it to the floor.
  if wr "$GED_PARAM/gpu_min_floor_khz" "$2"; then
    last=$(gpu_last_level)
    [ -n "$last" ] && wr "$GED_HAL/custom_boost_gpu_freq" "$last"
  fi
}

apply_plan() {
  case "$1" in
    default)
      # Nothing of the module stays active: limits off, the kernel's own GPU
      # values back.
      cpu_limits -1 -1 -1 -1
      wr "$GED_HAL/custom_upbound_gpu_freq" "$(cfg_get snap_gpu_ceil_level 0)"
      floor=$(cfg_get snap_gpu_floor "")
      [ -n "$floor" ] && gpu_limits "$(gpu_khz_of_level "$(cfg_get snap_gpu_ceil_level 0)")" "$floor"
      ;;
    battery)
      # Balanced with the peaks cut. Every core stays online and the GPU keeps
      # a floor, which is what keeps the 90 Hz UI from lagging.
      cpu_limits 1500000 1621000 -1 -1
      gpu_limits 875000 586000
      ;;
    balanced)
      # Stock-like: the GPU overclock (above 950 MHz) is not used.
      cpu_limits 1800000 1900000 -1 -1
      gpu_limits 950000 663000
      ;;
    performance)
      cpu_limits -1 -1 774000 998000
      gpu_limits 0 743000
      ;;
    ultra)
      # Hot and hungry. Thermal limits of the kernel still apply.
      cpu_limits -1 -1 1100000 1443000
      gpu_limits 0 875000
      ;;
    *) echo "unknown plan: $1" >&2; return 1 ;;
  esac
  cfg_set plan "$1"
  log "plan: $1"
}

# -------------------------------------------------------------------- Advanced
# Each key has the value "default" (leave the kernel's own value alone) or one
# of its own values. SUSFS settings are not here on purpose: see susfs_handlers.
adv_keys="tcp iosched swappiness schedstats fastcharge"

apply_adv() {
  key=$1; val=$(cfg_get "adv_$1" default)
  case "$key" in
    tcp)
      [ "$val" = default ] && val=$(cfg_get snap_tcp bbr)
      wr "$R/proc/sys/net/ipv4/tcp_congestion_control" "$val" ;;
    iosched)
      [ "$val" = default ] && val=$(cfg_get snap_iosched cfq)
      wr "$R/sys/block/mmcblk0/queue/scheduler" "$val" ;;
    swappiness)
      [ "$val" = default ] && val=$(cfg_get snap_swappiness 80)
      wr "$R/proc/sys/vm/swappiness" "$val" ;;
    schedstats)
      [ "$val" = default ] && val=$(cfg_get snap_schedstats 1)
      wr "$R/proc/sys/kernel/sched_schedstats" "$val" ;;
    fastcharge)
      if [ "$val" = on ]; then chargewatch_start; else chargewatch_stop; fi ;;
  esac
}

adv_valid() {
  case "$1:$2" in
    tcp:default|tcp:bbr|tcp:cubic|tcp:bic|tcp:reno) return 0 ;;
    iosched:default|iosched:cfq|iosched:deadline|iosched:noop) return 0 ;;
    swappiness:default|swappiness:60|swappiness:80|swappiness:100) return 0 ;;
    schedstats:default|schedstats:0|schedstats:1) return 0 ;;
    fastcharge:default|fastcharge:on) return 0 ;;
  esac
  return 1
}

# Screen-on fast charging. Samsung's battery driver slows charging when the
# ROM lowers "siop_level" (a throttle the ROM sets from the screen state and
# its own heat rules) and when it reports the screen as on. The ROM writes
# both again and again, so the module has to keep them at "no throttle" while
# a charger is connected. The kernel's own temperature limits are a different
# mechanism and keep working.
PIDFILE=$DATA/chargewatch.pid
chargewatch_running() {
  [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null
}
chargewatch_start() {
  chargewatch_running && return 0
  ( sh "$0" chargewatch > /dev/null 2>&1 & echo $! > "$PIDFILE" )
  log "screen-on fast charging: on"
}
chargewatch_stop() {
  chargewatch_running && kill "$(cat "$PIDFILE")" 2>/dev/null
  rm -f "$PIDFILE"
}
chargewatch_loop() {
  while [ "$(cfg_get adv_fastcharge default)" = on ]; do
    case "$(rd "$BATT/status")" in
      Charging)
        [ "$(rd "$BATT/siop_level")" = 100 ] || wr "$BATT/siop_level" 100
        wr "$BATT/lcd" 0
        sleep 10 ;;
      *) sleep 30 ;;
    esac
  done
}

# ---------------------------------------------------------------------- SUSFS
# SUSFS settings belong to whatever already manages SUSFS on the phone. The
# module only reports who that is, so the WebUI can show its own SUSFS items
# greyed out as "handled by <name>", and warns when two of them are active,
# because two managers writing the same settings fight each other.
susfs_handlers() {
  for m in "$R"/data/adb/modules/*; do
    [ -f "$m/module.prop" ] || continue
    [ -f "$m/disable" ] && continue
    [ -f "$m/remove" ] && continue
    id=$(sed -n 's/^id=//p' "$m/module.prop" | head -n 1)
    name=$(sed -n 's/^name=//p' "$m/module.prop" | head -n 1)
    [ "$id" = "$MODID" ] && continue
    case "$id" in
      brene) echo "BRENE" ;;
      susfs4ksu) echo "susfs4ksu module" ;;
      *)
        # Any other module that calls itself a SUSFS module.
        case "$id $name" in
          *[Ss][Uu][Ss][Ff][Ss]*) echo "${name:-$id}" ;;
        esac ;;
    esac
  done
}
# Managers with their own SUSFS screens. They only count as a handler when no
# module does the job: the screens exist whether the user uses them or not.
susfs_manager() {
  pkgs=$( (cat "$R/data/system/packages.list" 2>/dev/null | cut -d' ' -f1) )
  case "$pkgs" in
    *com.resukisu.resukisu*) echo "BakaSU / ReSukiSU manager"; return ;;
    *com.sukisu.ultra*) echo "SukiSU Ultra manager"; return ;;
  esac
}
susfs_bin() {
  for b in "$R/data/adb/ksu/bin/ksu_susfs" "$R/data/adb/ksu/bin/susfs"; do
    [ -x "$b" ] && { echo "$b"; return; }
  done
}

# ------------------------------------------------------------ zygote heap scrub
# A small native daemon (bin/zhs) wipes leftover package-name strings that
# zygote keeps in its ART heap after forking an app. A later isolated process
# can read those through an HPROF dump, which is how detectors (e.g. Duck) spot
# a hidden app or the root manager even when SUSFS hides everything at the
# kernel level. Targets come from the HMA-OSS config, an editable extra list,
# and the installed root-manager package (added so its own leftover is cleaned
# too). Source and MIT licence are in src/zhs; it is on by default.
scrub_available() { [ -x "$ZHS_BIN" ]; }
scrub_enabled()   { [ ! -f "$SCRUB_OFF" ]; }
scrub_running()   { pgrep -x zhs >/dev/null 2>&1; }

scrub_setup() {
  mkdir -p "$SCRUB_DATA" 2>/dev/null
  chmod 0700 "$SCRUB_DATA" 2>/dev/null
  if [ ! -f "$SCRUB_EXTRA" ]; then
    printf '%s\n' "# Extra packages to scrub from the zygote heap (one per line, # starts a comment)." > "$SCRUB_EXTRA"
    chmod 0600 "$SCRUB_EXTRA" 2>/dev/null
  fi
}

# Known root-manager packages installed on the phone: the apps whose own
# startup leaves the residue behind.
scrub_manager_pkgs() {
  list=$(cut -d' ' -f1 "$R/data/system/packages.list" 2>/dev/null | tr '\n' ' ')
  for p in com.resukisu.resukisu com.sukisu.ultra me.weishu.kernelsu com.rifsxd.ksunext; do
    case " $list " in *" $p "*) echo "$p" ;; esac
  done
}
scrub_pkg_args() { for p in $(scrub_manager_pkgs); do printf ' --pkg %s' "$p"; done; }

scrub_start() {
  scrub_available || { log "scrub: binary missing"; return 1; }
  kernel_ok       || { log "scrub: not started ($kernel_reason)"; return 0; }
  scrub_enabled   || { log "scrub: off, not started"; return 0; }
  scrub_setup
  pkill -x zhs >/dev/null 2>&1
  "$ZHS_BIN" --daemon --extra "$SCRUB_EXTRA" --log "$SCRUB_LOG" $(scrub_pkg_args) >/dev/null 2>&1 &
  log "scrub: daemon started"
}
scrub_stop() { pkill -x zhs >/dev/null 2>&1; log "scrub: daemon stopped"; }

scrub_status() {
  if scrub_available; then echo "SCRUB_BIN=1"; else echo "SCRUB_BIN=0"; fi
  if kernel_ok;       then echo "SCRUB_KERNEL=1"; else echo "SCRUB_KERNEL=0"; fi
  if scrub_enabled;   then echo "SCRUB_ENABLED=1"; else echo "SCRUB_ENABLED=0"; fi
  if scrub_running;   then echo "SCRUB_RUNNING=1"; else echo "SCRUB_RUNNING=0"; fi
  if scrub_available; then
    echo "SCRUB_VERSION=$("$ZHS_BIN" --version 2>/dev/null)"
    scrub_setup
    n=$("$ZHS_BIN" --list-targets --extra "$SCRUB_EXTRA" $(scrub_pkg_args) 2>/dev/null | sed -n 's/^Targets (\([0-9]*\)).*/\1/p')
    echo "SCRUB_TARGETS=${n:-0}"
  else
    echo "SCRUB_VERSION="
    echo "SCRUB_TARGETS=0"
  fi
  echo "SCRUB_MANAGERS=$(scrub_manager_pkgs | tr '\n' ' ' | sed 's/ *$//')"
}

# --------------------------------------------------------------------- status
status() {
  if kernel_ok; then echo "KERNEL_OK=1"; else echo "KERNEL_OK=0"; echo "KERNEL_REASON=$kernel_reason"; fi
  echo "VERSION=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)"
  echo "KERNEL=$(cut -d' ' -f3- "$R/proc/version" 2>/dev/null | cut -d'(' -f1)"
  echo "ROM=$(getprop ro.build.display.id 2>/dev/null)"
  echo "ANDROID=$(getprop ro.build.version.release 2>/dev/null)"
  echo "PLAN=$(cfg_get plan default)"
  echo "CPU_L_MAX=$(rd "$R/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
  echo "CPU_B_MAX=$(rd "$R/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"
  echo "CPU_L_MIN=$(rd "$R/sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq")"
  echo "CPU_B_MIN=$(rd "$R/sys/devices/system/cpu/cpufreq/policy6/scaling_min_freq")"
  echo "GPU_NOW=$(rd "$GED_HAL/current_freqency" | cut -d' ' -f2)"
  echo "GPU_CEIL=$(gpu_khz_of_level "$(rd "$GED_HAL/custom_upbound_gpu_freq" | cut -d' ' -f1)")"
  if [ -e "$GED_PARAM/gpu_min_floor_khz" ]; then
    echo "GPU_FLOOR=$(rd "$GED_PARAM/gpu_min_floor_khz")"
  else
    echo "GPU_FLOOR=unsupported"
  fi
  echo "GPU_MAX=$(gpu_table | head -n 1 | cut -d' ' -f2)"
  for z in "$R"/sys/class/thermal/thermal_zone*; do
    case "$(rd "$z/type")" in
      mtktscpu) echo "TEMP_CPU=$(rd "$z/temp")" ;;
      battery) echo "TEMP_BATT=$(rd "$z/temp")" ;;
    esac
  done
  echo "BATT_STATUS=$(rd "$BATT/status")"
  for k in $adv_keys; do echo "ADV_$k=$(cfg_get "adv_$k" default)"; done
  echo "NOW_tcp=$(rd "$R/proc/sys/net/ipv4/tcp_congestion_control")"
  echo "NOW_iosched=$(sed -n 's/.*\[\([a-z-]*\)\].*/\1/p' "$R/sys/block/mmcblk0/queue/scheduler" 2>/dev/null)"
  echo "NOW_swappiness=$(rd "$R/proc/sys/vm/swappiness")"
  echo "NOW_schedstats=$(rd "$R/proc/sys/kernel/sched_schedstats")"
  echo "CONSENT_ultra=$(cfg_get consent_ultra 0)"
  echo "CONSENT_advanced=$(cfg_get consent_advanced 0)"
  h=$(susfs_handlers | tr '\n' '|' | sed 's/|$//')
  echo "SUSFS_MODULES=$h"
  echo "SUSFS_MANAGER=$(susfs_manager)"
  bin=$(susfs_bin)
  if [ -n "$bin" ]; then echo "SUSFS_VERSION=$("$bin" show version 2>/dev/null | head -n 1)"; else echo "SUSFS_VERSION="; fi
}

# ------------------------------------------------------- issue report and logs
# Short and without anything personal: it goes into a public issue.
diag() {
  echo "COMPANION=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)"
  echo "KERNEL=$(cut -d' ' -f3- "$R/proc/version" 2>/dev/null | cut -d'(' -f1)"
  echo "ROM=$(getprop ro.build.display.id 2>/dev/null) (Android $(getprop ro.build.version.release 2>/dev/null), model $(getprop ro.product.model 2>/dev/null))"
  mgr=$(susfs_manager)
  echo "ROOT=${mgr:-unknown manager}, SUSFS $(b=$(susfs_bin); [ -n "$b" ] && "$b" show version 2>/dev/null | head -n 1)"
  echo "GPU=$(rd "$R/sys/class/misc/mali0/device/gpuinfo"), table max $(gpu_table | head -n 1 | cut -d' ' -f2) kHz"
  echo "PLAN=$(cfg_get plan default)"
  adv=
  for k in $adv_keys; do adv="$adv $k=$(cfg_get "adv_$k" default)"; done
  echo "ADVANCED=$adv"
  echo "SUSFS_HANDLERS=$(susfs_handlers | tr '\n' ',' | sed 's/,$//')"
  echo "LOG_BEGIN"
  tail -n 25 "$LOG" 2>/dev/null
  echo "--- kernel warnings"
  dmesg 2>/dev/null | grep -i -E "error|fail|panic|BUG|Oops" | grep -v -i "audit\|avc" | tail -n 12
}

logs() {
  out=$R/sdcard/Download/A325X-Companion-log-$(date +%Y%m%d_%H%M%S).txt
  {
    echo "A325X-Aigis-Najip-Companion log - $(date)"
    echo; echo "===== status"; status
    echo; echo "===== module log"; cat "$LOG" 2>/dev/null
    echo; echo "===== /proc/version"; cat "$R/proc/version" 2>/dev/null
    echo; echo "===== PPM limits"; cat "$PPM/hard_userlimit_cpu_freq" 2>/dev/null
    echo; echo "===== GPU"; cat "$R/proc/gpufreq/gpufreq_var_dump" 2>/dev/null
    echo; echo "===== battery"
    for f in status siop_level current_now temp capacity; do echo "$f=$(rd "$BATT/$f")"; done
    echo; echo "===== dmesg (last 400 lines)"; dmesg 2>/dev/null | tail -n 400
    echo; echo "===== last_kmsg (last 200 lines)"; tail -n 200 "$R/proc/last_kmsg" 2>/dev/null
  } > "$out" 2>&1
  echo "$out"
}

# ------------------------------------------------------------------------ main
case "$1" in
  status) status ;;
  plan)
    kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
    snapshot_defaults
    apply_plan "$2" || exit 1
    echo "ok" ;;
  set)
    kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
    adv_valid "$2" "$3" || { echo "bad value: $2 $3" >&2; exit 1; }
    snapshot_defaults
    cfg_set "adv_$2" "$3"
    apply_adv "$2"
    log "advanced: $2 = $3"
    echo "ok" ;;
  consent)
    case "$2" in ultra|advanced) cfg_set "consent_$2" 1; echo "ok" ;; *) exit 1 ;; esac ;;
  boot)
    if ! kernel_ok; then log "boot: nothing applied ($kernel_reason)"; exit 0; fi
    snapshot_defaults
    plan=$(cfg_get plan default)
    [ "$plan" = default ] || apply_plan "$plan"
    for k in $adv_keys; do
      [ "$(cfg_get "adv_$k" default)" = default ] || apply_adv "$k"
    done
    log "boot: plan $plan applied" ;;
  diag) diag ;;
  logs) logs ;;
  chargewatch) chargewatch_loop ;;
  scrub)
    case "$2" in
      boot) scrub_start ;;
      on)   kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
            rm -f "$SCRUB_OFF"; scrub_start; echo ok ;;
      off)  : > "$SCRUB_OFF"; scrub_stop; echo ok ;;
      once)
        scrub_available || { echo "scrub binary not installed" >&2; exit 1; }
        kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
        scrub_setup
        "$ZHS_BIN" --once --extra "$SCRUB_EXTRA" --log "$SCRUB_LOG" $(scrub_pkg_args)
        echo ok ;;
      dry)
        scrub_available || { echo "scrub binary not installed" >&2; exit 1; }
        kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
        scrub_setup
        "$ZHS_BIN" --dry-run --extra "$SCRUB_EXTRA" --log "$SCRUB_LOG" $(scrub_pkg_args) ;;
      targets)
        scrub_available || { echo "scrub binary not installed" >&2; exit 1; }
        scrub_setup
        "$ZHS_BIN" --list-targets --extra "$SCRUB_EXTRA" $(scrub_pkg_args) ;;
      log)      tail -n 80 "$SCRUB_LOG" 2>/dev/null ;;
      getextra) scrub_setup; cat "$SCRUB_EXTRA" 2>/dev/null ;;
      setextra)
        scrub_setup
        printf '%s' "$3" | base64 -d > "$SCRUB_EXTRA" 2>/dev/null || { echo "bad data" >&2; exit 1; }
        chmod 0600 "$SCRUB_EXTRA" 2>/dev/null
        log "scrub: extra packages updated"
        echo ok ;;
      status) scrub_status ;;
      pkgs)   scrub_manager_pkgs ;;
      *) echo "usage: scrub on|off|once|dry|targets|log|getextra|setextra|status|pkgs" >&2; exit 1 ;;
    esac ;;
  *) sed -n '2,14p' "$0" ;;
esac
