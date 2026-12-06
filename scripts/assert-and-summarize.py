#!/usr/bin/env python3
"""usage: assert-and-summarize.py [--no-reset-case] <shard|pooled> <summary.md> <expected-per-case> <results.jsonl>...

<expected-per-case> is how many bug, how many control and (unless --no-reset-case) how many reset iterations the given files must hold in total:
ROUNDS_PER_SHARD for one shard, SHARD_COUNT x ROUNDS_PER_SHARD for the pooled run.
--no-reset-case keeps the bug and control cases only: for replays of runs that had no reset case and for local runs without it.

Verdict, exit 0 only for CONFIRMED:
  INVALID        a harness error, a wrong count, an iteration whose install never showed, a missing reboot before the install
                 (every case reboots before it by design) or an installed iteration without its install-to-end time.
  NOT CONFIRMED  an installed bug iteration without the reboot after the install (the watcher's samples and a simctl exit, any code,
                 inside the launch step: xharness's log stream ending), or an installed control iteration with either.
  CONFIRMED      otherwise.
The reset case (xharness's --reset-simulator, a workaround test) is never gated: a harness error in it, a wrong reset count, a missing reboot before
its install or an installed reset iteration without its install-to-end time make the run INVALID, but a reset install that never shows is reported
(a failed reset or a launch timeout during it is a result of the workaround), and so is every reboot or log-stream result in it.
Everything else is reported and never gated: the times, the one-sided Fisher exact p for the reboot split, whether the app ran,
whether its line reached xharness's log-stream file, and every launch outcome (lost app, xharness timeout, other failure).
"""
import json
import statistics
import sys
from collections import Counter
from math import comb
from pathlib import Path

arguments = sys.argv[1:]
reset_enabled = "--no-reset-case" not in arguments
arguments = [argument for argument in arguments if argument != "--no-reset-case"]
mode = arguments[0]
summary_path = Path(arguments[1])
expected_per_case = int(arguments[2])
records = []
for path in arguments[3:]:
    if Path(path).exists():
        records += [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]
if not reset_enabled:
    records = [r for r in records if r["arm"] != "reset"]


def fisher_one_sided(bug_hits, bug_total, control_hits, control_total):
    """P(at least bug_hits of the pooled hits fall in the bug case | both cases equally likely)."""
    total_hits = bug_hits + control_hits
    total = bug_total + control_total
    if total == 0:
        return 1.0
    denominator = comb(total, total_hits)
    return sum(
        comb(bug_total, k) * comb(control_total, total_hits - k)
        for k in range(bug_hits, min(bug_total, total_hits) + 1)
    ) / denominator


harness_errors = [r for r in records if "harness_error" in r]
valid = [r for r in records if "harness_error" not in r]
bug = [r for r in valid if r["arm"] == "default"]
control = [r for r in valid if r["arm"] == "predisabled"]
reset = [r for r in valid if r["arm"] == "reset"]
bug_installed = [r for r in bug if r.get("install_seen")]
control_installed = [r for r in control if r.get("install_seen")]
reset_installed = [r for r in reset if r.get("install_seen")]


def count(group, field):
    return sum(1 for r in group if r.get(field))


def fraction(group, field, of=None):
    of = group if of is None else of
    return f"{count(group, field)}/{len(of)}"


def has_launch_step_simctl_exit(record):
    return record.get("simctl_launch_exits", 0) > 0


def is_bug_rebooted(record):
    return bool(record.get("reboot_after_install")) and has_launch_step_simctl_exit(record)


def is_control_rebooted(record):
    return bool(record.get("reboot_after_install")) or has_launch_step_simctl_exit(record)


def times(group, field):
    return sorted(r[field] for r in group if r.get(field) is not None)


def times_text(group, field):
    values = times(group, field)
    if not values:
        return "no times"
    return f"median {statistics.median(values):.0f}, range {min(values)}-{max(values)}, n {len(values)}"


def median_text(group, field):
    values = times(group, field)
    return f"{statistics.median(values):.0f} s" if values else "n/a"


def load_text(group):
    loads = sorted(r["load_average_1m"] for r in group if r.get("load_average_1m") is not None)
    return f"median {loads[len(loads) // 2]:.0f}, range {loads[0]:.0f}-{loads[-1]:.0f}" if loads else "not recorded"


