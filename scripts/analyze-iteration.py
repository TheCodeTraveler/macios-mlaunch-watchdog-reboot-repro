#!/usr/bin/env python3
"""Prints one JSON line describing a run-iteration.sh output directory.

The claim measured here is the reboot after the install and its time cost; a lost app is only reported.
Lost app = all of: no marker file, FBSOpenApplicationServiceErrorDomain code=4 in the xharness/mlaunch output,
and 'FBSApplicationLibrary) returned nil for "com.example.watchdogrepro"' in the simulator log read back after the run.
The sim log is a narrow query; when it did not finish, no-marker + code=4 is "lost app (sim log incomplete)".
An xharness timeout (its own --timeout, "Run timed out after", or the script's deadline) is its own outcome. Any other missing marker is a different launch failure.
The reboot-after-install check covers install through the end of the xharness run only; a reboot or shutdown after that is reported in late_shutdown_after_launch_step.
Times are epoch seconds; the xharness [HH:MM:SS] console lines are placed on the day of the start epoch (+1 day past midnight).
Times reported per iteration: install_to_xharness_end_seconds (install line to the end of xharness), launch_step_seconds
('Launching the app' to mlaunch's exit) and install_to_log_stream_exit_seconds (install line to the first simctl exit, any code, in the launch step).
app_line_in_log_stream is true when xharness's log-stream file holds the line the app prints at start.

Three cases: default (the bug), predisabled (the control) and reset (xharness's --reset-simulator, a workaround test that is only reported).
The gate reads the fields above; everything below is reported and never gated.
Watcher windows, split at the install line, 'Launching the app' and mlaunch's exit after it (the console clock), because in the reset case
the simulator goes down and boots between the install and the launch step, and xharness's cleanup shuts it down before xharness ends:
booted_at_install, restarted_between_install_and_launch_step, booted_at_launch_step, restarted_during_launch_step, down_after_launch_step_before_xharness_end.
A restart in a window is a shutdown sample after a sample where the simulator was up, or a launchd_sim pid that differs from the last one seen.
A (Booting) sample alone does not count, so a reset simulator that is still finishing its boot is not called rebooted.
log_stream_exit_code is the first simctl exit from 'Scanning log stream for' to the launch's mlaunch exit; it starts before 'Launching the app'
because a boot step that timed out can make the log stream fail first (exit 149).
The xharness_*_lines fields count mlaunch's own lines in xharness's console, which carry them only when xharness runs mlaunch with -v -v (the reset case's boot step).
Step times: reset_step_seconds, install_step_seconds, boot_step_seconds, second_boot_step_seconds, settings_step_seconds, xharness_run_seconds.
end_to_end_seconds: control = second_boot_step_seconds + xharness_run_seconds (its watchdog step runs before xharness); default and reset = xharness_run_seconds
(the reset is inside xharness). The harness's plain reboot and the Settings check are left out. Only reset against default is like for like.
previous_case is the case that ran right before this iteration, from previous-case.txt.
booted_devices_before_xharness is how many simulators were booted just before xharness started (the iteration's own plus any stray one), from
booted-devices-before-xharness.txt; null when the file is missing (runs from before it was written). Reported only.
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
APP_LOG_STREAM_FILE = "xharness/WatchdogRepro.log"
APP_STARTED_LINE = "WATCHDOG_REPRO_APP_STARTED"
LAUNCHING_APP_LINE = "Launching the app"
MLAUNCH_EXITED_LINE = "Process mlaunch exited"
WATCHDOGS_NOT_DISABLED_LINE = "watchdogs are not disabled"
WATCHDOGS_DISABLED_LINE = "Successfully disabled simulator watchdogs"
SHUTTING_DOWN_LINE = "Shutting down simulator"
SIMULATOR_APP_LAUNCH_LINE = "Launching simulator application"
DOWN_STATES = ("(Shutting Down)", "(Shutdown)")
SCANNING_LOG_STREAM_LINE = "Scanning log stream for"
# xharness spells it "Reseting" in its own log.
RESET_STARTED_LINE = "Reseting simulator"
RESET_FINISHED_LINE = "Simulator reset finished"
RESET_FAILED_LINE = "Failed to reset simulator"
INSTALL_STARTED_LINE = "Installing application '"
INSTALL_FINISHED_LINE = "was installed successfully"
BOOT_STARTED_LINE = "Booting simulator '"
BOOT_FAILED_LINE = "Failed to boot the simulator"


def read_text(path):
    return path.read_text(errors="replace") if path.exists() else ""


def read_launch_output(directory):
    parts = [read_text(directory / "xharness-console.log")]
    xharness_dir = directory / "xharness"
    if xharness_dir.exists():
        parts += [read_text(f) for f in sorted(xharness_dir.rglob("*")) if f.is_file()]
    return "\n".join(parts)


def console_clock_epoch(clock_time, start_epoch):
    start = datetime.fromtimestamp(start_epoch)
    hours, minutes, seconds = (int(part) for part in clock_time.split(":"))
    candidate = start.replace(hour=hours, minute=minutes, second=seconds, microsecond=0)
    if candidate.timestamp() < int(start_epoch):
        candidate += timedelta(days=1)
    return int(candidate.timestamp())


def line_epoch(line, start_epoch):
    match = re.match(r"\[(\d\d:\d\d:\d\d)\]", line)
    return console_clock_epoch(match.group(1), start_epoch) if match and start_epoch is not None else None


def read_launch_section(console, start_epoch):
    """The console from 'Launching the app' to the next mlaunch exit: the simulator going away under the launch shows here.

    Returns the number of simctl exits (any code) in it, the epoch of the launch line, of mlaunch's exit and of the first simctl exit.
    xharness's log stream is its only simctl process in this window; it ends with 137 or 143 when killed and with 89 when the reboot cancels its start.
    Stopping at mlaunch's exit leaves out the exits that come from xharness's own teardown."""
    lines = console.splitlines()
    launch_index = next((i for i, line in enumerate(lines) if LAUNCHING_APP_LINE in line), None)
    if launch_index is None:
        return 0, None, None, None
    exit_index = next((i for i in range(launch_index, len(lines)) if MLAUNCH_EXITED_LINE in lines[i]), len(lines))
    simctl_exit_lines = [line for line in lines[launch_index:exit_index] if re.search(r"Process simctl exited with \d+", line)]
    launch_epoch = line_epoch(lines[launch_index], start_epoch)
    exit_epoch = line_epoch(lines[exit_index], start_epoch) if exit_index < len(lines) else None
    first_simctl_exit_epoch = line_epoch(simctl_exit_lines[0], start_epoch) if simctl_exit_lines else None
    return len(simctl_exit_lines), launch_epoch, exit_epoch, first_simctl_exit_epoch


def parse_steps(text):
    steps = []
    for line in text.splitlines():
        epoch, _, step = line.partition(" ")
        if epoch.isdigit() and step:
            steps.append((int(epoch), step))
    return steps


def step_seconds(steps, start_step, end_step):
    """From the last start_step to the first end_step at or after it."""
    starts = [epoch for epoch, step in steps if step == start_step]
    if not starts:
        return None
    ends = [epoch for epoch, step in steps if step == end_step and epoch >= starts[-1]]
    return ends[0] - starts[-1] if ends else None


def console_span_seconds(lines, start_marker, end_markers, start_epoch):
    """From the first console line with start_marker to the next line with any of end_markers."""
    start_index = next((i for i, line in enumerate(lines) if start_marker in line), None)
    if start_index is None:
        return None
    end_index = next((i for i in range(start_index, len(lines)) if any(marker in lines[i] for marker in end_markers)), None)
    if end_index is None:
        return None
    return seconds_between(line_epoch(lines[start_index], start_epoch), line_epoch(lines[end_index], start_epoch))


def read_log_stream_exit_code(lines):
    """The first simctl exit between 'Scanning log stream for' and the launch's mlaunch exit, or None."""
    scan_index = next((i for i, line in enumerate(lines) if SCANNING_LOG_STREAM_LINE in line), None)
    launch_index = next((i for i, line in enumerate(lines) if LAUNCHING_APP_LINE in line), None)
    if scan_index is None or launch_index is None:
        return None
    exit_index = next((i for i in range(launch_index, len(lines)) if MLAUNCH_EXITED_LINE in lines[i]), len(lines))
    for line in lines[scan_index:exit_index]:
        match = re.search(r"Process simctl exited with (\d+)", line)
        if match:
            return int(match.group(1))
    return None


