#!/system/bin/sh
# Heat guard check: a built-in test of the heat guard (hg_* in companion.sh)
# on the phone and ROM in use, opened from the WebUI's developer options.
# Not a script of its own: companion.sh reads this file for
# "companion.sh heatcheck <cmd>", and it uses companion.sh's functions.
#
#   heatcheck start | stop | status | log | result | save | issue   (run = the runner)
#
# What it does (about 8 minutes; the phone gets warm and is not touched):
#   1.    the guard's loop alone on the idle phone for 30 s: what it costs
#   2.-5. all 8 cores busy for 60 s each: no guard, heat guard, heat guard,
#         no guard. The phone body warms up during the test; this order
#         evens that out. Before each run the chip cools to 56 C, for at
#         most 60 s.
# All of it with the Default plan's settings, so the two kinds of run differ
# in the guard alone. Your plan and screen timeout are put back at the end,
# on stop, and at the next boot if the phone restarted meanwhile (the plan
# test's code does that: bench_restore, bench_recover).
#
# This is probe v12/v13 (2026-12-09) built in: the same load (16 MB blocks
# hashed by 8 workers), the same measurements and the same text, which is
# saved to Download as heat_guard_check_<date>.txt. One difference: the
# probe had a guard of its own inside its measuring loop. Here the module's
# guard runs as it always does, and the test reads its step from the top
# speeds the kernel allows at each sample.
#
# What the probes taught, kept here:
#  - No part of this script is ever ended with a signal (Android's shell
#    passes TERM on to the whole script, see bench_sampler_start): the
#    workers end when their stop file appears or the runner is gone.
#  - The screen is kept on by raising the screen timeout. The "wake" key does
#    not count as activity on LumiROM 9 (probe v12). A run during which the
#    screen went off or dark, the phone was touched or the test stood still
#    is marked NOT COUNTED and left out of the averages.
#  - Everything read during a run is read by the shell itself, and it waits
#    by itself (a read with a time limit), as the guard's loop does.

HC=$DATA/heatcheck
# The plan test's helpers (state, progress, restore, touch watch) work on
# this folder, and know this runner by its command line.
BENCH=$HC; B_CMD=heatcheck; B_NAME="heat guard check"
HC_CF=$R/sys/devices/system/cpu/cpufreq
HC_BLF=$R/sys/class/backlight/panel/brightness
HC_PWR=$R/sys/power
HC_LOAD=60          # seconds of load per run
HC_TAIL=4           # seconds watched after the load
HC_IDLE=30          # seconds of the idle cost step
HC_COOL_C=56        # a run starts at this temperature or less...
HC_COOL_MAX=60      # ...after waiting at most this long (s)
HC_PRE_MAX=90       # before the first step a warm phone gets this long to cool (s)
HC_BATT_STOP=460    # battery temperature (tenths of a degree) that ends the test
HC_BLOCK_MB=16      # one block of work
# COMPANION_BENCH_FAST is the plan test's test hook (tests/run.sh): seconds
# instead of minutes, small blocks.
if [ -n "${COMPANION_BENCH_FAST:-}" ]; then HC_LOAD=2; HC_TAIL=1; HC_IDLE=1; HC_COOL_MAX=0; HC_PRE_MAX=0; HC_BLOCK_MB=1; fi
HC_GPU=$R/sys/module/ged/parameters/gpu_loading
HC_TOTAL=5
HC_LABELS="Guard loop alone|No guard|Heat guard|Heat guard|No guard"

# hc_rm <name...>: removes files of the check's own folder, by name only.
hc_rm() { for f in "$@"; do rm -f "$DATA/heatcheck/$f"; done; }
hc_deci() { echo "$(( $1 / 10 )).$(( $1 % 10 ))"; }             # 312 -> 31.2
hc_milli() { echo "$(( $1 / 1000 )).$(( $1 % 1000 / 100 ))"; }  # 78600 -> 78.6
hc_pct() { echo $(( ($1 * 200 + $2) / ($2 * 2) )); }             # 1022 of 1151 -> 89 (rounded, not cut off)
hc_pcb() { v=; read -r v 2>/dev/null < "$HC_ZPCB/temp"; case "$v" in ''|*[!0-9]*) echo "?" ;; *) hc_milli "$v" ;; esac; }
hc_bat() { v=; read -r v 2>/dev/null < "$BATT/temp"; case "$v" in ''|*[!0-9]*) echo "?" ;; *) hc_deci "$v" ;; esac; }
hc_up() { us=; read -r us rest 2>/dev/null < /proc/uptime; echo "${us%%.*}"; }
hc_clock() { hg_now; e=$(( (NOWCS - HC_START) / 100 )); printf '%d:%02d' $((e / 60)) $((e % 60)); }
# Awake, Asleep or Dozing, as Android's power service says it ("?" if unknown)
hc_wake() { ws=$(tmo 15 dumpsys power 2>/dev/null | sed -n 's/.*mWakefulness=\([A-Za-z]*\).*/\1/p' | head -n 1); echo "${ws:-?}"; }
# Screen brightness as the panel driver has it (0 = off), into BR; empty if unknown.
hc_bright() { BR=; read -r BR 2>/dev/null < "$HC_BLF"; case "$BR" in ''|*[!0-9]*) BR= ;; esac; }
# Turns a dark screen on again (the "wake" key), in the background so that a
# slow answer under load does not hold up the sampling. It ends by itself.
hc_poke() { ( tmo 10 input keyevent KEYCODE_WAKEUP ) </dev/null >/dev/null 2>&1 & }

# hc_nap <seconds>: a wait by the shell itself where it can (see "nap" in
# hg_run), on a pipe of its own.
hc_nap_setup() {
  hc_nap() { sleep "$1"; }
  HC_NAPHOW="the sleep program"
  hc_rm nap
  if mkfifo "$HC/nap" 2>/dev/null && [ -p "$HC/nap" ] && exec 8<>"$HC/nap"; then
    hg_now; n0=$NOWCS; read -t 0.2 -u8 napx 2>/dev/null; hg_now
    if [ $((NOWCS - n0)) -ge 15 ] && [ $((NOWCS - n0)) -le 80 ]; then
      hc_nap() { read -t "$1" -u8 napx 2>/dev/null; return 0; }
      HC_NAPHOW="the shell itself (read -t)"
    fi
  fi
}

# For the WebUI's picture of the test: the step it is at and what the
# finished steps gave (gui), and once a second where the step is (live:
# percent of the whole test|phase|second|of seconds|chip C|kernel limit
# seen so far|guard step).
hc_gui() {
  echo "HC_N=$N
HC_TOTAL=$HC_TOTAL
HC_LABELS=$HC_LABELS
HC_DONE=${HC_DONE#\|}
$HC_SUMS" > "$HC/gui" 2>/dev/null
}
hc_live() { echo "$1|$2|$3|$4|$5|$6|$7" > "$HC/live" 2>/dev/null; }

# ---- the kernel's own count of the time spent at each CPU speed
hc_tis_save() {   # hc_tis_save <a|b>
  cat "$HC_CF/policy0/stats/time_in_state" > "$HC/tis0$1" 2>/dev/null
  cat "$HC_CF/policy6/stats/time_in_state" > "$HC/tis6$1" 2>/dev/null
}
# hc_tis_line <0|6> <name> <below kHz>: prints the share of the time at each
# speed between the two saves; LOWP = share below <below kHz> in tenths of a
# percent (the kernel's limit sets 850 MHz, far below every guard step).
hc_tis_line() {
  LOWP=
  fa=$HC/tis${1}a; fb=$HC/tis${1}b
  [ -s "$fa" ] && [ -s "$fb" ] || return 0
  tot=0
  while read -r f1 v1 <&4 && read -r f2 v2 <&5; do
    case "$v1$v2" in ''|*[!0-9]*) continue ;; esac
    tot=$((tot + v2 - v1))
  done 4< "$fa" 5< "$fb"
  [ "$tot" -gt 0 ] || { echo "  $2 cores: the kernel counted no time at any speed"; return 0; }
  o=; low=0
  while read -r f1 v1 <&4 && read -r f2 v2 <&5; do
    case "$v1$v2" in ''|*[!0-9]*) continue ;; esac
    d=$((v2 - v1)); [ "$d" -gt 0 ] || continue
    [ "$f2" -lt "$3" ] && low=$((low + d))
    p=$((d * 1000 / tot))
    [ "$p" -ge 5 ] && o="$o $((f2 / 1000)) MHz $(hc_deci "$p")%,"
  done 4< "$fa" 5< "$fb"
  LOWP=$((low * 1000 / tot))
  echo "  $2 cores, time at each speed (the kernel's count, $((tot / 100)) s):${o%,}"
}

