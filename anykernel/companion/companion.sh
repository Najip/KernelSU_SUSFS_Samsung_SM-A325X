#!/system/bin/sh
# A325X-Aigis-Najip-Companion: the engine. Everything the module does goes
# through this one script: the boot service, the WebUI and a terminal all
# call it the same way, so there is one place that knows the kernel's knobs.
#
#   companion.sh status            KEY=VALUE lines for the WebUI
#   companion.sh plan <name>       default | battery | balanced | performance | ultra | custom
#   companion.sh custom <key> <v>  one value of the Custom plan (see custom_keys below)
#   companion.sh set <key> <value> one Advanced setting (see adv_keys below)
#   companion.sh lumi <cmd>        LumiROM 9 tuning: status|set|compile|apps|off|on (see lumi_*)
#   companion.sh consent <name>    remember a confirmed warning (ultra | advanced)
#   companion.sh boot              called by service.sh once the phone is up
#   companion.sh diag              short report for the pre-filled GitHub issue
#   companion.sh logs              full log bundle into /sdcard/Download
#   companion.sh chargewatch       internal: loop for screen-on fast charging
#   companion.sh scrub <cmd>       zygote heap scrubber: on|off|once|status|...
#
# Plans and the Custom plan work on any ROM with this kernel. The LumiROM
# tuning only shows up and only works on LumiROM 9.x (ro.lumi.rom.ver.code
# 90000-99999): its values come from a probe of LumiROM 9.0.4 on this phone
# (2026-12-08), and older or newer LumiROM releases are not supported.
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
# schedutil has one set of tunables for both clusters on this kernel (no
# governor per policy). usrtch is MediaTek's touch boost (perfmgr).
SU=$R/sys/devices/system/cpu/cpufreq/schedutil
TCH=$R/proc/perfmgr/tchbst/user/usrtch
EMMC=$R/sys/block/mmcblk0/queue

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
# put back exactly what the kernel and the ROM had chosen. A value this version
# reads for the first time is also taken during a boot that already has a
# snapshot: no older version of the module ever changed it.
snap() {
  if [ "$snap_new" = 1 ]; then cfg_set "snap_$1" "$2"
  elif [ ! -f "$CFG/snap_$1" ] && [ -n "$2" ]; then cfg_set "snap_$1" "$2"; fi
}
# usrtch prints "name:<tab>value" lines, e.g. "duration(ns):	100000000".
tch_get() { sed -n "s/^$1:[[:space:]]*//p" "$TCH" 2>/dev/null | head -n 1; }
snapshot_defaults() {
  boot=$(cat "$R/proc/sys/kernel/random/boot_id" 2>/dev/null)
  snap_new=0
  if [ "$(cfg_get snap_boot none)" != "$boot" ]; then snap_new=1; cfg_set snap_boot "$boot"; fi
  snap gpu_ceil_level "$(rd "$GED_HAL/custom_upbound_gpu_freq" | cut -d' ' -f1)"
  snap gpu_floor "$(rd "$GED_PARAM/gpu_min_floor_khz")"
  snap gpu_margin "$(rd "$GED_HAL/dvfs_margin_value")"
  snap tcp "$(rd "$R/proc/sys/net/ipv4/tcp_congestion_control")"
  snap iosched "$(sed -n 's/.*\[\([a-z-]*\)\].*/\1/p' "$EMMC/scheduler" 2>/dev/null)"
  snap swappiness "$(rd "$R/proc/sys/vm/swappiness")"
  snap schedstats "$(rd "$R/proc/sys/kernel/sched_schedstats")"
  snap su_up "$(rd "$SU/up_rate_limit_us")"
  snap su_down "$(rd "$SU/down_rate_limit_us")"
  snap tch_eas "$(tch_get eas_boost)"
  snap tch_opp "$(tch_get touch_opp)"
  snap tch_dur "$(tch_get 'duration(ns)')"
  snap tch_ttl "$(tch_get 'time_to_last_touch(ms)')"
  [ "$snap_new" = 1 ] && log "kernel values saved for this boot"
  return 0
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

# gpu_ceiling <ceiling kHz>: a GPU ceiling with the floor the kernel had at
# boot (only the ceiling where there is no floor knob). Ceiling 0 = fastest.
gpu_ceiling() {
  floor=$(cfg_get snap_gpu_floor "")
  if [ -n "$floor" ]; then gpu_limits "$1" "$floor"; return; fi
  if [ "$1" = 0 ]; then lvl=0; else lvl=$(gpu_level_at_most "$1"); fi
  [ -n "$lvl" ] && wr "$GED_HAL/custom_upbound_gpu_freq" "$lvl"
}

# gpu_margin <0-100|rom>: GED's DVFS headroom in percent. More headroom picks
# a faster GPU step for the same load (smoother, warmer). "rom" = the value
# the ROM had at boot.
gpu_margin() {
  m=$1; [ "$m" = rom ] && m=$(cfg_get snap_gpu_margin "")
  [ -n "$m" ] && wr "$GED_HAL/dvfs_margin_value" "$m"
}

# ramp <up us|rom> <down us|rom>: how long schedutil waits before it raises
# (up) or lowers (down) the CPU speed after the load changed.
ramp() {
  up=$1; dn=$2
  [ "$up" = rom ] && up=$(cfg_get snap_su_up "")
  [ "$dn" = rom ] && dn=$(cfg_get snap_su_down "")
  [ -n "$up" ] && wr "$SU/up_rate_limit_us" "$up"
  [ -n "$dn" ] && wr "$SU/down_rate_limit_us" "$dn"
}
ramp_preset() {
  case "$1" in
    relaxed) ramp 4000 500 ;;    # slow to speed up, quick to slow down
    quick)   ramp 500 8000 ;;
    fastest) ramp 0 20000 ;;
    *)       ramp rom rom ;;
  esac
}

