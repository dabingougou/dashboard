#!/bin/sh
# Silence all output: the Kindle would otherwise draw it on top of the dashboard.
exec >/dev/null 2>&1

BASE="http://192.168.0.2:8080"
IMG=/mnt/us/dashboard.png
TMP=/mnt/us/dashboard.png.new
PIDFILE=/mnt/us/dashboard.pid
# Fetch every PERIOD seconds, OFFSET seconds after each multiple of PERIOD on
# the clock (for example 10:05:40, 10:10:40), so each fetch comes just after
# the Pi's refresh at 10:05, 10:10 and the time in the footer is current.
PERIOD=300
OFFSET=40

# Only one loop at a time: the newest one wins. Each loop writes its process
# id here; an older loop that finds a different id exits at its next wake up.
echo $$ > "$PIDFILE"

FB=$(which fbink 2>/dev/null)
[ -z "$FB" ] && [ -x /mnt/us/libkh/bin/fbink ] && FB=/mnt/us/libkh/bin/fbink

draw() {
  if [ -n "$FB" ]; then
    "$FB" -q -f -g file="$IMG" >/dev/null 2>&1 || "$FB" -q -g file="$IMG" >/dev/null 2>&1
  else
    eips -g "$IMG" >/dev/null 2>&1
  fi
}

# Small note on the bottom text row of the screen, over the dashboard.
note() {
  [ -n "$FB" ] && "$FB" -q -y -1 -m "Battery draining fast: please restart Kindle" >/dev/null 2>&1
}

# One time hardware report for planning overnight sleep: which clocks can wake
# the Kindle. Read only; it shows up in the Pi's server log as a 404 for
# /probe?... and changes nothing on the Kindle.
probe() {
  info="k=$(uname -r) now=$(date +%s) power=$(cat /sys/power/state 2>/dev/null)"
  for r in /sys/class/rtc/rtc*; do
    [ -e "$r" ] || continue
    w=no; [ -w "$r/wakealarm" ] && w=yes
    info="$info ${r##*/}=$(cat "$r/name" 2>/dev/null),epoch:$(cat "$r/since_epoch" 2>/dev/null),alarm:$(cat "$r/wakealarm" 2>/dev/null),w:$w"
  done
  [ -e /sys/devices/platform/mxc_rtc.0/wakeup_enable ] && info="$info mxc_wakeup=yes"
  info="$info rtcwake=$(which rtcwake 2>/dev/null) wifi=$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null) pd=$(lipc-get-prop com.lab126.powerd status 2>/dev/null | head -n 1)"
  info=$(echo "$info" | tr -c 'A-Za-z0-9._:,=+/-' '_')
  wget -q -T 10 -O /dev/null "$BASE/probe?$info"
}
probe

