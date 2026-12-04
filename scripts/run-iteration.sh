#!/usr/bin/env bash
# usage: run-iteration.sh <arm: default|predisabled> <iteration> <results-dir> <app-path>
# default:     xharness installs the app onto a freshly booted simulator and launches it (the bug path).
# predisabled: the same, after mlaunch already disabled the simulator watchdogs (the control).
# A harness problem is written to harness-error.txt; the analyzer reports it and the shard fails.
set -u
ARM=$1
ITER=$2
OUT=$(cd "$3" && pwd)/$ARM-$ITER
APP=$(cd "$(dirname "$4")" && pwd)/$(basename "$4")
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
BUNDLE_ID=com.example.watchdogrepro
SETTINGS_BUNDLE_ID=com.apple.Preferences
mkdir -p "$OUT"

fail_iteration() {
  echo "$1" > "$OUT/harness-error.txt"
  echo "HARNESS ERROR: $1"
  exit 0
}

LAST_EXIT=0
# Waits for a background pid for at most $2 seconds; kills it and returns 1 on timeout. The exit code lands in LAST_EXIT.
wait_with_deadline() {
  local pid=$1 seconds=$2 waited=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$seconds" ]; then
      kill "$pid" 2>/dev/null
      pkill -P "$pid" 2>/dev/null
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
  [ -n "${mlaunch_pid:-}" ] && kill "$mlaunch_pid" 2>/dev/null
  xcrun simctl shutdown "$udid" 2>/dev/null
  xcrun simctl delete "$udid" 2>/dev/null
}
trap cleanup EXIT

xcrun simctl boot "$udid" || fail_iteration "simctl boot failed"
xcrun simctl bootstatus "$udid" -b > "$OUT/bootstatus.log" 2>&1 &
wait_with_deadline $! 300 || fail_iteration "first boot did not finish in 300 s"

# One sample per second: epoch seconds, simulator state, and the pid of its launchd_sim (a new pid means a new boot).
# It starts before the control's pre-disable step so that reboot is recorded too.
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

if [ "$ARM" = predisabled ]; then
  mlaunch_version=$(jq -r '.tools["microsoft.dotnet.xharness.cli"].version' "$ROOT/.config/dotnet-tools.json")
  mlaunch="$HOME/.nuget/packages/microsoft.dotnet.xharness.cli/$mlaunch_version/runtimes/any/native/mlaunch/bin/mlaunch"
  [ -x "$mlaunch" ] || fail_iteration "pinned mlaunch missing: $mlaunch"
  baseline_pid=$(simulator_launchd_pid)
  # mlaunch launches with `simctl launch --console` and Settings never exits, so it runs in the background.
  "$mlaunch" -v --launchsimbundleid "$SETTINGS_BUNDLE_ID" --device ":v2:udid=$udid" --sdkroot "$(xcode-select -p)" > "$OUT/predisable-mlaunch.log" 2>&1 &
  mlaunch_pid=$!
  waited=0
  until grep -q "Successfully disabled simulator watchdogs\|Launched" "$OUT/predisable-mlaunch.log" \
    || { new_pid=$(simulator_launchd_pid); [ -n "$new_pid" ] && [ "$new_pid" != "$baseline_pid" ] && [ "$(simulator_state)" = "(Booted)" ]; }; do
    [ "$waited" -ge 240 ] && fail_iteration "pre-disable reboot not seen within 240 s"
    sleep 1
    waited=$((waited + 1))
  done
  kill "$mlaunch_pid" 2>/dev/null
  pkill -P "$mlaunch_pid" 2>/dev/null
  mlaunch_pid=
  xcrun simctl terminate "$udid" "$SETTINGS_BUNDLE_ID" 2>/dev/null
  xcrun simctl bootstatus "$udid" -b >> "$OUT/bootstatus.log" 2>&1 &
  wait_with_deadline $! 300 || fail_iteration "boot after the pre-disable reboot did not finish in 300 s"
fi

rm -f "$OUT/app-started.txt"
date +%s > "$OUT/xharness-start-epoch.txt"
dotnet xharness apple run --app "$APP" --target ios-simulator-64 --device "$udid" \
  --set-env="WATCHDOG_REPRO_MARKER=$OUT/app-started.txt" \
  --expected-exit-code 0 --timeout 00:10:00 --output-directory "$OUT/xharness" --verbosity Debug \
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
