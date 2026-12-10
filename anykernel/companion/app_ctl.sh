#!/system/bin/sh
# A325X-Aigis-Najip-Companion: the companion app's requests.
# Read by companion.sh for "companion.sh ctl ..." only (its functions and
# paths are used here: cfg_get, apply_plan, reboot_cmd, $CTL, $DATA, ...).
#
# The companion app is an ordinary app without root. On a kernel built with
# the app control it asks the kernel through /proc/self/a325x_ctl for the
# ultra switch (quick settings tile) or a restart (its power menu). On a
# kernel with root the kernel does none of that itself: this loop attaches
# to that file ("agent 1"), sleeps in the kernel until the app asks for
# something ("wait <number>" returns then), carries the request out with the
# module's own code, and tells the kernel what is active ("state", done by
# ctl_tell in companion.sh). So the module and the kernel never both set the
# limits, and a plan set from the app runs with the heat guard like any
# other.
#
# The kernel only takes these words from the app, and only from the app
# that owns the data folder of its package: "ultra 0|1", "plan <name>",
# "reboot <target>". They are checked again here before anything is done.
# The kernel side: patches/kernel/0006-a325x-app-control.patch and
# docs/app-control.md in the kernel's build repo.
#
#   companion.sh ctl start|stop|restart   the loop
#   companion.sh ctl status               APPCTL=none|off|on
#   companion.sh ctl run                  internal: the loop itself
#   companion.sh ctl handle <request>     internal: carry out one request
#
# The loop keeps the control file open as file 8 for as long as it runs:
# when that is closed (stop, removal, a kill) the kernel knows the module is
# gone and answers the app by itself again. Nothing started from the loop
# may keep file 8 open, so every request is carried out with it closed.

CTL_DIR=$DATA/ctl

# Test hook, never set on the phone: a folder that plays the kernel. "wait"
# is then a read from the FIFO <folder>/wake, and the newest request is the
# file <folder>/req ("<number> <request>").
CTL_FAKE=${COMPANION_CTL_FAKE:-}

ctl_present() { [ -e "$CTL" ]; }
ctl_pid() { cat "$CTL_DIR/pid" 2>/dev/null; }
ctl_alive() {
  cp=$(ctl_pid)
  case "$cp" in ''|*[!0-9]*) return 1 ;; esac
  case "$(tr '\000' ' ' 2>/dev/null < "/proc/$cp/cmdline")" in *"companion.sh ctl run"*) return 0 ;; esac
  return 1
}

# The newest request as the kernel shows it: "<number> <request>".
ctl_req() {
  if [ -n "$CTL_FAKE" ]; then cat "$CTL_FAKE/req" 2>/dev/null; return 0; fi
  sed -n 's/^req=//p' "$CTL" 2>/dev/null | head -n 1
}
# Sleeps until the request number is not <number> any more.
ctl_wait() {
  if [ -n "$CTL_FAKE" ]; then read -r ctl_woke < "$CTL_FAKE/wake"; return $?; fi
  echo "wait $1" >&8
}

# A plan test or heat guard check is running: it has its own plan.
ctl_test_running() {
  bench_busy && return 0
  ( BENCH=$DATA/heatcheck; B_CMD=heatcheck; bench_busy )
}

# ctl_handle "<request>": one request of the app.
ctl_handle() {
  # Split into words only: no file name matching on a "*" in the request.
  set -f; set -- $1; set +f
  hc=$1; ha=$2
  case "$hc" in
    ultra)
      case "$ha" in 0|1) ;; *) return 0 ;; esac
      kernel_ok || return 0
      if ctl_test_running; then log "app: ultra $ha ignored, a test is running"; return 0; fi
      cur=$(cfg_get plan default)
      if [ "$ha" = 1 ]; then
        [ "$cur" = ultra ] && return 0
        # The plan to go back to when ultra is switched off again.
        cfg_set ctl_prev "$cur"
        snapshot_defaults
        apply_plan ultra && log "app: ultra on (was $cur)"
      else
        [ "$cur" = ultra ] || return 0
        prev=$(cfg_get ctl_prev default)
        case "$prev" in default|battery|balanced|performance|custom) ;; *) prev=default ;; esac
        snapshot_defaults
        apply_plan "$prev" && log "app: ultra off, back to $prev"
      fi ;;
    plan)
      case "$ha" in default|battery|balanced|performance|ultra) ;; *) return 0 ;; esac
      kernel_ok || return 0
      if ctl_test_running; then log "app: plan $ha ignored, a test is running"; return 0; fi
      snapshot_defaults
      apply_plan "$ha" && log "app: plan $ha" ;;
    reboot)
      # reboot_cmd checks the word against this phone's own list.
      case "$ha" in list|'') return 0 ;; esac
      log "app: restart $ha"
      reboot_cmd "$ha" >/dev/null 2>&1 ;;
  esac
  return 0
}

