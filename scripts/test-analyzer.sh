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
echo "$record" | jq -e '.install_seen == true and .reboot_before_install == true and .reboot_after_install == false and .late_shutdown_after_launch_step == false and .load_average_1m == 295.1 and .simulator_app_running == true and .install_to_xharness_end_seconds == 5 and .launch_step_seconds == null and .app_line_in_log_stream == false' > /dev/null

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

MISSED=$WORK/default-5
cp -R "$DIR" "$MISSED"
echo 100 > "$MISSED/baseline-pid.txt"
{
  echo "$((now - 20)) (Booted) none"
  echo "$((now - 12)) (Booted) 150"
} > "$MISSED/watch.log"
missed_record=$(python3 "$HERE/analyze-iteration.py" "$MISSED")
echo "$missed_record" | jq -e '.reboot_before_install == true and .reboot_after_install == false' > /dev/null
rm "$MISSED/baseline-pid.txt"
nobaseline_record=$(python3 "$HERE/analyze-iteration.py" "$MISSED")
echo "$nobaseline_record" | jq -e '.reboot_before_install == false' > /dev/null

KILLED=$WORK/default-6
cp -R "$DIR" "$KILLED"
{
  echo "$((now - 20)) (Booted) 100"
  echo "$((now - 15)) (Booting) 101"
  echo "$((now - 10)) (Booted) 101"
  echo "$((now - 3)) (Shutdown) none"
  echo "$((now - 2)) (Booted) 101"
} > "$KILLED/watch.log"
{
  echo "[$(date -r $((now - 5)) +%H:%M:%S)] dbug: Scanning log stream for WatchdogRepro into 'x'.."
  echo "[$(date -r $((now - 4)) +%H:%M:%S)] dbug: Launching the app"
  echo "[$(date -r $((now - 3)) +%H:%M:%S)] dbug: Process simctl exited with 143"
  echo "[$(date -r $((now - 1)) +%H:%M:%S)] dbug: Process mlaunch exited with 0"
  echo "[$(date -r $((now - 1)) +%H:%M:%S)] dbug: Process simctl exited with 137"
} >> "$KILLED/xharness-console.log"
killed_record=$(python3 "$HERE/analyze-iteration.py" "$KILLED")
echo "$killed_record" | jq -e '.simctl_launch_exits == 1 and .launch_step_seconds == 3 and .install_to_log_stream_exit_seconds == 2' > /dev/null
echo "$killed_record" | jq -e '.restarted_during_launch_step == true and .restarted_between_install_and_launch_step == false and .booted_at_launch_step == true and .log_stream_exit_code == 143 and .previous_case == null' > /dev/null

CANCELLED=$WORK/default-8
cp -R "$DIR" "$CANCELLED"
{
  echo "[$(date -r $((now - 4)) +%H:%M:%S)] dbug: Launching the app"
  echo "[$(date -r $((now - 3)) +%H:%M:%S)] dbug: Process simctl exited with 89"
  echo "[$(date -r $((now - 1)) +%H:%M:%S)] dbug: Process mlaunch exited with 0"
} >> "$CANCELLED/xharness-console.log"
python3 "$HERE/analyze-iteration.py" "$CANCELLED" | jq -e '.simctl_launch_exits == 1 and .install_to_log_stream_exit_seconds == 2' > /dev/null

