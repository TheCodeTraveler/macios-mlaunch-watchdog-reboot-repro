#!/usr/bin/env bash
# usage: run-iteration.sh <case: default|predisabled|reset> <iteration> <results-dir> <app-path>
# Every case boots a new simulator, reboots it once, launches and closes Settings, then runs xharness, so xharness installs on the second boot of every case.
# default:     the second boot is a plain reboot, so mlaunch disables the watchdogs and reboots after the install (the bug path).
# predisabled: the second boot is mlaunch's watchdog-disable reboot, so xharness installs on a simulator that already has them off (the control).
# reset:       the same simulator as default; xharness runs with --reset-simulator (a workaround test, reported only).
# A harness problem is written to harness-error.txt; the analyzer reports it and the shard fails.
# steps.log has one epoch-stamped line per step, so a hung step shows which one it was.
# A Settings launch or terminate that hangs is retried once on a fresh simulator; settings-hangs.txt counts the hangs.
set -u
ARM=$1
ITER=$2
case "$ARM" in
  default|predisabled|reset) ;;
  *) echo "unknown case '$ARM': expected default, predisabled or reset" >&2; exit 2 ;;
esac
OUT=$(cd "$3" && pwd)/$ARM-$ITER
APP=$(cd "$(dirname "$4")" && pwd)/$(basename "$4")
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
SETTINGS_BUNDLE_ID=com.apple.Preferences
mkdir -p "$OUT"

step() { echo "$(date +%s) $*" >> "$OUT/steps.log"; }

export XHARNESS_LOG_WITH_TIMESTAMPS=true XHARNESS_DISABLE_COLORED_OUTPUT=true

fail_iteration() {
  echo "$1" > "$OUT/harness-error.txt"
  echo "HARNESS ERROR: $1"
  exit 0
}

LAST_EXIT=0
# Returns 1 on timeout after killing the pid; otherwise the exit code lands in LAST_EXIT.
wait_with_deadline() {
  local pid=$1 seconds=$2 waited=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$seconds" ]; then
      pkill -P "$pid" 2>/dev/null
      kill "$pid" 2>/dev/null
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$pid" 2>/dev/null
  LAST_EXIT=$?
  return 0
}

simulator_state() {
  xcrun simctl list devices | grep "$udid" | grep -o '(Booted)\|(Shutdown)\|(Booting)\|(Shutting Down)' | head -1
}

simulator_launchd_pid() {
  pgrep -f "launchd_sim.*$udid" | head -1
}

runtime=$(xcrun simctl list -j runtimes | jq -r '[.runtimes[] | select(.platform == "iOS" and .isAvailable and (.identifier | test("^com\\.apple\\.CoreSimulator\\.SimRuntime\\.iOS-[0-9]+-[0-9]+$")))] | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')
device_type=$(xcrun simctl list -j runtimes | jq -r --arg id "$runtime" '[.runtimes[] | select(.identifier == $id)][0].supportedDeviceTypes | map(select(.productFamily == "iPhone")) | first | .identifier')

udid=
watcher_pid=
mlaunch_pid=

discard_simulator() {
  [ -n "${watcher_pid:-}" ] && kill "$watcher_pid" 2>/dev/null
  watcher_pid=
  [ -n "${mlaunch_pid:-}" ] && { pkill -P "$mlaunch_pid" 2>/dev/null; kill "$mlaunch_pid" 2>/dev/null; }
  mlaunch_pid=
  if [ -n "$udid" ]; then
    xcrun simctl shutdown "$udid" 2>/dev/null
    xcrun simctl delete "$udid" 2>/dev/null
  fi
  udid=
}
trap discard_simulator EXIT

boot_and_wait() {
  step "boot $udid"
  xcrun simctl boot "$udid" || fail_iteration "simctl boot failed"
  xcrun simctl bootstatus "$udid" -b >> "$OUT/bootstatus.log" 2>&1 &
  wait_with_deadline $! 300 || fail_iteration "boot did not finish in 300 s"
  [ "$LAST_EXIT" -eq 0 ] || fail_iteration "bootstatus exited with $LAST_EXIT"
  step "boot finished"
}