def seed_before(samples, before, baseline_pid):
    """The last pid seen and whether the simulator was up, from the samples before `before`."""
    pid, was_up = baseline_pid, True
    for time, state, sample_pid in samples:
        if time >= before:
            break
        was_up = sample_pid != "none" and state not in DOWN_STATES
        if sample_pid != "none":
            pid = sample_pid
    return pid, was_up


def find_restarts(samples, start, end, baseline_pid):
    """Times in [start, end) of a down state after the simulator was up, or of a launchd_sim pid that replaces an earlier one."""
    previous_pid, was_up = seed_before(samples, start, baseline_pid)
    restarts = []
    for time, state, pid in samples:
        if time < start or time >= end:
            continue
        if (was_up and state in DOWN_STATES) or (pid != "none" and previous_pid is not None and pid != previous_pid):
            restarts.append(time)
        was_up = pid != "none" and state not in DOWN_STATES
        if pid != "none":
            previous_pid = pid
    return restarts


def is_booted_at(samples, moment):
    earlier = [sample for sample in samples if sample[0] <= moment]
    return bool(earlier) and earlier[-1][1] == "(Booted)" and earlier[-1][2] != "none"


def seconds_between(earlier, later):
    return later - earlier if earlier is not None and later is not None else None


def find_reboot_times(samples, baseline_pid=None):
    """Times of samples that show a reboot: a reboot state or a launchd_sim pid that differs from the previous one.

    baseline_pid is the pid read before the second boot, so a reboot that fell between watcher samples still shows as a new pid."""
    reboot_times = []
    previous_pid = baseline_pid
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
install_time = console_clock_epoch(install_match.group(1), start_epoch) if install_match and start_epoch is not None else None

