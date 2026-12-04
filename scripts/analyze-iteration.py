#!/usr/bin/env python3
"""Prints one JSON line describing a run-iteration.sh output directory.

Lost app = all of: no marker file, FBSOpenApplicationServiceErrorDomain code=4 in the xharness/mlaunch output,
and "FBSApplicationLibrary) returned nil" in the simulator log read back after the run.
Any other missing marker is a different launch failure and is counted separately.
"""
import json
import re
import sys
from pathlib import Path

REBOOT_STATES = ("(Shutting Down)", "(Shutdown)", "(Booting)")
LOST_APP_ERROR = "FBSOpenApplicationServiceErrorDomain, code=4"
LOST_APP_LIBRARY_LINE = "FBSApplicationLibrary) returned nil"


def read_text(path):
    return path.read_text(errors="replace") if path.exists() else ""


def read_launch_output(directory):
    parts = [read_text(directory / "xharness-console.log")]
    xharness_dir = directory / "xharness"
    if xharness_dir.exists():
        parts += [read_text(f) for f in sorted(xharness_dir.rglob("*")) if f.is_file()]
    return "\n".join(parts)


def find_reboot_times(samples):
    """Times of samples that show a reboot: a reboot state or a launchd_sim pid that differs from the previous one."""
    reboot_times = []
    previous_pid = None
    for time, state, pid in samples:
        if state in REBOOT_STATES:
            reboot_times.append(time)
        elif pid != "none":
            if previous_pid is not None and pid != previous_pid:
                reboot_times.append(time)
            previous_pid = pid
    return reboot_times


iteration_dir = Path(sys.argv[1])
arm, iteration = iteration_dir.name.rsplit("-", 1)
runtime_file = iteration_dir / "simulator.txt"
runtime = runtime_file.read_text().split()[0] if runtime_file.exists() else "unknown"

error_file = iteration_dir / "harness-error.txt"
if error_file.exists():
    print(json.dumps({"arm": arm, "iteration": int(iteration), "harness_error": error_file.read_text().strip(), "runtime": runtime}))
    sys.exit(0)

launch_output = read_launch_output(iteration_dir)
install_match = re.search(r"\[(\d\d:\d\d:\d\d)\] info: Application '.*' was installed successfully", launch_output)
install_time = install_match.group(1) if install_match else None

samples = []
for line in read_text(iteration_dir / "watch.log").splitlines():
    parts = line.split(" ", 2)
    if len(parts) == 3:
        samples.append((parts[0], parts[1], parts[2]))

reboot_times = find_reboot_times(samples)
reboot_before_install = install_time is not None and any(t < install_time for t in reboot_times)
reboot_after_install = install_time is not None and any(t >= install_time for t in reboot_times)

app_ran = read_text(iteration_dir / "app-ran.txt").strip() == "true"
sim_log = read_text(iteration_dir / "sim-log-show.log")
lost_app = (not app_ran) and LOST_APP_ERROR in launch_output and LOST_APP_LIBRARY_LINE in sim_log

result = {
    "arm": arm,
    "iteration": int(iteration),
    "install_seen": install_time is not None,
    "reboot_before_install": reboot_before_install,
    "reboot_after_install": reboot_after_install,
    "app_ran": app_ran,
    "lost_app": lost_app,
    "other_launch_failure": (not app_ran) and not lost_app,
    "xharness_exit": int(read_text(iteration_dir / "xharness-exit.txt").strip() or -1),
    "runtime": runtime,
}
print(json.dumps(result))
