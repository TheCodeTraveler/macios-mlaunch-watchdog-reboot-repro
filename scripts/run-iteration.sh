#!/usr/bin/env bash
# usage: run-iteration.sh <case: default|predisabled> <iteration> <results-dir> <app-path>
# Both cases boot a new simulator, reboot it once, launch and close Settings, then run xharness, so xharness installs on the second boot of both.
# default:     the second boot is a plain reboot, so mlaunch disables the watchdogs and reboots after the install (the bug path).
# predisabled: the second boot is mlaunch's watchdog-disable reboot, so xharness installs on a simulator that already has them off (the control).
# A harness problem is written to harness-error.txt; the analyzer reports it and the shard fails.
set -u
ARM=$1
ITER=$2
OUT=$(cd "$3" && pwd)/$ARM-$ITER
APP=$(cd "$(dirname "$4")" && pwd)/$(basename "$4")
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
SETTINGS_BUNDLE_ID=com.apple.Preferences
mkdir -p "$OUT"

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
udid=$(xcrun simctl create "WatchdogRepro-$ARM-$ITER" "$device_type" "$runtime")
[ -n "$udid" ] || fail_iteration "simctl create failed"
echo "$runtime $udid" > "$OUT/simulator.txt"

cleanup() {
  [ -n "${watcher_pid:-}" ] && kill "$watcher_pid" 2>/dev/null
  [ -n "${mlaunch_pid:-}" ] && { pkill -P "$mlaunch_pid" 2>/dev/null; kill "$mlaunch_pid" 2>/dev/null; }
  xcrun simctl shutdown "$udid" 2>/dev/null
  xcrun simctl delete "$udid" 2>/dev/null
}
trap cleanup EXIT

boot_and_wait() {
  xcrun simctl boot "$udid" || fail_iteration "simctl boot failed"
  xcrun simctl bootstatus "$udid" -b >> "$OUT/bootstatus.log" 2>&1 &
  wait_with_deadline $! 300 || fail_iteration "boot did not finish in 300 s"
  [ "$LAST_EXIT" -eq 0 ] || fail_iteration "bootstatus exited with $LAST_EXIT"
}

launch_and_close_settings() {
  xcrun simctl launch "$udid" "$SETTINGS_BUNDLE_ID" > /dev/null || fail_iteration "launching Settings failed"
  xcrun simctl terminate "$udid" "$SETTINGS_BUNDLE_ID" 2>/dev/null
  sleep 2
}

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

if [ "$ARM" = default ]; then
  xcrun simctl shutdown "$udid" || fail_iteration "simctl shutdown failed"
  boot_and_wait
  launch_and_close_settings
else
  mlaunch_version=$(jq -r '.tools["microsoft.dotnet.xharness.cli"].version' "$ROOT/.config/dotnet-tools.json")
  mlaunch="$HOME/.nuget/packages/microsoft.dotnet.xharness.cli/$mlaunch_version/runtimes/any/native/mlaunch/bin/mlaunch"
  [ -x "$mlaunch" ] || fail_iteration "pinned mlaunch missing: $mlaunch"
  baseline_pid=$(simulator_launchd_pid)
  [ -n "$baseline_pid" ] || fail_iteration "no launchd_sim before the pre-disable"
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
  xcrun simctl bootstatus "$udid" -b >> "$OUT/bootstatus.log" 2>&1 &
  wait_with_deadline $! 300 || fail_iteration "boot after the pre-disable reboot did not finish in 300 s"
  [ "$LAST_EXIT" -eq 0 ] || fail_iteration "bootstatus after the pre-disable reboot exited with $LAST_EXIT"
  launch_and_close_settings
fi

rm -f "$OUT/app-started.txt"
# mlaunch opens Simulator.app itself; an iteration where it is not yet open at this point is not comparable.
if pgrep -x Simulator > /dev/null; then echo true > "$OUT/simulator-app-running.txt"; else echo false > "$OUT/simulator-app-running.txt"; fi
date +%s > "$OUT/xharness-start-epoch.txt"
uptime > "$OUT/load-average.txt"
dotnet xharness apple run --app "$APP" --target ios-simulator-64 --device "$udid" \
  --set-env="WATCHDOG_REPRO_MARKER=$OUT/app-started.txt" \
  --expected-exit-code 0 --timeout 00:10:00 --output-directory "$OUT/xharness" --verbosity=Debug \
  > "$OUT/xharness-console.log" 2>&1 &
if wait_with_deadline $! 900; then echo "$LAST_EXIT" > "$OUT/xharness-exit.txt"; else echo 124 > "$OUT/xharness-exit.txt"; fi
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

if [ -f "$OUT/app-started.txt" ]; then
  echo true > "$OUT/app-ran.txt"
else
  echo false > "$OUT/app-ran.txt"
fi