# touch_boost <boost 0-100> <CPU step 0-15> <ms> <ms between boosts>; any
# value may be "rom". On a touch, MediaTek's touch boost lifts the foreground
# app (EAS boost) and puts a floor under the CPU (step 0 = fastest) for <ms>.
# The ROM only boosts when nothing was touched for 10 minutes while frames
# are drawn (FPSGO does the rest); 0 boosts every touch.
touch_boost() {
  e=$1; o=$2; d=$3; t=$4
  [ "$e" = rom ] && e=$(cfg_get snap_tch_eas "")
  [ "$o" = rom ] && o=$(cfg_get snap_tch_opp "")
  if [ "$d" = rom ]; then d=$(cfg_get snap_tch_dur ""); elif [ -n "$d" ]; then d=$((d * 1000000)); fi
  [ "$t" = rom ] && t=$(cfg_get snap_tch_ttl "")
  [ -e "$TCH" ] || { log "skip (no such knob): $TCH"; return 1; }
  [ -n "$e" ] && wr "$TCH" "eas_boost $e"
  [ -n "$o" ] && wr "$TCH" "touch_opp $o"
  [ -n "$d" ] && wr "$TCH" "duration $d"
  [ -n "$t" ] && wr "$TCH" "time_to_last_touch $t"
  return 0
}
touch_preset() {
  case "$1" in
    light)  touch_boost 40 6 60 rom ;;
    strong) touch_boost 100 0 150 0 ;;
    max)    touch_boost 100 0 300 0 ;;
    *)      touch_boost rom rom rom rom ;;
  esac
}

