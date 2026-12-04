#!/usr/bin/env bash
# usage: ./repro.sh [pairs-per-leg=6] [stress: true|false=false]
# Builds the app, runs the bug and control legs, and prints the pooled verdict.
set -euo pipefail
cd "$(dirname "$0")"
PAIRS=${1:-6}
STRESS=${2:-false}

dotnet workload install ios --version 11.0.100.1
dotnet tool restore
dotnet build -c Debug
rm -rf results
./scripts/run-all.sh "$PAIRS" "$STRESS" results bin/Debug/net11.0-ios/iossimulator-arm64/WatchdogRepro.app
python3 scripts/assert-and-summarize.py pooled results/summary.md "$PAIRS" results/results.jsonl
