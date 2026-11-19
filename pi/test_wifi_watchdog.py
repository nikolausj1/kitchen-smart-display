#!/usr/bin/env python3
# Tests for wifi-watchdog.sh (stdlib only, runs on the Mac):
#
#   python3 -m unittest discover -s pi -v
#
# Not deployed: deploy.sh copies named files to the Pi, and this is not one.
# The script is run for real under bash with a fake `nmcli` (and a silent
# `logger`) first on PATH. The fake keeps the Wi-Fi's pretend state in a temp
# folder and records every call that would change something, so each test
# reads as "the Pi is in this state, the timer fires N times, this happened".

import os
import shutil
import stat
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, 'wifi-watchdog.sh')

FAKE_NMCLI = r'''#!/bin/bash
# Pretend nmcli. $FAKE holds: state (wlan0's state; missing = no answer),
# profiles (lines of NAME:TYPE), up_ok (exists = `connection up` works),
# radio_fixes (exists = a radio off/on makes `connection up` work), pin (the
# BSSID the profile is pinned to; missing = not pinned), unpinned_ok (exists =
# `connection up` works once there is no pin), calls (log).
args="$*"
case "$args" in
  "-t -f DEVICE,STATE device status")
    [ -f "$FAKE/state" ] || exit 8
    echo "lo:connected (externally)"
    echo "wlan0:$(cat "$FAKE/state")"
    echo "p2p-dev-wlan0:disconnected"
    echo "eth0:unavailable" ;;
  "-t -f NAME,TYPE connection show")
    cat "$FAKE/profiles" 2>/dev/null ;;
  "radio wifi off")
    echo "radio off" >>"$FAKE/calls" ;;
  "radio wifi on")
    echo "radio on" >>"$FAKE/calls"
    [ -f "$FAKE/radio_fixes" ] && touch "$FAKE/up_ok"
    exit 0 ;;
  "--wait "*" connection up id "*)
    echo "up ${args#*connection up id }" >>"$FAKE/calls"
    if [ -f "$FAKE/up_ok" ] || { [ -f "$FAKE/unpinned_ok" ] && [ ! -f "$FAKE/pin" ]; }; then
      echo connected >"$FAKE/state"
      echo "Connection successfully activated"
      exit 0
    fi
    echo "Error: Connection activation failed: Secrets were required, but not provided." >&2
    exit 4 ;;
  "-g 802-11-wireless.bssid connection show id "*)
    # Escaped the way the real one prints it.
    [ -f "$FAKE/pin" ] && sed 's/:/\\:/g' "$FAKE/pin"
    exit 0 ;;
  "connection modify id "*" 802-11-wireless.bssid ")
    name=${args#connection modify id }
    echo "unpin ${name% 802-11-wireless.bssid }" >>"$FAKE/calls"
    [ -f "$FAKE/modify_fails" ] && exit 1
    rm -f "$FAKE/pin" ;;
  *)
    echo "unexpected nmcli call: $args" >>"$FAKE/calls"
    exit 2 ;;
esac
'''


class WatchdogTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix='wifi-watchdog-test-')
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.fake = os.path.join(self.tmp, 'fake')
        self.bin = os.path.join(self.tmp, 'bin')
        self.state_dir = os.path.join(self.tmp, 'run')
        self.log_file = os.path.join(self.tmp, 'watchdog.log')
        self.selfheal = os.path.join(self.bin, 'selfheal')
        os.makedirs(self.fake)
        os.makedirs(self.bin)
        self._exe('nmcli', FAKE_NMCLI)
        self._exe('logger', '#!/bin/bash\nexit 0\n')
        self._exe('selfheal', '#!/bin/bash\necho selfheal >>"$FAKE/calls"\n')
        self.env = {}
        self.set_state('connected')
        self.write('profiles', 'journey24:802-11-wireless\nlo:loopback\n')

    def _exe(self, name, body):
        path = os.path.join(self.bin, name)
        with open(path, 'w') as f:
            f.write(body)
        os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)

    def write(self, name, text=''):
        with open(os.path.join(self.fake, name), 'w') as f:
            f.write(text)

    def set_state(self, state):
        self.write('state', state + '\n')

    def calls(self):
        try:
            with open(os.path.join(self.fake, 'calls')) as f:
                return f.read().split('\n')[:-1]
        except FileNotFoundError:
            return []

    def log(self):
        try:
            with open(self.log_file) as f:
                # Drop the "YYYY-MM-DD HH:MM:SS " stamp.
                return [line[20:] for line in f.read().split('\n')[:-1]]
        except FileNotFoundError:
            return []

    def counters(self):
        try:
            return sorted(os.listdir(self.state_dir))
        except FileNotFoundError:
            return []

    def run_once(self, *args):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ['PATH'],
                   FAKE=self.fake, STATE_DIR=self.state_dir, LOG_FILE=self.log_file,
                   SELFHEAL=self.selfheal, RADIO_OFF_S='0', RADIO_ON_S='0', **self.env)
        return subprocess.run(['bash', SCRIPT, *args], env=env, capture_output=True,
                              text=True, timeout=30)

    def run_times(self, n):
        return [self.run_once().returncode for _ in range(n)]

    # --- the healthy minute ---

    def test_connected_does_nothing_and_says_nothing(self):
        r = self.run_once()
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, '', ''))
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.log(), [])
        self.assertEqual(self.counters(), [])

    # --- the 2026-11-13 failure: disconnected and NetworkManager not retrying ---

    def test_first_sight_of_a_drop_only_counts(self):
        self.set_state('disconnected')
        self.assertEqual(self.run_once().returncode, 0)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.log(), [])
        self.assertEqual(self.counters(), ['down', 'since'])

    def test_second_check_brings_the_profile_up(self):
        self.set_state('disconnected')
        self.write('up_ok')
        self.assertEqual(self.run_times(2), [0, 0])
        self.assertEqual(self.calls(), ['up journey24 ifname wlan0'])
        self.assertEqual(len(self.log()), 1)
        self.assertIn("HEALED: 'journey24' back up on wlan0, attempt 1", self.log()[0])
        self.assertIn("(found it 'disconnected')", self.log()[0])
        self.assertEqual(self.counters(), [])
        # And the next minute is quiet again.
        self.assertEqual(self.run_once().returncode, 0)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(len(self.log()), 1)

    def test_stuck_waiting_for_a_password_is_treated_as_down(self):
        # What the 07:24 boot sat in for two minutes before giving up.
        self.set_state('connecting (need authentication)')
        self.write('up_ok')
        self.run_times(2)
        self.assertEqual(self.calls(), ['up journey24 ifname wlan0'])

    def test_a_roam_that_recovers_inside_the_grace_is_left_alone(self):
        self.set_state('disconnected')
        self.run_once()
        self.set_state('connected')
        self.assertEqual(self.run_once().returncode, 0)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.log(), [])
        self.assertEqual(self.counters(), [])
        # The count starts over: one more bad check is again only a first sight.
        self.set_state('disconnected')
        self.run_once()
        self.assertEqual(self.calls(), [])

    # --- the eero stays down for a while ---

    def test_keeps_trying_every_run_and_cycles_the_radio_on_the_fifth(self):
        self.set_state('disconnected')
        self.assertEqual(self.run_times(6), [0, 1, 1, 1, 1, 1])
        up = 'up journey24 ifname wlan0'
        self.assertEqual(self.calls(), [up, up, up, up, 'radio off', 'radio on', up])
        log = self.log()
        # Attempts 1 to 3 are logged, 4 is not, 5 logs the radio cycle only.
        self.assertEqual(len(log), 4)
        self.assertIn("attempt 1 to bring up 'journey24' failed", log[0])
        self.assertIn('Secrets were required, but not provided', log[0])
        self.assertIn('attempt 3', log[2])
        self.assertIn('switching the radio off and on', log[3])

    def test_long_outage_logs_every_tenth_attempt(self):
        self.set_state('disconnected')
        self.run_times(12)   # 11 attempts
        attempts = [l for l in self.log() if l.startswith('attempt ')]
        self.assertEqual([l.split()[1] for l in attempts], ['1', '2', '3', '10'])

    def test_radio_cycle_can_be_what_fixes_it(self):
        self.set_state('disconnected')
        self.write('radio_fixes')
        self.assertEqual(self.run_times(6), [0, 1, 1, 1, 1, 0])
        self.assertIn('attempt 5', self.log()[-1])
        self.assertIn('HEALED', self.log()[-1])
        self.assertEqual(self.counters(), [])

    def test_coming_back_by_itself_after_failed_attempts_is_logged(self):
        self.set_state('disconnected')
        self.run_times(3)
        self.set_state('connected')
        self.assertEqual(self.run_once().returncode, 0)
        self.assertIn('connected again by itself', self.log()[-1])
        self.assertIn('2 attempt(s) by the watchdog had failed', self.log()[-1])
        self.assertEqual(self.counters(), [])

    # --- other ways to be off the network ---

    def test_radio_switched_off_is_switched_on_first(self):
        self.set_state('unavailable')
        self.write('radio_fixes')
        self.assertEqual(self.run_times(2), [0, 0])
        self.assertEqual(self.calls(), ['radio on', 'up journey24 ifname wlan0'])

    def test_no_profile_hands_over_to_selfheal(self):
        self.set_state('disconnected')
        self.write('profiles', 'lo:loopback\n')
        self.assertEqual(self.run_times(2), [0, 1])
        self.assertEqual(self.calls(), ['selfheal'])
        self.assertIn('there is no wifi profile', self.log()[0])

    def test_networkmanager_not_answering_changes_nothing(self):
        os.remove(os.path.join(self.fake, 'state'))
        self.assertEqual(self.run_times(2), [0, 1])
        self.assertEqual(self.calls(), [])
        self.assertIn('NetworkManager reports no state for wlan0', self.log()[0])

    def test_profile_name_with_a_colon_and_a_space(self):
        self.set_state('disconnected')
        self.write('profiles', 'lo:loopback\nKitchen\\: 5 GHz:802-11-wireless\n')
        self.write('up_ok')
        self.run_times(2)
        self.assertEqual(self.calls(), ['up Kitchen: 5 GHz ifname wlan0'])

    # --- the profile is pinned to one radio (2026-11-14) ---

    PIN = '98:ED:7E:13:6E:28'
    UP = 'up journey24 ifname wlan0'

    def test_pinned_radio_gone_for_good_loses_the_pin_and_the_pi_gets_back(self):
        self.env['PIN_GIVEUP'] = '3'
        self.set_state('disconnected')
        self.write('pin', self.PIN + '\n')
        self.write('unpinned_ok')    # some other radio would take it
        # First sight, two refused attempts, then the third takes the pin off and gets through.
        self.assertEqual(self.run_times(4), [0, 1, 1, 0])
        self.assertEqual(self.calls(), [self.UP, self.UP, 'unpin journey24', self.UP])
        removed = [l for l in self.log() if l.startswith('PIN REMOVED')]
        self.assertEqual(len(removed), 1)
        self.assertIn("was pinned to %s, which refused 2 attempt(s)" % self.PIN, removed[0])
        self.assertIn("802-11-wireless.bssid %s" % self.PIN, removed[0])
        self.assertIn('HEALED', self.log()[-1])

    def test_pin_is_left_alone_while_the_outage_is_short(self):
        self.env['PIN_GIVEUP'] = '4'
        self.set_state('disconnected')
        self.write('pin', self.PIN + '\n')
        self.run_times(3)            # two attempts; the next is still one short of giving up
        self.write('up_ok')          # the eero is back
        self.assertEqual(self.run_once().returncode, 0)
        self.assertEqual(self.calls(), [self.UP] * 3)
        self.assertTrue(os.path.exists(os.path.join(self.fake, 'pin')))

    def test_pin_removal_is_logged_even_deep_into_a_quiet_outage(self):
        # Attempt 5 is one the log would otherwise skip.
        self.env['PIN_GIVEUP'] = '5'
        self.env['RADIO_EVERY'] = '0'
        self.set_state('disconnected')
        self.write('pin', self.PIN + '\n')
        self.run_times(6)
        self.assertEqual(len([l for l in self.log() if l.startswith('PIN REMOVED')]), 1)
        # And only once: the attempts after it find no pin.
        self.run_times(3)
        self.assertEqual(self.calls().count('unpin journey24'), 1)

    def test_unpinned_profile_is_never_modified(self):
        self.env['PIN_GIVEUP'] = '2'
        self.set_state('disconnected')
        self.run_times(5)
        self.assertEqual(self.calls(), [self.UP] * 4)

    def test_pin_giveup_zero_keeps_the_pin_forever(self):
        self.env['PIN_GIVEUP'] = '0'
        self.set_state('disconnected')
        self.write('pin', self.PIN + '\n')
        self.run_times(4)
        self.assertEqual(self.calls(), [self.UP] * 3)

    def test_pin_that_cannot_be_removed_says_so_and_keeps_trying(self):
        self.env['PIN_GIVEUP'] = '2'
        self.set_state('disconnected')
        self.write('pin', self.PIN + '\n')
        self.write('modify_fails')
        self.assertEqual(self.run_times(3), [0, 1, 1])
        self.assertEqual(self.calls(), [self.UP, 'unpin journey24', self.UP])
        self.assertIn('could not remove the pin to %s' % self.PIN, '\n'.join(self.log()))

    def test_check_reports_the_pin_and_leaves_it(self):
        self.env['PIN_GIVEUP'] = '2'
        self.set_state('disconnected')
        self.write('pin', self.PIN + '\n')
        self.run_times(2)            # first sight, attempt 1
        r = self.run_once('--check')
        self.assertIn('attempt 2, pin to %s removed first' % self.PIN, r.stdout)
        self.assertEqual(self.calls(), [self.UP])
        self.assertTrue(os.path.exists(os.path.join(self.fake, 'pin')))

    # --- --check ---

    def test_check_reports_and_changes_nothing(self):
        r = self.run_once('--check')
        self.assertEqual(r.returncode, 0)
        self.assertIn('ok: wlan0 connected; nothing to do', r.stdout)

        self.set_state('disconnected')
        r = self.run_once('--check')
        self.assertIn('would wait one more check', r.stdout)
        self.assertEqual(self.counters(), [])

        self.run_once()            # a real run: first sight
        r = self.run_once('--check')
        self.assertIn("would bring up 'journey24' (attempt 1)", r.stdout)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.log(), [])
        self.assertEqual(self.counters(), ['down', 'since'])


if __name__ == '__main__':
    unittest.main()