samples = []
for line in read_text(iteration_dir / "watch.log").splitlines():
    epoch_and_rest = line.split(" ", 1)
    if len(epoch_and_rest) == 2 and epoch_and_rest[0].isdigit() and " " in epoch_and_rest[1]:
        state, pid = epoch_and_rest[1].rsplit(" ", 1)
        samples.append((int(epoch_and_rest[0]), state, pid))

end_text = read_text(iteration_dir / "xharness-end-epoch.txt").strip()
end_epoch = int(end_text) if end_text.isdigit() else None

baseline_pid = read_text(iteration_dir / "baseline-pid.txt").strip() or None
launch_simctl_exits, launch_epoch, mlaunch_exit_epoch, first_simctl_exit_epoch = read_launch_section(read_text(iteration_dir / "xharness-console.log"), start_epoch)
reboot_times = find_reboot_times(samples, baseline_pid)
reboot_before_install = install_time is not None and any(t < install_time for t in reboot_times)
reboot_after_install = install_time is not None and any(
    t >= install_time and (end_epoch is None or t <= end_epoch) for t in reboot_times
)
late_shutdown_after_launch_step = end_epoch is not None and any(t > end_epoch for t in reboot_times)

console_lines = read_text(iteration_dir / "xharness-console.log").splitlines()
steps = parse_steps(read_text(iteration_dir / "steps.log"))
window_start_known = install_time is not None and launch_epoch is not None and mlaunch_exit_epoch is not None
if window_start_known:
    restarted_between_install_and_launch_step = bool(find_restarts(samples, install_time, launch_epoch, baseline_pid))
    restarted_during_launch_step = bool(find_restarts(samples, launch_epoch, mlaunch_exit_epoch + 1, baseline_pid))
    down_after_launch_step_before_xharness_end = end_epoch is not None and bool(find_restarts(samples, mlaunch_exit_epoch + 1, end_epoch + 1, baseline_pid))
else:
    restarted_between_install_and_launch_step = restarted_during_launch_step = down_after_launch_step_before_xharness_end = None
booted_at_install = is_booted_at(samples, install_time) if install_time is not None else None
booted_at_launch_step = is_booted_at(samples, launch_epoch) if launch_epoch is not None else None