# ---- one sample: ac = the kernel's limit is on, tr = the chip's temperature
# (1/1000 C), lm bm = the top speeds the kernel allows now. The limit also
# counts when the big cores are held under 1000 MHz: no guard step goes there.
hc_sample() {
  ac=0
  while read -r a b c d e; do
    [ "$a $b $c" = "PPM thermal activate" ] && [ "$e" = 1 ] && ac=1
  done 2>/dev/null < "$HG_TL"
  lm=; read -r lm 2>/dev/null < "$HC_CF/policy0/scaling_max_freq"
  bm=; read -r bm 2>/dev/null < "$HC_CF/policy6/scaling_max_freq"
  case "$lm" in ''|*[!0-9]*) lm=0 ;; esac
  case "$bm" in ''|*[!0-9]*) bm=0 ;; esac
  [ "$bm" -gt 0 ] && [ "$bm" -lt 1000000 ] && ac=1
  tr=; read -r tr 2>/dev/null < "$B_TZ/temp"
  case "$tr" in ''|*[!0-9]*) tr=0 ;; esac
}
# hc_step: LV = the guard step (see hg_step) that the allowed top speeds
# stand for, SG = its sign in the report (0-9, then a-e for 10-14). Top
# speeds that are no step (something else limits the CPU, or a look between
# the guard's two writes) give 15 and "?".
hc_step() {
  case "$lm/$bm" in
    1800000/2000000) LV=0; SG=0 ;; 1800000/1900000) LV=1; SG=1 ;; 1800000/1800000) LV=2; SG=2 ;;
    1625000/1800000) LV=3; SG=3 ;; 1625000/1710000) LV=4; SG=4 ;; 1500000/1710000) LV=5; SG=5 ;;
    1500000/1621000) LV=6; SG=6 ;; 1375000/1621000) LV=7; SG=7 ;; 1375000/1532000) LV=8; SG=8 ;;
    1275000/1532000) LV=9; SG=9 ;; 1275000/1443000) LV=10; SG=a ;; 1175000/1443000) LV=11; SG=b ;;
    1175000/1354000) LV=12; SG=c ;; 1100000/1354000) LV=13; SG=d ;; 999000/1295000) LV=14; SG=e ;;
    *) LV=15; SG='?' ;;
  esac
}
hc_sign() { case "$1" in 10) echo a ;; 11) echo b ;; 12) echo c ;; 13) echo d ;; 14) echo e ;; 15) echo "?" ;; *) echo "$1" ;; esac; }
# hc_gval <NAME>: one value of the guard's state, as read into GST (hg_state_text).
hc_gval() { echo "$GST" | sed -n "s/^GUARD_$1=//p" | head -n 1; }

# ---- what else the phone is doing during a step
# The first check on the phone (2026-12-09) got a third less work done than
# the probes at the same top speeds, and drew 1035 mA "idle" against 580 mA.
# The file could not say why. So each step now writes down: how much of the
# CPU time the workers got, how busy all cores were, the GPU's load, and at
# half time the limits the kernel had in force and who set them.
#
# hc_cpu: BUSY and TOTAL = CPU time of all cores so far (1/100 s): not idle,
# and all of it.
hc_cpu() {
  BUSY=; TOTAL=
  xu=; read -r xc xu xn xs xi xw xq xsq xt rest 2>/dev/null < /proc/stat
  case "$xu$xn$xs$xi" in ''|*[!0-9]*) return 1 ;; esac
  TOTAL=$((xu + xn + xs + xi + ${xw:-0} + ${xq:-0} + ${xsq:-0} + ${xt:-0}))
  BUSY=$((TOTAL - xi - ${xw:-0}))
}
# hc_share <part> <whole>: percent, "?" if unknown
hc_share() { if [ -n "$1" ] && [ -n "$2" ] && [ "$2" -gt 0 ]; then echo $(( $1 * 100 / $2 )); else echo "?"; fi; }
# hc_wcpu: WCPU = CPU time used so far by the workers and by the programs
# they ran and waited for (1/100 s; fields 14-17 of /proc/<pid>/stat).
hc_wcpu() {
  WCPU=0
  for wpid in $WP; do
    ws=; read -r ws 2>/dev/null < "/proc/$wpid/stat"
    [ -n "$ws" ] || continue
    ws=${ws##*) }
    set -- $ws
    WCPU=$((WCPU + ${12:-0} + ${13:-0} + ${14:-0} + ${15:-0}))
  done
}
# hc_gpu: adds the GPU's load now (percent) to GSUM and counts it in GN.
hc_gpu() {
  gl=; read -r gl 2>/dev/null < "$HC_GPU"
  case "$gl" in ''|*[!0-9]*) ;; *) GSUM=$((GSUM + gl)); GN=$((GN + 1)) ;; esac
}
hc_gpu_avg() { if [ "$GN" -gt 0 ]; then echo "$((GSUM / GN))%"; else echo "?"; fi; }
# hc_ppm: one line on the CPU limits in force right now and who set them
# (/proc/ppm/dump_policy_list: per cluster the slowest and fastest step
# allowed, 0 = fastest, and the fewest and most cores).
hc_ppm() {
  [ -r "$R/proc/ppm/dump_policy_list" ] || return 0
  on=; read -r on 2>/dev/null < "$R/sys/devices/system/cpu/online"
  iso=; read -r iso 2>/dev/null < "$R/sys/devices/system/cpu/sched_isolated"
  awk -v on="$on" -v iso="$iso" '
    /^Final limit:/ { sec = "final"; next }
    /^Policy limit:/ { sec = "pol"; next }
    sec == "final" && /^cluster/ { fin = fin (fin ? ", " : "") $0 }
    sec == "pol" && /^\[[0-9]+\]/ { name = $2; sub(/^PPM_POLICY_/, "", name) }
    sec == "pol" && /^is_enabled/ { act = ($0 ~ /is_activated = 1/) }
    sec == "pol" && /^req_perf_idx/ {
      if (act) { b = $0; sub(/.*req_power_budget = /, "", b); out = out (out ? ", " : "") name (b + 0 > 0 ? " (budget " b + 0 " mW)" : "") }
    }
    END { print "cores in use " (on ? on : "?") ", set aside " (iso != "" ? iso : "none") "; limits (slowest)(fastest)(fewest cores)(most cores): " (fin ? fin : "?") "; set by: " (out ? out : "nobody") }
  ' "$R/proc/ppm/dump_policy_list" 2>/dev/null
}
# Why the screen went off, as far as Android's power service says (settings
# and reasons only; no app names are in these lines).
hc_sleep_why() {
  tmo 15 dumpsys power 2>/dev/null | grep -E "mLastSleepReason|mLastGlobalSleepReason|mLastGlobalSleepTime|mLastSleepTime|mScreenOffTimeoutSetting|mSleepTimeoutSetting|mAttentiveTimeout|mMaximumScreenOffTimeoutFromDeviceAdmin|mLowPowerModeEnabled|mStayOn=" | head -n 10 | sed 's/^ */    /'
}