# Every plan sets every knob, so switching plans never leaves one behind.
apply_plan() {
  case "$1" in
    default)
      # Nothing of the module stays active: limits off, the kernel's and the
      # ROM's own values back.
      cpu_limits -1 -1 -1 -1
      wr "$GED_HAL/custom_upbound_gpu_freq" "$(cfg_get snap_gpu_ceil_level 0)"
      floor=$(cfg_get snap_gpu_floor "")
      [ -n "$floor" ] && gpu_limits "$(gpu_khz_of_level "$(cfg_get snap_gpu_ceil_level 0)")" "$floor"
      gpu_margin rom; touch_preset rom; ramp_preset rom
      ;;
    battery)
      # The fastest CPU and GPU steps cost the most power for the least
      # speed. Plan probe v8 (2026-12-08, each plan run twice): apps opened
      # 7% slower than with Default, scrolling frame time was 15% longer,
      # and under load the CPU ran 9.5 C cooler. The values before (big
      # cores 1.71 GHz, a GPU floor below the ROM's) opened apps 15% slower
      # and scrolled 27% worse (probe v4).
      cpu_limits 1625000 1800000 -1 -1
      gpu_ceiling 875000
      gpu_margin rom; touch_preset rom; ramp_preset relaxed
      ;;
    balanced)
      # Stock-like: the GPU overclock (above 950 MHz) is not used.
      cpu_limits 1800000 1900000 -1 -1
      gpu_limits 950000 663000
      gpu_margin rom; touch_preset rom; ramp_preset rom
      ;;
    performance)
      # Knob probe v7 tried each setting alone. A boost on every touch, more
      # GPU headroom and the quick ramp each made scrolling smoother (frame
      # time p50 about 20 ms instead of 23-26). Higher minimum CPU or GPU
      # speeds did not open apps faster on a warm phone and keep it warm
      # even when idle, so this plan has none (Ultra keeps them). Probe v8:
      # scrolling 6% and CPU work 9% quicker than Default, same temperature.
      # The phone's own heat protection is the real limit: at 77 C it held
      # the little cores at 900 MHz even with Default.
      cpu_limits -1 -1 -1 -1
      gpu_ceiling 0
      gpu_margin 50; touch_preset max; ramp_preset quick
      ;;
    ultra)
      # Hot and hungry. Thermal limits of the kernel still apply.
      cpu_limits -1 -1 1100000 1443000
      gpu_limits 0 875000
      gpu_margin 50; touch_preset max; ramp_preset fastest
      ;;
    custom) apply_custom ;;
    *) echo "unknown plan: $1" >&2; return 1 ;;
  esac
  cfg_set plan "$1"
  log "plan: $1"
}

# ---------------------------------------------------------------- Custom plan
# The user's own values. Defaults are the Default plan (nothing changed).
custom_keys="l_max b_max l_min b_min gpu_ceil gpu_floor gpu_margin touch ramp"
custom_default() {
  case "$1" in
    l_max|b_max|l_min|b_min) echo -1 ;;
    gpu_ceil) echo 0 ;;
    *) echo rom ;;
  esac
}
custom_get() { cfg_get "custom_$1" "$(custom_default "$1")"; }
freqs_of() { rd "$R/sys/devices/system/cpu/cpufreq/$1/scaling_available_frequencies"; }
custom_valid() {
  case "$1" in
    l_max|l_min) [ "$2" = -1 ] && return 0; case " $(freqs_of policy0) " in *" $2 "*) return 0 ;; esac ;;
    b_max|b_min) [ "$2" = -1 ] && return 0; case " $(freqs_of policy6) " in *" $2 "*) return 0 ;; esac ;;
    gpu_ceil) [ "$2" = 0 ] && return 0; gpu_table | cut -d' ' -f2 | grep -qx "$2" && return 0 ;;
    gpu_floor) [ "$2" = rom ] && return 0; gpu_table | cut -d' ' -f2 | grep -qx "$2" && return 0 ;;
    gpu_margin) case "$2" in rom|5|10|20|30|50) return 0 ;; esac ;;
    touch) case "$2" in rom|light|strong|max) return 0 ;; esac ;;
    ramp) case "$2" in rom|relaxed|quick|fastest) return 0 ;; esac ;;
  esac
  return 1
}
apply_custom() {
  cpu_limits "$(custom_get l_max)" "$(custom_get b_max)" "$(custom_get l_min)" "$(custom_get b_min)"
  ceil=$(custom_get gpu_ceil); floor=$(custom_get gpu_floor)
  if [ "$floor" = rom ]; then gpu_ceiling "$ceil"; else gpu_limits "$ceil" "$floor"; fi
  gpu_margin "$(custom_get gpu_margin)"
  touch_preset "$(custom_get touch)"
  ramp_preset "$(custom_get ramp)"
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

# ------------------------------------------------------------ LumiROM 9 tuning
# Only on LumiROM 9.x: the values below were chosen from a probe of LumiROM
# 9.0.4 on this phone (2026-12-08). Older and newer LumiROM releases are not
# supported (the tab says so and nothing is applied); other ROMs do not see it.
# Everything here is reversible and nothing runs in the background: kernel
# knobs are set at boot, settings and app states stay by themselves.
LUMI_LIST=$MODDIR/lumi9_apps.txt
prop() { getprop "$1" 2>/dev/null; }
lumi_code() {
  c=$(prop ro.lumi.rom.ver.code)
  case "$c" in
    ''|*[!0-9]*) v=$(prop ro.lumi.version)
                 [ -n "$v" ] && echo "$v" | awk -F. '{printf "%d\n", $1 * 10000 + $2 * 100 + $3}' ;;
    *) echo "$c" ;;
  esac
}
lumi_state() {
  c=$(lumi_code)
  if [ -z "$c" ]; then echo none
  elif [ "$c" -ge 90000 ] && [ "$c" -le 99999 ]; then echo supported
  else echo unsupported; fi
}
lumi_ok() { [ "$(lumi_state)" = supported ] && kernel_ok; }
lumi_refuse() {
  st=$(lumi_state)
  if [ "$st" = none ]; then echo "refused: LumiROM tuning is only for LumiROM 9" >&2
  elif [ "$st" = unsupported ]; then echo "refused: LumiROM $(prop ro.lumi.version) is not supported (only 9.x)" >&2
  else echo "refused: $kernel_reason" >&2; fi
}

