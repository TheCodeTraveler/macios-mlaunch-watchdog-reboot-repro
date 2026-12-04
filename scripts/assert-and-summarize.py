#!/usr/bin/env python3
"""usage: assert-and-summarize.py <shard|pooled> <summary.md> <results.jsonl>...

shard:  fails only on harness or invariant errors (the reboot checks).
pooled: also gates on the lost-app symptom: at least MIN_LOST_BUG_ITERATIONS in the bug leg and none in the control,
        and reports the one-sided Fisher exact p. Otherwise the verdict is NOT REPRODUCED.
"""
import json
import sys
from math import comb
from pathlib import Path

MIN_LOST_BUG_ITERATIONS = 5

mode = sys.argv[1]
summary_path = Path(sys.argv[2])
records = []
for path in sys.argv[3:]:
    records += [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]


def fisher_one_sided(bug_lost, bug_total, control_lost, control_total):
    """P(at least bug_lost lost apps in the bug leg | pooled losses, both legs equally likely)."""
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

failures = [f"{r['arm']} iteration {r['iteration']}: {r['harness_error']}" for r in harness_errors]
if len(bug) != len(control):
    failures.append(f"unequal legs: bug={len(bug)} control={len(control)}")
if any(not r["install_seen"] for r in valid):
    failures.append("an iteration never installed the app, so its reboot checks are vacuous")

bug_reboots = sum(r["reboot_after_install"] for r in bug)
control_reboots_after = sum(r["reboot_after_install"] for r in control)
control_reboots_before = sum(r["reboot_before_install"] for r in control)
bug_reboots_before = sum(r["reboot_before_install"] for r in bug)
bug_lost = sum(r["lost_app"] for r in bug)
control_lost = sum(r["lost_app"] for r in control)
bug_other = sum(r["other_launch_failure"] for r in bug)
control_other = sum(r["other_launch_failure"] for r in control)

if bug_reboots != len(bug):
    failures.append(f"bug leg: reboot after install in {bug_reboots}/{len(bug)}, expected all")
if bug_reboots_before != 0:
    failures.append(f"bug leg: reboot before install in {bug_reboots_before}/{len(bug)}, expected none")
if control_reboots_before != len(control):
    failures.append(f"control leg: reboot before install in {control_reboots_before}/{len(control)}, expected all")
if control_reboots_after != 0:
    failures.append(f"control leg: reboot after install in {control_reboots_after}/{len(control)}, expected none")
if control_other != 0:
    failures.append(f"control leg: other launch failures in {control_other}/{len(control)}, expected none")

p_value = fisher_one_sided(bug_lost, len(bug), control_lost, len(control)) if bug and control else 1.0
symptom_reproduced = bug_lost >= MIN_LOST_BUG_ITERATIONS and control_lost == 0
if mode == "pooled" and not symptom_reproduced:
    failures.append(f"lost-app symptom: {bug_lost}/{len(bug)} vs {control_lost}/{len(control)}, need at least {MIN_LOST_BUG_ITERATIONS} vs 0")

if symptom_reproduced:
    verdict = f"REPRODUCED {bug_lost}/{len(bug)} vs {control_lost}/{len(control)}, one-sided Fisher exact p = {p_value:.4f}"
else:
    verdict = f"NOT REPRODUCED {bug_lost}/{len(bug)} vs {control_lost}/{len(control)}, one-sided Fisher exact p = {p_value:.4f}"

runtimes = sorted({r["runtime"] for r in records})
lines = [
    f"**Verdict ({mode}): {verdict}**" if mode == "pooled" else f"Shard counts: lost app {bug_lost}/{len(bug)} vs {control_lost}/{len(control)}",
    "",
    "| Leg | Check | Expected | Observed |",
    "|---|---|---|---|",
    f"| bug (default) | reboot after install | all | {bug_reboots}/{len(bug)} |",
    f"| bug (default) | reboot before install | none | {bug_reboots_before}/{len(bug)} |",
    f"| control (predisabled) | reboot before install | all | {control_reboots_before}/{len(control)} |",
    f"| control (predisabled) | reboot after install | none | {control_reboots_after}/{len(control)} |",
    f"| bug (default) | lost app | at least {MIN_LOST_BUG_ITERATIONS} pooled | {bug_lost}/{len(bug)} |",
    f"| control (predisabled) | lost app | 0 | {control_lost}/{len(control)} |",
    f"| bug (default) | other launch failure (reported) | n/a | {bug_other}/{len(bug)} |",
    f"| control (predisabled) | other launch failure | 0 | {control_other}/{len(control)} |",
    "",
    f"Runtime: {', '.join(runtimes)}",
]
if failures:
    lines += ["", "**FAILED**", ""] + [f"- {failure}" for failure in failures]
summary_path.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(1 if failures else 0)