# hc_snap <a|b>: the CPU time used so far by every program on the phone, one
# line each (pid, user id, parent, time in 1/100 s), after a first line with
# the time of all cores together. No names are kept: the report only says
# which kind of program used the time, never which app.
hc_snap() {
  hc_cpu
  { echo "T ${TOTAL:-0} ${BUSY:-0}"
    cat /proc/[0-9]*/stat 2>/dev/null
    echo "S"
    cat /proc/[0-9]*/status 2>/dev/null
  } | awk '
    NR == 1 { print; next }
    $0 == "S" { st = 1; next }
    !st {
      pid = $1; s = $0; sub(/^.*\) /, "", s); n = split(s, f, " ")
      if (n >= 13) { pp[pid] = f[2]; tm[pid] = f[12] + f[13] }
      next
    }
    $1 == "Pid:" { cur = $2; next }
    $1 == "Uid:" { if (cur in tm) print cur, $2, pp[cur], tm[cur]; cur = ""; next }
  ' > "$HC/who.$1" 2>/dev/null
}
# hc_who <guard loop pid, or nothing> [the workers' CPU time]: who used the
# CPU between the two snapshots, in percent of the time of all cores. The
# workers (WP) and what they ran are left out: they are counted on their own
# (hc_wcpu). Kinds, by the user id: kernel threads, system programs (under
# 10000), apps (10000 to 19999), sandboxed parts of apps (from 90000: the
# part of an app that draws a web page is one, this WebUI's too). What is
# left of the busy time belongs to programs that started and ended between
# the snapshots (commands, also the ones this check runs).
hc_who() {
  [ -s "$HC/who.a" ] && [ -s "$HC/who.b" ] || return 0
  awk -v me="$$" -v gp="${1:-0}" -v wk="${2:-0}" -v wp=" $WP " -v app="${HC_APPUID:-x}" '
    FNR == 1 { if (FNR == NR) { t0 = $2; b0 = $3 } else { t1 = $2; b1 = $3 }; next }
    FNR == NR { was[$1] = $4; next }
    {
      pid = $1; uid = $2; ppid = $3
      d = $4 - (pid in was ? was[pid] : 0); if (d <= 0) next
      if (index(wp, " " pid " ") || index(wp, " " ppid " ")) next
      if (pid == me) { chk += d; next }
      if (pid == gp) { grd += d; next }
      if (pid == 2 || ppid == 2) { ker += d; next }
      u = uid % 100000
      if (u < 10000) sys += d
      else if (u < 20000) { apps += d; per[uid] += d; if (uid == app) own += d }
      else if (u >= 90000) box += d
      else oth += d
    }
    END {
      tot = t1 - t0; if (tot <= 0) exit
      for (k in per) if (per[k] > top) top = per[k]
      s = sprintf("kernel %.1f, system programs %.1f, apps %.1f", ker * 100 / tot, sys * 100 / tot, apps * 100 / tot)
      if (apps > 0) {
        s = s sprintf(" (the busiest app alone %.1f", top * 100 / tot)
        if (app != "x") s = s sprintf(", the app the check was started from %.1f", own * 100 / tot)
        s = s ")"
      }
      s = s sprintf(", sandboxed parts of apps %.1f", box * 100 / tot)
      if (oth > 0) s = s sprintf(", others %.1f", oth * 100 / tot)
      s = s sprintf(", this check itself %.1f", chk * 100 / tot)
      if (gp > 0) s = s sprintf(", the guard loop %.2f", grd * 100 / tot)
      rest = (b1 - b0) - (ker + sys + apps + box + oth + chk + grd) - wk
      if (rest < 0) rest = 0
      s = s sprintf(", short-lived programs %.1f", rest * 100 / tot)
      print s
    }
  ' "$HC/who.a" "$HC/who.b" 2>/dev/null
}
# The app the check was started from (the one showing the WebUI, or a
# terminal): its user id, found by walking up from this shell to the first
# program that is an app. Only the number, for hc_who; never a name.
hc_appuid() {
  p=$$; n=0
  while [ "$n" -lt 8 ]; do
    u=; pp=
    while read -r k v rest; do
      case "$k" in PPid:) pp=$v ;; Uid:) u=$v; break ;; esac
    done 2>/dev/null < "/proc/$p/status"
    case "$u" in ''|*[!0-9]*) return 0 ;; esac
    [ $((u % 100000)) -ge 10000 ] && { echo "$u"; return 0; }
    case "$pp" in ''|*[!0-9]*|0|1) return 0 ;; esac
    p=$pp; n=$((n + 1))
  done
  return 0
}
# Which cores this check (and so its workers) may run on, and the scheduler
# groups it is in. A check started from the WebUI and one started from a
# terminal can differ here.
hc_where() {
  ca=
  while read -r k v rest; do
    [ "$k" = Cpus_allowed_list: ] && { ca=$v; break; }
  done 2>/dev/null < "/proc/$$/status"
  cg=
  while IFS=: read -r n ctl path; do
    case "$ctl" in *cpuset*|*schedtune*|cpu|cpu,cpuacct|cpuacct,cpu) cg="$cg $ctl $path," ;; esac
  done 2>/dev/null < "/proc/$$/cgroup"
  echo "this check may use cores ${ca:-?}; scheduler groups:${cg:- ?}" | sed 's/,$//'
}

# ---- step 1: what the guard's own loop costs while the phone is idle
hc_idle() {
  N=$((N + 1)); HC_STEP="step $N, the guard loop alone"
  echo; echo "===== $N of $HC_TOTAL: the guard's own loop while the phone is idle, $HC_IDLE s ====="
  bench_say "[$(( (N - 1) * 100 / HC_TOTAL ))%] guard loop alone, phone idle, $HC_IDLE s  ($(hc_clock))"
  hc_gui
  # A phone that is warm from what it did before gets a moment to cool.
  w0=$(hc_up); waited=0
  while :; do
    c=$(cpu_temp)
    case "$c" in ''|*[!0-9]*) break ;; esac
    [ "$c" -le "$HC_COOL_C" ] && break
    waited=$(( $(hc_up) - w0 ))
    [ "$waited" -ge "$HC_PRE_MAX" ] && break
    hc_live 0 cool "$waited" "$HC_PRE_MAX" "$c" 0 0
    hc_nap 3
  done
  echo "before the first step: waited $waited s for the phone to cool, CPU now $(cpu_temp) C, PCB $(hc_pcb) C"
  hg_start force >/dev/null 2>&1
  gp=$(hg_pid)
  hc_snap a
  r0=; read -r r0 rest 2>/dev/null < "/proc/$gp/schedstat"
  hg_now; g0=$NOWCS
  hc_cpu; cb0=$BUSY; ct0=$TOTAL
  i=0; csum=0; cn=0; tsum=0; tn=0; GSUM=0; GN=0
  while [ "$i" -lt "$HC_IDLE" ]; do
    ua=; read -r ua 2>/dev/null < "$BATT/batt_current_ua_now"; ua=${ua#-}
    case "$ua" in ''|*[!0-9]*) ;; *) csum=$((csum + ua / 1000)); cn=$((cn + 1)) ;; esac
    tr=; read -r tr 2>/dev/null < "$B_TZ/temp"
    case "$tr" in ''|*[!0-9]*) tr=0 ;; *) tsum=$((tsum + tr / 1000)); tn=$((tn + 1)) ;; esac
    hc_gpu
    hc_live $(( i * 20 / HC_IDLE )) idle "$i" "$HC_IDLE" $((tr / 1000)) 0 0
    i=$((i + 1)); hc_nap 1
  done
  r1=; n1=; read -r r1 w1 n1 2>/dev/null < "/proc/$gp/schedstat"
  hg_now; gs=$(( (NOWCS - g0) / 100 )); [ "$gs" -gt 0 ] || gs=1   # a wait can end early
  hc_cpu; busy=$(hc_share "$(( ${BUSY:-0} - ${cb0:-0} ))" "$(( ${TOTAL:-0} - ${ct0:-0} ))")
  hc_snap b
  GST=$(hg_state_text); gw=$(hc_gval WAIT)
  hg_stop
  ma="?"; [ "$cn" -gt 0 ] && ma=$((csum / cn))
  at="?"; [ "$tn" -gt 0 ] && at=$((tsum / tn))
  IDLE_BUSY=$busy; IDLE_MA=$ma
  echo "phone idle: $ma mA, CPU $at C, PCB $(hc_pcb) C, battery $(hc_bat) C; all programs together used $busy% of the CPU time, GPU load $(hc_gpu_avg)"
  who=$(hc_who "$gp")
  [ -n "$who" ] && echo "  who used the CPU (% of the time of all cores): $who"
  case "$r0$r1" in
    ''|*[!0-9]*)
      echo "guard loop: the kernel gives no CPU time count for it (/proc/<pid>/schedstat)"
      bench_say "    idle: $ma mA, CPU $at C; no CPU time count for the guard loop"
      HC_DONE="$HC_DONE|no CPU time count" ;;
    *) # nanoseconds are too big for the shell's numbers: cut to microseconds
      u0=${r0%???}; u1=${r1%???}; us=$(( ${u1:-0} - ${u0:-0} ))
      p=$((us / (gs * 10)))                    # thousandths of a percent of one core
      pc="$((p / 1000)).$(printf '%03d' $((p % 1000)))"
      echo "guard loop: $(( us / 1000 )).$(( us % 1000 / 100 )) ms of CPU time in $gs s = $pc% of one core, ${n1:-?} wake-ups; it waits by ${gw:-?}"
      bench_say "    guard loop used $(( us / 1000 )).$(( us % 1000 / 100 )) ms of CPU in $gs s ($pc% of one core); idle: $ma mA, CPU $at C"
      HC_DONE="$HC_DONE|$pc% of one core" ;;
  esac
  hc_gui
}