# (pre.1 had a storage setting, add_random/iostats off for the eMMC. Probe v4
# measured it off and on: no gain, so it was taken out. It did not outlive a
# reboot, so nothing needs undoing.)

# Animation speed (the three Developer options scales). The value the user had
# is kept the first time, and put back by "rom" and by uninstall.
ANIM_KEYS="window_animation_scale transition_animation_scale animator_duration_scale"
lumi_anim() {
  for k in $ANIM_KEYS; do
    [ -f "$CFG/lumi_orig_$k" ] || cfg_set "lumi_orig_$k" "$(settings get global "$k" 2>/dev/null)"
    v=$1
    if [ "$v" = rom ]; then v=$(cfg_get "lumi_orig_$k" null); fi
    if [ "$v" = null ] || [ -z "$v" ]; then settings delete global "$k" >/dev/null 2>&1
    else settings put global "$k" "$v" >/dev/null 2>&1; fi
  done
}

# One UI's "Reduce transparency and blur". The key is looked up on the phone
# instead of assumed: the toggle only shows when the ROM has one of them.
blur_key() {
  for ns in secure system global; do
    k=$(settings list "$ns" 2>/dev/null | sed -nE 's/^(accessibility_reduce_transparency|reduce_transparency)=.*/\1/p' | head -n 1)
    [ -n "$k" ] && { echo "$ns $k"; return 0; }
  done
  return 1
}
lumi_blur() {
  bk=$(blur_key) || { log "blur: no reduce-transparency setting on this ROM"; return 1; }
  ns=${bk% *}; k=${bk#* }
  [ -f "$CFG/lumi_orig_blur" ] || cfg_set lumi_orig_blur "$(settings get "$ns" "$k" 2>/dev/null)"
  if [ "$1" = on ]; then settings put "$ns" "$k" 1 >/dev/null 2>&1
  else
    v=$(cfg_get lumi_orig_blur 0); [ "$v" = null ] && v=0
    settings put "$ns" "$k" "$v" >/dev/null 2>&1
  fi
}

# Apps that open often, compiled fully ahead of time ("speed") instead of only
# their hot code (speed-profile). The probe showed the launcher at 40 ms per
# frame at the median. Undo = back to speed-profile.
lumi_compile_pkgs() {
  ime=$(settings get secure default_input_method 2>/dev/null | cut -d/ -f1)
  home=$(cmd package resolve-activity --brief -c android.intent.category.HOME -a android.intent.action.MAIN 2>/dev/null | tail -n 1 | cut -d/ -f1)
  for p in com.android.systemui ${home:-com.sec.android.app.launcher} com.android.settings $ime; do
    case "$p" in *.*) echo "$p" ;; esac
  done | awk '!seen[$0]++'
}
dexopt_status() {
  s=$(pm art get-dexopt-status "$1" 2>/dev/null | sed -n 's/.*\[status=\([a-z-]*\)\].*/\1/p' | head -n 1)
  [ -n "$s" ] || s=$(dumpsys package dexopt 2>/dev/null | sed -n "/^  \[$1\]/,/^  \[/p" | sed -n 's/.*\[status=\([a-z-]*\)\].*/\1/p' | head -n 1)
  echo "${s:-unknown}"
}
lumi_compile() {
  filter=speed; [ "$1" = undo ] && filter=speed-profile
  set -- $(lumi_compile_pkgs); n=$#; i=0
  for p in "$@"; do
    i=$((i + 1))
    echo "[$i/$n] $p -> $filter"
    cmd package compile -m "$filter" -f "$p" 2>&1 | tail -n 1
  done
  if [ "$filter" = speed ]; then cfg_set lumi_compiled 1; else rm -f "$CFG/lumi_compiled"; fi
  log "lumi: apps compiled ($filter)"
}

