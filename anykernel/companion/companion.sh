#!/system/bin/sh
# A325X-Aigis-Najip-Companion: the engine. Everything the module does goes
# through this one script: the boot service, the WebUI and a terminal all
# call it the same way, so there is one place that knows the kernel's knobs.
#
#   companion.sh status            KEY=VALUE lines for the WebUI
#   companion.sh plan <name>       default | battery | balanced | performance | ultra | custom
#   companion.sh planis            prints the plan in use
#   companion.sh custom <key> <v>  one value of the Custom plan (see custom_keys below)
#   companion.sh set <key> <value> one Advanced setting (see adv_keys below)
#   companion.sh lumi <cmd>        LumiROM 9 tuning: status|set|compile|apps|off|on (see lumi_*)
#   companion.sh consent <name>    remember a confirmed warning (ultra | advanced)
#   companion.sh boot              called by service.sh once the phone is up
#   companion.sh diag              short report for the pre-filled GitHub issue
#   companion.sh logs              full log bundle into /sdcard/Download
#   companion.sh chargewatch       internal: loop for screen-on fast charging
#   companion.sh scrub <cmd>       zygote heap scrubber: on|off|once|status|...
#   companion.sh bench <cmd>       plan test for other ROMs: start|stop|status|log|result
#   companion.sh heatguard <cmd>   heat guard: status|restart|stop (see hg_*)
#   companion.sh heatcheck <cmd>   heat guard check: start|stop|status|log|result|save|issue
#   companion.sh reboot <target>   restart menu: list | system | soft | ui | recovery | download | fastboot | safe | off
#   companion.sh ctl <cmd>         the companion app's requests: start|stop|restart|status (see app_ctl.sh)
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
# The kernel's control file for the companion app (kernels built with it).
# Every process has it in its own /proc folder; it is the same file.
CTL=$R/proc/self/a325x_ctl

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
# The limits are also noted (cfg cpu_caps): the heat guard works inside them.
cpu_limits() {
  wr "$PPM/hard_userlimit_max_cpu_freq" "0 $1"
  wr "$PPM/hard_userlimit_max_cpu_freq" "1 $2"
  wr "$PPM/hard_userlimit_min_cpu_freq" "0 $3"
  wr "$PPM/hard_userlimit_min_cpu_freq" "1 $4"
  cfg_set cpu_caps "$1 $2 $3 $4"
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
# app (uclamp minimum for top-app) and puts a floor under the CPU (step 0 =
# fastest) for <ms>. With the kernel's own values it is skipped while frames
# were drawn in the last 100 ms, unless the last touch is 10 minutes ago;
# 0 as the last value boosts every touch.
#
# It only fires when the ROM tells the kernel about the touch (FPSGO_TOUCH
# through /proc/perfmgr/perf_ioctl). LumiROM 9 never does: probe v9
# (2026-12-09) saw no boost with a real finger or a software swipe, with the
# ROM's values or with "max". There this setting changes nothing, and the
# WebUI says so. What does fire on that ROM: Samsung's input booster in the
# kernel (/sys/class/input_booster/touch: 200 ms from finger-down, little
# cores at 1.175 GHz or more, big cores at 1.176 GHz or more, scheduler
# boost; a real finger only, on any ROM) and One UI's own request through
# /sys/power/cpufreq_min_limit (1.175/1.295 GHz, seen on a fling).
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

# Long heavy work (probe v10, LumiROM 9, 2026-12-09: all 8 cores busy for
# 45 s from 56 C; top speed of the little/big cores in MHz, work in 16 MB
# blocks hashed per 10 s):
#   no limit   254 and 232 blocks, 1070 mA; 80 C after 5 s, then the
#              kernel's heat limit cut in about once a second (51 times)
#   1800/1900  272 blocks, 1065 mA, 50 cuts               (Balanced)
#   1625/1800  299 blocks,  969 mA, peak 79 C, no cut     (Battery saver)
#   1500/1710  269 blocks,  808 mA, peak 73 C, no cut
#   1375/1621  255 blocks,  706 mA, peak 67 C, no cut
# So when all cores stay busy for more than a few seconds, the plans without
# a CPU limit (Default, Performance, Ultra) get the least done, and Battery
# saver's limit the most, on less battery. The reason is the kernel's heat
# limit, which is all or nothing here: the CPU zone's trip point is 80 C and
# is looked at every 0.1 to 0.2 s; at 80 C the power budget goes straight
# to its minimum (all cores at 850 MHz) until a look finds the chip under
# 80 C again, by then about 10 C cooler. In the kernel source the budget is
# steered toward a target temperature that a vendor thermal program sets; the
# built-in start value is 85, read as 0.085 C, so without that program every
# trip ends at the minimum.
# A fixed limit costs speed in short tasks (see battery below). The heat guard
# (further down) is a limit that only acts close to 80 C; it runs with every
# plan except Default.
# How much staying under the limit gains was measured again, in mirrored
# order on a rested phone, by the heat guard check: about 5% more work on 5%
# less current (see the heat guard). Go by that, not by the gaps in the list
# above: those runs were made one after another on a phone that kept warming.
#
# Every plan sets every knob, so switching plans never leaves one behind.
apply_plan() {
  case "$1" in
    default|battery|balanced|performance|ultra|custom) ;;
    *) echo "unknown plan: $1" >&2; return 1 ;;
  esac
  # The heat guard holds the CPU's top speeds while it runs. So it ends first
  # (and puts the old plan's back), and starts again for the new plan.
  hg_stop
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
      # The fastest CPU and GPU steps are off. Measured on LumiROM 9
      # (2026-12-08, probes v7 and v8, against Default runs that were neither
      # the first of a session nor heat-limited): apps open 6-8% slower, a
      # scrolled frame takes about 20% longer (27 ms instead of 22-23), and
      # the chip ends a run 7-11 C cooler. The scrolling cost comes with the
      # big-core cap: 1.9 GHz (Balanced) scrolls like Default, 1.8 GHz does
      # not, so at 90 Hz this phone has no room to spare there. The values
      # before (big cores 1.71 GHz) opened apps 15% slower (probe v4).
      # The relaxed ramp was never measured on its own.
      cpu_limits 1625000 1800000 -1 -1
      gpu_ceiling 875000
      gpu_margin rom; touch_preset rom; ramp_preset relaxed
      ;;
    balanced)
      # Stock-like: the GPU overclock (above 950 MHz) is not used. Bursts
      # measured like Default (probes v7, v8). In long heavy work these
      # limits alone still reached the heat limit (probe v10): staying under
      # it is the heat guard's job.
      cpu_limits 1800000 1900000 -1 -1
      gpu_limits 950000 663000
      gpu_margin rom; touch_preset rom; ramp_preset rom
      ;;
    performance)
      # What is measured (LumiROM 9, 2026-12-08): the quick ramp makes short
      # CPU bursts about 9% faster (192 MB through a pipe: 1075 ms instead of
      # 1185 in probe v8; in probe v7 every setting with a longer ramp-down
      # hold or a CPU floor was 5-14% faster, the others within 1%). App
      # start did not change with any setting (probe v7, within 1-2% of the
      # warm-up drift). Scrolling did not measurably change either: the
      # single-setting runs of probe v7 (20-23 ms a frame) and both runs of
      # this plan in probe v8 (20 and 24 ms) are inside what Default itself
      # varies by (22-25 ms), and the test's software swipes never reach the
      # kernel's touch boosts anyway (see the plan test).
      # The touch boost never fires on LumiROM 9 (see touch_boost), so there
      # this plan is the quick ramp and the GPU headroom. Not measured yet:
      # what the headroom costs in battery (the plan test now measures the
      # current). Higher minimum speeds are left to Ultra.
      # For anything longer than a burst the limit is heat. These settings
      # alone are then no faster than Default (see "Long heavy work" above);
      # the heat guard is what keeps the chip under the limit.
      cpu_limits -1 -1 -1 -1
      gpu_ceiling 0
      gpu_margin 50; touch_preset max; ramp_preset quick
      ;;
    ultra)
      # Hot and hungry. Thermal limits of the kernel still apply, and the
      # heat guard too (it never goes under this plan's minimum speeds).
      cpu_limits -1 -1 1100000 1443000
      gpu_limits 0 875000
      gpu_margin 50; touch_preset max; ramp_preset fastest
      ;;
    custom) apply_custom ;;
  esac
  cfg_set plan "$1"
  hg_start
  ctl_tell
  log "plan: $1"
}

# The companion app (no root) shows the plan and the ultra switch from what
# the kernel's control file says. While this module is attached there (see
# app_ctl.sh), the kernel sets nothing itself and shows what it is told here.
# Not attached, or a kernel without the file: the write fails, which is fine.
ctl_tell() {
  [ -e "$CTL" ] || return 0
  tp=$(cfg_get plan default); tu=0
  [ "$tp" = ultra ] && tu=1
  ( echo "state $tp $tu" > "$CTL" ) 2>/dev/null
  return 0
}

# ---------------------------------------------------------------- Custom plan
# The user's own values. Defaults are the Default plan (nothing changed),
# with the heat guard on ("guard": see hg_want).
custom_keys="l_max b_max l_min b_min gpu_ceil gpu_floor gpu_margin touch ramp guard"
custom_default() {
  case "$1" in
    l_max|b_max|l_min|b_min) echo -1 ;;
    gpu_ceil) echo 0 ;;
    guard) echo on ;;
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
    guard) case "$2" in on|off) return 0 ;; esac ;;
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

