#!/usr/bin/env bash
# Feeds assert-and-summarize.py synthetic records to check each verdict and its exit code.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

record() {
  local arm=$1 iteration=$2 overrides=${3:-'{}'}
  local base
  if [ "$arm" = default ]; then
    base='{"reboot_after_install": true, "simctl_launch_exits": 1, "install_to_xharness_end_seconds": 160, "launch_step_seconds": 140, "install_to_log_stream_exit_seconds": 8, "app_line_in_log_stream": false, "restarted_during_launch_step": true, "log_stream_exit_code": 137, "end_to_end_seconds": 200}'
  elif [ "$arm" = reset ]; then
    base='{"reboot_after_install": true, "simctl_launch_exits": 0, "install_to_xharness_end_seconds": 120, "launch_step_seconds": 20, "install_to_log_stream_exit_seconds": null, "app_line_in_log_stream": true, "restarted_during_launch_step": false, "log_stream_exit_code": null, "boot_step_timed_out": false, "reset_step_seconds": 90, "end_to_end_seconds": 300}'
  else
    base='{"reboot_after_install": false, "simctl_launch_exits": 0, "install_to_xharness_end_seconds": 20, "launch_step_seconds": 14, "install_to_log_stream_exit_seconds": null, "app_line_in_log_stream": true, "end_to_end_seconds": 440}'
  fi
  jq -cn --arg arm "$arm" --argjson iteration "$iteration" --argjson base "$base" --argjson overrides "$overrides" \
    '{arm: $arm, iteration: $iteration, install_seen: true, reboot_before_install: true, app_ran: true, lost_app: false, lost_app_sim_log_incomplete: false, xharness_timeout: false, other_launch_failure: false, runtime: "test"} + $base + $overrides'
}

check() {
  local name=$1 expected_exit=$2 expected_word=$3 pairs=$4 file=$5
  local flags=("${@:6}")
  local code=0 output
  output=$(python3 "$HERE/assert-and-summarize.py" ${flags[@]+"${flags[@]}"} pooled "$WORK/summary.md" "$pairs" "$file") || code=$?
  if [ "$code" -ne "$expected_exit" ] || ! echo "$output" | head -1 | grep -q "Verdict (pooled): $expected_word"; then
    echo "FAILED $name: exit $code, expected $expected_exit and '$expected_word'"
    echo "$output"
    exit 1
  fi
  echo "ok $name"
}

clean() { { record default 1; record predisabled 1; record default 2; record predisabled 2; } > "$1"; }

clean "$WORK/1.jsonl"
check "clean pairs" 0 "CONFIRMED" 2 "$WORK/1.jsonl" --no-reset-case

{ record default 1; record predisabled 1 '{"simctl_launch_exits": 1}'; record default 2; record predisabled 2; } > "$WORK/2.jsonl"
check "control killed" 1 "NOT CONFIRMED" 2 "$WORK/2.jsonl" --no-reset-case

{ record default 1; record predisabled 1; record default 2 '{"reboot_after_install": false}'; record predisabled 2; } > "$WORK/3.jsonl"
check "bug without the watcher reboot" 1 "NOT CONFIRMED" 2 "$WORK/3.jsonl" --no-reset-case

{ record default 1 '{"app_ran": false, "lost_app": true}'; record predisabled 1 '{"app_ran": false, "xharness_timeout": true}'; record default 2; record predisabled 2; } > "$WORK/4.jsonl"
check "lost app and control timeout are reported only" 0 "CONFIRMED" 2 "$WORK/4.jsonl" --no-reset-case
grep -q '^| lost app (reported) | n/a | 1/2 |' "$WORK/summary.md"

{ record default 1; jq -cn '{arm: "predisabled", iteration: 1, harness_error: "boom", runtime: "test"}'; record default 2; record predisabled 2; } > "$WORK/5.jsonl"
check "harness error" 1 "INVALID" 2 "$WORK/5.jsonl" --no-reset-case

{ record default 1; record predisabled 1 '{"reboot_before_install": false}'; record default 2; record predisabled 2; } > "$WORK/6.jsonl"
check "missing reboot before the install" 1 "INVALID" 2 "$WORK/6.jsonl" --no-reset-case

{ record default 1; record predisabled 1; record predisabled 2; } > "$WORK/7.jsonl"
check "count short" 1 "INVALID" 2 "$WORK/7.jsonl" --no-reset-case
{ record default 1 '{"simctl_launch_exits": 1}'; record predisabled 1; } > "$WORK/8.jsonl"
check "one pair" 0 "CONFIRMED" 1 "$WORK/8.jsonl" --no-reset-case

: > "$WORK/9.jsonl"
check "zero expected pairs" 1 "INVALID" 0 "$WORK/9.jsonl" --no-reset-case
grep -q 'expected per case is 0' "$WORK/summary.md"

{ record default 1; record predisabled 1; record default 2 '{"simctl_launch_exits": 0}'; record predisabled 2; } > "$WORK/10.jsonl"
check "bug without a simctl exit in the launch step" 1 "NOT CONFIRMED (1 failed check)" 2 "$WORK/10.jsonl" --no-reset-case

