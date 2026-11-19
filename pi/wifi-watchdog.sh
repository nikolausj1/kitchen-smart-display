#!/bin/bash
# wifi-watchdog.sh - bring the kitchen Pi's Wi-Fi back when NetworkManager has
# stopped trying. Runs as root once a minute (wifi-watchdog.timer); also
# runnable by hand: `sudo wifi-watchdog.sh`.
#
# Why: on 2026-11-13 at 03:06 the eero restarted and refused the Pi for about
# 90 seconds. NetworkManager read the refusals as a wrong password, asked for a
# new one, found nobody to ask on a kiosk, failed the profile with reason
# 'no-secrets' and never tried again: a profile that fails that way is blocked
# from autoconnect until someone activates it by hand, whatever
# connection.autoconnect-retries says. The Pi sat off the network for four
# hours. A restart did not help either: the first handshake of that boot
# failed ("RSNXE mismatch", the eero's WPA2/WPA3 mixed mode) and
# NetworkManager gave up the same way two minutes in. Every roam between eero
# radios is another handshake that can end like this.
#
# What it does, each run:
#   1. Wi-Fi connected: nothing. If an outage was in progress, log how it ended.
#   2. Not connected: count the run. NetworkManager gets GRACE_RUNS checks
#      (about a minute) to recover by itself, which is what a normal roam or a
#      brief eero hiccup needs.
#   3. Still down after that: `nmcli connection up` the Wi-Fi profile. An
#      explicit activation is exactly what clears the autoconnect block. Tried
#      again on every run until it works; the eero may be down for a while.
#   4. Every RADIO_EVERY-th failed attempt, switch the radio off and on first,
#      for the case where the Wi-Fi chip itself is wedged.
#   5. No Wi-Fi profile at all: hand over to wifi-selfheal.sh, which rebuilds
#      it from the Imager's network-config.
#   6. The profile is pinned to one radio (802-11-wireless.bssid) and that
#      radio has refused PIN_GIVEUP attempts in a row: remove the pin, so any
#      radio will do. See "The pin" below.
# It never reboots the Pi: a reboot did not fix this failure, and a boot loop
# on an underpowered Pi is how the profile got truncated on 2026-10-20.
#
# The pin: since 2026-11-14 the profile is pinned by hand to the gateway eero's
# 5 GHz radio on channel 100 (`nmcli connection modify journey24
# 802-11-wireless.bssid 98:ED:7E:13:6E:28`). Unpinned, wpa_supplicant scanned
# every five minutes, saw the eeros' channel 36 radios as stronger, left a
# working connection to roam to them and was refused (4 of 408 tries got
# through that day): a drop every five minutes, some of them minutes long. A
# pinned profile does no background scan and never roams, which is right for
# a screen bolted to a wall. The cost is that it has no second choice, so if
# the pinned radio is gone for good (eero replaced, network rebuilt) step 6
# takes the pin off after about 25 minutes of trying rather than leave a
# kiosk nobody can type on stranded. It does not put the pin back; the log
# line says how.
#
# To keep Wi-Fi down on purpose: `sudo systemctl stop wifi-watchdog.timer`
# (start it again afterwards; a reboot also restarts it).
#
# Transitions are logged, not every run: one line to the journal (tag
# wifi-watchdog) and the same line appended to LOG_FILE. A healthy minute
# writes nothing.
#
#   wifi-watchdog.sh          check, and heal if needed
#   wifi-watchdog.sh --check  report what it sees and would do, change nothing

set -u

IFACE=${IFACE:-wlan0}
STATE_DIR=${STATE_DIR:-/run/wifi-watchdog}
LOG_FILE=${LOG_FILE:-/home/pi/wifi-watchdog.log}
SELFHEAL=${SELFHEAL:-/home/pi/wifi-selfheal.sh}
GRACE_RUNS=${GRACE_RUNS:-2}     # consecutive not-connected runs before stepping in
RADIO_EVERY=${RADIO_EVERY:-5}   # cycle the radio before every Nth attempt
PIN_GIVEUP=${PIN_GIVEUP:-20}    # failed attempts before a radio pin is removed (0 = never)
UP_WAIT=${UP_WAIT:-90}          # seconds nmcli waits for NetworkManager's verdict
RADIO_OFF_S=${RADIO_OFF_S:-3}
RADIO_ON_S=${RADIO_ON_S:-6}
CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

log() {
  local line="$(date '+%F %T') $*"
  echo "$line"
  if [ "$CHECK" = 0 ]; then
    logger -t wifi-watchdog -p user.notice -- "$*" 2>/dev/null || true
    { echo "$line" >>"$LOG_FILE"; } 2>/dev/null || true
  fi
}

# The outage in progress, if any: three small files on tmpfs, gone at reboot
# (a fresh boot is a fresh outage as far as this script is concerned).
num() { local v; v=$(cat "$STATE_DIR/$1" 2>/dev/null); case "$v" in ''|*[!0-9]*) echo 0 ;; *) echo "$v" ;; esac; }
put() { [ "$CHECK" = 1 ] && return 0; mkdir -p "$STATE_DIR" && echo "$2" >"$STATE_DIR/$1"; }
clear_state() { [ "$CHECK" = 1 ] && return 0; rm -f "$STATE_DIR/down" "$STATE_DIR/tries" "$STATE_DIR/since"; }

# "connected", "disconnected", "connecting (need authentication)", "unavailable"...
# Empty when NetworkManager is not answering or the interface is gone.
state=$(nmcli -t -f DEVICE,STATE device status 2>/dev/null | awk -F: -v d="$IFACE" '$1 == d { print $2; exit }')