# ------------------------------------------------------------------ heat guard
# Keeps the chip just under the kernel's heat limit while it is worked hard,
# with every plan except Default (Custom has a switch for it).
#
# Why: the kernel's own heat limit is all or nothing on this phone (see "Long
# heavy work" above apply_plan): at 80 C every core drops to 850 MHz until the
# chip has cooled by about 10 C, again and again. A chip that never reaches
# 80 C gets more done on less battery. Probe v12 (LumiROM 9, 2026-12-09, all
# 8 cores busy for 60 s, work in 16 MB blocks hashed per 10 s, the kernel's
# limit counted as the big cores' time under 1000 MHz):
#   no limit                 261 blocks on a cool phone (limit on 13% of the
#                            time), 192 on a hot one (42%), 1120-1220 mA
#   this guard, 3.5 C under  307 and 294 blocks, 970-995 mA, peak 78 C, no cut
#   a guard 2 C under        one cut in two runs, peak 79.6 C: too close
#   fixed 1625/1800 MHz      315 blocks, 1022 mA, no cut (a fixed limit is
#                            paid for in short tasks instead)
# It left the CPU at full speed for the first 8 s from 50 C (1.3 s from 66 C)
# and had given everything back 2 s after the load. Its loop alone cost 0.06%
# of one core on an idle phone. Those runs were made by the probe's own loop;
# this is the same loop inside the module.
#
# The module's own check (heat_check.sh) then ran on the phone, on a bad day
# for a test (2026-12-09: battery 9%, body 54-58 C, 1035 mA drawn "idle"
# where the probe had 580 mA, every run started at 71-78 C):
#   no guard    179 blocks, 1151 mA, the kernel's limit on 31.8% of the time
#   this guard  176 and 173 blocks, 1022 mA, limit on 0.7%, 3 cuts in all
# So on a hot phone the guard kept the limit off and drew about 10% less for
# the same work; the probe's extra work did not show there.
#
# The same check again that day on a rested phone (battery 57%, 230 mA idle,
# runs started at 44-58 C, all four counted, the workers had 87% of the CPU):
#   no guard    307 and 303 blocks, 964 mA, limit on 30.6% of the time,
#               88 cuts a run, peak 80.8 C
#   this guard  325 and 318 blocks, 913 mA, limit on 1.1%, no cut seen,
#               peak 78.2 C; its loop took 2% of one core while it held
# = 5% more work on 5% less current, 11% more work for the same charge, and
# no drops to 850 MHz. This is the number the texts use. The probe's +32% did
# not hold: its runs were not in mirrored order on a rested phone, this
# check's are. The average chip temperature is the same with and without
# (73-74 C): the guard makes the speed steady, it does not make the phone
# cooler.
#
# How: a loop of its own ("companion.sh heatguard run", started by apply_plan)
# reads the CPU temperature and takes the CPU's top speed down step by step
# while the chip is within HG_MARGIN of the kernel's limit, and gives the
# steps back once it has cooled. It only ever lowers top speeds, through the
# knob the plans use; the kernel's own heat protection is not touched and
# stays the last line of defence. With T_HI = the kernel's limit - HG_MARGIN:
#   kernel's limit seen on            two steps down, none back for 1.5 s
#   T_HI + 1 C or more                two steps down
#   T_HI or more                      one step down
#   T_HI - 3 C or less for 2 s        one step back, then 2 s wait
#   T_HI - 9 C or less for 0.75 s     one step back at every decision
# "For 2 s" means without a break: right after the kernel's limit was on, the
# chip reads up to 14 C cooler for a moment, and that must not count as cool.
# A decision is made every 0.2 s, as in the probe.
#
# The steps (hg_step) are the probe's. With a plan in use a step means the
# lower of the plan's and the step's top speed, and never less than the
# plan's lowest speed: the kernel lowers a plan's lowest speed for good when
# a top speed is written under it (ppm_hard_userlimit_max_cpu_freq_proc_write
# in the kernel source). Steps that change nothing with a plan are left out.
#
# The loop only uses what the shell does by itself, so no program is started
# per look: files are read with "read", and it waits with a read that has a
# time limit, on a pipe nobody writes to. Through that pipe it is also woken
# when it has to end. It looks more often the warmer the chip is: every 2 s
# while a sudden full load could not take the chip to T_HI before the next
# look (measured from idle: about 10 C more within 0.2 s, 13 C after 1 s,
# 18 C after 2 s), every 0.1 s close to T_HI. A look far from the limit
# reads the temperature and little else (from T_W1 up also the big cores'
# top speed, where the kernel's limit shows): on the phone a full look (the
# clock, the kernel's limit, the rules) cost 2.3 ms, 1.1% of one core at
# five looks a second on a 68 C phone (check of 2026-12-09).
#
# Not measured: games, where much of the heat comes from the GPU. The guard
# only lowers CPU speeds.
HG=$DATA/heatguard
HG_MARGIN=3500      # T_HI is this far under the kernel's limit (1/1000 C)
HG_LMAX=14          # the last step
HG_DWELL=200        # a cooler chip gets one step back after this long (1/100 s)
HG_HOLD=150         # no step back this long after the kernel's limit was seen
HG_TL=$PPM/thermal_limit
HG_BMAX=$R/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq   # the big cores' top speed now
HG_TZCPU=$R/proc/driver/thermal/tzcpu

# hg_rm <name...>: removes files of the guard's own folder, by name only.
hg_rm() { for f in "$@"; do rm -f "$DATA/heatguard/$f"; done; }