# Apps that can be turned off: only the ones in lumi9_apps.txt (group|package|
# name|note), only while they are installed, and only for user 0 (pm
# disable-user: the app stays on the phone and comes back with "Turn on").
# The module remembers what it turned off, so undo never touches anything else.
lumi_known() { grep -v '^#' "$LUMI_LIST" 2>/dev/null | cut -d'|' -f2 | grep -qx "$1"; }
lumi_ours() { grep -qx "$1" "$CFG/lumi_off" 2>/dev/null; }
lumi_apps() {
  all=$(pm list packages 2>/dev/null | sed 's/^package://')
  off=$(pm list packages -d 2>/dev/null | sed 's/^package://')
  grep -v '^#' "$LUMI_LIST" 2>/dev/null | while IFS='|' read -r g p n note; do
    [ -n "$p" ] || continue
    echo "$all" | grep -qx "$p" || continue
    state=on; echo "$off" | grep -qx "$p" && state=off
    ours=0; lumi_ours "$p" && ours=1
    echo "APP=$g|$p|$n|$state|$ours|$note"
  done
}
lumi_off() {
  for p in "$@"; do
    lumi_known "$p" || { echo "not in the list: $p" >&2; continue; }
    if pm disable-user --user 0 "$p" >/dev/null 2>&1; then
      lumi_ours "$p" || echo "$p" >> "$CFG/lumi_off"
      echo "off: $p"; log "lumi: turned off $p"
    else echo "failed: $p" >&2; fi
  done
}
lumi_on() {
  [ "$1" = all ] && set -- $(cat "$CFG/lumi_off" 2>/dev/null)
  for p in "$@"; do
    lumi_known "$p" || lumi_ours "$p" || { echo "not in the list: $p" >&2; continue; }
    pm enable "$p" >/dev/null 2>&1 && echo "on: $p" && log "lumi: turned on $p"
    if [ -f "$CFG/lumi_off" ]; then grep -vx "$p" "$CFG/lumi_off" > "$CFG/lumi_off.tmp"; mv "$CFG/lumi_off.tmp" "$CFG/lumi_off"; fi
  done
}

lumi_status() {
  st=$(lumi_state)
  echo "LUMI_STATE=$st"
  echo "LUMI_VERSION=$(prop ro.lumi.version)"
  echo "LUMI_ANIM=$(cfg_get lumi_anim rom)"
  echo "LUMI_BLUR=$(cfg_get lumi_blur off)"
  if blur_key >/dev/null; then echo "LUMI_BLUR_KEY=1"; else echo "LUMI_BLUR_KEY=0"; fi
  echo "LUMI_COMPILED=$(cfg_get lumi_compiled 0)"
  n=$(grep -c . "$CFG/lumi_off" 2>/dev/null); echo "LUMI_OFF_COUNT=${n:-0}"
  echo "NOW_anim=$(settings get global window_animation_scale 2>/dev/null)"
  sim=$(prop gsm.sim.state); case "$sim" in *READY*|*LOADED*) echo "SIM=1" ;; *) echo "SIM=0" ;; esac
  if [ "$1" = full ]; then
    for p in $(lumi_compile_pkgs); do echo "DEX=$p|$(dexopt_status "$p")"; done
    lumi_apps
  fi
}