# ---- steps 2-5: cool down, load for HC_LOAD seconds, measure
SUM=""; BASE=""; SKIP=0; LEFTOUT=0
TS_MIN=; TS_MAX=; WS_SUM=0; BS_SUM=0; WS_N=0; IDLE_BUSY=; IDLE_MA=; WP=
for k in n g; do eval "${k}_n=0; ${k}_r=0; ${k}_m=0; ${k}_k=0; ${k}_p=0; ${k}_l=0; ${k}_ln=0"; done
hc_run1() {   # hc_run1 <label> <key n|g> <none|guard>
  label=$1; key=$2; mode=$3
  N=$((N + 1))
  if [ "$SKIP" = 1 ]; then HC_DONE="$HC_DONE|skipped: battery too warm"; hc_gui; return 0; fi
  HC_STEP="step $N, $label"
  base=$(( (N - 1) * 100 / HC_TOTAL ))
  echo; echo "===== $N of $HC_TOTAL: $label ====="
  bench_say "[$base%] $label  ($(hc_clock))"
  bench_put pct "$base"; hc_gui
  hg_stop
  bt=; read -r bt 2>/dev/null < "$BATT/temp"
  case "$bt" in ''|*[!0-9]*) ;; *)
    if [ "$bt" -ge "$HC_BATT_STOP" ]; then
      SKIP=1; echo "battery at $(hc_deci "$bt") C: this run and the ones after it are skipped"
      bench_say "    battery at $(hc_deci "$bt") C: this run and the ones after it are skipped"
      HC_DONE="$HC_DONE|skipped: battery too warm"; hc_gui; return 0
    fi ;;
  esac
  # cool down
  w0=$(hc_up)
  while :; do
    c=$(cpu_temp)
    case "$c" in ''|*[!0-9]*) break ;; esac
    [ "$c" -le "$HC_COOL_C" ] && break
    waited=$(( $(hc_up) - w0 ))
    [ "$waited" -ge "$HC_COOL_MAX" ] && break
    hc_live $(( base + waited * 4 / HC_COOL_MAX )) cool "$waited" "$HC_COOL_MAX" "$c" 0 0
    hc_nap 3
  done
  # The screen: on? A dark screen is turned on before the run starts, and the
  # run is then left out of the averages: what the phone shows and how it
  # cooled differ from the other runs. The power service's own reason for
  # the sleep goes into the report.
  ws0=$(hc_wake); wsnote=; wasoff=; whyoff=
  case "$ws0" in Awake|'?') ;; *)
    wasoff=$ws0; whyoff=$(hc_sleep_why)
    wsnote="$ws0 before the run, turned on; "; bench_screen_on; hc_nap 3; ws0=$(hc_wake) ;;
  esac
  # Is the screen timeout still the test's 30 minutes? (Something may set it back.)
  sto=$(tmo 10 settings get system screen_off_timeout 2>/dev/null)
  if [ -n "$sto" ] && [ "$sto" != 1800000 ]; then
    tmo 10 settings put system screen_off_timeout 1800000 >/dev/null 2>&1
    wsnote="${wsnote}screen timeout had become $sto ms, set to 30 min again; "
  fi
  hc_snap a
  hc_bright; b0=$BR; bmin=$BR; bmax=$BR
  bench_watch_start
  waited=$(( $(hc_up) - w0 )); c=$(cpu_temp); t_start=$c
  pcb0=$(hc_pcb); bat0=$(hc_bat); lvl0=$(rd "$BATT/capacity")
  hc_rm load_stop; rm -f "$DATA/heatcheck/"cnt.*
  gp=; gr0=; gr1=
  if [ "$mode" = guard ]; then
    hg_start force >/dev/null 2>&1
    gp=$(hg_pid)
    read -r gr0 rest 2>/dev/null < "/proc/$gp/schedstat"
  fi
  # 8 workers. Each hashes blocks until the stop file appears, or until the
  # runner is gone (kill -0 $$: $$ is the runner's pid in a subshell too), so
  # nothing keeps running if the runner is killed.
  WP=; wk=1
  while [ "$wk" -le 8 ]; do
    ( while [ ! -f "$HC/load_stop" ] && kill -0 $$ 2>/dev/null; do
        dd if=/dev/zero bs=1048576 count="$HC_BLOCK_MB" 2>/dev/null | md5sum >/dev/null
        echo >> "$HC/cnt.$wk"
      done ) </dev/null >/dev/null 2>&1 &
    WP="$WP $!"
    wk=$((wk + 1))
  done
  hc_tis_save a
  hc_cpu; cb0=$BUSY; ct0=$TOTAL
  hc_wcpu; wc0=$WCPU
  GSUM=0; GN=0; ppmline=
  # sample until HC_LOAD seconds have passed: everything read by the shell
  hg_now; c0=$NOWCS; ticks=0; on=0; ep=0; prev=0; peak=0; tsum=0; tn=0; csum=0; cn=0
  strip=; trace=; lastsec=-1; lastwake=$((c0 - 1000)); suml=0; sumb=0; lastcs=$c0; maxgap=0
  lmaxseen=0; plv=0; seen=0; lo2=999999; hi2=0; capl=1800000; capb=2000000
  for d in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do eval "lc$d=0"; done
  while :; do
    hg_now
    [ $((NOWCS - c0)) -ge $((HC_LOAD * 100)) ] && break
    [ $((NOWCS - lastcs)) -gt "$maxgap" ] && maxgap=$((NOWCS - lastcs))
    lastcs=$NOWCS
    hc_sample
    if [ "$tr" -gt 0 ]; then
      [ "$tr" -gt "$peak" ] && peak=$tr
      tsum=$((tsum + tr / 1000)); tn=$((tn + 1))
      if [ $((NOWCS - c0)) -ge $((HC_LOAD * 50)) ]; then      # second half of the run
        [ "$tr" -lt "$lo2" ] && lo2=$tr
        [ "$tr" -gt "$hi2" ] && hi2=$tr
      fi
    fi
    ua=; read -r ua 2>/dev/null < "$BATT/batt_current_ua_now"
    ua=${ua#-}
    case "$ua" in ''|*[!0-9]*) ;; *) csum=$((csum + ua / 1000)); cn=$((cn + 1)) ;; esac
    ticks=$((ticks + 1))
    if [ "$ac" = 1 ]; then
      # under the kernel's limit the allowed speeds say nothing about the guard
      on=$((on + 1)); [ "$prev" = 0 ] && ep=$((ep + 1)); strip="$strip#"; SG="#"; LV=$plv
    else
      hc_step
      if [ "$LV" = 15 ]; then LV=$plv; strip="$strip?"
      else
        capl=$lm; capb=$bm
        [ "$LV" != "$plv" ] && seen=$((seen + 1))
        [ "$LV" -gt "$lmaxseen" ] && lmaxseen=$LV
        if [ "$mode" = guard ]; then strip="$strip$SG"
        elif [ "$LV" = 0 ]; then strip="$strip."
        else strip="$strip$SG"; fi
      fi
    fi
    plv=$LV; prev=$ac
    eval "lc$LV=\$((lc$LV + 1))"
    suml=$((suml + capl / 1000)); sumb=$((sumb + capb / 1000))
    sec=$(( (NOWCS - c0) / 100 ))
    if [ "$sec" != "$lastsec" ]; then            # once a second
      lastsec=$sec; trace="$trace $((tr / 1000))"
      hc_live $(( base + 4 + sec * 15 / HC_LOAD )) load "$sec" "$HC_LOAD" $((tr / 1000)) "$ep" "$SG"
      hc_gpu
      [ -z "$ppmline" ] && [ "$sec" -ge $((HC_LOAD / 2)) ] && ppmline=$(hc_ppm)
      hc_bright
      if [ -n "$BR" ]; then
        { [ -z "$bmin" ] || [ "$BR" -lt "$bmin" ]; } && bmin=$BR
        { [ -z "$bmax" ] || [ "$BR" -gt "$bmax" ]; } && bmax=$BR
        # a dark screen is turned on again (tried every 5 s)
        [ "$BR" = 0 ] && [ $((NOWCS - lastwake)) -ge 500 ] && { lastwake=$NOWCS; hc_poke; }
      fi
    fi
    hc_nap 0.1
  done
  # CPU time is read while the workers are still there (their last, unfinished
  # blocks are not in it: a few tenths of a second each).
  hc_wcpu; hc_cpu
  [ -n "$gp" ] && read -r gr1 rest 2>/dev/null < "/proc/$gp/schedstat"
  ct=$(( ${TOTAL:-0} - ${ct0:-0} ))
  wshare=$(hc_share "$((WCPU - wc0))" "$ct"); busy=$(hc_share "$(( ${BUSY:-0} - ${cb0:-0} ))" "$ct")
  : > "$HC/load_stop"
  hg_now; cend=$NOWCS; ms=$(( (cend - c0) * 10 ))
  hc_tis_save b
  # after the load: how fast the chip cools and the guard lets go
  rel=; t1=; t2=; t4=; endsg=0
  while :; do
    hg_now; el=$((NOWCS - cend))
    [ "$el" -ge $((HC_TAIL * 100)) ] && break
    hc_sample
    if [ "$mode" = guard ] && [ "$ac" = 0 ]; then
      hc_step; endsg=$SG
      [ -z "$rel" ] && [ "$LV" = 0 ] && rel=$el
    fi
    [ -z "$t1" ] && [ "$el" -ge 100 ] && t1=$((tr / 1000))
    [ -z "$t2" ] && [ "$el" -ge 200 ] && t2=$((tr / 1000))
    [ -z "$t4" ] && [ "$el" -ge 380 ] && t4=$((tr / 1000))
    hc_live $(( base + 19 )) after $((el / 100)) "$HC_TAIL" $((tr / 1000)) "$ep" "$endsg"
    hc_nap 0.1
  done
  wait $WP 2>/dev/null
  hc_snap b
  who=$(hc_who "$gp" "$((WCPU - wc0))")
  gnote=; gline=
  if [ "$mode" = guard ]; then
    GST=$(hg_state_text)
    gm=$(hc_gval MOVES); ga=$(hc_gval ACTS); gh=$(hc_gval HELD); gc=$(hc_gval CUTS)
    gl=$(hc_gval LOW_L); gb=$(hc_gval LOW_B); gw=$(hc_gval WAIT); gi=$(hc_gval IDLE)
    if hg_alive; then
      gline="  the module's guard says: stepped in ${ga:-?} times, ${gm:-?} steps, held for ${gh:-?} s, lowest top speeds ${gl:-?}/${gb:-?} kHz, kernel's limit seen ${gc:-?} times; it waits by ${gw:-?}"
    else
      gline="  the module's guard was NOT running at the end of the load (${gi:-no reason given})"
    fi
    hg_stop
  fi
  # Was the phone touched, did the screen stay on, and did the test stand
  # still at any time (a sleeping phone)? Such a run is marked and left out
  # of the averages.
  bad=
  bench_watch_touched && bad="the screen was touched"
  ws1=$(hc_wake)
  [ -n "$wasoff" ] && bad="the screen was off before it"
  case "$ws0" in Awake|'?') ;; *) bad="the screen was off at its start" ;; esac
  case "$ws1" in Awake|'?') ;; *) bad="the screen was off at its end" ;; esac
  if [ -n "$bmin" ] && [ -n "$b0" ]; then
    { [ "$bmin" = 0 ] || [ $((bmin * 2)) -lt "$b0" ]; } && bad="the screen went dark or dim during it"
  fi
  [ "$maxgap" -ge 200 ] && bad="the test stood still for $(hc_deci $((maxgap / 10))) s"
  pcb1=$(hc_pcb); bat1=$(hc_bat)
  smax=$(rd "$HC_PWR/cpufreq_max_limit")
  blocks=0
  for f in "$HC"/cnt.*; do [ -f "$f" ] && blocks=$((blocks + $(wc -c < "$f"))); done
  rm -f "$DATA/heatcheck/"cnt.*
  [ "$ms" -gt 0 ] || ms=1
  [ "$ticks" -gt 0 ] || ticks=1
  [ "$tn" -gt 0 ] || tn=1
  ma="?"; mah="?"; eff="?"; man=0
  if [ "$cn" -gt 0 ]; then
    ma=$((csum / cn)); man=$ma; mah100=$((ma * (ms / 10) / 3600)); mah="$((mah100 / 100)).$(printf '%02d' $((mah100 % 100)))"
    [ "$mah100" -gt 0 ] && eff=$((blocks * 100 / mah100))
  fi
  rate=$((blocks * 10000 / ms))                 # blocks per 10 s
  [ -n "$BASE" ] || BASE=$rate
  [ "$BASE" -gt 0 ] || BASE=1
  rel100=$(hc_pct "$rate" "$BASE")
  line=$(printf '%-10s %4s blocks/10 s (%3s%%) | %4s mA, %5s mAh, %4s blocks/mAh | start %2s C, peak %s C, avg %2s C | kernel limit seen %2s times, in %2s%% of the samples%s' \
    "$label" "$rate" "$rel100" "$ma" "$mah" "$eff" "$t_start" "$(hc_milli "$peak")" "$((tsum / tn))" "$ep" "$((on * 100 / ticks))" "${bad:+ | NOT COUNTED: $bad}")
  echo "$line"
  echo "  cooled to $t_start C in $waited s; screen: $wsnote$ws0 > $ws1, brightness ${bmin:-?} to ${bmax:-?}; longest gap between two samples $(hc_deci $((maxgap / 10))) s"
  if [ "$mode" = guard ]; then
    lt=
    for d in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
      eval "v=\$lc$d"; [ $((v * 100 / ticks)) -ge 1 ] && lt="$lt $(hc_sign "$d"): $((v * 100 / ticks))%,"
    done
    echo "  guard: acts at $(hc_milli "$T_HI") C, level back at $(hc_milli "$T_LO") C; ${gm:-$seen} steps, lowest level reached $(hc_sign "$lmaxseen"); share of the samples at each level:${lt%,}"
    echo "$gline"
    gnote=", guard levels 0-$(hc_sign "$lmaxseen")"
  fi
  echo "  average allowed top speed: little $((suml / ticks)) MHz, big $((sumb / ticks)) MHz"
  echo "  CPU time: the 8 workers got $wshare% of it, all programs together $busy%; GPU load $(hc_gpu_avg)"
  [ -n "$who" ] && echo "  who else used the CPU (% of the time of all cores, up to $HC_TAIL s after the load): $who"
  case "$gr0$gr1" in ''|*[!0-9]*) ;; *)
    g0u=${gr0%???}; g1u=${gr1%???}; gus=$(( ${g1u:-0} - ${g0u:-0} ))   # microseconds (see hc_idle)
    gd=$((ms / 10)); [ "$gd" -gt 0 ] || gd=1
    gp100=$((gus / gd))                          # hundredths of a percent of one core
    [ "$gus" -ge 0 ] && echo "  the guard's own loop used $((gus / 1000)) ms of CPU time during the load ($((gp100 / 100)).$(printf '%02d' $((gp100 % 100)))% of one core)" ;;
  esac
  [ -n "$ppmline" ] && echo "  at half time: $ppmline"
  [ -n "$whyoff" ] && { echo "  the screen was $wasoff before this run; the power service says:"; echo "$whyoff"; }
  if [ "$mode" = guard ]; then
    echo "  over time (one sign per sample of about $((ms / ticks)) ms; 0-9 a-e = guard level, # = kernel limit on): $strip"
  else
    echo "  over time (one sign per sample of about $((ms / ticks)) ms; # = kernel limit on): $strip"
  fi
  echo "  temperature at each second (C):$trace"
  [ "$hi2" -gt 0 ] && echo "  second half of the run: chip between $(hc_milli "$lo2") and $(hc_milli "$hi2") C"
  hc_tis_line 0 little 900000
  hc_tis_line 6 big 1000000
  lowp=${LOWP:-}
  if [ -n "$lowp" ]; then
    echo "  big cores under 1000 MHz (= the kernel's limit was on): $(hc_deci "$lowp")% of the time"
    [ -z "$bad" ] && eval "${key}_l=\$((${key}_l + lowp)); ${key}_ln=\$((${key}_ln + 1))"
  fi
  if [ "$mode" = guard ]; then
    if [ -n "$rel" ]; then echo "  after the load: guard back at level 0 after $(hc_deci $((rel / 10))) s; chip at ${t1:-?} C after 1 s, ${t2:-?} C after 2 s, ${t4:-?} C after 4 s"
    else echo "  after the load: guard still at level $endsg after $HC_TAIL s; chip at ${t1:-?} C after 1 s, ${t2:-?} C after 2 s, ${t4:-?} C after 4 s"; fi
  else
    echo "  after the load: chip at ${t1:-?} C after 1 s, ${t2:-?} C after 2 s, ${t4:-?} C after 4 s"
  fi
  echo "  $blocks blocks in $ms ms, $ticks samples; PCB $pcb0 > $pcb1 C, battery $bat0 > $bat1 C and ${lvl0:-?}% > $(rd "$BATT/capacity")%; Samsung's own top speed limit: ${smax:-none}"
  bench_say "    cooled to $t_start C in $waited s, load for $HC_LOAD s: $rel100% work, $ma mA, peak $(hc_milli "$peak") C, kernel limit $ep times$gnote${bad:+. NOT COUNTED: $bad}"
  SUM="$SUM