# hg_step <n>: SL SB = the top speed of the little and big cores at step n
# (kHz, -1 = no limit).
hg_step() {
  case "$1" in
    0) SL=-1; SB=-1 ;;
    1) SL=-1; SB=1900000 ;;
    2) SL=-1; SB=1800000 ;;
    3) SL=1625000; SB=1800000 ;;
    4) SL=1625000; SB=1710000 ;;
    5) SL=1500000; SB=1710000 ;;
    6) SL=1500000; SB=1621000 ;;
    7) SL=1375000; SB=1621000 ;;
    8) SL=1375000; SB=1532000 ;;
    9) SL=1275000; SB=1532000 ;;
    10) SL=1275000; SB=1443000 ;;
    11) SL=1175000; SB=1443000 ;;
    12) SL=1175000; SB=1354000 ;;
    13) SL=1100000; SB=1354000 ;;
    *) SL=999000; SB=1295000 ;;
  esac
}
# hg_eff <n>: EL EB = what step n means with the plan in use (HG_PL HG_PB =
# the plan's top speeds, HG_FL HG_FB = its lowest speeds).
hg_eff() {
  hg_step "$1"
  EL=$HG_PL; EB=$HG_PB
  if [ "$SL" != -1 ]; then { [ "$EL" = -1 ] || [ "$SL" -lt "$EL" ]; } && EL=$SL; fi
  if [ "$SB" != -1 ]; then { [ "$EB" = -1 ] || [ "$SB" -lt "$EB" ]; } && EB=$SB; fi
  [ "$EL" != -1 ] && [ "$HG_FL" != -1 ] && [ "$EL" -lt "$HG_FL" ] && EL=$HG_FL
  [ "$EB" != -1 ] && [ "$HG_FB" != -1 ] && [ "$EB" -lt "$HG_FB" ] && EB=$HG_FB
  return 0
}
# The steps that change something with this plan: LBASE is the last one that
# still means the plan's own top speeds (BL BB), LTOP the first that means
# the lowest the guard can go. Equal = there is nothing for the guard to do.
hg_bounds() {
  hg_eff 0; BL=$EL; BB=$EB
  hg_eff "$HG_LMAX"; XL=$EL; XB=$EB
  LBASE=0
  while [ "$LBASE" -lt "$HG_LMAX" ]; do
    hg_eff $((LBASE + 1)); [ "$EL $EB" = "$BL $BB" ] || break
    LBASE=$((LBASE + 1))
  done
  LTOP=$HG_LMAX
  while [ "$LTOP" -gt "$LBASE" ]; do
    hg_eff $((LTOP - 1)); [ "$EL $EB" = "$XL $XB" ] || break
    LTOP=$((LTOP - 1))
  done
}
# The kernel's heat limit: the trip point of the CPU zone that has a
# "cpu_adaptive" cooler (the lowest one if there are several), 80 C on this
# kernel. A ROM's thermal program may move it, so it is read, not assumed.
# The lines look like:  trip_1=80000 0 cpu_adaptive_0
hg_trip() {
  TRIP=
  while read -r a b c; do
    case "$a" in interval=*) break ;; esac
    case "$c" in cpu_adaptive_*)
      v=${a#*=}
      case "$v" in ''|*[!0-9]*) ;; *) { [ -z "$TRIP" ] || [ "$v" -lt "$TRIP" ]; } && TRIP=$v ;; esac ;;
    esac
  done 2>/dev/null < "$HG_TZCPU"
  [ -n "$TRIP" ] && [ "$TRIP" -ge 60000 ] && [ "$TRIP" -le 110000 ] && return 0
  TRIP=
  return 1
}
# The temperatures of the rules, and of how often to look (T_W1: every 0.2 s
# from there up, T_W2: every 0.5 s, T_W3: every second, below: every 2 s).
# From T_NEAR up every look is a full one. With the limit at 80 C: 76.5,
# 77.5, 73.5 and 67.5 C for the rules; 62, 58 and 54 C for the looks, full
# ones from 70.5 C. A full load that starts at once takes the chip up by 9 C
# within a tenth of a second (71 to 80 C in the check of 2026-12-09), and by
# about 3 C more in the next second.
hg_set() {
  T_HI=$((TRIP - HG_MARGIN)); T_HI2=$((T_HI + 1000)); T_LO=$((T_HI - 3000)); T_FAST=$((T_LO - 6000))
  T_W1=$((T_HI - 14500)); T_W2=$((T_HI - 18500)); T_W3=$((T_HI - 22500)); T_NEAR=$((T_HI - 6000))
}
# Time since boot in hundredths of a second, into NOWCS. /proc/uptime reads
# "12345.07": the leading zero of the fraction is cut, or the shell would
# take 08 and 09 for bad octal numbers.
hg_now() { us=; read -r us rest 2>/dev/null < /proc/uptime; fr=${us##*.}; fr=${fr#0}; NOWCS=$(( ${us%%.*} * 100 + ${fr:-0} )); }
# hg_write <little> <big>: the top speeds in use from now on (kept in CL CB).
# Only what changed is written: every write makes the kernel work out all
# its limits anew.
hg_write() {
  [ "$1" = "$CL" ] || { echo "0 $1" > "$PPM/hard_userlimit_max_cpu_freq"; CL=$1; }
  [ "$2" = "$CB" ] || { echo "1 $2" > "$PPM/hard_userlimit_max_cpu_freq"; CB=$2; }
} 2>/dev/null
# hg_go <n>: to step n, kept inside LBASE..LTOP. A step in between that means
# the top speeds already in use is passed over. Fails when nothing changed.
hg_go() {
  n=$1
  [ "$n" -gt "$LTOP" ] && n=$LTOP
  [ "$n" -lt "$LBASE" ] && n=$LBASE
  [ "$n" = "$lvl" ] && return 1
  d=1; [ "$n" -lt "$lvl" ] && d=-1
  hg_eff "$n"
  while [ "$EL $EB" = "$CL $CB" ] && [ "$n" != "$LTOP" ] && [ "$n" != "$LBASE" ]; do
    n=$((n + d)); hg_eff "$n"
  done
  lvl=$n
  hg_write "$EL" "$EB"
  return 0
}
# One look at the rules. tr = the chip's temperature (1/1000 C), ac = the
# kernel's limit is on right now.
hg_decide() {
  [ "$tr" -gt "$T_LO" ] && lo_since=$NOWCS
  [ "$tr" -gt "$T_FAST" ] && fa_since=$NOWCS
  new=$lvl
  if [ "$ac" = 1 ]; then
    lo_since=$NOWCS; fa_since=$NOWCS
    [ $((NOWCS - last_ac)) -ge 50 ] && { new=$((lvl + 2)); last_ac=$NOWCS; }
    hold=$((NOWCS + HG_HOLD))
  elif [ $((NOWCS - last_dec)) -lt 20 ]; then
    return 0
  elif [ "$tr" -ge "$T_HI2" ]; then new=$((lvl + 2))
  elif [ "$tr" -ge "$T_HI" ]; then new=$((lvl + 1))
  elif [ "$lvl" -gt "$LBASE" ] && [ "$NOWCS" -ge "$hold" ]; then
    if [ $((NOWCS - fa_since)) -ge 75 ]; then new=$((lvl - 1))
    elif [ $((NOWCS - lo_since)) -ge "$HG_DWELL" ] && [ $((NOWCS - last_chg)) -ge "$HG_DWELL" ]; then new=$((lvl - 1))
    fi
  fi
  last_dec=$NOWCS
  [ "$new" = "$lvl" ] && return 0
  was=$lvl
  hg_go "$new" || return 0
  last_chg=$NOWCS; moves=$((moves + 1)); dirty=1
  [ "$was" = "$LBASE" ] && acts=$((acts + 1))
  [ "$lvl" -gt "$lowest" ] && { lowest=$lvl; lowl=$CL; lowb=$CB; }
  return 0
}
# What the loop is doing, for "status" (the GUARD_ lines). IDLE = why it does
# nothing (nozone, noroom, notrip). STEP 0 = the plan's own top speeds are in
# use. ACTS = how often it stepped in, HELD = for how many seconds in all,
# CUTS = how often the kernel's limit was seen on all the same, LOW = the
# lowest top speeds it went to, WAIT = how it waits (shell or sleep).
hg_state() {
  echo "GUARD_PID=$$
GUARD_SINCE=$HG_SINCE
GUARD_WAIT=$HG_WAIT
GUARD_IDLE=$1
GUARD_TRIP=$TRIP
GUARD_ACT=${TRIP:+$T_HI}
GUARD_STEP=$((lvl - LBASE))
GUARD_STEP_MAX=$((LTOP - LBASE))
GUARD_CAP_L=$CL
GUARD_CAP_B=$CB
GUARD_PEAK=$peak
GUARD_ACTS=$acts
GUARD_MOVES=$moves
GUARD_HELD=$((held / 100))
GUARD_CUTS=$cuts
GUARD_LOW_L=$lowl
GUARD_LOW_B=$lowb" > "$HG/state" 2>/dev/null
  dirty=0; pdirty=0; st_at=$NOWCS
}
# The loop. hg_run <id> <little top> <big top> <little lowest> <big lowest>:
# the plan's limits in kHz, -1 = none. It runs while $HG/run holds its id.
hg_run() {
  HG_ID=$1; HG_PL=$2; HG_PB=$3; HG_FL=$4; HG_FB=$5
  [ -n "$HG_ID" ] || return 1
  for v in "$HG_PL" "$HG_PB" "$HG_FL" "$HG_FB"; do
    case "$v" in -1) ;; ''|*[!0-9]*) return 1 ;; esac
  done
  cur=; read -r cur 2>/dev/null < "$HG/run"
  [ "$cur" = "$HG_ID" ] || return 0
  # A closed terminal or WebUI must not end it. TERM and INT end it the tidy
  # way (the loop sees hg_quit). They are caught by this script's own shell,
  # so they are not passed on (see bench_sampler_start).
  hg_quit=
  trap '' HUP
  trap 'hg_quit=1' INT TERM
  HG_SINCE=$(date +%s); HG_WAIT=sleep
  HG_Z=$(bench_tz)
  hg_bounds
  lvl=$LBASE; CL=; CB=; TRIP=; T_HI=
  moves=0; acts=0; cuts=0; held=0; peak=0; lowest=$LBASE; lowl=$BL; lowb=$BB
  hg_now
  # What it is about to do, or why it does nothing, is written first and its
  # pid after that: hg_start waits for the pid (or the reason), and "status"
  # then has the rest at once.
  if [ -z "$HG_Z" ]; then
    hg_state nozone
    log "heat guard: not running, no CPU temperature found"
    return 0
  fi
  if [ "$LBASE" = "$LTOP" ]; then
    hg_state noroom
    log "heat guard: not running, the plan's limits leave it nothing to lower"
    return 0
  fi
  CL=$BL; CB=$BB
  if hg_trip; then hg_set; hg_state ""; else hg_state notrip; fi
  CL=; CB=
  echo $$ > "$HG/pid"
  # nap <seconds>: a wait. "sleep" is a program of its own, and starting one
  # several times a second would cost more than everything else here. Checked
  # once: if this shell cannot wait by itself, sleep is used.
  # COMPANION_HG_FAST is a test hook (tests/run.sh): every wait is 0.05 s.
  if [ -n "${COMPANION_HG_FAST:-}" ]; then nap() { sleep 0.05; }
  else nap() { sleep "$1"; }; fi
  hg_rm nap
  if mkfifo "$HG/nap" 2>/dev/null && [ -p "$HG/nap" ] && exec 7<>"$HG/nap"; then
    hg_now; n0=$NOWCS; read -t 0.2 -u7 napx 2>/dev/null; hg_now
    if [ $((NOWCS - n0)) -ge 15 ] && [ $((NOWCS - n0)) -le 80 ]; then
      HG_WAIT=shell
      # napx is what woke it: a line through the pipe (a stop), else nothing
      if [ -n "${COMPANION_HG_FAST:-}" ]; then nap() { napx=; read -t 0.05 -u7 napx 2>/dev/null; return 0; }
      else nap() { napx=; read -t "$1" -u7 napx 2>/dev/null; return 0; }; fi
    fi
  fi
  # The plan's own top speeds, written once so the start is a known one.
  hg_write "$BL" "$BB"
  hg_now
  lo_since=$NOWCS; fa_since=$NOWCS; hold=$NOWCS; last_chg=$NOWCS
  last_ac=$((NOWCS - 1000)); last_dec=$((NOWCS - 1000))
  trip_at=$((NOWCS - 100000)); st_at=$((NOWCS - 100000))
  hot_until=$NOWCS; loop_cs=$NOWCS; prev_tr=0; prev_cs=$NOWCS; good_cs=$NOWCS
  skipped=0; pac=0; quick=0; dirty=1; pdirty=0
  lite=0; lskip=0; ltr=0; got=0; napx=; first=1
  log "heat guard: on (the plan's top speeds: $BL/$BB kHz; waits by $HG_WAIT)"
  while :; do
    # Far from the limit and holding nothing: a short look, at the
    # temperature. All the rest (is this loop still wanted, the clock, the
    # kernel's limit, the state file) is looked at every 20th time, and at
    # once when the loop is woken or the chip comes near the limit. Only
    # where the shell waits by itself: there a stop wakes it. With "sleep"
    # every look is a full one, or a stop would have to wait. The first look
    # is a full one too: it writes down how the loop waits.
    if [ -z "$first" ] && [ "$lite" -lt 20 ] && [ "$lvl" = "$LBASE" ] && [ -n "$TRIP" ] && [ -z "$napx" ] && [ -z "$hg_quit" ] && [ "$HG_WAIT" = shell ]; then
      tr=; read -r tr 2>/dev/null < "$HG_Z/temp"
      case "$tr" in ''|*[!0-9]*) tr=0 ;; esac
      if [ "$tr" -gt 0 ]; then
        # One reading far off the one before is not believed, the next one is
        # (see below): between two looks the chip cannot do 25 C.
        df=$((tr - ltr)); [ "$df" -lt 0 ] && df=$((0 - df))
        if [ "$ltr" -gt 0 ] && [ "$lskip" = 0 ] && [ "$df" -gt 25000 ]; then
          lskip=1; lite=$((lite + 1)); nap 0.1; continue
        fi
        lskip=0; ltr=$tr
        if [ "$tr" -lt "$T_NEAR" ]; then
          lim=0
          if [ "$tr" -ge "$T_W1" ]; then
            w=0.2
            # This warm, a sudden load can set off the kernel's limit between
            # two looks, and under it the chip is soon cooler again. The mark
            # of the limit is cheap to see: the big cores are held under
            # 1000 MHz (no plan and no guard step goes there). Then the full
            # look takes over.
            bm=; read -r bm 2>/dev/null < "$HG_BMAX"
            case "$bm" in ''|*[!0-9]*) ;; *) [ "$bm" -lt 1000000 ] && lim=1 ;; esac
          elif [ "$tr" -ge "$T_W2" ]; then w=0.5
          elif [ "$tr" -ge "$T_W3" ]; then w=1
          else w=2; fi
          if [ "$lim" = 0 ]; then
            [ "$tr" -gt "$peak" ] && { peak=$tr; pdirty=1; }
            lite=$((lite + 1)); nap "$w"; continue
          fi
        fi
        got=1                 # the full look goes on with this reading
      fi
    fi
    first=
    cur=; read -r cur 2>/dev/null < "$HG/run"
    [ "$cur" = "$HG_ID" ] || break
    [ -z "$hg_quit" ] || { cur=; break; }
    hg_now
    el=$((NOWCS - loop_cs)); loop_cs=$NOWCS
    [ "$lvl" -gt "$LBASE" ] && [ "$el" -gt 0 ] && [ "$el" -le 300 ] && held=$((held + el))
    # A wait that kept coming back at once would make this a busy loop. After
    # 25 looks in a row without a real wait, or 20 short looks in under 0.2 s,
    # sleep is used from then on.
    if [ "$lite" -ge 20 ] && [ "$el" -lt 20 ]; then quick=25
    elif [ "$lite" = 0 ] && [ "$el" -lt 4 ]; then quick=$((quick + 1))
    else quick=0; fi
    lite=0
    if [ "$quick" -ge 25 ] && [ "$HG_WAIT" = shell ]; then
      HG_WAIT=sleep; nap() { sleep "$1"; }; dirty=1
    fi
    # The kernel's limit, read again twice a minute (at every look while there
    # is none). Without one there is nothing to stay under: nothing is held.
    if [ -z "$TRIP" ] || [ $((NOWCS - trip_at)) -ge 3000 ]; then
      trip_at=$NOWCS; ot=$TRIP
      hg_trip
      if [ "$TRIP" != "$ot" ]; then
        [ -n "$TRIP" ] && hg_set
        dirty=1
      fi
      if [ -z "$TRIP" ]; then
        hg_go "$LBASE"
        [ "$dirty" = 1 ] && hg_state notrip
        got=0; nap 30; continue
      fi
    fi
    if [ "$got" = 1 ]; then got=0
    else
      tr=; read -r tr 2>/dev/null < "$HG_Z/temp"
      case "$tr" in ''|*[!0-9]*) tr=0 ;; esac
    fi
    if [ "$tr" -le 0 ]; then
      # No reading. After 5 s without one nothing is held any more.
      [ "$lvl" -gt "$LBASE" ] && [ $((NOWCS - good_cs)) -ge 500 ] && hg_go "$LBASE" && dirty=1
      if [ "$lvl" -gt "$LBASE" ]; then nap 0.2; else nap 2; fi
      continue
    fi
    good_cs=$NOWCS
    # One reading far off the one just before is passed over (probe v12 had
    # one of 26 C between 74 and 76 C). The chip cannot do 25 C in half a
    # second; if the next reading says the same, it is believed.
    if [ "$prev_tr" -gt 0 ] && [ "$skipped" = 0 ] && [ $((NOWCS - prev_cs)) -le 60 ]; then
      df=$((tr - prev_tr)); [ "$df" -lt 0 ] && df=$((0 - df))
      if [ "$df" -gt 25000 ]; then skipped=1; nap 0.1; continue; fi
    fi
    skipped=0; prev_tr=$tr; prev_cs=$NOWCS; ltr=$tr
    [ "$tr" -gt "$peak" ] && { peak=$tr; pdirty=1; }
    # Warm, or holding a step: the rules apply, and for 2 s more.
    if [ "$lvl" -gt "$LBASE" ] || [ "$tr" -ge "$T_W1" ]; then hot_until=$((NOWCS + 200)); fi
    if [ "$NOWCS" -lt "$hot_until" ]; then
      ac=0
      while read -r a b c d e; do
        [ "$a $b $c" = "PPM thermal activate" ] && [ "$e" = 1 ] && ac=1
      done 2>/dev/null < "$HG_TL"
      [ "$ac" = 1 ] && [ "$pac" = 0 ] && { cuts=$((cuts + 1)); dirty=1; }
      pac=$ac
      hg_decide
      if [ "$lvl" -gt "$LBASE" ] || [ "$tr" -ge "$T_LO" ] || [ "$ac" = 1 ]; then w=0.1; else w=0.2; fi
    else
      pac=0
      if [ "$tr" -ge "$T_W2" ]; then w=0.5
      elif [ "$tr" -ge "$T_W3" ]; then w=1
      else w=2; fi
    fi
    # The state file: once a second at most; for a new peak alone, twice a
    # minute; while a step is held, every 5 s (for how long it has been held).
    [ "$lvl" -gt "$LBASE" ] && [ $((NOWCS - st_at)) -ge 500 ] && dirty=1
    if [ "$dirty" = 1 ] && [ $((NOWCS - st_at)) -ge 100 ]; then hg_state ""
    elif [ "$pdirty" = 1 ] && [ $((NOWCS - st_at)) -ge 3000 ]; then hg_state ""; fi
    nap "$w"
  done
  # Ended. The plan's own top speeds go back, unless another guard loop has
  # taken over (then the run file holds its id, and it wrote its own).
  if [ -z "$cur" ]; then
    hg_write "$BL" "$BB"
    p=; read -r p 2>/dev/null < "$HG/pid"
    [ "$p" = "$$" ] && hg_rm pid state
    [ "$acts" -gt 0 ] || [ "$cuts" -gt 0 ] && log "heat guard: stepped in $acts times ($((held / 100)) s in all, down to $lowl/$lowb kHz), peak $((peak / 1000)) C, kernel's limit seen $cuts times"
  fi
  return 0
}
# With which plans it runs: all but Default; Custom has its own switch.
hg_want() {
  case "$(cfg_get plan default)" in
    default) return 1 ;;
    custom) [ "$(custom_get guard)" = on ] ;;
    *) return 0 ;;
  esac
}
# The loop is alive: by its command line, not kill -0, so a pid that
# something else got after a restart does not count.
hg_pid() { cat "$HG/pid" 2>/dev/null; }
hg_alive() {
  hp=$(hg_pid)
  case "$hp" in ''|*[!0-9]*) return 1 ;; esac
  case "$(tr '\000' ' ' 2>/dev/null < "/proc/$hp/cmdline")" in *"companion.sh heatguard run"*) return 0 ;; esac
  return 1
}
# Ends the loop: its run file goes and it is woken from its wait (a line into
# its pipe, opened for reading and writing so that this can never hang). The
# loop puts the plan's own top speeds back before it ends. Not with TERM (see
# bench_sampler_start); KILL only if it has not ended after 3 s, and then the
# top speeds are put back here.
hg_stop() {
  [ -d "$HG" ] || return 0
  hg_rm run
  if hg_alive; then
    [ -p "$HG/nap" ] && ( echo stop 1<>"$HG/nap" ) 2>/dev/null
    i=0; while hg_alive && [ "$i" -lt 60 ]; do sleep 0.05; i=$((i + 1)); done
    if hg_alive; then
      kill -9 "$(hg_pid)" 2>/dev/null
      set -- $(cfg_get cpu_caps "-1 -1 -1 -1")
      wr "$PPM/hard_userlimit_max_cpu_freq" "0 $1"
      wr "$PPM/hard_userlimit_max_cpu_freq" "1 $2"
      log "heat guard: did not end by itself and was ended"
    fi
  fi
  hg_rm pid nap state
  return 0
}
# Starts the loop for the plan in use, if the plan wants one (cpu_limits
# noted the plan's limits). "hg_start force" starts it whatever the plan (the
# heat guard check does, with Default). Detached (own session), so it
# outlives the shell that started it. Waits until the loop has written its
# pid, or why it does not run, so a stop that follows at once finds it.
hg_start() {
  [ "$1" = force ] || hg_want || return 0
  mkdir -p "$HG" 2>/dev/null
  hid="$$-$(date +%s)"
  echo "$hid" > "$HG/run"
  hg_rm pid state
  set -- $(cfg_get cpu_caps "-1 -1 -1 -1")
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/companion.sh" heatguard run "$hid" "$1" "$2" "$3" "$4" </dev/null >/dev/null 2>&1 &
  else
    nohup sh "$MODDIR/companion.sh" heatguard run "$hid" "$1" "$2" "$3" "$4" </dev/null >/dev/null 2>&1 &
  fi
  i=0
  while [ ! -s "$HG/pid" ] && [ "$i" -lt 60 ]; do
    case "$(cat "$HG/state" 2>/dev/null)" in *GUARD_IDLE=nozone*|*GUARD_IDLE=noroom*) break ;; esac
    sleep 0.05; i=$((i + 1))
  done
  return 0
}
# The loop's state file as text. The loop writes it anew in place, so a read
# can catch it half written: then it is read once more (its last line is
# GUARD_LOW_B).
hg_state_text() {
  [ -f "$HG/state" ] || return 0
  i=0
  while :; do
    hs=$(cat "$HG/state" 2>/dev/null)
    case "$hs" in *GUARD_LOW_B=*) break ;; esac
    i=$((i + 1)); [ "$i" -ge 5 ] && break
    sleep 0.05
  done
  [ -n "$hs" ] && echo "$hs"
  return 0
}
hg_status() {
  if hg_want; then echo "GUARD=on"; else echo "GUARD=off"; fi
  if hg_alive; then echo "GUARD_RUNNING=1"; else echo "GUARD_RUNNING=0"; fi
  hg_state_text
}
hg_cmd() {
  case "$1" in
    run) shift; hg_run "$@" ;;
    status) hg_status ;;
    restart)
      kernel_ok || { echo "refused: $kernel_reason" >&2; return 2; }
      hg_stop; hg_start; echo "ok" ;;
    stop) hg_stop; echo "ok" ;;
    *) echo "usage: companion.sh heatguard status|restart|stop" >&2; return 1 ;;
  esac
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
  # The companion app's requests: none = this kernel has no control file for
  # it, on = the module is attached to it (see app_ctl.sh), off = it is not.
  if [ ! -e "$CTL" ]; then echo "APPCTL=none"
  else
    ap=$(cat "$DATA/ctl/pid" 2>/dev/null)
    case "$ap" in ''|*[!0-9]*) echo "APPCTL=off" ;; *) if [ -d "/proc/$ap" ]; then echo "APPCTL=on"; else echo "APPCTL=off"; fi ;; esac
  fi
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
  hg_status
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
  echo "HEATGUARD=$(hg_status | tr '\n' ' ')"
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

