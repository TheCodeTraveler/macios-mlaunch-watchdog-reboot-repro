#!/usr/bin/env bash
# usage: run-iteration.sh <arm: default|predisabled> <iteration> <results-dir> <app-path>
# default:     xharness installs the app onto a freshly booted simulator and launches it (the bug path).
# predisabled: the same, after mlaunch already disabled the simulator watchdogs (the control).
set -u
ARM=$1
ITER=$2
OUT=$3/$ARM-$ITER
APP=$4
BUNDLE_ID=com.example.watchdogrepro
mkdir -p "$OUT"

runtime=$(xcrun simctl list -j runtimes | jq -r '[.runtimes[] | select(.platform == "iOS" and .isAvailable and (.identifier | test("^com\\.apple\\.CoreSimulator\\.SimRuntime\\.iOS-[0-9]+-[0-9]+$")))] | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')
device_type=$(xcrun simctl list -j runtimes | jq -r --arg id "$runtime" '[.runtimes[] | select(.identifier == $id)][0].supportedDeviceTypes | map(select(.productFamily == "iPhone")) | first | .identifier')
udid=$(xcrun simctl create "WatchdogRepro-$ARM-$ITER" "$device_type" "$runtime")
echo "$runtime $udid" > "$OUT/simulator.txt"

cleanup() {
  [ -n "${watcher_pid:-}" ] && kill "$watcher_pid" 2>/dev/null
  [ -n "${stream_pid:-}" ] && kill "$stream_pid" 2>/dev/null
  xcrun simctl shutdown "$udid" 2>/dev/null
  xcrun simctl delete "$udid" 2>/dev/null
}
trap cleanup EXIT

xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b > "$OUT/bootstatus.log" 2>&1

if [ "$ARM" = predisabled ]; then
  mlaunch=$(ls -d "$HOME"/.nuget/packages/microsoft.dotnet.xharness.cli/*/runtimes/any/native/mlaunch/bin/mlaunch | head -1)
  # Launching any app makes mlaunch disable the watchdogs, and that reboots the simulator; wait it out before the measured run.
  "$mlaunch" --launchsimbundleid com.apple.Preferences --device ":v2:udid=$udid" --sdkroot "$(xcode-select -p)" > "$OUT/predisable-mlaunch.log" 2>&1
  echo "predisable mlaunch exit $?" >> "$OUT/predisable-mlaunch.log"
  xcrun simctl terminate "$udid" com.apple.Preferences 2>/dev/null
  xcrun simctl bootstatus "$udid" -b >> "$OUT/bootstatus.log" 2>&1
fi

# One sample per second: wall clock, simulator state, and the pid of its launchd_sim (a new pid means a new boot).
(
  while true; do
    state=$(xcrun simctl list devices | grep "$udid" | grep -o '(Booted)\|(Shutdown)\|(Booting)\|(Shutting Down)' | head -1)
    pid=$(pgrep -f "launchd_sim.*$udid" | head -1)
    echo "$(date +%T) ${state:-(unknown)} ${pid:-none}" >> "$OUT/watch.log"
    sleep 1
  done
) &
watcher_pid=$!
xcrun simctl spawn "$udid" log stream --level debug --style compact > "$OUT/sim-log-stream.log" 2>&1 &
stream_pid=$!
sleep 2

dotnet xharness apple run --app "$APP" --target ios-simulator-64 --device "$udid" \
  --expected-exit-code 0 --timeout 00:03:00 --output-directory "$OUT/xharness" --verbosity Debug \
  > "$OUT/xharness-console.log" 2>&1
echo $? > "$OUT/xharness-exit.txt"
sleep 3

container=$(xcrun simctl get_app_container "$udid" "$BUNDLE_ID" data 2>/dev/null)
if [ -n "$container" ] && [ -f "$container/Documents/app-started.txt" ]; then
  echo true > "$OUT/app-ran.txt"
else
  echo false > "$OUT/app-ran.txt"
fi