$line"
  if [ -n "$bad" ]; then
    LEFTOUT=$((LEFTOUT + 1)); HC_DONE="$HC_DONE|not counted: $bad"; hc_gui
    return 0
  fi
  if [ -n "$lowp" ]; then HC_DONE="$HC_DONE|$rate blocks/10 s, kernel's limit on $(hc_deci "$lowp")% of the time"
  else HC_DONE="$HC_DONE|$rate blocks/10 s, kernel's limit seen $ep times"; fi
  hc_gui
  eval "${key}_n=\$((${key}_n + 1)); ${key}_r=\$((${key}_r + rate)); ${key}_m=\$((${key}_m + man)); ${key}_k=\$((${key}_k + ep)); ${key}_p=\$((${key}_p + peak / 100))"
  # for the "Conditions" line: start temperatures, and the workers' share
  case "$t_start" in ''|*[!0-9]*) ;; *)
    { [ -z "$TS_MIN" ] || [ "$t_start" -lt "$TS_MIN" ]; } && TS_MIN=$t_start
    { [ -z "$TS_MAX" ] || [ "$t_start" -gt "$TS_MAX" ]; } && TS_MAX=$t_start ;;
  esac
  case "$wshare$busy" in *[!0-9]*|'') ;; *) WS_SUM=$((WS_SUM + wshare)); BS_SUM=$((BS_SUM + busy)); WS_N=$((WS_N + 1)) ;; esac
}
# hc_avg <key> <name> <NAME for the WebUI>: one line of the averages, and the
# same numbers for the WebUI (work|mA|limit in tenths of a percent|limit seen
# per run|peak in tenths of a degree|runs).
hc_avg() {
  eval "n=\$${1}_n; r=\$${1}_r; m=\$${1}_m; k=\$${1}_k; p=\$${1}_p; l=\$${1}_l; ln=\$${1}_ln"
  [ "$n" -gt 0 ] || return 0
  r=$((r / n)); m=$((m / n)); p=$((p / n))
  [ -n "$AVGBASE" ] || AVGBASE=$r
  [ "$AVGBASE" -gt 0 ] || AVGBASE=1
  lt="not counted by the kernel"; lv=
  [ "$ln" -gt 0 ] && { lv=$((l / ln)); lt="$(hc_deci "$lv")% of the time"; }
  printf '%-25s %4s blocks/10 s = %3s%% | %4s mA | peak %s C | kernel limit seen %s times a run, on %s | %s run(s)\n' \
    "$2" "$r" "$(hc_pct "$r" "$AVGBASE")" "$m" "$(hc_deci "$p")" "$((k / n))" "$lt" "$n"
  HC_SUMS="${HC_SUMS}HC_SUM_$3=$r|$m|$lv|$((k / n))|$p|$n
"
  eval "avg_${1}_r=$r; avg_${1}_m=$m; avg_${1}_l=${lv:-x}"
}