{ record default 1; record predisabled 1 '{"install_seen": false}'; record default 2; record predisabled 2; } > "$WORK/11.jsonl"
check "one error is singular" 1 "INVALID (1 error)" 2 "$WORK/11.jsonl" --no-reset-case

# The reset case (a third case, reported only)
triplets() { { record default 1; record predisabled 1; record reset 1; record default 2; record predisabled 2; record reset 2; } > "$1"; }

triplets "$WORK/12.jsonl"
check "clean triplets" 0 "CONFIRMED" 2 "$WORK/12.jsonl"
grep -q '^| Check | Required | Bug (default) | Control (predisabled) | Reset (--reset-simulator, reported) |' "$WORK/summary.md"

{ record default 1; record predisabled 1; record reset 1 '{"restarted_during_launch_step": true, "simctl_launch_exits": 1, "log_stream_exit_code": 137, "app_line_in_log_stream": false}'; record default 2; record predisabled 2; record reset 2; } > "$WORK/13.jsonl"
check "reset rebooted but the verdict is still bug against control" 0 "CONFIRMED" 2 "$WORK/13.jsonl"
sed -n 2p "$WORK/summary.md" | grep -q 'reboot during the launch step 1/2, log stream ended 1/2, app.s line 1/2 where the app ran'

{ record default 1; record predisabled 1; jq -cn '{arm: "reset", iteration: 1, harness_error: "boom", runtime: "test"}'; record default 2; record predisabled 2; record reset 2; } > "$WORK/14.jsonl"
check "reset harness error" 1 "INVALID" 2 "$WORK/14.jsonl"

{ record default 1; record predisabled 1; record reset 1 '{"install_seen": false, "install_to_xharness_end_seconds": null}'; record default 2; record predisabled 2; record reset 2; } > "$WORK/15.jsonl"
check "reset install never seen is reported" 0 "CONFIRMED" 2 "$WORK/15.jsonl"
grep -q 'install never seen, after the rerun .* | 0/2 | 0/2 | 1/2 |' "$WORK/summary.md"

{ record default 1; record predisabled 1; record reset 1; record default 2; record predisabled 2; } > "$WORK/16.jsonl"
check "one reset record missing" 1 "INVALID" 2 "$WORK/16.jsonl"

{ record default 1; record predisabled 1; record reset 1 '{"reboot_before_install": false}'; record default 2; record predisabled 2; record reset 2; } > "$WORK/17.jsonl"
check "reset without the reboot before the install" 1 "INVALID" 2 "$WORK/17.jsonl"

{ record default 1; record predisabled 1; record reset 1 '{"install_to_xharness_end_seconds": null}'; record default 2; record predisabled 2; record reset 2; } > "$WORK/18.jsonl"
check "installed reset without an install-to-end time" 1 "INVALID" 2 "$WORK/18.jsonl"

# Booted simulators before xharness: reported only, "not recorded" for runs from before the file existed.
{ record default 1 '{"booted_devices_before_xharness": 1}'; record predisabled 1 '{"booted_devices_before_xharness": 1}'; record reset 1 '{"booted_devices_before_xharness": 2}'; record default 2 '{"booted_devices_before_xharness": 1}'; record predisabled 2 '{"booted_devices_before_xharness": 1}'; record reset 2 '{"booted_devices_before_xharness": 1}'; } > "$WORK/20.jsonl"
check "booted simulators before xharness are reported" 0 "CONFIRMED" 2 "$WORK/20.jsonl"
grep -q '^| booted simulators before xharness (reported) | n/a | more than one in 0/2 | more than one in 0/2 | more than one in 1/2 |' "$WORK/summary.md"
triplets "$WORK/21.jsonl"
check "booted simulators not recorded" 0 "CONFIRMED" 2 "$WORK/21.jsonl"
grep -q '^| booted simulators before xharness (reported) | n/a | not recorded | not recorded | not recorded |' "$WORK/summary.md"

triplets "$WORK/19.jsonl"
check "end to end line" 0 "CONFIRMED" 2 "$WORK/19.jsonl"
sed -n 2p "$WORK/summary.md" | grep -q 'end to end median: bug 200 s, control 440 s, reset 300 s'

# Old runs have no reset case: the same triplets with --no-reset-case drop the reset records and column.
check "no-reset-case ignores reset records" 0 "CONFIRMED" 2 "$WORK/19.jsonl" --no-reset-case
sed -n 2p "$WORK/summary.md" | grep -q '^End to end median: bug 200 s, control 440 s$'
if grep -q 'Reset (--reset-simulator' "$WORK/summary.md"; then echo "FAILED: reset column present with --no-reset-case"; exit 1; fi

# Bug and control records alone, without --no-reset-case, are a count error: the reset case is expected.
check "reset expected but absent" 1 "INVALID" 2 "$WORK/1.jsonl"
echo "summary test OK"
