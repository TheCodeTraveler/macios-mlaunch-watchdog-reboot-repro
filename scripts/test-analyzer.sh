#!/usr/bin/env bash
# Feeds the analyzer a console line in the exact format real xharness prints with the timestamp variables set.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DIR=$(mktemp -d)/default-1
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
echo 0 > "$DIR/xharness-exit.txt"
: > "$DIR/sim-log-show.log"
record=$(python3 "$HERE/analyze-iteration.py" "$DIR")
echo "$record"
echo "$record" | jq -e '.install_seen == true and .reboot_before_install == true and .reboot_after_install == false and .simulator_app_running == true' > /dev/null
echo "analyzer test OK"