lumi_cmd() {
  case "$1" in
    status) lumi_status "$2" ;;
    on) shift; lumi_on "$@" ;;
    *)
      lumi_ok || { lumi_refuse; exit 3; }
      snapshot_defaults
      case "$1" in
        set)
          case "$2:$3" in
            anim:rom|anim:1|anim:0.75|anim:0.5) cfg_set lumi_anim "$3"; lumi_anim "$3" ;;
            blur:on|blur:off) cfg_set lumi_blur "$3"; lumi_blur "$3" || exit 1 ;;
            *) echo "bad value: $2 $3" >&2; exit 1 ;;
          esac
          log "lumi: $2 = $3"; echo ok ;;
        compile) lumi_compile "$2" ;;
        apps) lumi_apps ;;
        off) shift; lumi_off "$@" ;;
        *) echo "usage: lumi status [full]|set anim|blur <v>|compile [undo]|apps|off <pkg..>|on <pkg..>|all" >&2; exit 1 ;;
      esac ;;
  esac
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
  echo "NOW_ramp=$(rd "$SU/up_rate_limit_us")/$(rd "$SU/down_rate_limit_us")"
  echo "NOW_gpu_margin=$(rd "$GED_HAL/dvfs_margin_value")"
  echo "NOW_touch=$(tch_get eas_boost)/$(tch_get touch_opp)/$(tch_get 'duration(ns)')/$(tch_get 'time_to_last_touch(ms)')"
  echo "CPU_L_FREQS=$(freqs_of policy0)"
  echo "CPU_B_FREQS=$(freqs_of policy6)"
  echo "GPU_FREQS=$(gpu_table | cut -d' ' -f2 | tr '\n' ' ' | sed 's/ *$//')"
  for k in $custom_keys; do echo "CUSTOM_$k=$(custom_get "$k")"; done
  echo "LUMI_STATE=$(lumi_state)"
  echo "LUMI_VERSION=$(prop ro.lumi.version)"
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
  cus=
  for k in $custom_keys; do cus="$cus $k=$(custom_get "$k")"; done
  [ "$(cfg_get plan default)" = custom ] && echo "CUSTOM=$cus"
  echo "LUMIROM=$(lumi_state) $(prop ro.lumi.version) anim=$(cfg_get lumi_anim rom) blur=$(cfg_get lumi_blur off) compiled=$(cfg_get lumi_compiled 0) apps_off=$(cat "$CFG/lumi_off" 2>/dev/null | tr '\n' ',' | sed 's/,$//')"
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
  custom)
    kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
    if [ "$2" = show ]; then for k in $custom_keys; do echo "CUSTOM_$k=$(custom_get "$k")"; done; exit 0; fi
    custom_valid "$2" "$3" || { echo "bad value: $2 $3" >&2; exit 1; }
    # Keep min below max and the GPU floor below the ceiling.
    case "$2" in
      l_min) mx=$(custom_get l_max); [ "$3" != -1 ] && [ "$mx" != -1 ] && [ "$3" -gt "$mx" ] && { echo "bad value: little min above little max" >&2; exit 1; } ;;
      l_max) mn=$(custom_get l_min); [ "$3" != -1 ] && [ "$mn" != -1 ] && [ "$mn" -gt "$3" ] && { echo "bad value: little max below little min" >&2; exit 1; } ;;
      b_min) mx=$(custom_get b_max); [ "$3" != -1 ] && [ "$mx" != -1 ] && [ "$3" -gt "$mx" ] && { echo "bad value: big min above big max" >&2; exit 1; } ;;
      b_max) mn=$(custom_get b_min); [ "$3" != -1 ] && [ "$mn" != -1 ] && [ "$mn" -gt "$3" ] && { echo "bad value: big max below big min" >&2; exit 1; } ;;
      gpu_floor) c=$(custom_get gpu_ceil); [ "$3" != rom ] && [ "$c" != 0 ] && [ "$3" -gt "$c" ] && { echo "bad value: GPU floor above the ceiling" >&2; exit 1; } ;;
      gpu_ceil) f=$(custom_get gpu_floor); [ "$f" != rom ] && [ "$3" != 0 ] && [ "$f" -gt "$3" ] && { echo "bad value: GPU ceiling below the floor" >&2; exit 1; } ;;
    esac
    snapshot_defaults
    cfg_set "custom_$2" "$3"
    log "custom: $2 = $3"
    [ "$(cfg_get plan default)" = custom ] && apply_custom
    echo "ok" ;;
  lumi) shift; lumi_cmd "$@" ;;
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
    rm -f "$CFG/lumi_io"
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
  *) sed -n '2,23p' "$0" ;;
esac
