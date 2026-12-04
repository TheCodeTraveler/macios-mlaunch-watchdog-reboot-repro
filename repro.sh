#!/usr/bin/env bash
# usage: ./repro.sh [pairs-per-case=6] [stress: true|false=false]
# Builds the app, runs the bug and control cases, and prints the pooled verdict.
set -euo pipefail
cd "$(dirname "$0")"
PAIRS=${1:-6}
STRESS=${2:-false}

if ! dotnet workload list | grep -q '^ios '; then
  dotnet workload install ios --version 11.0.100.1
fi
dotnet tool restore
dotnet xharness version
jq -r '.tools["microsoft.dotnet.xharness.cli"].version' .config/dotnet-tools.json | xargs -I{} "$HOME/.nuget/packages/microsoft.dotnet.xharness.cli/{}/runtimes/any/native/mlaunch/bin/mlaunch" --version
dotnet build -c Debug
rm -rf results
./scripts/run-all.sh "$PAIRS" "$STRESS" results bin/Debug/net11.0-ios/iossimulator-arm64/WatchdogRepro.app
python3 scripts/assert-and-summarize.py pooled results/summary.md "$PAIRS" results/results.jsonl
