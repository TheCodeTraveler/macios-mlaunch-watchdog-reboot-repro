#!/usr/bin/env python3
"""usage: assert-and-summarize.py <shard|pooled> <summary.md> <expected-pairs> <results.jsonl>...

<expected-pairs> is how many bug and how many control iterations the given files must hold in total:
PAIRS_PER_SHARD for one shard, 8 x PAIRS_PER_SHARD per load level, 16 x PAIRS_PER_SHARD for both levels.
shard:  fails on harness errors, wrong counts, the reboot checks and a dirty control.
pooled: also gates on the lost-app symptom: at least MIN_LOST_BUG_ITERATIONS in the bug case and none in the control,
        and reports the one-sided Fisher exact p. The headline names the condition that decided the verdict.
"""
import json
import sys
from math import comb
from pathlib import Path

MIN_LOST_BUG_ITERATIONS = 5

mode = sys.argv[1]
summary_path = Path(sys.argv[2])
expected_pairs = int(sys.argv[3])
records = []
for path in sys.argv[4:]:
    if Path(path).exists():
        records += [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]


def fisher_one_sided(bug_lost, bug_total, control_lost, control_total):
    """P(at least bug_lost lost apps in the bug case | pooled losses, both cases equally likely)."""
    total_lost = bug_lost + control_lost
    total = bug_total + control_total
    denominator = comb(total, total_lost)
    return sum(
        comb(bug_total, k) * comb(control_total, total_lost - k)
        for k in range(bug_lost, min(bug_total, total_lost) + 1)
    ) / denominator


harness_errors = [r for r in records if "harness_error" in r]
valid = [r for r in records if "harness_error" not in r]
bug = [r for r in valid if r["arm"] == "default"]
control = [r for r in valid if r["arm"] == "predisabled"]


def count(group, field):
    return sum(r.get(field, False) for r in group)


bug_reboots = count(bug, "reboot_after_install")
bug_reboots_before = count(bug, "reboot_before_install")
control_reboots_after = count(control, "reboot_after_install")
control_reboots_before = count(control, "reboot_before_install")
bug_simulator_app = count(bug, "simulator_app_running")
control_simulator_app = count(control, "simulator_app_running")
bug_lost = count(bug, "lost_app")
control_lost = count(control, "lost_app")
bug_incomplete = count(bug, "lost_app_sim_log_incomplete")
control_incomplete = count(control, "lost_app_sim_log_incomplete")
bug_timeouts = count(bug, "xharness_timeout")
control_timeouts = count(control, "xharness_timeout")
bug_other = count(bug, "other_launch_failure")
control_other = count(control, "other_launch_failure")
control_not_disabled = count(control, "predisable_not_disabled_lines")
control_disabled = count(control, "predisable_disabled_lines")
bug_late_shutdown = count(bug, "late_shutdown_after_launch_step")
control_late_shutdown = count(control, "late_shutdown_after_launch_step")
bug_settings_hangs = count(bug, "settings_hangs")
control_settings_hangs = count(control, "settings_hangs")


def load_text(group):
    loads = sorted(r["load_average_1m"] for r in group if r.get("load_average_1m") is not None)
    return f"median {loads[len(loads) // 2]:.0f}, range {loads[0]:.0f}-{loads[-1]:.0f}" if loads else "not recorded"


invalid = [f"{r['arm']} iteration {r['iteration']}: {r['harness_error']}" for r in harness_errors]
if len(bug) != expected_pairs or len(control) != expected_pairs:
    invalid.append(f"expected {expected_pairs} bug and {expected_pairs} control iterations, found bug={len(bug)} control={len(control)}")
if any(not r["install_seen"] for r in valid):
    invalid.append("an iteration never installed the app, so its reboot checks are vacuous")
if bug_reboots != len(bug):
    invalid.append(f"bug case: reboot after install in {bug_reboots}/{len(bug)}, expected all")
if bug_reboots_before != len(bug):
    invalid.append(f"bug case: reboot before install in {bug_reboots_before}/{len(bug)}, expected all")
if control_reboots_before != len(control):
    invalid.append(f"control case: reboot before install in {control_reboots_before}/{len(control)}, expected all")
if control_reboots_after != 0:
    invalid.append(f"control case: reboot after install in {control_reboots_after}/{len(control)}, expected none")

control_problems = control_lost + control_incomplete + control_timeouts + control_other
control_not_clean = f"CONTROL NOT CLEAN (lost {control_lost}, lost with sim log incomplete {control_incomplete}, xharness timeout {control_timeouts}, other {control_other})"

