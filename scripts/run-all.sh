#!/usr/bin/env bash
# usage: run-all.sh <iterations-per-case> <stress: true|false> <results-dir> <app-path> [reset-case: true|false=true]
# Interleaves the cases so host drift and order effects hit each equally.
# With the reset case, a round runs default, predisabled and reset in an order that rotates each round, so each case goes first once in every 3 rounds.
# Without it, the two cases alternate which goes first every round.
# Every iteration folder gets previous-case.txt, the case that ran before it ("warmup" for the first).
set -u
set -o pipefail
ITERATIONS=$1
STRESS=$2
RESULTS=$3
APP=$4
RESET_CASE=${5:-true}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$RESULTS"
RESULTS=$(cd "$RESULTS" && pwd)
: > "$RESULTS/results.jsonl"

STRESS_FILE="${RUNNER_TEMP:-$RESULTS}/stress.bin"
stress_pids=()
if [ "$STRESS" = true ]; then
  for _ in $(seq $((3 * $(sysctl -n hw.ncpu)))); do
    yes > /dev/null &
    stress_pids+=($!)
  done
  (while true; do dd if=/dev/zero of="$STRESS_FILE" bs=1m count=512 2>/dev/null; rm -f "$STRESS_FILE"; done) &
  stress_pids+=($!)
fi
trap 'kill ${stress_pids[@]+"${stress_pids[@]}"} 2>/dev/null; rm -f "$STRESS_FILE"' EXIT

# Discarded warm-up: the first boot and first mlaunch run on a runner open the simulator app (DeviceHub.app), which would otherwise hit only the first bug iteration.
echo "::group::warm-up (not counted)"
mkdir -p "$RESULTS/warmup"
"$HERE/run-iteration.sh" predisabled 0 "$RESULTS/warmup" "$APP"
for file in harness-error.txt xharness-exit.txt app-ran.txt simulator-app-running.txt settings-hangs.txt; do
  echo "warm-up $file: $(cat "$RESULTS/warmup/predisabled-0/$file" 2>/dev/null || echo missing)"
done
echo "::endgroup::"

# --reset-simulator kills CoreSimulatorService and the simulator app; bring both back so the next case starts as it would without a reset before it.
# Never a harness error: a miss shows in the next iteration's simulator_app_running and the control's pre-disable 'Launching simulator application' count.
reopen_after_reset() {
  local log=$1 pid waited
  echo "$(date +%s) waiting for simctl to respond" >> "$log"
  xcrun simctl list devices > /dev/null 2>&1 &
  pid=$!
  waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 120 ]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null
    echo "$(date +%s) simctl did not respond within 120 s" >> "$log"
  else
    echo "$(date +%s) simctl responded after $waited s" >> "$log"
  fi
  if pgrep -x DevicesTrampoline > /dev/null || pgrep -f "DeviceHub.app" > /dev/null; then
    echo "$(date +%s) simulator app already running" >> "$log"
    return 0
  fi
  echo "$(date +%s) reopening the simulator app" >> "$log"
  open -g -b com.apple.dt.Devices >> "$log" 2>&1
  waited=0
  until pgrep -x DevicesTrampoline > /dev/null || pgrep -f "DeviceHub.app" > /dev/null; do
    if [ "$waited" -ge 60 ]; then
      echo "$(date +%s) simulator app not seen within 60 s" >> "$log"
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  echo "$(date +%s) simulator app seen after $waited s" >> "$log"
  return 0
}

# Opening the simulator app with no device can boot one; the log shows whether it did, and the iterations that follow record their own booted devices.
log_booted_devices() {
  local log=$1
  sleep 10
  { echo "$(date +%s) booted devices after the reopen:"; xcrun simctl list devices booted; } >> "$log" 2>&1
}

previous_case=warmup
for i in $(seq "$ITERATIONS"); do
  if [ "$RESET_CASE" = true ]; then
    case $(( (i - 1) % 3 )) in
      0) cases="default predisabled reset" ;;
      1) cases="predisabled reset default" ;;
      *) cases="reset default predisabled" ;;
    esac
  elif [ $((i % 2)) -eq 1 ]; then
    cases="default predisabled"
  else
    cases="predisabled default"
  fi
  for arm in $cases; do
    echo "::group::$arm iteration $i"
    "$HERE/run-iteration.sh" "$arm" "$i" "$RESULTS" "$APP"
    # In the bug and control cases the install happens before any launch, so a hang there says nothing about the bug: one rerun on a fresh simulator, with the hung folder kept.
    # Not in the reset case: there a missing install is a result of the workaround, and a rerun would add an estimated 45 minutes or more to a shard.
    if [ "$arm" != reset ] && [ ! -f "$RESULTS/$arm-$i/harness-error.txt" ] && ! grep -q "was installed successfully" "$RESULTS/$arm-$i/xharness-console.log" 2>/dev/null; then
      echo "install hang in $arm iteration $i, rerunning once"
      mv "$RESULTS/$arm-$i" "$RESULTS/$arm-$i-install-hang"
      "$HERE/run-iteration.sh" "$arm" "$i" "$RESULTS" "$APP"
      echo 1 > "$RESULTS/$arm-$i/install-hangs.txt"
    fi
    echo "$previous_case" > "$RESULTS/$arm-$i/previous-case.txt"
    previous_case=$arm
    if ! record=$(python3 "$HERE/analyze-iteration.py" "$RESULTS/$arm-$i"); then
      record=$(jq -cn --arg arm "$arm" --argjson iteration "$i" '{arm: $arm, iteration: $iteration, harness_error: "the analyzer failed", runtime: "unknown"}')
    fi
    echo "$record" | tee -a "$RESULTS/results.jsonl"
    if [ "$arm" = reset ]; then
      reopen_after_reset "$RESULTS/reset-$i/after-reset.log"
      log_booted_devices "$RESULTS/reset-$i/after-reset.log"
    fi
    echo "::endgroup::"
  done
done