# ------------------------------------------------------------------ plan test
# Measures the power plans on the ROM in use. Users of other ROMs send the
# numbers in a prefilled GitHub issue (WebUI), so the plans can be checked for
# their ROM.
#
# Three test sessions on LumiROM 9 (probes v4, v7 and v8, 2026-12-08) showed
# what a measurement on this phone has to deal with:
#  - The first run of a session is slower with the same settings (scrolling
#    25-27 ms a frame in the first run, 22-23 ms later; the first app start
#    takes a second longer). So there is a warm-up run that is not counted.
#  - One run heats the chip from about 55 C to 65-77 C. The kernel's heat
#    limit starts at 80 C (probe v9, 2026-12-09: with all cores busy it is
#    reached after about 6 s, and then every 2 s all cores are held at
#    850 MHz for about a quarter of a second). So runs must not inherit each
#    other's heat: before every run the test waits, with the Default plan,
#    until the chip is as cool as it was before the first counted run (at
#    most B_WAITMAX s). Every run also records its start and end temperature
#    and whether the heat limit was on at its end
#    (/proc/ppm/policy/thermal_limit).
#  - The rest drifts slowly, so the plans run twice each in the order
#    D B Bal P P Bal B D: every plan has one early and one late run.
#  - Two runs with the same settings still differ: CPU work by about 1%, app
#    start by 1-3%, scrolling by about 8% (1.7 ms). A difference in scrolling
#    only shows when it is large, as Battery saver's is; the result says so.
#
# Per run: a CPU work time (192 MB hashed through a pipe), app start (Settings,
# 3 cold starts, median) and scrolling (8 swipes in Settings: frame times and
# frames drawn, from gfxinfo). A sampler reads the battery current four times
# a second during the run (batt_current_ua_now follows the load at once;
# current_now lags by many seconds, probes v7 and v9), so each run also has
# its average current and the charge it used. The same sampler notes which
# CPU boosts were asked for and by whom (perfmgr's request list), because
# that differs between ROMs.
#
# The swipes are made by software (input swipe). They never pass the kernel's
# touch driver, so Samsung's input booster in this kernel does not see them
# (with a real finger it holds little cores at 1.175 GHz and big cores at
# 1.176 GHz or more for 200 ms from finger-down, on any ROM). What a ROM does
# by itself still happens: on LumiROM 9, One UI asks for 1.175/1.295 GHz on a
# fling, for software swipes too (probe v9). Sending real touch events to the
# driver is not done on purpose: a test that died between "finger down" and
# "finger up" would leave the booster counting a finger that is not there
# until the next reboot.
#
# Touches are not blocked: switching the touchscreen off would leave the phone
# untouchable if the test died, and an overlay would also catch the test's own
# swipes. Each run watches the touchscreen instead: a finger shows up on its
# input device, the software swipes do not. A run that was touched, or during
# which the screen went off, is thrown away and repeated (twice at most), then
# marked in the result and left out of the averages.
#
# The test runs detached (bench start), so it goes on while Settings covers the
# WebUI. The plan and the screen timeout are put back at the end, on bench
# stop, and at the next boot if the phone restarted during the test.
#
# "bench start custom" compares the Custom plan with Default instead (D C C D,
# about 5 minutes): the way to try values for a ROM before they become a plan.
#
#   bench start [custom] | stop | status | log | result | save
#   (bench run [custom] = the runner)
BENCH=$DATA/bench
BENCH_RUNS="default battery balanced performance performance balanced battery default"
BENCH_RUNS_CUSTOM="default custom custom default"
B_COOL=60        # the first cool-down ends below this (C)
# COMPANION_BENCH_FAST is a test hook (tests/run.sh): no waiting, tiny CPU work.
if [ -n "${COMPANION_BENCH_FAST:-}" ]; then
  B_SETTLE=0; B_COOLMAX=0; B_WAITMAX=0; B_WORK=1; B_PAUSE=0; B_SWIPE=0; B_RETRY=0