# A notification that the check is done (as bench_notify; no quote characters
# in the text, it goes through su -c).
hc_notify() {
  bn="Open the companion WebUI to see the result. It is also saved in Download."
  tmo 10 su -lp 2000 -c "cmd notification post -t 'Heat guard check finished' a325x_heat_check '$bn'" >/dev/null 2>&1 && return 0
  tmo 10 cmd notification post -t "Heat guard check finished" a325x_heat_check "$bn" >/dev/null 2>&1
}
# The report (an unfinished one too) as a text file in Download. Prints its path.
hc_save() {
  [ -s "$HC/report.txt" ] || { echo "no result yet" >&2; return 1; }
  ts=$(date -r "$HC/report.txt" +%Y%m%d_%H%M%S 2>/dev/null || date +%Y%m%d_%H%M%S)
  # /sdcard first. The last place is the storage behind it, for the case that
  # this shell cannot write through /sdcard: there the file gets the folder's
  # owner, so that apps can read it.
  for d in "$R/sdcard/Download" "$R/storage/emulated/0/Download" "$R/data/media/0/Download"; do
    [ -d "$d" ] || continue
    out=$d/heat_guard_check_$ts.txt
    if cat "$HC/report.txt" > "$out" 2>/dev/null && [ -s "$out" ]; then
      case "$d" in */data/media/*) chown "$(stat -c %u:%g "$d" 2>/dev/null)" "$out" 2>/dev/null; chmod 0664 "$out" 2>/dev/null ;; esac
      echo "$out"; return 0
    fi
  done
  echo "could not write to Download" >&2
  return 1
}

# The result in short, for the pre-filled GitHub issue (the WebUI's "Send
# result"): a link cannot carry the whole report, so this is the head, step
# 1, and everything from the summary on. The long lines of each run (speeds
# over time, temperatures, time at each speed) stay in the saved file, which
# the issue form asks to attach. No names of apps are in the report at all.
hc_short() {
  awk '
    NR == 1 { print; next }
    /^ROM: / { sub(/^.*\| battery: /, "battery: "); print; next }
    /^kernel.s heat limit starts/ || /^shell: / || /^kernel heat control mode/ || /^battery saver: / || /^this check may use/ || /^WARNING/ { print; next }
    /^===== 1 of / { one = 1; next }
    /^===== [2-9] of / { one = 0; next }
    one && (/^before the first step/ || /^phone idle: / || /^  who used the CPU/ || /^guard loop: /) { print; next }
    /^===== Summary/ { sum = 1; print ""; print "Summary (work in % of the first run):"; next }
    !sum { next }
    /^kernel log lines of the heat limit/ { klog = 1; next }
    klog == 1 { print "kernel log lines of the heat limit: " $0; klog = 2; next }
    klog == 2 && /^\[/ { next }
    { print }
  ' "$HC/result.txt" 2>/dev/null
}
# For the issue link: who and what (as in the plan test's result), then the
# short result. The companion version is the one the check ran with.
hc_issue() {
  [ -s "$HC/result.txt" ] || { echo "no result yet" >&2; return 1; }
  echo "KERNEL=$(cut -d' ' -f3- "$R/proc/version" 2>/dev/null | cut -d'(' -f1)"
  echo "COMPANION=$(sed -n '1s/^heat_guard_check (companion \([^)]*\)).*/\1/p' "$HC/result.txt")"
  echo "ROM=$(getprop ro.build.display.id 2>/dev/null) (Android $(getprop ro.build.version.release 2>/dev/null), model $(getprop ro.product.model 2>/dev/null))"
  echo "TITLE=Heat guard check: $(getprop ro.build.display.id 2>/dev/null)"
  echo "RESULT_BEGIN"
  hc_short
}

