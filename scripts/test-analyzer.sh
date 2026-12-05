#!/usr/bin/env bash
# Feeds the analyzer a console line in the exact format real xharness prints with the timestamp variables set.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
DIR=$WORK/default-1
mkdir -p "$DIR"
now=$(date +%s)
echo "com.apple.CoreSimulator.SimRuntime.iOS-27-0 00000000-0000-0000-0000-000000000000" > "$DIR/simulator.txt"
echo "$((now - 10))" > "$DIR/xharness-start-epoch.txt"
echo "[$(date -r $((now - 5)) +%H:%M:%S)] info: Application 'com.example.watchdogrepro' was installed successfully" > "$DIR/xharness-console.log"
{
  echo "$((now - 20)) (Booted) 100"
  echo "$((now - 15)) (Booting) 101"
  echo "$((now - 2)) (Booted) 101"
} > "$DIR/watch.log"
echo true > "$DIR/app-ran.txt"
echo true > "$DIR/simulator-app-running.txt"
echo true > "$DIR/sim-log-complete.txt"
echo "$now" > "$DIR/xharness-end-epoch.txt"
echo "load averages: 295.10 280.00 250.00" > "$DIR/load-average.txt"
echo 0 > "$DIR/xharness-exit.txt"
: > "$DIR/sim-log-show.log"
record=$(python3 "$HERE/analyze-iteration.py" "$DIR")
echo "$record"
echo "$record" | jq -e '.install_seen == true and .reboot_before_install == true and .reboot_after_install == false and .late_shutdown_after_launch_step == false and .load_average_1m == 295.1 and .simulator_app_running == true' > /dev/null

LOST=$WORK/default-2
cp -R "$DIR" "$LOST"
echo false > "$LOST/app-ran.txt"
echo 83 > "$LOST/xharness-exit.txt"
echo "[$(date +%H:%M:%S)] error: FBSOpenApplicationServiceErrorDomain, code=4 " >> "$LOST/xharness-console.log"
echo 'FBSApplicationLibrary) returned nil for "com.example.watchdogrepro"' > "$LOST/sim-log-show.log"
lost_record=$(python3 "$HERE/analyze-iteration.py" "$LOST")
echo "$lost_record"
echo "$lost_record" | jq -e '.lost_app == true and .other_launch_failure == false' > /dev/null

LATE=$WORK/predisabled-1
cp -R "$DIR" "$LATE"
{
  echo "$((now - 20)) (Booted) 100"
  echo "$((now - 15)) (Booting) 101"
  echo "$((now - 12)) (Booted) 101"
  echo "$((now + 30)) (Shutdown) none"
} > "$LATE/watch.log"
echo "$((now + 20))" > "$LATE/xharness-end-epoch.txt"
late_record=$(python3 "$HERE/analyze-iteration.py" "$LATE")
echo "$late_record"
echo "$late_record" | jq -e '.reboot_after_install == false and .late_shutdown_after_launch_step == true' > /dev/null

HUNG=$WORK/default-3
cp -R "$DIR" "$HUNG"
echo false > "$HUNG/app-ran.txt"
echo 83 > "$HUNG/xharness-exit.txt"
echo "[$(date +%H:%M:%S)] error: Run timed out after 600 seconds" >> "$HUNG/xharness-console.log"
echo 1 > "$HUNG/settings-hangs.txt"
printf 'Successfully disabled simulator watchdogs\nwatchdogs are not disabled\n' > "$HUNG/predisable-mlaunch.log"
hung_record=$(python3 "$HERE/analyze-iteration.py" "$HUNG")
echo "$hung_record"
echo "$hung_record" | jq -e '.xharness_timeout == true and .other_launch_failure == false and .settings_hangs == 1 and .predisable_disabled_lines == 1 and .predisable_not_disabled_lines == 1' > /dev/null
TIMEOUT90=$WORK/default-4
cp -R "$DIR" "$TIMEOUT90"
echo false > "$TIMEOUT90/app-ran.txt"
echo 90 > "$TIMEOUT90/xharness-exit.txt"
echo "[$(date +%H:%M:%S)] error: Application failed to launch in time" >> "$TIMEOUT90/xharness-console.log"
t90_record=$(python3 "$HERE/analyze-iteration.py" "$TIMEOUT90")
echo "$t90_record" | jq -e '.xharness_timeout == true and .other_launch_failure == false' > /dev/null
echo "analyzer test OK"