else
  B_SETTLE=5; B_COOLMAX=120; B_WAITMAX=45; B_WORK=192; B_PAUSE=1; B_SWIPE=0.4; B_RETRY=5
fi

# tmo <seconds> <command...>: a time limit, so no Android command can hang the
# test. stdin from /dev/null: toybox timeout runs it in its own process group.
tmo() {
  tmo_s=$1; shift      # a name of its own: callers have an "s" too
  if command -v timeout >/dev/null 2>&1; then timeout "$tmo_s" "$@" </dev/null; else "$@" </dev/null; fi
}
bench_get() { cat "$BENCH/$1" 2>/dev/null; }
bench_put() { echo "$2" > "$BENCH/$1"; }
bench_say() { echo "$(date +%H:%M:%S) $*" >> "$BENCH/progress"; }
bench_ms() { awk '{printf "%d", $1 * 1000}' /proc/uptime; }
# The CPU's thermal zone. bench_run looks it up once (B_TZ); without that the
# zones are searched on every call.
bench_tz() {
  for z in "$R"/sys/class/thermal/thermal_zone*; do
    [ "$(rd "$z/type")" = mtktscpu ] && { echo "$z"; return; }
  done
}
cpu_temp() {
  tz=${B_TZ:-$(bench_tz)}
  tc=$(rd "$tz/temp")
  case "$tc" in ''|*[!0-9]*) echo "?" ;; *) echo $((tc / 1000)) ;; esac
}
# bench_wait_cool <C> <max s>: waits until the CPU is at most <C>.
bench_wait_cool() {
  bw=0
  while :; do
    c=$(cpu_temp)
    case "$c" in ''|*[!0-9]*) return 0 ;; esac
    [ "$c" -le "$1" ] && return 0
    [ "$bw" -ge "$2" ] && return 0
    sleep 3; bw=$((bw + 3))
  done
}
# Who asked perfmgr for a CPU limit (index in perfserv_freq, from the kernel's
# cpu_ctrl.h with CONFIG_CPU_FREQ_LIMIT). The plans' own limits are not in
# that list: they go through PPM's hard user limit.
bench_kir_name() {
  case "$1" in
    0) echo "PowerHAL" ;; 1) echo "FPSGO" ;; 2) echo "Wi-Fi" ;; 3) echo "boot" ;;
    4) echo "MediaTek touch boost" ;; 5) echo "PowerHAL touch" ;; 6) echo "USB" ;;
    10) echo "syslimiter" ;; 11) echo "core control" ;;
    12) echo "Samsung framework (cpufreq_min_limit)" ;; 13) echo "Samsung input booster" ;;
    14) echo "Samsung fingerprint" ;; 15) echo "Samsung over-limit" ;; *) echo "kicker $1" ;;
  esac
}
# The sampler of one run, a background job. Every 0.25 s it writes one line
# into $BENCH/cur: the battery current (uA), whether the kernel's heat limit
# is on (1/0) and the CPU temperature (m°C), "x" for what it could not read.
# The CPU limit requests that are set go into $BENCH/kir, which is kept for
# the whole test. It is started as a plain job, never inside $( ): Android's
# shell would wait for it there (probe v5 hung on that). It ends when its
# stop file appears, when the runner is gone ($$ is the runner's pid in a
# subshell too), or after 5 minutes.
# It must never be ended with "kill". Android's shell (mksh, built with
# DEBUG_LEAKS) lets a part of a script that is ended by the TERM signal pass
# that signal on to the whole process group (kill(0) in its exit path) when
# the script's shell leads the group, and under setsid the runner does: the
# test would stop itself at the end of its first run. Probe v11 stopped
# itself that way (2026-12-09). The Linux build of the same shell does not
# do this, so a PC never shows it.
# The heat limit is sampled, not read once at the end: under load it is on
# for about a quarter of a second at a time (probe v9).
bench_sampler_start() {
  B_SP=
  rm -f "$BENCH/sampler_stop"
  : > "$BENCH/cur"
  (
    cur=$BATT/batt_current_ua_now; kf=$R/proc/perfmgr/boost_ctrl/cpu_ctrl/perfserv_freq
    tl=$R/proc/ppm/policy/thermal_limit; tz=$B_TZ/temp
    i=0
    while [ "$i" -lt 1200 ] && [ ! -f "$BENCH/sampler_stop" ] && kill -0 $$ 2>/dev/null; do
      v=; read -r v 2>/dev/null < "$cur"
      case "$v" in ''|*[!0-9-]*) v=x ;; esac
      ac=0
      while read -r a b c d e; do
        [ "$a $b $c" = "PPM thermal activate" ] && [ "$e" = 1 ] && ac=1
      done 2>/dev/null < "$tl"
      tc=; read -r tc 2>/dev/null < "$tz"
      case "$tc" in ''|*[!0-9]*) tc=x ;; esac
      echo "$v $ac $tc"
      while read -r a b c d e; do
        case "$a" in KIR*) [ "$d $e" = "min:-1 max:-1" ] || echo "$a $c $d $e" >&3 ;; esac
      done 2>/dev/null < "$kf"
      i=$((i + 1)); sleep 0.25
    done
  ) > "$BENCH/cur" 3>> "$BENCH/kir" 2>/dev/null </dev/null &
  B_SP=$!
  bench_put sampler_pid "$B_SP"
}
# Stops it and sets B_MA (average current in mA, as a positive number), B_HL
# (percent of the samples with the heat limit on) and B_PK (highest CPU
# temperature in C); "?" for what was not sampled.
bench_sampler_stop() {
  # by its stop file (it looks four times a second), never by a signal
  [ -n "${B_SP:-}" ] && { : > "$BENCH/sampler_stop"; wait "$B_SP" 2>/dev/null; }
  B_SP=; rm -f "$BENCH/sampler_pid" "$BENCH/sampler_stop"
  br=$(awk '
    $1 ~ /^-?[0-9]+$/ { v = $1 < 0 ? -$1 : $1; s += v; n++ }
    NF >= 2 { t++; if ($2 == 1) on++ }
    $3 ~ /^[0-9]+$/ { if ($3 > pk) pk = $3; np++ }
    END { printf "%s %s %s", (n ? int(s / n / 1000) : "?"), (t ? int(on * 100 / t + 0.5) : "?"), (np ? int(pk / 1000) : "?") }' "$BENCH/cur" 2>/dev/null)
  case "$br" in *" "*" "*) B_MA=${br%% *}; br=${br#* }; B_HL=${br%% *}; B_PK=${br#* } ;; *) B_MA="?"; B_HL="?"; B_PK="?" ;; esac
}
# The requests seen during the test, one line: who, and the highest minimum
# speed asked for each cluster.
bench_boosts() {
  [ -s "$BENCH/kir" ] || { echo "none"; return; }
  sort -u "$BENCH/kir" | awk '
    { k = $1; gsub(/[^0-9]/, "", k); m = substr($3, 5) + 0; x = substr($4, 5)
      if (!(k in seen)) { seen[k] = 1; order[++n] = k }
      if (m > mn[k, $2]) mn[k, $2] = m
      if (x != "-1") cap[k] = 1 }
    END { for (j = 1; j <= n; j++) { k = order[j]; printf "%s %d %d %d\n", k, mn[k, 0], mn[k, 1], cap[k] } }' |
  while read -r k l b cap; do
    printf '%s (little %s, big %s kHz%s); ' "$(bench_kir_name "$k")" "$([ "$l" -gt 0 ] && echo "$l" || echo -)" "$([ "$b" -gt 0 ] && echo "$b" || echo -)" "$([ "$cap" = 1 ] && echo ', also a maximum')"
  done
  echo
}

# The runner is alive: checked by its command line, not kill -0, so a zombie
# or a pid reused after a restart does not count.
# These helpers also serve the heat guard check (heat_check.sh), which sets
# BENCH to its own folder, B_CMD to its command and B_NAME to its name.
bench_alive() {
  bp=$(bench_get pid)
  [ -n "$bp" ] && [ "$(bench_get state)" = running ] || return 1
  case "$(tr '\000' ' ' 2>/dev/null < "/proc/$bp/cmdline")" in *"companion.sh ${B_CMD:-bench} run"*) return 0 ;; esac
  return 1
}
# Running, or just started and the runner has not written its pid yet (it has
# 30 s for that; after that it counts as not started). The pid can appear
# between the two looks at it: then the first look is taken again.
bench_busy() {
  [ "$(bench_get state)" = running ] || return 1
  bench_alive && return 0
  bs=$(bench_get started); case "$bs" in ''|*[!0-9]*) bs=0 ;; esac
  [ $(( $(date +%s) - bs )) -le 30 ] || return 1
  [ -z "$(bench_get pid)" ] && return 0
  bench_alive
}
bench_screen_on() { tmo 10 input keyevent KEYCODE_WAKEUP >/dev/null 2>&1; }
bench_awake() { tmo 15 dumpsys power 2>/dev/null | grep -q 'mWakefulness=Awake'; }
bench_median3() { printf '%s\n' "$@" | grep -E '^[0-9]+$' | sort -n | awk '{a[NR] = $1} END {if (NR) print a[int((NR + 1) / 2)]; else print "?"}'; }
bench_plan_name() {
  case "$1" in battery) echo "Battery saver" ;; balanced) echo Balanced ;; performance) echo Performance ;; custom) echo Custom ;; *) echo Default ;; esac
}