hc_end() {   # hc_end <done|stopped>
  trap '' INT TERM
  # The workers end by their stop file, which stays until the next test
  # starts. The touch watcher is a program of its own and can be killed.
  : > "$HC/load_stop"
  [ -n "${B_WP:-}" ] && kill "$B_WP" 2>/dev/null
  hc_rm watch_pid live
  if [ "$1" != done ]; then
    hg_now
    echo "stopped after $(( (NOWCS - HC_START) / 100 )) s, during: ${HC_STEP:-the start}  ($(date))" >> "$HC/report.txt"
  fi
  # your plan (apply_plan also ends a guard this test started) and screen timeout
  bench_restore
  # first what it has to say, then the state (see bench_end)
  if [ "$1" = done ]; then bench_put pct 100; bench_say "Finished. $(bench_back_msg)"
  else bench_say "Stopped. $(bench_back_msg)"; fi
  log "heat guard check: $1"
  bench_put state "$1"
  hc_rm pid
  [ "$1" = done ] && hc_notify
  exit 0
}

hc_run() {
  mkdir -p "$HC"
  bench_put pid $$
  trap 'hc_end stopped' INT TERM
  trap '' HUP
  snapshot_defaults
  B_TZ=$(bench_tz); HC_ZPCB=
  for z in "$R"/sys/class/thermal/thermal_zone*; do
    [ "$(rd "$z/type")" = mtktsAP ] && HC_ZPCB=$z
  done
  hc_nap_setup
  hg_now; HC_START=$NOWCS
  hg_trip || { bench_say "The kernel has no heat limit set: nothing to check."; hc_end stopped; }
  hg_set
  op=$(bench_get orig_plan); ot=$(bench_get orig_timeout); HC_APPUID=$(bench_get appuid)
  tmo 10 settings put system screen_off_timeout 1800000 >/dev/null 2>&1
  case "$ot" in
    null) scr="screen timeout: 30 min for the test (none was set), taken away again at the end" ;;
    ''|*[!0-9]*) scr="screen timeout: 30 min for the test" ;;
    *) scr="screen timeout: 30 min for the test (yours is $((ot / 1000)) s), put back at the end" ;;
  esac
  bench_screen_on
  B_TDEV=$(bench_touch_dev)
  apply_plan default >/dev/null 2>&1
  N=0; HC_DONE=; HC_SUMS=; HC_STEP="the start"; hc_gui
  {
    echo "heat_guard_check (companion $(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null))  $(date)"
    echo "ROM: $(getprop ro.build.display.id 2>/dev/null) | kernel: $(cut -d' ' -f3 "$R/proc/version" 2>/dev/null) | battery: $(rd "$BATT/status") $(rd "$BATT/capacity")% | CPU $(cpu_temp) C, PCB $(hc_pcb) C, battery $(hc_bat) C"
    echo "companion: $(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null) your plan: ${op:-default} (the test runs with Default's settings)"
    echo "kernel's heat limit starts at $(hc_milli "$TRIP") C (read from the kernel); the heat guard acts at $(hc_milli "$T_HI") C"
    echo "shell: ${KSH_VERSION:-unknown version}; waits are done by $HC_NAPHOW"
    echo "$scr"
    hc_bright; echo "screen now: $(hc_wake), brightness ${BR:-?} of $(rd "${HC_BLF%/*}/max_brightness")"
    if [ -n "$B_TDEV" ]; then echo "touch watch: on ($B_TDEV)"; else echo "touch watch: no touchscreen found, touches could not be noticed"; fi
    hc_where
    echo "battery saver: $(case "$(tmo 10 settings get global low_power 2>/dev/null)" in 1) echo on ;; 0) echo off ;; *) echo "not known" ;; esac)"
    echo "screen refresh setting (Samsung's refresh_rate_mode; 0 = 60 Hz): $(tmo 10 settings get secure refresh_rate_mode 2>/dev/null)"
    echo "kernel heat control mode: $(rd "$R/proc/driver/thermal/clctm")"
    echo "thermal programs running: $(tmo 10 ps -A -o NAME 2>/dev/null | grep -i therm | tr '\n' ' ')"
    echo "thermal services (getprop):"; tmo 10 getprop 2>/dev/null | grep -i therm | head -n 12
    echo "Samsung's own limits: max $(rd "$HC_PWR/cpufreq_max_limit") min $(rd "$HC_PWR/cpufreq_min_limit")"
    if [ "$(rd "$BATT/status")" = Charging ]; then
      echo "WARNING: charging; the current numbers mean little and the phone runs warmer. Unplug and run again."
      bench_say "WARNING: charging; the current numbers mean little. Unplug and check again."
    fi
    bl=$(rd "$BATT/capacity"); LVL_START=$bl
    case "$bl" in ''|*[!0-9]*) ;; *)
      if [ "$bl" -le 15 ]; then
        echo "WARNING: battery at $bl%. Under 16% the kernel may hold the CPU back (see \"at half time\" in each run); charge first for a clear result."
        bench_say "WARNING: battery at $bl%: charge first for a clear result."
      fi ;;
    esac
    hc_idle
    hc_run1 "no guard" n none
    hc_run1 "heat guard" g guard
    hc_run1 "heat guard" g guard
    hc_run1 "no guard" n none
    HC_STEP="the end"
    echo; echo "===== Summary (work in % of the first run) ====="
    echo "$SUM" | sed '/^$/d'
    echo
    echo "Averages (work in % of no guard):"
    AVGBASE=; avg_n_r=; avg_g_r=
    hc_avg n "no guard" NONE
    hc_avg g "heat guard (3.5 C under)" GUARD
    [ "$LEFTOUT" -gt 0 ] && echo "$LEFTOUT run(s) left out of the averages (marked NOT COUNTED above)"
    if [ -n "$avg_n_r" ] && [ -n "$avg_g_r" ] && [ "$avg_n_r" -gt 0 ]; then
      vw=$(( $(hc_pct "$avg_g_r" "$avg_n_r") - 100 )); [ "$vw" -ge 0 ] && vw="+$vw"
      verdict="With the heat guard: $vw% work"
      if [ "$avg_n_m" -gt 0 ] && [ "$avg_g_m" -gt 0 ]; then
        vc=$(( $(hc_pct "$avg_g_m" "$avg_n_m") - 100 )); [ "$vc" -ge 0 ] && vc="+$vc"
        verdict="$verdict, $vc% current"
      fi
      case "$avg_n_l$avg_g_l" in *x*) ;; *) verdict="$verdict; the kernel's limit was on $(hc_deci "$avg_g_l")% of the time instead of $(hc_deci "$avg_n_l")%" ;; esac
    else
      verdict="Too few runs counted for a comparison"
    fi
    echo "$verdict."
    HC_SUMS="${HC_SUMS}HC_VERDICT=$verdict."
    # What the runs were made under, and what of it leaves the result unclear
    # (each reason on a line of its own; all of them together for the WebUI).
    cond="battery $LVL_START% at the start, $(rd "$BATT/capacity")% now"
    [ -n "$TS_MIN" ] && cond="$cond; the counted runs started at $TS_MIN to $TS_MAX C (the check waits for $HC_COOL_C C, at most $HC_COOL_MAX s)"
    oavg=
    if [ "$WS_N" -gt 0 ]; then
      wavg=$((WS_SUM / WS_N)); oavg=$(( (BS_SUM - WS_SUM) / WS_N ))
      cond="$cond; the workers got $wavg% of the CPU time, other programs $oavg%"
    fi
    case "$IDLE_BUSY" in ''|*[!0-9]*) IDLE_BUSY= ;; *) cond="$cond; before the runs the phone used $IDLE_BUSY% of the CPU time and drew ${IDLE_MA:-?} mA" ;; esac
    echo "Conditions: $cond."
    notes=
    hc_note() { echo "NOTE: $1"; notes="${notes:+$notes }$1"; }
    [ -n "$oavg" ] && [ "$oavg" -ge 15 ] && hc_note "Other programs used $oavg% of the CPU time during the runs, so the work numbers say little: close other apps and check again."
    [ -n "$IDLE_BUSY" ] && [ "$IDLE_BUSY" -ge 25 ] && hc_note "The phone was busy before the runs started ($IDLE_BUSY% of the CPU time in use): let it rest first."
    case "$LVL_START" in ''|*[!0-9]*) ;; *)
      [ "$LVL_START" -le 15 ] && hc_note "The battery was at $LVL_START%. Under 16% the kernel may hold the CPU back: charge first." ;;
    esac
    [ -n "$TS_MIN" ] && [ "$TS_MIN" -ge 65 ] && hc_note "The phone was hot the whole time (every counted run started at $TS_MIN C or more): this is the result for a hot phone."
    [ -n "$notes" ] && HC_SUMS="${HC_SUMS}
HC_NOTE=$notes"
    echo
    echo "kernel log lines of the heat limit (count, then the last 3):"
    tmo 15 dmesg 2>/dev/null | grep -i -c -E "cetj|TARGET_TJ|ttj"
    tmo 15 dmesg 2>/dev/null | grep -i -E "cetj|TARGET_TJ|ttj" | tail -n 3
    echo "done $(date)"
  } >> "$HC/report.txt" 2>&1 </dev/null
  N=$HC_TOTAL; hc_gui
  bench_say "$verdict."
  cat "$HC/report.txt" > "$HC/result.txt" 2>/dev/null
  if sf=$(hc_save 2>/dev/null); then bench_put file "$sf"; bench_say "Saved: $sf"
  else bench_say "Could not save the result to Download (Save as file tries again)."; fi
  hc_end done
}

hc_cmd() {
  mkdir -p "$HC"
  case "$1" in
    start)
      kernel_ok || { echo "refused: $kernel_reason" >&2; return 2; }
      bench_busy && { echo "a heat guard check is running already" >&2; return 1; }
      ( BENCH=$DATA/bench; B_CMD=bench; bench_busy ) && { echo "a plan test is running: wait for it or stop it first" >&2; return 1; }
      [ -w "$PPM/hard_userlimit_max_cpu_freq" ] || { echo "no CPU limit setting on this kernel" >&2; return 1; }
      [ -n "$(bench_tz)" ] || { echo "no CPU temperature found" >&2; return 1; }
      hg_trip || { echo "the kernel has no heat limit set, so there is nothing to check" >&2; return 1; }
      bench_recover
      # as in the plan test: your screen timeout has to be known first
      [ -f "$HC/orig_timeout" ] && { echo "the screen timeout of the last check could not be put back yet: try again in a moment" >&2; return 1; }
      ot=$(bench_timeout_now) || { echo "Android's settings did not answer (screen timeout): try again in a moment" >&2; return 1; }
      bench_put orig_plan "$(cfg_get plan default)"
      bench_put orig_timeout "$ot"
      bench_put appuid "$(hc_appuid)"
      bench_put state running; bench_put pct 0; bench_put started "$(date +%s)"
      : > "$HC/progress"
      hc_rm result.txt report.txt pid gui live file load_stop who.a who.b
      bench_say "Starting."
      log "heat guard check: started"
      # Detached (own session), so it outlives the WebUI's shell.
      if command -v setsid >/dev/null 2>&1; then
        setsid sh "$MODDIR/companion.sh" heatcheck run </dev/null >/dev/null 2>&1 &
      else
        nohup sh "$MODDIR/companion.sh" heatcheck run </dev/null >/dev/null 2>&1 &
      fi
      echo "ok" ;;
    run) hc_run ;;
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
      # when the last check ended.
      if [ "$s" = running ] && ! bench_busy; then bench_recover; s=$(bench_get state)
      elif [ -f "$HC/orig_timeout" ] && [ ! -f "$HC/orig_plan" ]; then bench_recover; s=$(bench_get state); fi
      echo "HC_STATE=$s"
      echo "HC_TOBACK=$([ -f "$HC/orig_timeout" ] && [ ! -f "$HC/orig_plan" ] && echo 1 || echo 0)"
      echo "HC_PCT=$(bench_get pct)"
      echo "HC_STEP=$(tail -n 1 "$HC/progress" 2>/dev/null | cut -d' ' -f2-)"
      cat "$HC/gui" 2>/dev/null
      [ "$s" = running ] && echo "HC_LIVE=$(bench_get live)"
      # for the page's hints before a start: battery percent|charging state|chip C
      [ "$s" = running ] || echo "HC_NOW=$(rd "$BATT/capacity")|$(rd "$BATT/status")|$(cpu_temp)"
      echo "HC_RESULT=$([ -s "$HC/result.txt" ] && echo 1 || echo 0)"
      echo "HC_PARTIAL=$([ ! -s "$HC/result.txt" ] && [ -s "$HC/report.txt" ] && echo 1 || echo 0)"
      echo "HC_WHEN=$([ -s "$HC/report.txt" ] && date -r "$HC/report.txt" '+%Y-%m-%d %H:%M' 2>/dev/null)"
      echo "HC_FILE=$(bench_get file)"
      # "status log": the last lines of the progress log too, in one call
      [ "$2" = log ] && { echo "HC_LOG_BEGIN"; tail -n 60 "$HC/progress" 2>/dev/null; }
      return 0 ;;
    log) cat "$HC/progress" 2>/dev/null ;;
    result) cat "$HC/report.txt" 2>/dev/null ;;
    save) sf=$(hc_save) || return 1; bench_put file "$sf"; echo "$sf" ;;
    issue) hc_issue ;;
    *) echo "usage: companion.sh heatcheck start|stop|status|log|result|save|issue" >&2; return 1 ;;
  esac
}
