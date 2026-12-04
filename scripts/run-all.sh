#!/usr/bin/env bash
# usage: run-all.sh <iterations-per-case> <stress: true|false> <results-dir> <app-path>
# Interleaves the two cases so host drift hits both equally.
set -u
set -o pipefail
ITERATIONS=$1
STRESS=$2
RESULTS=$3
APP=$4
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$RESULTS"
RESULTS=$(cd "$RESULTS" && pwd)
: > "$RESULTS/results.jsonl"

stress_pids=()
if [ "$STRESS" = true ]; then
  for _ in $(seq $((3 * $(sysctl -n hw.ncpu)))); do
    yes > /dev/null &
    stress_pids+=($!)
  done
  (while true; do dd if=/dev/zero of="$RESULTS/stress.bin" bs=1m count=512 2>/dev/null; rm -f "$RESULTS/stress.bin"; done) &
  stress_pids+=($!)
fi
trap 'kill ${stress_pids[@]+"${stress_pids[@]}"} 2>/dev/null; rm -f "$RESULTS/stress.bin"' EXIT

# Discarded warm-up: the first boot and first mlaunch run on a runner open Simulator.app, which would otherwise hit only the first bug iteration.
echo "::group::warm-up (not counted)"
"$HERE/run-iteration.sh" predisabled 0 "$RESULTS/warmup" "$APP"
echo "::endgroup::"

for i in $(seq "$ITERATIONS"); do
  for arm in default predisabled; do
    echo "::group::$arm iteration $i"
    "$HERE/run-iteration.sh" "$arm" "$i" "$RESULTS" "$APP"
    if ! record=$(python3 "$HERE/analyze-iteration.py" "$RESULTS/$arm-$i"); then
      record=$(jq -cn --arg arm "$arm" --argjson iteration "$i" '{arm: $arm, iteration: $iteration, harness_error: "the analyzer failed", runtime: "unknown"}')
    fi
    echo "$record" | tee -a "$RESULTS/results.jsonl"
    echo "::endgroup::"
  done
done