# The touchscreen: the input device that reports finger positions.
bench_touch_dev() { tmo 10 getevent -pl 2>/dev/null | awk '/^add device/ {d = $4} /ABS_MT_POSITION_X/ && d != "" {print d; exit}'; }
# getevent -c 1 ends by itself (exit 0) at the first event of the device, so
# a run was touched when the watcher is gone and ended well.
bench_watch_start() {
  B_WP=
  [ -n "$B_TDEV" ] || return 0
  getevent -q -c 1 "$B_TDEV" </dev/null >/dev/null 2>&1 &
  B_WP=$!
  bench_put watch_pid "$B_WP"
}
bench_watch_touched() {
  [ -n "$B_WP" ] || return 1
  if kill -0 "$B_WP" 2>/dev/null; then
    kill "$B_WP" 2>/dev/null; wait "$B_WP" 2>/dev/null; wrc=1
  else
    wait "$B_WP" 2>/dev/null; wrc=$?
    [ "$wrc" = 0 ] || { B_TDEV=; bench_say "Touch watch stopped working (getevent ended with $wrc)."; }
  fi
  B_WP=; rm -f "$BENCH/watch_pid"
  [ "$wrc" = 0 ]
}

# The screen timeout as Android's settings have it now ("null" = none set).
# Three tries; nothing and "false" if Android does not answer.
bench_timeout_now() {
  bi=0
  while [ "$bi" -lt 3 ]; do
    bt=$(tmo 15 settings get system screen_off_timeout 2>/dev/null)
    case "$bt" in null) echo null; return 0 ;; ''|*[!0-9]*) ;; *) echo "$bt"; return 0 ;; esac
    bi=$((bi + 1)); [ "$bi" -lt 3 ] && sleep 1
  done
  return 1
}
# Puts the screen timeout from before the test back ($BENCH/orig_timeout) and
# forgets it only once Android really has it again. A write that did not take
# stays noted and is tried again: at the next look at the test's state, the
# next test, and the next start of the phone.
# Why: on 2026-12-09 a phone was left at the test's 30 minutes after a
# restart. Most likely it shut down under a test: the test is told to end,
# writes the old value while Android's settings are already gone, and the
# note of the old value was removed all the same.
bench_timeout_back() {
  [ -f "$BENCH/orig_timeout" ] || return 0
  ot=$(bench_get orig_timeout)
  case "$ot" in
    null) tmo 15 settings delete system screen_off_timeout >/dev/null 2>&1 ;;
    ''|*[!0-9]*) rm -f "$BENCH/orig_timeout"; return 0 ;;
    *) tmo 15 settings put system screen_off_timeout "$ot" >/dev/null 2>&1 ;;
  esac
  if [ "$(bench_timeout_now)" = "$ot" ]; then
    rm -f "$BENCH/orig_timeout"
    return 0
  fi
  log "${B_NAME:-plan test}: the screen timeout ($ot) could not be put back yet, it will be tried again"
  return 1
}
# The runner's pid file stays until the runner has said how it ended
# (bench_end, hc_end): a stop waits for that, and the put-back of the screen
# timeout can take a few seconds when Android is slow to answer.
bench_restore() {   # the plan and screen timeout from before the test
  op=$(bench_get orig_plan)
  [ -n "$op" ] && apply_plan "$op" >/dev/null 2>&1
  rm -f "$BENCH/orig_plan"
  bench_timeout_back
  return 0
}
# What to say after a test: the plan is back, and the screen timeout too?
bench_back_msg() {
  if [ -f "$BENCH/orig_timeout" ]; then echo "Your plan is back. The screen timeout could not be put back yet: it is tried again each time this page is opened."
  else echo "Your plan and screen timeout are back."; fi
}

# Leftovers of a test that is not running any more (stopped, killed, or the
# phone restarted): put things back. Called by start, stop and boot.
bench_recover() {
  bench_busy && return 0
  if [ ! -f "$BENCH/orig_plan" ]; then
    # The plan is back already. What can be left: a screen timeout that could
    # not be put back (see bench_timeout_back), and the state, if the runner
    # was cut off while it ended.
    bench_timeout_back
    if [ "$(bench_get state)" = running ]; then
      rm -f "$BENCH/pid"
      bench_put state stopped
      bench_say "The test was cut off. $(bench_back_msg)"
    fi
    return 0
  fi
  wp=$(bench_get watch_pid)
  if [ -n "$wp" ]; then
    case "$(tr '\000' ' ' 2>/dev/null < "/proc/$wp/cmdline")" in getevent*) kill "$wp" 2>/dev/null ;; esac
    rm -f "$BENCH/watch_pid"
  fi
  # The sampler ends by itself once the runner is gone; this is for the case
  # that it has not noticed yet (it has the runner's command line). KILL, not
  # TERM: see bench_sampler_start.
  wp=$(bench_get sampler_pid)
  if [ -n "$wp" ]; then
    case "$(tr '\000' ' ' 2>/dev/null < "/proc/$wp/cmdline")" in *"companion.sh ${B_CMD:-bench} run"*) kill -9 "$wp" 2>/dev/null ;; esac
    rm -f "$BENCH/sampler_pid"
  fi
  bench_restore
  rm -f "$BENCH/pid"
  if [ "$(bench_get state)" = running ]; then
    bench_put state stopped
    bench_say "The test was cut off. $(bench_back_msg)"
  fi
  if [ -f "$BENCH/orig_timeout" ]; then log "${B_NAME:-plan test}: cut off, plan put back"
  else log "${B_NAME:-plan test}: cut off, plan and screen timeout put back"; fi
}

# bench_run1 <plan>: one run. Sets B_LINE ("plan app p50 p90 work peak start
# frames limit mA ds": times in ms; peak = highest CPU temperature during the
# measured part and start = the one before it, in C; limit = percent of that
# part with the kernel's heat limit on; mA = average battery current over it;
# ds = how long it took, in tenths of a second) and B_DETAIL; returns 1, with
# the reason in B_WHY, when the run was disturbed.
bench_run1() {
  B_WHY=
  apply_plan "$1" >/dev/null 2>&1
  bench_screen_on
  tmo 10 input keyevent KEYCODE_HOME >/dev/null 2>&1
  bench_watch_start
  sleep "$B_SETTLE"
  ts=$(cpu_temp)
  bench_sampler_start
  r0=$(bench_ms)
  t0=$(bench_ms); dd if=/dev/zero bs=1048576 count="$B_WORK" 2>/dev/null | md5sum >/dev/null; t1=$(bench_ms)
  work=$((t1 - t0))
  a1=; a2=; a3=
  for i in 1 2 3; do
    tmo 15 am force-stop com.android.settings >/dev/null 2>&1; sleep "$B_PAUSE"
    v=$(tmo 20 am start -W -a android.settings.SETTINGS 2>/dev/null | sed -n 's/^TotalTime: //p')
    eval "a$i=\${v:-?}"; sleep "$B_PAUSE"
  done
  tmo 15 am force-stop com.android.settings >/dev/null 2>&1
  app=$(bench_median3 "$a1" "$a2" "$a3")
  tmo 20 am start -a android.settings.SETTINGS >/dev/null 2>&1; sleep $((B_PAUSE * 2))
  tmo 20 dumpsys gfxinfo com.android.settings reset >/dev/null 2>&1
  for i in 1 2 3 4; do
    tmo 10 input swipe "$B_X" "$B_YA" "$B_X" "$B_YB" 180 >/dev/null 2>&1; sleep "$B_SWIPE"
    tmo 10 input swipe "$B_X" "$B_YB" "$B_X" "$B_YA" 180 >/dev/null 2>&1; sleep "$B_SWIPE"
  done
  sleep "$B_PAUSE"
  r1=$(bench_ms)
  bench_sampler_stop
  ds=$(( (r1 - r0) / 100 ))
  g=$(tmo 20 dumpsys gfxinfo com.android.settings 2>/dev/null)
  p50=$(echo "$g" | sed -n 's/^50th percentile: \([0-9]*\)ms.*/\1/p' | head -n 1)
  p90=$(echo "$g" | sed -n 's/^90th percentile: \([0-9]*\)ms.*/\1/p' | head -n 1)
  fr=$(echo "$g" | sed -n 's/^Total frames rendered: \([0-9]*\).*/\1/p' | head -n 1)
  tmo 15 am force-stop com.android.settings >/dev/null 2>&1
  bench_watch_touched && B_WHY="the screen was touched"
  bench_awake || B_WHY="${B_WHY:+$B_WHY, }the screen went off"
  [ "$app" = "?" ] && B_WHY="${B_WHY:+$B_WHY, }Settings did not start"
  B_LINE="$1 $app ${p50:-?} ${p90:-?} $work $B_PK $ts ${fr:-?} $B_HL $B_MA $ds"
  B_DETAIL="apps $a1/$a2/$a3 ms, scrolling ${p50:-?}/${p90:-?} ms (${fr:-?} frames), CPU work $work ms, CPU $ts C, peak $B_PK C, heat limit on $B_HL% of the time, $B_MA mA"
  [ -z "$B_WHY" ]
}

# What the plan in use set, read back from the kernel (once per plan).
bench_knobs() {
  cf=$R/sys/devices/system/cpu/cpufreq
  echo "$1: little $(rd "$cf/policy0/scaling_min_freq")-$(rd "$cf/policy0/scaling_max_freq"), big $(rd "$cf/policy6/scaling_min_freq")-$(rd "$cf/policy6/scaling_max_freq"), GPU ceiling level $(rd "$GED_HAL/custom_upbound_gpu_freq" | cut -d' ' -f1) floor $(rd "$GED_PARAM/gpu_min_floor_khz"), headroom $(rd "$GED_HAL/dvfs_margin_value"), touch $(tch_get eas_boost)/$(tch_get touch_opp)/$(tch_get 'duration(ns)')/$(tch_get 'time_to_last_touch(ms)'), ramp $(rd "$SU/up_rate_limit_us")/$(rd "$SU/down_rate_limit_us")"
}