# Returns 1 when the launch or terminate hangs, so the caller can start over on a fresh simulator.
launch_and_close_settings() {
  step "launch Settings"
  xcrun simctl launch "$udid" "$SETTINGS_BUNDLE_ID" > /dev/null &
  wait_with_deadline $! 120 || return 1
  [ "$LAST_EXIT" -eq 0 ] || fail_iteration "launching Settings failed"
  step "terminate Settings"
  xcrun simctl terminate "$udid" "$SETTINGS_BUNDLE_ID" 2>/dev/null &
  wait_with_deadline $! 60 || return 1
  sleep 2
  step "Settings closed"
}

# Creates a simulator, boots it, reboots it once (default and reset) or pre-disables the watchdogs (predisabled), then closes Settings.
prepare_simulator() {
  udid=$(xcrun simctl create "WatchdogRepro-$ARM-$ITER" "$device_type" "$runtime")
  [ -n "$udid" ] || fail_iteration "simctl create failed"
  echo "$runtime $udid" > "$OUT/simulator.txt"
  step "created $udid"

  boot_and_wait

  # One sample per second: epoch seconds, simulator state, and the pid of its launchd_sim (a new pid means a new boot).
  # It starts before the second boot so that reboot is recorded too.
  (
    while true; do
      state=$(simulator_state)
      pid=$(simulator_launchd_pid)
      echo "$(date +%s) ${state:-(unknown)} ${pid:-none}" >> "$OUT/watch.log"
      sleep 1
    done
  ) &
  watcher_pid=$!
  sleep 2

  # The watcher can miss the whole reboot window; the analyzer compares its first pid with this one.
  baseline_pid=$(simulator_launchd_pid)
  [ -n "$baseline_pid" ] || fail_iteration "no launchd_sim before the second boot"
  echo "$baseline_pid" > "$OUT/baseline-pid.txt"

  if [ "$ARM" = default ] || [ "$ARM" = reset ]; then
    step "shutdown for the second boot"
    xcrun simctl shutdown "$udid" || fail_iteration "simctl shutdown failed"
    boot_and_wait
    launch_and_close_settings
  else
    mlaunch_version=$(jq -r '.tools["microsoft.dotnet.xharness.cli"].version' "$ROOT/.config/dotnet-tools.json")
    mlaunch="$HOME/.nuget/packages/microsoft.dotnet.xharness.cli/$mlaunch_version/runtimes/any/native/mlaunch/bin/mlaunch"
    [ -x "$mlaunch" ] || fail_iteration "pinned mlaunch missing: $mlaunch"
    step "pre-disable mlaunch start"
    # mlaunch launches with `simctl launch --console` and Settings never exits, so it runs in the background.
    "$mlaunch" -v --launchsimbundleid "$SETTINGS_BUNDLE_ID" --device ":v2:udid=$udid" --sdkroot "$(xcode-select -p)" > "$OUT/predisable-mlaunch.log" 2>&1 &
    mlaunch_pid=$!
    waited=0
    until grep -q "Launched" "$OUT/predisable-mlaunch.log" \
      || { new_pid=$(simulator_launchd_pid); [ -n "$new_pid" ] && [ "$new_pid" != "$baseline_pid" ] && [ "$(simulator_state)" = "(Booted)" ]; }; do
      [ "$waited" -ge 420 ] && fail_iteration "pre-disable reboot not seen within 420 s"
      sleep 1
      waited=$((waited + 1))
    done
    pkill -P "$mlaunch_pid" 2>/dev/null
    kill "$mlaunch_pid" 2>/dev/null
    mlaunch_pid=
    step "pre-disable reboot seen"
    xcrun simctl bootstatus "$udid" -b >> "$OUT/bootstatus.log" 2>&1 &
    wait_with_deadline $! 300 || fail_iteration "boot after the pre-disable reboot did not finish in 300 s"
    [ "$LAST_EXIT" -eq 0 ] || fail_iteration "bootstatus after the pre-disable reboot exited with $LAST_EXIT"
    step "boot after the pre-disable reboot finished"
    launch_and_close_settings
  fi
}