ctl_run() {
  ctl_present || return 0
  mkdir -p "$CTL_DIR" 2>/dev/null
  # Limits the kernel set itself for the app (before this loop attached) go
  # away when it attaches: then the module's own plan has to be set again.
  ctl_had=$(sed -n 's/^plan=//p' "$CTL" 2>/dev/null | head -n 1)
  ctl_att=$(sed -n 's/^agent=//p' "$CTL" 2>/dev/null | head -n 1)
  exec 8<>"$CTL" || { log "app control: the control file could not be opened"; return 1; }
  if ! echo "agent 1" >&8 2>/dev/null; then
    log "app control: the kernel did not take the module (another one attached?)"
    return 1
  fi
  trap 'exit 0' TERM INT HUP
  echo $$ > "$CTL_DIR/pid"
  log "app control: attached"
  if [ "$ctl_att" = 0 ] && [ -n "$ctl_had" ] && [ "$ctl_had" != default ]; then
    ctl_plan=$(cfg_get plan default)
    if [ "$ctl_plan" != default ] && kernel_ok && ! ctl_test_running; then
      snapshot_defaults
      apply_plan "$ctl_plan" 8<&-
    fi
  fi
  ctl_tell 8<&-
  # Names with ctl_ in front: the functions called from here use many short
  # names of their own.
  ctl_seq=$(ctl_req); ctl_seq=${ctl_seq%% *}
  case "$ctl_seq" in ''|*[!0-9]*) ctl_seq=0 ;; esac
  while :; do
    if ! ctl_wait "$ctl_seq"; then sleep 5; continue; fi
    ctl_line=$(ctl_req)
    ctl_n=${ctl_line%% *}
    case "$ctl_n" in ''|*[!0-9]*) sleep 1; continue ;; esac
    [ "$ctl_n" = "$ctl_seq" ] && continue
    ctl_seq=$ctl_n
    case "$ctl_line" in *" "*) ctl_handle "${ctl_line#* }" 8<&- ;; esac
    ctl_tell 8<&-
  done
}

ctl_stop() {
  cp=$(ctl_pid)
  if ctl_alive; then
    kill "$cp" 2>/dev/null
    i=0
    while [ -d "/proc/$cp" ] && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i + 1)); done
    [ -d "/proc/$cp" ] && kill -9 "$cp" 2>/dev/null
    log "app control: detached"
  fi
  rm -f "$CTL_DIR/pid"
  return 0
}

ctl_start() {
  ctl_present || return 0
  ctl_alive && return 0
  mkdir -p "$CTL_DIR" 2>/dev/null
  rm -f "$CTL_DIR/pid"
  # Detached (own session), so it outlives the shell that started it.
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/companion.sh" ctl run </dev/null >/dev/null 2>&1 &
  else
    nohup sh "$MODDIR/companion.sh" ctl run </dev/null >/dev/null 2>&1 &
  fi
  # Wait until it is attached (it writes its pid then): the caller sets the
  # plan after this.
  i=0
  while [ ! -s "$CTL_DIR/pid" ] && [ "$i" -lt 60 ]; do sleep 0.05; i=$((i + 1)); done
  return 0
}

ctl_cmd() {
  case "$1" in
    run) ctl_run ;;
    start) ctl_start ;;
    stop) ctl_stop ;;
    restart) ctl_stop; ctl_start ;;
    handle) shift; ctl_handle "$*" ;;
    status)
      if ! ctl_present; then echo "APPCTL=none"
      elif ctl_alive; then echo "APPCTL=on"
      else echo "APPCTL=off"; fi ;;
    *) echo "usage: companion.sh ctl start|stop|restart|status" >&2; return 1 ;;
  esac
}