# The result: header lines for the WebUI's issue link, then the text. The
# WebUI's table reads the first five columns of the plan lines (plan, app,
# scroll, work and the first temperature) and the mAh column.
bench_report() {   # bench_report <runs>
  echo "KERNEL=$(cut -d' ' -f3- "$R/proc/version" 2>/dev/null | cut -d'(' -f1)"
  echo "COMPANION=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)"
  echo "ROM=$(getprop ro.build.display.id 2>/dev/null) (Android $(getprop ro.build.version.release 2>/dev/null), model $(getprop ro.product.model 2>/dev/null))"
  echo "TITLE=Plan test: $(getprop ro.build.display.id 2>/dev/null)"
  echo "RESULTS_BEGIN"
  echo "Both runs of each plan averaged. Lower is better, except frames. peak, start = CPU temperature; limit = part of a run with the kernel's heat limit on; mA = average battery current, mAh = charge one run used."
  echo "$1" | sed '/^$/d' | awk '
    $NF == "ok" {
      k = $1
      for (i = 2; i <= 9; i++) if ($i ~ /^[0-9]+$/) { s[k, i] += $i; c[k, i]++ }
      if ($10 ~ /^[0-9]+$/ && $11 ~ /^[0-9]+$/) { s[k, 10] += $10; c[k, 10]++; s[k, 12] += $10 * $11 / 36000; c[k, 12]++ }
    }
    { if (!($1 in seen)) { seen[$1] = 1; order[++n] = $1 } }
    function avg(k, i) { return c[k, i] ? s[k, i] / c[k, i] : -1 }
    END {
      printf "%-12s %7s %11s %7s %6s %6s %6s %5s %6s %8s\n", "plan", "app", "scroll", "work", "peak", "start", "frames", "limit", "mA", "mAh"
      for (j = 1; j <= n; j++) {
        k = order[j]
        line = sprintf("%-12s %5.0fms %4.1f/%4.1fms %5.0fms %5.1fC %5.1fC %6.0f %4.0f%% %4.0fmA %5.2fmAh", k, avg(k, 2), avg(k, 3), avg(k, 4), avg(k, 5), avg(k, 6), avg(k, 7), avg(k, 8), avg(k, 9), avg(k, 10), avg(k, 12))
        if (k != "default" && avg("default", 2) > 0 && avg(k, 2) > 0 && avg("default", 3) > 0) {
          line = line sprintf("  app %+.0f%%, scroll %+.0f%%, work %+.0f%%, peak %+.1fC", (avg(k, 2) / avg("default", 2) - 1) * 100, (avg(k, 3) / avg("default", 3) - 1) * 100, (avg("default", 5) > 0 ? (avg(k, 5) / avg("default", 5) - 1) * 100 : 0), avg(k, 6) - avg("default", 6))
          if (avg("default", 12) > 0 && avg(k, 12) > 0) line = line sprintf(", charge %+.0f%%", (avg(k, 12) / avg("default", 12) - 1) * 100)
        }
        print line
      }
    }'
  echo
  echo "Runs in order (plan app p50 p90 work peak start frames limit% mA tenths-of-seconds):"
  echo "$1" | sed '/^$/d' | awk '{ printf "%d %s\n", NR, $0 }'
  echo
  cat "$BENCH/notes" 2>/dev/null
  echo "CPU boosts asked for during the runs: $(bench_boosts)"
  echo "Two runs with the same settings differ by about 1% (work), 1-3% (app) and 8% (scroll); smaller differences between plans mean nothing."
  echo "Swipes are made by software: the kernel's own boost at finger-down (200 ms) is not in these numbers; what the ROM boosts by itself is."
  echo "VALUES_BEGIN"
  d=$(cfg_get snap_tch_dur ""); case "$d" in ''|*[!0-9]*) d="?" ;; *) d=$((d / 1000000)) ;; esac
  sv() { v=$(cfg_get "snap_$1" ""); echo "${v:-?}"; }   # a saved ROM value, ? when there is none
  echo "ROM values (before the module changed anything): touch boost $(sv tch_eas)% at CPU step $(sv tch_opp) for $d ms, pause $(sv tch_ttl) ms; CPU speed-up wait up $(sv su_up) us, down $(sv su_down) us; GPU headroom $(sv gpu_margin)%, floor $(sv gpu_floor) kHz, ceiling level $(sv gpu_ceil_level)"
  echo "governor: $(rd "$R/sys/devices/system/cpu/cpufreq/policy0/scaling_governor")/$(rd "$R/sys/devices/system/cpu/cpufreq/policy6/scaling_governor"); LumiROM: $(lumi_state) $(prop ro.lumi.version)"
  echo "CPU little kHz: $(freqs_of policy0)"
  echo "CPU big kHz: $(freqs_of policy6)"
  echo "GPU kHz: $(gpu_table | cut -d' ' -f2 | tr '\n' ' ')"
  echo "Read back during the test (min-max kHz, GPU, headroom, touch eas/step/ns/pause, ramp up/down us):"
  cat "$BENCH/knobs" 2>/dev/null
}

# A notification that the test is done. As the shell user where su can switch
# to it (some Android versions drop a notification posted as root), else as
# root. The text has no quote characters on purpose: it goes through su -c.
bench_notify() {
  bn="Open the companion WebUI to see and send the results."
  tmo 10 su -lp 2000 -c "cmd notification post -t 'Plan test finished' a325x_plan_test '$bn'" >/dev/null 2>&1 && return 0
  tmo 10 cmd notification post -t "Plan test finished" a325x_plan_test "$bn" >/dev/null 2>&1
}

bench_end() {   # bench_end <done|stopped>
  trap '' INT TERM
  # The watcher is a program of its own (getevent) and can be killed. The
  # sampler is a part of this script: it ends by its stop file, which stays
  # until the next test starts (see bench_sampler_start for why).
  [ -n "${B_WP:-}" ] && kill "$B_WP" 2>/dev/null
  [ -n "${B_SP:-}" ] && : > "$BENCH/sampler_stop"
  rm -f "$BENCH/watch_pid" "$BENCH/sampler_pid"
  tmo 15 am force-stop com.android.settings >/dev/null 2>&1
  bench_restore
  # First what it has to say, then the state: whoever waits for the end
  # (stop, the WebUI) finds all of it there.
  if [ "$1" = done ]; then bench_put pct 100; bench_say "Finished. $(bench_back_msg)"
  else bench_say "Stopped. $(bench_back_msg)"; fi
  log "plan test: $1"
  bench_put state "$1"
  rm -f "$BENCH/pid"
  if [ "$1" = done ]; then
    tmo 10 input keyevent KEYCODE_HOME >/dev/null 2>&1
    bench_notify
  fi
  exit 0
}

bench_run() {   # bench_run [custom]
  mkdir -p "$BENCH"
  bench_put pid $$
  trap 'bench_end stopped' INT TERM
  snapshot_defaults
  : > "$BENCH/knobs"; : > "$BENCH/notes"; : > "$BENCH/kir"
  # The heat guard is part of every plan but Default: the result says so.
  if hg_trip; then
    hg_set
    echo "Heat guard: on with every plan except Default$([ "$1" = custom ] && echo " (in Custom: $(custom_get guard))"); it steps in from $((T_HI / 1000)).$((T_HI % 1000 / 100)) C, the kernel's own limit is at $((TRIP / 1000)) C." >> "$BENCH/notes"
  fi
  B_LIST=$BENCH_RUNS
  [ "$1" = custom ] && B_LIST=$BENCH_RUNS_CUSTOM
  B_TOTAL=$(( $(echo $B_LIST | wc -w) ))
  B_TZ=$(bench_tz)
  sz=$(tmo 15 wm size 2>/dev/null | sed -n 's/.*size: \([0-9]*\)x\([0-9]*\).*/\1 \2/p' | tail -n 1)
  w=${sz% *}; h=${sz#* }
  case "$w$h" in ''|*[!0-9]*) w=1080; h=2400 ;; esac
  B_X=$((w / 2)); B_YA=$((h * 3 / 4)); B_YB=$((h * 3 / 10))
  tmo 10 settings put system screen_off_timeout 1800000 >/dev/null 2>&1
  bench_screen_on
  B_TDEV=$(bench_touch_dev)
  if [ -n "$B_TDEV" ]; then echo "Touch watch: on ($B_TDEV)." >> "$BENCH/notes"
  else echo "Touch watch: no touchscreen found, touches could not be noticed." >> "$BENCH/notes"; fi
  [ "$(rd "$BATT/status")" = Charging ] && echo "Charging during the test (adds heat)." >> "$BENCH/notes"
  # Everything between the runs happens with the Default plan, so no plan's
  # limits change how fast the chip cools.
  apply_plan default >/dev/null 2>&1
  bench_say "Waiting for the CPU to cool below $B_COOL C (at most 2 minutes)."
  waited=0
  while :; do
    c=$(cpu_temp)
    case "$c" in ''|*[!0-9]*) break ;; esac
    [ "$c" -lt "$B_COOL" ] && break
    [ "$waited" -ge "$B_COOLMAX" ] && break
    bench_say "CPU $c C"
    sleep 10; waited=$((waited + 10)); bench_screen_on
  done
  bench_say "Warm-up run (not counted)."
  bench_run1 default
  bench_say "Warm-up done: $B_DETAIL"
  bench_put pct 10
  apply_plan default >/dev/null 2>&1
  bench_wait_cool $((B_COOL - 5)) "$B_WAITMAX"
  # Every counted run starts at most 2 C above this.
  c=$(cpu_temp)
  case "$c" in ''|*[!0-9]*) B_TARGET=200 ;; *) B_TARGET=$((c + 2)) ;; esac
  echo "CPU before the first counted run: $c C (first cool-down ${waited} s); later runs wait for $B_TARGET C or less, at most $B_WAITMAX s each." >> "$BENCH/notes"
  n=0; runs=""; seen=" "
  for p in $B_LIST; do
    n=$((n + 1)); tries=0
    while :; do
      apply_plan default >/dev/null 2>&1
      c=$(cpu_temp)
      case "$c" in ''|*[!0-9]*) ;; *) [ "$c" -gt "$B_TARGET" ] && bench_say "Cooling before run $n (CPU $c C)." ;; esac
      bench_wait_cool "$B_TARGET" "$B_WAITMAX"
      bench_say "Run $n of $B_TOTAL: $(bench_plan_name "$p")"
      if bench_run1 "$p"; then flag=ok; break; fi
      tries=$((tries + 1))
      if [ "$tries" -ge 3 ]; then flag=disturbed; break; fi
      bench_say "Run $n: $B_WHY. Repeating it."
      sleep "$B_RETRY"
    done
    case "$seen" in *" $p "*) ;; *) seen="$seen$p "; bench_knobs "$p" >> "$BENCH/knobs" ;; esac
    if [ "$flag" = ok ]; then bench_say "Run $n done: $B_DETAIL"
    else bench_say "Run $n left out ($B_WHY): $B_DETAIL"; echo "Run $n left out of the averages: $B_WHY." >> "$BENCH/notes"; fi
    runs="$runs
