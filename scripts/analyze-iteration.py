#!/usr/bin/env python3
"""Prints one JSON line describing a run-iteration.sh output directory.

Lost app = all of: no marker file, FBSOpenApplicationServiceErrorDomain code=4 in the xharness/mlaunch output,
and 'FBSApplicationLibrary) returned nil for "com.example.watchdogrepro"' in the simulator log read back after the run.
The sim log is a narrow query; when it did not finish, no-marker + code=4 is "lost app (sim log incomplete)".
An xharness timeout (its own --timeout, "Run timed out after", or the script's deadline) is its own outcome. Any other missing marker is a different launch failure.
The reboot-after-install check covers install through the end of the xharness run only; a reboot or shutdown after that is reported in late_shutdown_after_launch_step.
Times are epoch seconds; the xharness [HH:MM:SS] install line is placed on the day of the start epoch (+1 day past midnight).
"""
import json
import re
import sys
from datetime import datetime, timedelta
from pathlib import Path

REBOOT_STATES = ("(Shutting Down)", "(Shutdown)", "(Booting)")
LOST_APP_ERROR = "FBSOpenApplicationServiceErrorDomain, code=4"
LOST_APP_LIBRARY_LINE = 'FBSApplicationLibrary) returned nil for "com.example.watchdogrepro"'
XHARNESS_SCRIPT_DEADLINE_EXIT_CODE = 124
XHARNESS_TIMED_OUT_LINE = "Run timed out after"
XHARNESS_LAUNCH_TIMEOUT_EXIT_CODE = 90
XHARNESS_LAUNCH_TIMED_OUT_LINE = "failed to launch in time"
WATCHDOGS_NOT_DISABLED_LINE = "watchdogs are not disabled"
WATCHDOGS_DISABLED_LINE = "Successfully disabled simulator watchdogs"


def read_text(path):
    return path.read_text(errors="replace") if path.exists() else ""


def read_launch_output(directory):
    parts = [read_text(directory / "xharness-console.log")]
    xharness_dir = directory / "xharness"
    if xharness_dir.exists():
        parts += [read_text(f) for f in sorted(xharness_dir.rglob("*")) if f.is_file()]
    return "\n".join(parts)


def install_epoch(clock_time, start_epoch):
    start = datetime.fromtimestamp(start_epoch)
    hours, minutes, seconds = (int(part) for part in clock_time.split(":"))
    candidate = start.replace(hour=hours, minute=minutes, second=seconds, microsecond=0)
    if candidate.timestamp() < int(start_epoch):
        candidate += timedelta(days=1)
    return int(candidate.timestamp())


def find_reboot_times(samples):
    """Times of samples that show a reboot: a reboot state or a launchd_sim pid that differs from the previous one."""
    reboot_times = []
    previous_pid = None
    for time, state, pid in samples:
        if state in REBOOT_STATES:
            reboot_times.append(time)
        elif pid != "none" and previous_pid is not None and pid != previous_pid:
            reboot_times.append(time)
        if pid != "none":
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
start_text = read_text(iteration_dir / "xharness-start-epoch.txt").strip()
start_epoch = int(start_text) if start_text.isdigit() else None
install_match = re.search(r"\[(\d\d:\d\d:\d\d)\] info: Application '.*' was installed successfully", launch_output)
install_time = install_epoch(install_match.group(1), start_epoch) if install_match and start_epoch is not None else None

samples = []
for line in read_text(iteration_dir / "watch.log").splitlines():
    epoch_and_rest = line.split(" ", 1)
    if len(epoch_and_rest) == 2 and epoch_and_rest[0].isdigit() and " " in epoch_and_rest[1]:
        state, pid = epoch_and_rest[1].rsplit(" ", 1)
        samples.append((int(epoch_and_rest[0]), state, pid))

end_text = read_text(iteration_dir / "xharness-end-epoch.txt").strip()
end_epoch = int(end_text) if end_text.isdigit() else None

reboot_times = find_reboot_times(samples)
reboot_before_install = install_time is not None and any(t < install_time for t in reboot_times)
reboot_after_install = install_time is not None and any(
    t >= install_time and (end_epoch is None or t <= end_epoch) for t in reboot_times
)
late_shutdown_after_launch_step = end_epoch is not None and any(t > end_epoch for t in reboot_times)

load_match = re.search(r"load averages?: ([\d.]+)", read_text(iteration_dir / "load-average.txt"))
load_average_1m = float(load_match.group(1)) if load_match else None
hangs_text = read_text(iteration_dir / "settings-hangs.txt").strip()
settings_hangs = int(hangs_text) if hangs_text.isdigit() else 0
predisable_log = read_text(iteration_dir / "predisable-mlaunch.log")

app_ran = read_text(iteration_dir / "app-ran.txt").strip() == "true"
sim_log = read_text(iteration_dir / "sim-log-show.log")
sim_log_complete = read_text(iteration_dir / "sim-log-complete.txt").strip() == "true"
xharness_exit = int(read_text(iteration_dir / "xharness-exit.txt").strip() or -1)
no_marker_code_4 = (not app_ran) and LOST_APP_ERROR in launch_output
lost_app = no_marker_code_4 and LOST_APP_LIBRARY_LINE in sim_log
lost_app_sim_log_incomplete = no_marker_code_4 and not lost_app and not sim_log_complete
xharness_timeout = (not app_ran) and not lost_app and not lost_app_sim_log_incomplete and (
    xharness_exit in (XHARNESS_SCRIPT_DEADLINE_EXIT_CODE, XHARNESS_LAUNCH_TIMEOUT_EXIT_CODE)
    or XHARNESS_TIMED_OUT_LINE in launch_output
    or XHARNESS_LAUNCH_TIMED_OUT_LINE in launch_output
)

result = {
    "arm": arm,
    "iteration": int(iteration),
    "install_seen": install_time is not None,
    "reboot_before_install": reboot_before_install,
    "reboot_after_install": reboot_after_install,
    "late_shutdown_after_launch_step": late_shutdown_after_launch_step,
    "settings_hangs": settings_hangs,
    "load_average_1m": load_average_1m,
    "simulator_app_running": read_text(iteration_dir / "simulator-app-running.txt").strip() == "true",
    "app_ran": app_ran,
    "lost_app": lost_app,
    "lost_app_sim_log_incomplete": lost_app_sim_log_incomplete,
    "xharness_timeout": xharness_timeout,
    "other_launch_failure": (not app_ran) and not (lost_app or lost_app_sim_log_incomplete or xharness_timeout),
    "xharness_exit": xharness_exit,
    "predisable_not_disabled_lines": predisable_log.count(WATCHDOGS_NOT_DISABLED_LINE),
    "predisable_disabled_lines": predisable_log.count(WATCHDOGS_DISABLED_LINE),
    "runtime": runtime,
}
print(json.dumps(result))