def of_app_ran(group, field):
    ran = [r for r in group if r.get("app_ran")]
    return fraction(ran, field, ran)


invalid = [f"{r['arm']} iteration {r['iteration']}: {r['harness_error']}" for r in harness_errors]
if expected_per_case < 1:
    invalid.append(f"expected per case is {expected_per_case}; at least 1 is needed")
if len(bug) != expected_per_case or len(control) != expected_per_case:
    invalid.append(f"expected {expected_per_case} bug and {expected_per_case} control iterations, found bug={len(bug)} control={len(control)}")
if reset_enabled and len(reset) != expected_per_case:
    invalid.append(f"expected {expected_per_case} reset iterations, found reset={len(reset)}")
never_installed = [r for r in bug + control if not r.get("install_seen")]
if never_installed:
    invalid.append(f"{len(never_installed)} iteration(s) never installed the app (install still not seen after the one rerun), so they are left out of the reboot checks")
checked_groups = [("bug", bug_installed), ("control", control_installed)] + ([("reset", reset_installed)] if reset_enabled else [])
for label, group in checked_groups:
    without_reboot_before = [r for r in group if not r.get("reboot_before_install")]
    if without_reboot_before:
        invalid.append(f"{label} case: reboot before install in {len(group) - len(without_reboot_before)}/{len(group)}, expected all")
    without_time = [r for r in group if r.get("install_to_xharness_end_seconds") is None]
    if without_time:
        invalid.append(f"{label} case: {len(without_time)} installed iteration(s) without an install-to-xharness-end time")

bug_rebooted = sum(1 for r in bug_installed if is_bug_rebooted(r))
control_rebooted = sum(1 for r in control_installed if is_control_rebooted(r))
not_confirmed = []
if bug_rebooted != len(bug_installed):
    not_confirmed.append(f"bug case: reboot after install (watcher and a simctl exit in the launch step) in {bug_rebooted}/{len(bug_installed)}, expected all")
if control_rebooted != 0:
    not_confirmed.append(f"control case: reboot after install (watcher or a simctl exit in the launch step) in {control_rebooted}/{len(control_installed)}, expected none")

verdict = "INVALID" if invalid else "NOT CONFIRMED" if not_confirmed else "CONFIRMED"
failures = invalid + not_confirmed
detail = {"INVALID": f"INVALID ({len(invalid)} {'error' if len(invalid) == 1 else 'errors'})", "NOT CONFIRMED": f"NOT CONFIRMED ({len(not_confirmed)} failed {'check' if len(not_confirmed) == 1 else 'checks'})"}.get(verdict, verdict)

p_value = fisher_one_sided(bug_rebooted, len(bug_installed), control_rebooted, len(control_installed))
counts = (
    f"reboot after the install in bug {bug_rebooted}/{len(bug_installed)} "
    f"(watcher {fraction(bug_installed, 'reboot_after_install')}, log stream ended {sum(1 for r in bug_installed if has_launch_step_simctl_exit(r))}/{len(bug_installed)}), "
    f"control {control_rebooted}/{len(control_installed)}; "
    f"install to xharness end median {median_text(bug_installed, 'install_to_xharness_end_seconds')} vs {median_text(control_installed, 'install_to_xharness_end_seconds')}; "
    f"one-sided Fisher exact p = {p_value:.2g}"
)
headline = f"**Verdict (pooled): {detail}: {counts}**" if mode == "pooled" else f"Shard {'OK' if verdict == 'CONFIRMED' else f'FAILED ({detail})'}: {counts}"
end_to_end_medians = f"bug {median_text(bug, 'end_to_end_seconds')}, control {median_text(control, 'end_to_end_seconds')}" + (f", reset {median_text(reset, 'end_to_end_seconds')}" if reset_enabled else "")
if reset_enabled:
    reset_ran = [r for r in reset_installed if r.get("app_ran")]
    reset_line = (
        f"Reset case (reported, never gated): reboot during the launch step {count(reset_installed, 'restarted_during_launch_step')}/{len(reset_installed)}, "
        f"log stream ended {sum(1 for r in reset_installed if r.get('log_stream_exit_code') is not None)}/{len(reset_installed)}, "
        f"app's line {count(reset_ran, 'app_line_in_log_stream')}/{len(reset_ran)} where the app ran, "
        f"boot step timed out {count(reset_installed, 'boot_step_timed_out')}/{len(reset_installed)}; end to end median: {end_to_end_medians}"
    )