xharness_run_seconds = seconds_between(start_epoch, end_epoch)
second_boot_step_seconds = (
    step_seconds(steps, "pre-disable mlaunch start", "boot after the pre-disable reboot finished")
    if arm == "predisabled"
    else step_seconds(steps, "shutdown for the second boot", "boot finished")
)
if arm == "predisabled":
    end_to_end_seconds = second_boot_step_seconds + xharness_run_seconds if second_boot_step_seconds is not None and xharness_run_seconds is not None else None
else:
    end_to_end_seconds = xharness_run_seconds
reset_step_seconds = console_span_seconds(console_lines, RESET_STARTED_LINE, (RESET_FINISHED_LINE, RESET_FAILED_LINE), start_epoch)
previous_case = read_text(iteration_dir / "previous-case.txt").strip() or None

booted_devices_path = iteration_dir / "booted-devices-before-xharness.txt"
booted_devices_before_xharness = read_text(booted_devices_path).count("(Booted)") if booted_devices_path.exists() else None

load_match = re.search(r"load averages?: ([\d.]+)", read_text(iteration_dir / "load-average.txt"))
load_average_1m = float(load_match.group(1)) if load_match else None
hangs_text = read_text(iteration_dir / "settings-hangs.txt").strip()
settings_hangs = int(hangs_text) if hangs_text.isdigit() else 0
install_hangs_text = read_text(iteration_dir / "install-hangs.txt").strip()
install_hangs = int(install_hangs_text) if install_hangs_text.isdigit() else 0
predisable_log = read_text(iteration_dir / "predisable-mlaunch.log")
console_text = "\n".join(console_lines)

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
    "install_hangs": install_hangs,
    "simctl_launch_exits": launch_simctl_exits,
    "install_to_xharness_end_seconds": seconds_between(install_time, end_epoch),
    "launch_step_seconds": seconds_between(launch_epoch, mlaunch_exit_epoch),
    "install_to_log_stream_exit_seconds": seconds_between(install_time, first_simctl_exit_epoch),
    "app_line_in_log_stream": APP_STARTED_LINE in read_text(iteration_dir / APP_LOG_STREAM_FILE),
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
    "restarted_between_install_and_launch_step": restarted_between_install_and_launch_step,
    "restarted_during_launch_step": restarted_during_launch_step,
    "down_after_launch_step_before_xharness_end": down_after_launch_step_before_xharness_end,
    "booted_at_install": booted_at_install,
    "booted_at_launch_step": booted_at_launch_step,
    "log_stream_exit_code": read_log_stream_exit_code(console_lines),
    "xharness_watchdogs_not_disabled_lines": console_text.count(WATCHDOGS_NOT_DISABLED_LINE),
    "xharness_watchdogs_disabled_lines": console_text.count(WATCHDOGS_DISABLED_LINE),
    "xharness_shutting_down_lines": console_text.count(SHUTTING_DOWN_LINE),
    "xharness_simulator_app_launch_lines": console_text.count(SIMULATOR_APP_LAUNCH_LINE),
    "predisable_simulator_app_launch_lines": predisable_log.count(SIMULATOR_APP_LAUNCH_LINE),
    "reset_step_seconds": reset_step_seconds,
    "reset_failed": RESET_FAILED_LINE in console_text,
    "install_step_seconds": console_span_seconds(console_lines, INSTALL_STARTED_LINE, (INSTALL_FINISHED_LINE,), start_epoch),
    "boot_step_seconds": console_span_seconds(console_lines, BOOT_STARTED_LINE, (MLAUNCH_EXITED_LINE,), start_epoch),
    "boot_step_timed_out": BOOT_FAILED_LINE in console_text,
    "second_boot_step_seconds": second_boot_step_seconds,
    "settings_step_seconds": step_seconds(steps, "launch Settings", "Settings closed"),
    "xharness_run_seconds": xharness_run_seconds,
    "end_to_end_seconds": end_to_end_seconds,
    "previous_case": previous_case,
    "booted_devices_before_xharness": booted_devices_before_xharness,
    "runtime": runtime,
}
print(json.dumps(result))