down=$(num down)
tries=$(num tries)
since=$(num since)
now=$(date +%s)

case "$state" in connected*)
  if [ "$down" -gt 0 ]; then
    # Only worth a line if the watchdog had already stepped in.
    if [ "$tries" -gt 0 ]; then
      log "ok: $IFACE connected again by itself after $((now - since))s ($tries attempt(s) by the watchdog had failed)"
    fi
    clear_state
  elif [ "$CHECK" = 1 ]; then
    log "ok: $IFACE connected; nothing to do"
  fi
  exit 0 ;;
esac

down=$((down + 1))
[ "$down" = 1 ] && since=$now
put down "$down"
put since "$since"

if [ "$down" -lt "$GRACE_RUNS" ]; then
  [ "$CHECK" = 1 ] && log "$IFACE is '${state:-not reported}' (check $down of $GRACE_RUNS); would wait one more check"
  exit 0
fi

attempt=$((tries + 1))
# The first few attempts and then every tenth: a long eero outage should not
# fill the log with one line a minute.
quiet=1
{ [ "$attempt" -le 3 ] || [ $((attempt % 10)) = 0 ]; } && quiet=0

# No state at all: NetworkManager is not answering, or the interface is gone
# (driver crashed). Neither is something `connection up` can fix; say so and
# leave it to systemd's own restart of NetworkManager, or to a person.
if [ -z "$state" ]; then
  put tries "$attempt"
  { [ "$quiet" = 0 ] || [ "$CHECK" = 1 ]; } && \
    log "NetworkManager reports no state for $IFACE (not answering, or the interface is gone); nothing the watchdog can do"
  exit 1
fi

# The type is the last field; a profile name may itself contain an escaped colon.
profile=$(nmcli -t -f NAME,TYPE connection show 2>/dev/null \
  | awk '/:802-11-wireless$/ { sub(/:802-11-wireless$/, ""); gsub(/\\:/, ":"); print; exit }')
cycle=0
[ "$RADIO_EVERY" -gt 0 ] && [ $((attempt % RADIO_EVERY)) = 0 ] && cycle=1

# The radio the profile is pinned to, once it has refused enough attempts to
# be worth giving up on; empty before that, and when there is no pin. nmcli
# prints the colons escaped ("98\:ED\:..."), and that is all a BSSID can need
# unescaping.
pin=
if [ -n "$profile" ] && [ "$PIN_GIVEUP" -gt 0 ] && [ "$attempt" -ge "$PIN_GIVEUP" ]; then
  pin=$(nmcli -g 802-11-wireless.bssid connection show id "$profile" 2>/dev/null | tr -d '\\')
fi

if [ "$CHECK" = 1 ]; then
  if [ -z "$profile" ]; then
    log "$IFACE is '$state' and there is no wifi profile; would run $SELFHEAL"
  else
    log "$IFACE is '$state' for $((now - since))s; would bring up '$profile' (attempt $attempt$([ "$cycle" = 1 ] && echo ', radio cycled first')$([ -n "$pin" ] && echo ", pin to $pin removed first"))"
  fi
  exit 0
fi

put tries "$attempt"

if [ -z "$profile" ]; then
  [ "$quiet" = 0 ] && log "$IFACE is '$state' and there is no wifi profile; running $SELFHEAL"
  [ -x "$SELFHEAL" ] && "$SELFHEAL" >/dev/null 2>&1
  exit 1
fi

# Always logged, however long the outage: from here on the Pi roams again.
if [ -n "$pin" ]; then
  if nmcli connection modify id "$profile" 802-11-wireless.bssid "" >/dev/null 2>&1; then
    log "PIN REMOVED: '$profile' was pinned to $pin, which refused $tries attempt(s); any radio will do now. To pin again: sudo nmcli connection modify '$profile' 802-11-wireless.bssid $pin"
  else
    log "could not remove the pin to $pin from '$profile'; still trying that radio only"
  fi
fi

# 'unavailable' usually means the radio is switched off (rfkill). Switching it
# on is harmless when it already is.
if [ "$state" = "unavailable" ] && [ "$cycle" = 0 ]; then
  nmcli radio wifi on >/dev/null 2>&1
  sleep "$RADIO_ON_S"
fi

if [ "$cycle" = 1 ]; then
  log "$IFACE still '$state' after $tries attempt(s); switching the radio off and on"
  nmcli radio wifi off >/dev/null 2>&1
  sleep "$RADIO_OFF_S"
  nmcli radio wifi on >/dev/null 2>&1
  sleep "$RADIO_ON_S"
fi

# Wait long enough to hear NetworkManager's own verdict: a good activation
# took 39 s on 2026-11-13 (four refused associations first), and a doomed one
# fails by itself after about 75 s. nmcli's error is one line about the
# activation ("Secrets were required, but not provided", "Connection
# activation failed: ..."); it never carries the password. Kept short for the log.
if err=$(nmcli --wait "$UP_WAIT" connection up id "$profile" ifname "$IFACE" 2>&1 >/dev/null); then
  log "HEALED: '$profile' back up on $IFACE, attempt $attempt, $(( $(date +%s) - since ))s after first seen down (found it '$state')"
  clear_state
  exit 0
fi
err=$(printf '%s' "$err" | tr '\n' ' ' | cut -c1-160)
[ "$quiet" = 0 ] && log "attempt $attempt to bring up '$profile' failed (found $IFACE '$state'): $err"
exit 1