p_value = fisher_one_sided(bug_lost, len(bug), control_lost, len(control)) if bug and control else 1.0
counts = f"lost app {bug_lost}/{len(bug)} vs {control_lost}/{len(control)}, one-sided Fisher exact p = {p_value:.4f}"

failures = list(invalid)
if control_problems:
    failures.append(control_not_clean)
if mode == "pooled" and bug_lost < MIN_LOST_BUG_ITERATIONS:
    failures.append(f"lost-app symptom: {bug_lost}/{len(bug)} in the bug case, need at least {MIN_LOST_BUG_ITERATIONS}")

if invalid:
    deciding = f"INVALID ({len(invalid)} harness, count or reboot-check errors)"
elif control_problems:
    deciding = control_not_clean
elif bug_lost < MIN_LOST_BUG_ITERATIONS:
    deciding = f"NOT REPRODUCED ({bug_lost} < {MIN_LOST_BUG_ITERATIONS} lost apps in the bug case)"
else:
    deciding = "REPRODUCED"
headline = f"**Verdict (pooled): {deciding}: {counts}**" if mode == "pooled" else f"Shard {'FAILED' if failures else 'OK'}: {counts}"

runtimes = sorted({r["runtime"] for r in records})
lines = [
    headline,
    "",
    "| Case | Check | Required | Observed |",
    "|---|---|---|---|",
    f"| bug (default) | iterations | {expected_pairs} | {len(bug)} |",
    f"| control (predisabled) | iterations | {expected_pairs} | {len(control)} |",
    f"| bug (default) | reboot after install | all | {bug_reboots}/{len(bug)} |",
    f"| bug (default) | reboot before install | all | {bug_reboots_before}/{len(bug)} |",
    f"| control (predisabled) | reboot before install | all | {control_reboots_before}/{len(control)} |",
    f"| control (predisabled) | reboot after install | none | {control_reboots_after}/{len(control)} |",
    f"| bug (default) | simulator app (DeviceHub.app or Simulator.app) running before xharness (reported) | n/a | {bug_simulator_app}/{len(bug)} |",
    f"| control (predisabled) | simulator app (DeviceHub.app or Simulator.app) running before xharness (reported) | n/a | {control_simulator_app}/{len(control)} |",
    f"| bug (default) | lost app | at least {MIN_LOST_BUG_ITERATIONS} pooled | {bug_lost}/{len(bug)} |",
    f"| control (predisabled) | lost app | 0 | {control_lost}/{len(control)} |",
    f"| bug (default) | lost app (sim log incomplete, reported) | n/a | {bug_incomplete}/{len(bug)} |",
    f"| control (predisabled) | lost app (sim log incomplete) | 0 | {control_incomplete}/{len(control)} |",
    f"| bug (default) | xharness timeout (reported) | n/a | {bug_timeouts}/{len(bug)} |",
    f"| control (predisabled) | xharness timeout | 0 | {control_timeouts}/{len(control)} |",
    f"| bug (default) | other launch failure (reported) | n/a | {bug_other}/{len(bug)} |",
    f"| control (predisabled) | other launch failure | 0 | {control_other}/{len(control)} |",
    f"| control (predisabled) | pre-disable mlaunch lines 'watchdogs are not disabled' / 'Successfully disabled simulator watchdogs' (reported) | n/a | {control_not_disabled} / {control_disabled} |",
    f"| bug (default) | shutdown or reboot after the launch step (reported) | n/a | {bug_late_shutdown}/{len(bug)} |",
    f"| control (predisabled) | shutdown or reboot after the launch step (reported) | n/a | {control_late_shutdown}/{len(control)} |",
    f"| bug (default) | Settings launch hung and was retried (reported) | n/a | {bug_settings_hangs}/{len(bug)} |",
    f"| control (predisabled) | Settings launch hung and was retried (reported) | n/a | {control_settings_hangs}/{len(control)} |",
    f"| bug (default) | 1-minute load average before xharness (reported) | n/a | {load_text(bug)} |",
    f"| control (predisabled) | 1-minute load average before xharness (reported) | n/a | {load_text(control)} |",
    "",
    f"Runtime: {', '.join(runtimes)}",
]
if failures:
    lines += ["", "**FAILED**", ""] + [f"- {failure}" for failure in failures]
summary_path.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(1 if failures else 0)