STREAMED=$WORK/default-7
cp -R "$DIR" "$STREAMED"
mkdir -p "$STREAMED/xharness"
echo "2026-12-05 00:00:00 WatchdogRepro: WATCHDOG_REPRO_APP_STARTED" > "$STREAMED/xharness/WatchdogRepro.log"
python3 "$HERE/analyze-iteration.py" "$STREAMED" | jq -e '.app_line_in_log_stream == true' > /dev/null
echo "Child process terminated with signal 15: Terminated" > "$STREAMED/xharness/WatchdogRepro.log"
python3 "$HERE/analyze-iteration.py" "$STREAMED" | jq -e '.app_line_in_log_stream == false' > /dev/null
echo "$record" | jq -e '.simctl_launch_exits == 0 and .install_hangs == 0' > /dev/null
# The reset case: xharness's --reset-simulator, then --installsim boots and shuts the simulator down, then the boot step starts it again.
RESET=$WORK/reset-1
mkdir -p "$RESET"
cp "$DIR/simulator.txt" "$DIR/app-ran.txt" "$DIR/simulator-app-running.txt" "$DIR/sim-log-complete.txt" "$DIR/load-average.txt" "$DIR/sim-log-show.log" "$RESET/"
echo 0 > "$RESET/xharness-exit.txt"
echo "$((now - 100))" > "$RESET/xharness-start-epoch.txt"
echo "$now" > "$RESET/xharness-end-epoch.txt"
echo 100 > "$RESET/baseline-pid.txt"
echo predisabled > "$RESET/previous-case.txt"
clock() { date -r $(($1)) +%H:%M:%S; }
{
  echo "[$(clock $((now - 90)))] info: Reseting simulator 'x'"
  echo "[$(clock $((now - 60)))] info: Simulator reset finished"
  echo "[$(clock $((now - 59)))] info: Installing application 'WatchdogRepro' on 'x'"
  echo "[$(clock $((now - 40)))] info: Application 'com.example.watchdogrepro' was installed successfully on 'x'"
  echo "[$(clock $((now - 39)))] info: Booting simulator 'x'"
  echo "[$(clock $((now - 39)))] dbug: Xamarin.Hosting: Simulator watchdogs are not disabled for 'x (0000)'."
  echo "[$(clock $((now - 38)))] dbug: Xamarin.Hosting: Successfully disabled simulator watchdogs for 'x (0000)'."
  echo "[$(clock $((now - 27)))] dbug: Process mlaunch exited with 0"
  echo "[$(clock $((now - 27)))] info: Simulator 'x' booted in 12 seconds"
  echo "[$(clock $((now - 26)))] dbug: Scanning log stream for WatchdogRepro into 'x'.."
  echo "[$(clock $((now - 25)))] dbug: Launching the app"
  echo "[$(clock $((now - 4)))] dbug: Process mlaunch exited with 0"
} > "$RESET/xharness-console.log"
{
  echo "$((now - 120)) (Booted) 100"
  echo "$((now - 80)) (Shutdown) none"
  echo "$((now - 45)) (Shutdown) none"
  echo "$((now - 35)) (Booting) 200"
  echo "$((now - 26)) (Booted) 200"
  echo "$((now - 10)) (Booted) 200"
  echo "$((now - 3)) (Shutdown) none"
} > "$RESET/watch.log"
{
  echo "$((now - 300)) shutdown for the second boot"
  echo "$((now - 200)) boot finished"
  echo "$((now - 199)) launch Settings"
  echo "$((now - 190)) Settings closed"
} > "$RESET/steps.log"
reset_record=$(python3 "$HERE/analyze-iteration.py" "$RESET")
echo "$reset_record"
echo "$reset_record" | jq -e '.arm == "reset" and .reset_step_seconds == 30 and .reset_failed == false and .install_step_seconds == 19 and .boot_step_seconds == 12 and .boot_step_timed_out == false' > /dev/null
echo "$reset_record" | jq -e '.xharness_watchdogs_not_disabled_lines == 1 and .xharness_watchdogs_disabled_lines == 1 and .xharness_shutting_down_lines == 0 and .xharness_simulator_app_launch_lines == 0' > /dev/null
echo "$reset_record" | jq -e '.booted_at_install == false and .restarted_between_install_and_launch_step == true and .booted_at_launch_step == true and .restarted_during_launch_step == false and .down_after_launch_step_before_xharness_end == true' > /dev/null
echo "$reset_record" | jq -e '.reboot_before_install == true and .log_stream_exit_code == null and .simctl_launch_exits == 0 and .previous_case == "predisabled"' > /dev/null
echo "$reset_record" | jq -e '.booted_devices_before_xharness == null' > /dev/null
printf 'Booted devices:\n    WatchdogRepro-reset-1 (AAAA) (Booted)\n    iPhone 17 (BBBB) (Booted)\n' > "$RESET/booted-devices-before-xharness.txt"
python3 "$HERE/analyze-iteration.py" "$RESET" | jq -e '.booted_devices_before_xharness == 2' > /dev/null
printf -- '-- Booted --\n' > "$RESET/booted-devices-before-xharness.txt"
python3 "$HERE/analyze-iteration.py" "$RESET" | jq -e '.booted_devices_before_xharness == 0' > /dev/null
rm "$RESET/booted-devices-before-xharness.txt"
echo "$reset_record" | jq -e '.second_boot_step_seconds == 100 and .settings_step_seconds == 9 and .xharness_run_seconds == 100 and .end_to_end_seconds == .xharness_run_seconds' > /dev/null