$B_LINE $flag"
    bench_put pct $((10 + n * 90 / B_TOTAL))
  done
  bench_report "$runs" > "$BENCH/result.tmp" && mv "$BENCH/result.tmp" "$BENCH/result.txt"
  bench_end done
}

bench_cmd() {
  mkdir -p "$BENCH"
  case "$1" in
    start)
      kernel_ok || { echo "refused: $kernel_reason" >&2; return 2; }
      bench_busy && { echo "a plan test is running already" >&2; return 1; }
      ( BENCH=$DATA/heatcheck; B_CMD=heatcheck; bench_busy ) && { echo "a heat guard check is running: wait for it or stop it first" >&2; return 1; }
      bench_recover
      # The test changes the screen timeout, so it has to know yours first,
      # and yours must not be the last test's own value.
      [ -f "$BENCH/orig_timeout" ] && { echo "the screen timeout of the last test could not be put back yet: try again in a moment" >&2; return 1; }
      ot=$(bench_timeout_now) || { echo "Android's settings did not answer (screen timeout): try again in a moment" >&2; return 1; }
      bench_put orig_plan "$(cfg_get plan default)"
      bench_put orig_timeout "$ot"
      bench_put state running; bench_put pct 0; bench_put started "$(date +%s)"
      : > "$BENCH/progress"; rm -f "$BENCH/result.txt" "$BENCH/pid"
      bm=; [ "$2" = custom ] && bm=custom
      bench_say "Starting${bm:+ (Custom against Default)}."
      log "plan test: started $bm"
      # Detached (own session), so it outlives the WebUI's shell.
      if command -v setsid >/dev/null 2>&1; then
        setsid sh "$MODDIR/companion.sh" bench run $bm </dev/null >/dev/null 2>&1 &
      else
        nohup sh "$MODDIR/companion.sh" bench run $bm </dev/null >/dev/null 2>&1 &
      fi
      echo "ok" ;;
    run) bench_run "$2" ;;
    stop)
      if bench_alive; then
        kill "$(bench_get pid)" 2>/dev/null
        i=0; while bench_alive && [ "$i" -lt 30 ]; do sleep 1; i=$((i + 1)); done
      fi
      bench_recover
      echo "ok" ;;
    status)
      s=$(bench_get state); [ -n "$s" ] || s=idle
      # A runner that died without saying so (killed), or never started:
      # put things back. Also a screen timeout that could not be put back
      # when the last test ended.
      if [ "$s" = running ] && ! bench_busy; then bench_recover; s=$(bench_get state)
      elif [ -f "$BENCH/orig_timeout" ] && [ ! -f "$BENCH/orig_plan" ]; then bench_recover; s=$(bench_get state); fi
      echo "BENCH_STATE=$s"
      echo "BENCH_TOBACK=$([ -f "$BENCH/orig_timeout" ] && [ ! -f "$BENCH/orig_plan" ] && echo 1 || echo 0)"
      echo "BENCH_PCT=$(bench_get pct)"
      echo "BENCH_STEP=$(tail -n 1 "$BENCH/progress" 2>/dev/null | cut -d' ' -f2-)"
      echo "BENCH_RESULT=$([ -s "$BENCH/result.txt" ] && echo 1 || echo 0)"
      echo "BENCH_WHEN=$([ -s "$BENCH/result.txt" ] && date -r "$BENCH/result.txt" '+%Y-%m-%d %H:%M' 2>/dev/null)" ;;
    log) cat "$BENCH/progress" 2>/dev/null ;;
    result) cat "$BENCH/result.txt" 2>/dev/null ;;
    save)
      # The result as a text file in Download, for sharing without GitHub.
      [ -s "$BENCH/result.txt" ] || { echo "no result yet" >&2; return 1; }
      out=$R/sdcard/Download/plan_test_$(date -r "$BENCH/result.txt" +%Y%m%d_%H%M%S 2>/dev/null || date +%Y%m%d_%H%M%S).txt
      { echo "A325X Aigis Najip Companion: plan test"; sed -e 's/^RESULTS_BEGIN$//' -e 's/^VALUES_BEGIN$//' "$BENCH/result.txt"; } > "$out" 2>/dev/null || { echo "could not write $out" >&2; return 1; }
      echo "$out" ;;
    *) echo "usage: companion.sh bench start [custom]|stop|status|log|result|save" >&2; return 1 ;;
  esac
}

# -------------------------------------------------------------------- restarts
# The restart menu: the WebUI's power button, and the companion app's power
# menu on a root kernel (app_ctl.sh). All of them go through Android's own
# shutdown ("svc power"), so apps are closed and data is written first; the
# plain "reboot" command is only the fallback.
#   system    normal restart
#   soft      Android only: the kernel keeps running (userspace reboot where
#             the ROM has it, else zygote is started again)
#   ui        SystemUI only (status bar, quick settings, lock screen)
#   recovery  the recovery (TWRP, or Samsung's)
#   download  Samsung's download mode (Odin)
#   fastboot  fastbootd inside the recovery (phones with dynamic partitions)
#   safe      one start in safe mode: third-party apps are off
#   off       power off
reboot_targets() {
  echo system
  echo soft
  echo ui
  echo recovery
  echo download
  [ "$(prop ro.boot.dynamic_partitions)" = true ] && echo fastboot
  echo safe
  echo off
}
# rb <command...>: runs it. In a test (COMPANION_ROOT set) it is only written
# down, so a test can never restart the PC it runs on.
rb() {
  if [ -n "$R" ]; then echo "$*" >> "$R/restart.cmd"; return 0; fi
  "$@" >/dev/null 2>&1
}
reboot_go() {
  case "$1" in
    system)   rb svc power reboot || rb reboot ;;
    recovery) rb svc power reboot recovery || rb reboot recovery ;;
    download) rb svc power reboot download || rb reboot download ;;
    fastboot) rb svc power reboot fastboot || rb reboot fastboot ;;
    safe)     rb setprop persist.sys.safemode 1; rb svc power reboot || rb reboot ;;
    soft)
      if [ "$(prop ro.init.userspace_reboot.is_supported)" = true ]; then
        rb svc power reboot userspace || rb setprop ctl.restart zygote
      else
        rb setprop ctl.restart zygote
      fi ;;
    ui)       rb pkill -f com.android.systemui ;;
    off)      rb svc power shutdown || rb reboot -p ;;
  esac
}
# A kernel is being written to the boot partition right now (the Update tab,
# kernel_update.sh notes its pid while it flashes).
ku_flashing() {
  fp=$(cat "$DATA/update/flashing" 2>/dev/null)
  case "$fp" in ''|*[!0-9]*) return 1 ;; esac
  [ -d "$R/proc/$fp" ]
}
reboot_cmd() {
  case "$1" in
    list) reboot_targets; return 0 ;;
    '') echo "usage: companion.sh reboot list|system|soft|ui|recovery|download|fastboot|safe|off" >&2; return 1 ;;
  esac
  reboot_targets | grep -qx -- "$1" || { echo "refused: this phone has no restart called '$1'" >&2; return 1; }
  if [ "$1" != ui ]; then
    if ku_flashing; then
      echo "refused: a kernel update is being written. Wait until it has finished." >&2
      return 3
    fi
    # A running test is stopped first, so the plan and the screen timeout
    # from before it are put back and not found changed after the restart.
    bench_busy && sh "$MODDIR/companion.sh" bench stop >/dev/null 2>&1
    ( BENCH=$DATA/heatcheck; B_CMD=heatcheck; bench_busy ) && sh "$MODDIR/companion.sh" heatcheck stop >/dev/null 2>&1
    sync
  fi
  log "restart: $1"
  # On its own and a moment later, so the answer still reaches the page.
  ( sleep 1; reboot_go "$1" ) </dev/null >/dev/null 2>&1 &
  echo ok
}

# ------------------------------------------------------------------------ main
case "$1" in
  status) status ;;
  reboot) shift; reboot_cmd "$@"; exit $? ;;
  # The companion app's requests, on a kernel that has the control file. The
  # loop lives in a file of its own, read only for this ("exit": see below).
  ctl)
    shift
    [ -f "$MODDIR/app_ctl.sh" ] || { echo "app_ctl.sh is missing: install the module again" >&2; exit 1; }
    . "$MODDIR/app_ctl.sh"
    ctl_cmd "$@"; exit $? ;;
  plan)
    kernel_ok || { echo "refused: $kernel_reason" >&2; exit 2; }
    snapshot_defaults
    apply_plan "$2" || exit 1
    echo "ok" ;;
  planis)
    # The plan in use, and nothing else: the page asks this now and then to
    # notice a plan that the companion app has set.
    cfg_get plan default ;;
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
    # with the heat guard out of the way, as in apply_plan
    [ "$(cfg_get plan default)" = custom ] && { hg_stop; apply_custom; hg_start; }
    echo "ok" ;;
  lumi) shift; lumi_cmd "$@" ;;
  bench) shift; bench_cmd "$@" ;;
  # "exit" on purpose: the loop may run for days, and an update replaces this
  # file under it. A shell reads a script as it goes, so it must never read
  # on after the loop.
  heatguard) shift; hg_cmd "$@"; exit $? ;;
  # The heat guard check lives in a file of its own, read only for this.
  heatcheck)
    shift
    [ -f "$MODDIR/heat_check.sh" ] || { echo "heat_check.sh is missing: install the module again" >&2; exit 1; }
    . "$MODDIR/heat_check.sh"
    hc_cmd "$@"; exit $? ;;
  consent)
    case "$2" in ultra|advanced) cfg_set "consent_$2" 1; echo "ok" ;; *) exit 1 ;; esac ;;
  boot)
    if ! kernel_ok; then log "boot: nothing applied ($kernel_reason)"; exit 0; fi
    snapshot_defaults
    # A plan test or heat guard check cut off by a restart: its plan must not stay.
    bench_recover
    ( BENCH=$DATA/heatcheck; B_CMD=heatcheck; B_NAME="heat guard check"; bench_recover )
    plan=$(cfg_get plan default)
    # The companion app's requests: attach to the kernel's control file
    # before the plan is set. (When the module attaches, the kernel takes
    # away limits it had set itself for the app; the plan comes after that.)
    [ -e "$CTL" ] && [ -f "$MODDIR/app_ctl.sh" ] && sh "$MODDIR/companion.sh" ctl start >/dev/null 2>&1
    # What a heat guard left behind before the restart (apply_plan does the
    # same, but is not called for Default).
    hg_stop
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
  *) sed -n '2,25p' "$0" ;;
esac
