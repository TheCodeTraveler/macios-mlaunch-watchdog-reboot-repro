#!/usr/bin/env python3
"""usage: assert-and-summarize.py <results.jsonl> <iterations-per-arm> <summary.md>

Fails unless the bug leg shows the reboot in every iteration and the control leg is clean.
The lost-app count of the bug leg is reported, not asserted: it is the probabilistic symptom.
"""
import json
import sys
from pathlib import Path

records = [json.loads(line) for line in Path(sys.argv[1]).read_text().splitlines() if line.strip()]
expected_count = int(sys.argv[2])
summary_path = Path(sys.argv[3])

bug = [r for r in records if r["arm"] == "default"]
control = [r for r in records if r["arm"] == "predisabled"]

failures = []
if len(bug) != expected_count or len(control) != expected_count:
    failures.append(f"expected {expected_count} iterations per arm, got bug={len(bug)} control={len(control)}")

bug_reboots = sum(r["reboot_after_install"] for r in bug)
control_reboots = sum(r["reboot_after_install"] for r in control)
bug_installs = sum(r["install_seen"] for r in bug)
control_installs = sum(r["install_seen"] for r in control)
bug_lost = sum((not r["app_ran"]) for r in bug)
control_lost = sum((not r["app_ran"]) for r in control)

if bug_installs != len(bug) or control_installs != len(control):
    failures.append("an iteration never installed the app, so its reboot check is vacuous")
if bug_reboots != len(bug):
    failures.append(f"bug leg: reboot after install in {bug_reboots}/{len(bug)} iterations, expected all")
if control_reboots != 0:
    failures.append(f"control leg: reboot after install in {control_reboots}/{len(control)} iterations, expected none")
if control_lost != 0:
    failures.append(f"control leg: app did not run in {control_lost}/{len(control)} iterations, expected none")

runtimes = sorted({r["runtime"] for r in records})
lines = [
    "| Leg | Check | Expected | Observed | Result |",
    "|---|---|---|---|---|",
    f"| bug (default) | reboot after install | {len(bug)}/{len(bug)} | {bug_reboots}/{len(bug)} | {'PASS' if bug_reboots == len(bug) and bug else 'FAIL'} |",
    f"| control (watchdogs pre-disabled) | reboot after install | 0/{len(control)} | {control_reboots}/{len(control)} | {'PASS' if control_reboots == 0 and control else 'FAIL'} |",
    f"| control (watchdogs pre-disabled) | app did not run | 0/{len(control)} | {control_lost}/{len(control)} | {'PASS' if control_lost == 0 and control else 'FAIL'} |",
    f"| bug (default) | app did not run (probabilistic symptom, reported only) | n/a | {bug_lost}/{len(bug)} | INFO |",
    "",
    f"Runtime: {', '.join(runtimes)}",
]
if failures:
    lines += ["", "**FAILED**", ""] + [f"- {failure}" for failure in failures]
summary_path.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(1 if failures else 0)