# xharness's boot step hit its 30 s limit, so the log stream started on a simulator that was not up (exit 149 before the launch line).
TIMED_OUT=$WORK/reset-2
cp -R "$RESET" "$TIMED_OUT"
{
  echo "[$(clock $((now - 90)))] info: Reseting simulator 'x'"
  echo "[$(clock $((now - 60)))] info: Simulator reset finished"
  echo "[$(clock $((now - 40)))] info: Application 'com.example.watchdogrepro' was installed successfully on 'x'"
  echo "[$(clock $((now - 39)))] info: Booting simulator 'x'"
  echo "[$(clock $((now - 9)))] dbug: Process mlaunch exited with 137"
  echo "[$(clock $((now - 9)))] error: Failed to boot the simulator 'x'"
  echo "[$(clock $((now - 9)))] dbug: Scanning log stream for WatchdogRepro into 'x'.."
  echo "[$(clock $((now - 8)))] dbug: Process simctl exited with 149"
  echo "[$(clock $((now - 8)))] dbug: Launching the app"
  echo "[$(clock $((now - 6)))] dbug: Process mlaunch exited with 1"
} > "$TIMED_OUT/xharness-console.log"
timed_out_record=$(python3 "$HERE/analyze-iteration.py" "$TIMED_OUT")
echo "$timed_out_record" | jq -e '.boot_step_timed_out == true and .boot_step_seconds == 30 and .log_stream_exit_code == 149 and .simctl_launch_exits == 0' > /dev/null

# A reset that failed has no "Simulator reset finished" line.
RESET_FAILED=$WORK/reset-3
cp -R "$RESET" "$RESET_FAILED"
{
  echo "[$(clock $((now - 90)))] info: Reseting simulator 'x'"
  echo "[$(clock $((now - 70)))] error: Failed to reset simulator: boom"
} > "$RESET_FAILED/xharness-console.log"
failed_record=$(python3 "$HERE/analyze-iteration.py" "$RESET_FAILED")
echo "$failed_record" | jq -e '.reset_failed == true and .reset_step_seconds == 20 and .install_seen == false' > /dev/null

# The control's end to end time is its watchdog step plus xharness's run.
CONTROL=$WORK/predisabled-2
cp -R "$DIR" "$CONTROL"
{
  echo "$((now - 400)) pre-disable mlaunch start"
  echo "$((now - 30)) boot after the pre-disable reboot finished"
} > "$CONTROL/steps.log"
printf 'Xamarin.Hosting: Launching simulator application\n' > "$CONTROL/predisable-mlaunch.log"
control_record=$(python3 "$HERE/analyze-iteration.py" "$CONTROL")
echo "$control_record" | jq -e '.second_boot_step_seconds == 370 and .xharness_run_seconds == 10 and .end_to_end_seconds == 380 and .predisable_simulator_app_launch_lines == 1 and .previous_case == null' > /dev/null
echo "analyzer test OK"