# Hourly health report for battery questions. Read only; logged by the Pi as
# GET /diag?... (404). Fields: load average, front light, CPU busy and
# suspended time since the last report (cs/ct in clock ticks), the CPU time used
# per process since the last report (biggest first), the newest processes
# (something spawning many short programs shows up here), and the last lines of
# the system log, and the CPU clock speed settings (governor, current, limits,
# time spent at each speed), CPU idle states, battery current and Wi-Fi power
# saving.
prev_ps=""
prev_cpu=""
prev_pm=""
# Battery warning. After running completely flat, this Kindle sometimes starts
# in a state that drains about 4% per hour instead of 1%, and only a restart
# cures it. The sign seen so far: the system process monitor "pmond" uses about
# 800 CPU ticks per hour in the good state and about 150 in the bad one. Below
# 400 per hour, show a small note asking for a restart. Only a note; it changes
# nothing else. warn stays empty if pmond is not found.
warn=""
diag() {
  cpu=$(head -n 1 /proc/stat)
  set -- $cpu
  tot=$(( $2 + $3 + $4 + $5 + $6 + $7 + $8 ))
  idle=$(( $5 + $6 ))
  cs=""
  if [ -n "$prev_cpu" ]; then
    set -- $prev_cpu
    cs="busy:$(( (tot - idle) - ($1 - $2) )),all:$(( tot - $1 ))"
  fi
  prev_cpu="$tot $idle"
  # name and total cpu ticks (utime+stime) of every process
  now_ps=$(for d in /proc/[0-9]*; do
    s=$(cat "$d/stat" 2>/dev/null) || continue
    name=${s#*(}; name=${name%%)*}; set -- $name; name=${1:-x}
    rest=${s##*) }
    set -- $rest
    echo "${d#/proc/} $name $(( ${12} + ${13} ))"
  done)
  hogs=""
  if [ -n "$prev_ps" ]; then
    hogs=$( { echo "$prev_ps"; echo "--"; echo "$now_ps"; } | awk '$1=="--" {f=1; next} !f {o[$1]=$3; next} {d=$3-o[$1]; if (d>0) print d, $2}' | sort -rn | head -n 8 | tr ' \n' ':,')
  fi
  prev_ps="$now_ps"
  up=$(cut -d . -f 1 /proc/uptime)
  pm_t=$(echo "$now_ps" | awk '$2=="pmond" {print $3; exit}')
  if [ -n "$pm_t" ] && [ -n "$prev_pm" ]; then
    set -- $prev_pm
    el=$(( up - $2 ))
    if [ "$el" -ge 1800 ]; then
      if [ $(( (pm_t - $1) * 3600 / el )) -lt 400 ]; then warn=1; else warn=""; fi
    fi
  fi
  [ -n "$pm_t" ] && prev_pm="$pm_t $up"
  newest=$(echo "$now_ps" | sort -n | tail -n 12 | cut -d ' ' -f 2 | tr '\n' ',')
  logt=$(tail -n 4 /var/log/messages 2>/dev/null | cut -c 1-90 | tr '\n' '~')
  cf=/sys/devices/system/cpu/cpu0/cpufreq
  freq="gov:$(cat $cf/scaling_governor 2>/dev/null),cur:$(cat $cf/scaling_cur_freq 2>/dev/null),min:$(cat $cf/scaling_min_freq 2>/dev/null),max:$(cat $cf/scaling_max_freq 2>/dev/null),tis:$(cat $cf/stats/time_in_state 2>/dev/null | tr ' \n' '/,')"
  # idle states (name/entries/time), battery current, power supplies, wifi power save
  idle=$(for st in /sys/devices/system/cpu/cpu0/cpuidle/state*; do
    [ -d "$st" ] && echo "$(cat $st/name 2>/dev/null)/$(cat $st/usage 2>/dev/null)/$(cat $st/time 2>/dev/null)"
  done | tr '\n' ',')
  ps_info=$(for ps in /sys/class/power_supply/*; do
    [ -d "$ps" ] && echo "${ps##*/}/$(cat $ps/status 2>/dev/null)/$(cat $ps/online 2>/dev/null)/$(cat $ps/current_now 2>/dev/null)"
  done | tr '\n' ',')
  gg="c:$(gasgauge-info -c 2>/dev/null),v:$(gasgauge-info -v 2>/dev/null)"
  pm=$(iwconfig wlan0 2>/dev/null | grep -o 'Power Management[^ ]*')
  info="freq=$freq idle=$idle psu=$ps_info gg=$gg pm=$pm la=$(cut -d ' ' -f 1-3 /proc/loadavg) fl=$(lipc-get-prop com.lab126.powerd flIntensity 2>/dev/null) up=$(cut -d ' ' -f 1 /proc/uptime) cpu=$cs hogs=$hogs new=$newest warn=$warn log=$logt"
  info=$(echo "$info" | tr -c 'A-Za-z0-9._:,=+/~-' '_' | cut -c 1-1800)
  wget -q -T 10 -O /dev/null "$BASE/diag?$info"
}

# Deep sleep test (planning the overnight sleep). Runs once per launch, only
# when the Pi serves a file named "sleeptest". It sets a wake alarm 2 minutes
# ahead on the Kindle's own clock chip, reads it back, and refuses to sleep
# unless the alarm is confirmed set. Then it suspends (processor and Wi-Fi off),
# wakes on the alarm, waits for Wi-Fi and reports to the Pi as GET /sleep?...
# If the Kindle ever fails to wake, the power button wakes it.
slept_test=""
send() {
  wget -q -T 10 -O /dev/null "$BASE/sleep?$(echo "$*" | tr -c 'A-Za-z0-9._:,=+/~-' '_' | cut -c 1-1500)"
}
pick_rtc() {
  for r in /sys/class/rtc/rtc0 /sys/class/rtc/rtc1; do
    [ -w "$r/wakealarm" ] || continue
    case "$(cat "$r/name" 2>/dev/null)" in max77696*) ;; *) continue ;; esac
    e=$(cat "$r/since_epoch" 2>/dev/null)
    [ -n "$e" ] || continue
    d=$(( $(date +%s) - e )); [ "$d" -lt 0 ] && d=$(( -d ))
    [ "$d" -le 60 ] && { echo "$r"; return; }
  done
}
sleeptest() {
  slept_test=1
  r=$(pick_rtc)
  if [ -z "$r" ]; then send "step=refused why=no_usable_rtc"; return; fi
  target=$(( $(cat "$r/since_epoch") + 120 ))
  echo 0 > "$r/wakealarm"
  echo "$target" > "$r/wakealarm"
  got=$(cat "$r/wakealarm" 2>/dev/null)
  if [ "$got" != "$target" ]; then
    echo 0 > "$r/wakealarm"
    send "step=refused why=alarm_not_set rtc=${r##*/} want=$target got=$got"
    return
  fi
  send "step=armed rtc=${r##*/} target=$target now=$(date +%s) bat=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null)"
  sleep 2
  sync
  t0=$(date +%s)
  err=$( { echo mem > /sys/power/state; } 2>&1 ); rc=$?
  t1=$(date +%s)
  left=$(cat "$r/wakealarm" 2>/dev/null)
  echo 0 > "$r/wakealarm"
  w=0
  while [ "$w" -lt 90 ]; do
    [ "$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null)" = CONNECTED ] && break
    sleep 3; w=$((w + 3))
  done
  sleep 3
  send "step=woke rc=$rc err=$err slept=$((t1 - t0)) late=$((t1 - target)) left=$left wifi_wait=$w bat=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null) dmesg=$(dmesg 2>/dev/null | grep -iE 'suspend|resume|wake|rtc' | tail -n 6 | cut -c 1-80 | tr '\n' '~')"
}