else:
    reset_line = f"End to end median: {end_to_end_medians}"


def row(check, required, bug_cell, control_cell, reset_cell="n/a"):
    cells = [bug_cell, control_cell] + ([reset_cell] if reset_enabled else [])
    return f"| {check} | {required} | " + " | ".join(str(cell) for cell in cells) + " |"


def reported_row(check, group_bug, group_control, field, group_reset=()):
    return row(f"{check} (reported)", "n/a", fraction(group_bug, field), fraction(group_control, field), fraction(group_reset, field))


def reported_times_row(check, field, groups=None):
    bug_group, control_group, reset_group = groups or (bug, control, reset)
    return row(f"{check}, seconds (reported)", "n/a", times_text(bug_group, field), times_text(control_group, field), times_text(reset_group, field))


def window_row(check, field):
    return reported_row(check, bug_installed, control_installed, field, reset_installed)


def log_stream_exit_text(group):
    codes = sorted(Counter(r["log_stream_exit_code"] for r in group if r.get("log_stream_exit_code") is not None).items())
    ended = sum(count for _, count in codes)
    return f"{ended}/{len(group)}" + (f" ({', '.join(f'{code}: {count}' for code, count in codes)})" if codes else "")


def xharness_lines_text(group):
    fields = ("xharness_watchdogs_not_disabled_lines", "xharness_watchdogs_disabled_lines", "xharness_shutting_down_lines", "xharness_simulator_app_launch_lines")
    return " / ".join(str(sum(r.get(field, 0) for r in group)) for field in fields)


def ran_after_reset_text(group):
    return f"{sum(1 for r in group if r.get('previous_case') == 'reset')}/{len(group)}"


def booted_devices_text(group):
    known = [r["booted_devices_before_xharness"] for r in group if r.get("booted_devices_before_xharness") is not None]
    if not known:
        return "not recorded"
    return f"more than one in {sum(1 for value in known if value > 1)}/{len(known)}"


