#!/usr/bin/env python3
"""Prints one JSON line describing a run-iteration.sh output directory."""
import json
import re
import sys
from pathlib import Path

LOST_APP_SIGNATURES = ("FBSApplicationLibrary", "FBSOpenApplicationServiceErrorDomain", "HE0042")

iteration_dir = Path(sys.argv[1])
arm, iteration = iteration_dir.name.rsplit("-", 1)

console = (iteration_dir / "xharness-console.log").read_text(errors="replace")
install_match = re.search(r"\[(\d\d:\d\d:\d\d)\] info: Application '.*' was installed successfully", console)
install_time = install_match.group(1) if install_match else None

samples = []
for line in (iteration_dir / "watch.log").read_text().splitlines():
    parts = line.split(" ", 2)
    if len(parts) == 3:
        samples.append((parts[0], parts[1], parts[2]))

reboot_after_install = False
if install_time:
    before = [pid for time, _, pid in samples if time < install_time and pid != "none"]
    baseline_pid = before[-1] if before else None
    for time, state, pid in samples:
        if time < install_time:
            continue
        if state != "(Booted)" or (baseline_pid and pid not in (baseline_pid, "none")):
            reboot_after_install = True
            break

sim_log = (iteration_dir / "sim-log-stream.log").read_text(errors="replace")
lost_signature_seen = any(signature in console or signature in sim_log for signature in LOST_APP_SIGNATURES)

result = {
    "arm": arm,
    "iteration": int(iteration),
    "install_seen": install_time is not None,
    "reboot_after_install": reboot_after_install,
    "app_ran": (iteration_dir / "app-ran.txt").read_text().strip() == "true",
    "lost_signature_seen": lost_signature_seen,
    "xharness_exit": int((iteration_dir / "xharness-exit.txt").read_text().strip()),
    "runtime": (iteration_dir / "simulator.txt").read_text().split()[0],
}
print(json.dumps(result))
