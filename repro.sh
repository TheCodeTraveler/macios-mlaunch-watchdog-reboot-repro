#!/usr/bin/env bash
# usage: ./repro.sh [rounds=3] [stress: true|false=false] [reset: true|false=false]
# Builds the app, runs the bug and control cases (and the reset case when the third argument is true), and prints the pooled verdict.
# The reset case is off by default: xharness's --reset-simulator kills CoreSimulatorService and the simulator app on the developer's Mac.
set -euo pipefail
cd "$(dirname "$0")"
ROUNDS=${1:-3}
STRESS=${2:-false}
RESET=${3:-false}
summary_flags=()
[ "$RESET" = true ] || summary_flags=(--no-reset-case)

if ! dotnet workload list | grep -q '^ios '; then
  dotnet workload install ios --version 11.0.100.1
fi
dotnet tool restore
dotnet xharness version
jq -r '.tools["microsoft.dotnet.xharness.cli"].version' .config/dotnet-tools.json | xargs -I{} "$HOME/.nuget/packages/microsoft.dotnet.xharness.cli/{}/runtimes/any/native/mlaunch/bin/mlaunch" --version
dotnet build -c Debug
rm -rf results
./scripts/run-all.sh "$ROUNDS" "$STRESS" results bin/Debug/net11.0-ios/iossimulator-arm64/WatchdogRepro.app "$RESET"
python3 scripts/assert-and-summarize.py ${summary_flags[@]+"${summary_flags[@]}"} pooled results/summary.md "$ROUNDS" results/results.jsonl