runtimes = sorted({r["runtime"] for r in records})
lines = [
    headline,
    reset_line,
    "",
    "| Check | Required | Bug (default) | Control (predisabled) |" + (" Reset (--reset-simulator, reported) |" if reset_enabled else ""),
    "|---|---|---|" + ("---|---|" if reset_enabled else "---|"),
    row("iterations", expected_per_case, len(bug), len(control), len(reset)),
    row("reboot before install", "all", fraction(bug_installed, "reboot_before_install"), fraction(control_installed, "reboot_before_install"), fraction(reset_installed, "reboot_before_install")),
    row("reboot after install, watcher samples", "bug all, control none", fraction(bug_installed, "reboot_after_install"), fraction(control_installed, "reboot_after_install"), fraction(reset_installed, "reboot_after_install")),
    row("log stream's simctl exit during the launch step (any code)", "bug all, control none",
        f"{sum(1 for r in bug_installed if has_launch_step_simctl_exit(r))}/{len(bug_installed)}", f"{sum(1 for r in control_installed if has_launch_step_simctl_exit(r))}/{len(control_installed)}",
        f"{sum(1 for r in reset_installed if has_launch_step_simctl_exit(r))}/{len(reset_installed)}"),
    row("install to xharness end, seconds (reported)", "n/a", times_text(bug_installed, "install_to_xharness_end_seconds"), times_text(control_installed, "install_to_xharness_end_seconds"), times_text(reset_installed, "install_to_xharness_end_seconds")),
    row("launch step, seconds (reported)", "n/a", times_text(bug_installed, "launch_step_seconds"), times_text(control_installed, "launch_step_seconds"), times_text(reset_installed, "launch_step_seconds")),
    row("install to the log stream's simctl exit, seconds (reported)", "n/a", times_text(bug_installed, "install_to_log_stream_exit_seconds"), times_text(control_installed, "install_to_log_stream_exit_seconds"), times_text(reset_installed, "install_to_log_stream_exit_seconds")),
    reported_row("app ran", bug, control, "app_ran", reset),
    row("app's line in xharness's log-stream file, of the iterations where the app ran (reported)", "n/a", of_app_ran(bug, "app_line_in_log_stream"), of_app_ran(control, "app_line_in_log_stream"), of_app_ran(reset, "app_line_in_log_stream")),
    reported_row("lost app", bug, control, "lost_app", reset),
    reported_row("lost app (sim log incomplete)", bug, control, "lost_app_sim_log_incomplete", reset),
    reported_row("xharness timeout", bug, control, "xharness_timeout", reset),
    reported_row("other launch failure", bug, control, "other_launch_failure", reset),
    reported_row("simulator app (DeviceHub.app or Simulator.app) running before xharness", bug, control, "simulator_app_running", reset),
    row("booted simulators before xharness (reported)", "n/a", booted_devices_text(bug), booted_devices_text(control), booted_devices_text(reset)),
    row("pre-disable mlaunch lines 'watchdogs are not disabled' / 'Successfully disabled simulator watchdogs' / 'Launching simulator application' (reported)", "n/a", "n/a",
        f"{sum(r.get('predisable_not_disabled_lines', 0) for r in control)} / {sum(r.get('predisable_disabled_lines', 0) for r in control)} / {sum(r.get('predisable_simulator_app_launch_lines', 0) for r in control)}", "n/a"),
    reported_row("shutdown or reboot after the launch step", bug, control, "late_shutdown_after_launch_step", reset),
    row("install not seen and the iteration was rerun once (reported)", "n/a", fraction(bug, "install_hangs"), fraction(control, "install_hangs"), fraction(reset, "install_hangs")),
    row("install never seen, after the rerun in the bug and control cases (INVALID for those, reported for reset)", "none in bug and control",
        f"{len(bug) - len(bug_installed)}/{len(bug)}", f"{len(control) - len(control_installed)}/{len(control)}", f"{len(reset) - len(reset_installed)}/{len(reset)}"),
    row("Settings launch hung (reported)", "n/a", fraction(bug, "settings_hangs"), fraction(control, "settings_hangs"), fraction(reset, "settings_hangs")),
    window_row("simulator booted at the install", "booted_at_install"),
    window_row("simulator restarted between the install and the launch step", "restarted_between_install_and_launch_step"),
    window_row("simulator booted at 'Launching the app'", "booted_at_launch_step"),
    window_row("simulator restarted during the launch step", "restarted_during_launch_step"),
    window_row("simulator down after the launch step, before xharness's end", "down_after_launch_step_before_xharness_end"),
    row("log stream's first simctl exit before the launch's mlaunch exit, with its codes (reported)", "n/a", log_stream_exit_text(bug_installed), log_stream_exit_text(control_installed), log_stream_exit_text(reset_installed)),
    row("mlaunch lines in xharness's output: 'watchdogs are not disabled' / 'Successfully disabled simulator watchdogs' / 'Shutting down simulator' / 'Launching simulator application' (reported)", "n/a",
        xharness_lines_text(bug), xharness_lines_text(control), xharness_lines_text(reset)),
    *([reported_times_row("reset step", "reset_step_seconds"), reported_row("reset failed", bug, control, "reset_failed", reset)] if reset_enabled else []),
    reported_times_row("install step", "install_step_seconds"),
    *([reported_times_row("xharness's boot step (30 s limit)", "boot_step_seconds"), reported_row("xharness's boot step timed out", bug, control, "boot_step_timed_out", reset)] if reset_enabled else []),
    reported_times_row("second boot step (the control's is its watchdog step)", "second_boot_step_seconds"),
    reported_times_row("xharness run", "xharness_run_seconds"),
    reported_times_row("end to end (the control's includes its watchdog step; compare reset against bug only)", "end_to_end_seconds"),
    *([row("ran right after a reset iteration (reported)", "n/a", ran_after_reset_text(bug), ran_after_reset_text(control), ran_after_reset_text(reset))] if reset_enabled else []),
    row("1-minute load average before xharness (reported)", "n/a", load_text(bug), load_text(control), load_text(reset)),
    "",
    f"Runtime: {', '.join(runtimes)}",
]
if failures:
    lines += ["", f"**{verdict}**", ""] + [f"- {failure}" for failure in failures]
summary_path.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(0 if verdict == "CONFIRMED" else 1)