lipc-set-prop com.lab126.powerd preventScreenSaver 1 2>/dev/null
cleanup() {
  # Only the loop that owns the pid file gives the screensaver back.
  if [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ]; then
    lipc-set-prop com.lab126.powerd preventScreenSaver 0 2>/dev/null
    rm -f "$PIDFILE"
  fi
}
trap cleanup EXIT

n=1
while true; do
  # A newer loop has started: leave it to that one.
  [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ] || exit 0

  # Stop switch: if the Pi serves a file named "stop", end the loop.
  if wget -q -T 10 -O /dev/null "$BASE/stop"; then
    exit 0
  fi

  [ -z "$slept_test" ] && wget -q -T 10 -O /dev/null "$BASE/sleeptest" && sleeptest
  [ $((n % 12)) -eq 1 ] && diag
  BAT=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null)
  changed=0
  # t= is the Kindle's clock, so the server log shows whether it is right.
  if wget -q -T 20 -O "$TMP" "$BASE/dashboard.png?n=$n&bat=$BAT&t=$(date +%s)" && [ -s "$TMP" ]; then
    if [ ! -f "$IMG" ] || ! cmp -s "$TMP" "$IMG"; then
      changed=1
    fi
    mv "$TMP" "$IMG"
  else
    rm -f "$TMP"
  fi

  # Redraw when the image changed, and also about once an hour to keep the screen clean.
  if [ -f "$IMG" ]; then
    if [ "$changed" = 1 ] || [ $((n % 12)) -eq 1 ]; then
      draw
      [ -n "$warn" ] && note
    fi
  fi

  n=$((n+1))
  # Sleep until the next fetch time on the clock (never less than 30 seconds).
  now=$(date +%s)
  wait=$(( PERIOD - (now - OFFSET) % PERIOD ))
  [ "$wait" -lt 30 ] && wait=$((wait + PERIOD))
  sleep "$wait"
done