settings_hangs=0
until prepare_simulator; do
  settings_hangs=$((settings_hangs + 1))
  echo "$settings_hangs" > "$OUT/settings-hangs.txt"
  step "Settings launch hung (attempt $settings_hangs)"
  [ "$settings_hangs" -ge 2 ] && fail_iteration "Settings launch hung on both attempts"
  mv "$OUT/watch.log" "$OUT/watch-attempt-$settings_hangs.log" 2>/dev/null
  rm -f "$OUT/predisable-mlaunch.log"
  discard_simulator
done
echo "$settings_hangs" > "$OUT/settings-hangs.txt"

rm -f "$OUT/app-started.txt"
# Xcode 27 has DeviceHub.app (bundle ID com.apple.dt.Devices, executable DevicesTrampoline) in place of Simulator.app, and mlaunch opens it itself.
# Reported only: the iteration is still comparable when it is not open.
if pgrep -x Simulator > /dev/null || pgrep -x DevicesTrampoline > /dev/null || pgrep -f "DeviceHub.app" > /dev/null; then
  echo true > "$OUT/simulator-app-running.txt"
else
  echo false > "$OUT/simulator-app-running.txt"
fi
# Reported only: a second booted simulator (for example one started by reopening the simulator app after a reset) adds load to this iteration.
xcrun simctl list devices booted > "$OUT/booted-devices-before-xharness.txt" 2>&1
step "xharness start"
date +%s > "$OUT/xharness-start-epoch.txt"
uptime > "$OUT/load-average.txt"
reset_args=()
[ "$ARM" = reset ] && reset_args=(--reset-simulator)
# --reset-simulator adds an erase and up to three boots before the launch, and xharness's own limits allow 10 min to launch plus 10 min to run.
xharness_deadline_seconds=900
[ "$ARM" = reset ] && xharness_deadline_seconds=1500
step "xharness deadline $xharness_deadline_seconds s"
dotnet xharness apple run --app "$APP" --target ios-simulator-64 --device "$udid" \
  ${reset_args[@]+"${reset_args[@]}"} --set-env="WATCHDOG_REPRO_MARKER=$OUT/app-started.txt" \
  --expected-exit-code 0 --launch-timeout 00:10:00 --timeout 00:10:00 --output-directory "$OUT/xharness" --verbosity=Debug \
  > "$OUT/xharness-console.log" 2>&1 &
if wait_with_deadline $! "$xharness_deadline_seconds"; then echo "$LAST_EXIT" > "$OUT/xharness-exit.txt"; else echo 124 > "$OUT/xharness-exit.txt"; fi
date +%s > "$OUT/xharness-end-epoch.txt"
step "xharness end"
sleep 3

# The live log stream dies at the reboot, so the lines that classify a lost app are read back afterwards.
# The narrow query finishes in seconds; sim-log-complete.txt records whether it did.
xcrun simctl spawn "$udid" log show --last 15m --style compact \
  --predicate 'eventMessage CONTAINS "FBSApplicationLibrary" OR eventMessage CONTAINS "restoration prompt"' \
  > "$OUT/sim-log-show.log" 2>&1 &
if wait_with_deadline $! 180 && [ "$LAST_EXIT" -eq 0 ]; then echo true > "$OUT/sim-log-complete.txt"; else echo false > "$OUT/sim-log-complete.txt"; fi

if [ "${FULL_SIM_LOG:-false}" = true ]; then
  xcrun simctl spawn "$udid" log show --last 15m 2>&1 | gzip > "$OUT/sim-log-full.log.gz" &
  wait_with_deadline $! 300 || true
fi

# The watcher keeps sampling through the log reads so a late shutdown is reported; the analyzer counts only samples up to xharness-end-epoch.txt as the launch step.
[ -n "${watcher_pid:-}" ] && kill "$watcher_pid" 2>/dev/null
watcher_pid=

if [ -f "$OUT/app-started.txt" ]; then
  echo true > "$OUT/app-ran.txt"
else
  echo false > "$OUT/app-ran.txt"
fi
