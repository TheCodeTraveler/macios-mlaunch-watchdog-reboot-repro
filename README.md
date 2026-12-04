# macios-mlaunch-watchdog-reboot-repro

xharness installs an app on an already-booted iOS simulator, then `mlaunch --launchsimbundleid` disables the simulator watchdogs, which reboots the simulator right after the install. The reboot is deterministic. This repo measures whether the reboot makes the app go missing at launch (`FBSOpenApplicationServiceErrorDomain` code 4, `HE0042`, xharness exit 83), which has been seen in about 1 of 9 runs locally and is not yet proven.

CI: (run link added after the first run)
Upstream issue: (to be filed)

## Repro

On a Mac with Xcode 27.2 and the iOS simulator runtimes:

```sh
dotnet workload install ios --version 11.0.100.1
dotnet tool restore
dotnet build -c Debug
./scripts/run-all.sh 6 false results bin/Debug/net11.0-ios/iossimulator-arm64/WatchdogRepro.app
python3 scripts/assert-and-summarize.py shard results/summary.md results/results.jsonl
```

## Versions

- .NET SDK 11.0.100, iOS workload set 11.0.100.1
- `Microsoft.DotNet.XHarness.CLI` 11.0.0-prerelease.26569.1 (bundles mlaunch; xharness main 3aef03a84)
- Xcode 27.2, newest general iOS simulator runtime on the `xcode-27` runner

## Legs

Each iteration creates a fresh simulator, boots it, runs `xharness apple run` on a tiny app that writes a marker file and exits, and samples the simulator state and `launchd_sim` pid once per second. The app never runs from user code that could affect the simulator.

| Leg | What differs | Expected |
|---|---|---|
| Bug (`default`) | xharness installs onto the freshly booted simulator | A reboot right after the install, every iteration |
| Control (`predisabled`) | mlaunch first launches Settings in the background; the repro waits for the reboot to finish, then stops mlaunch | The same reboot, but before the install; none after it |

The arms differ only in when the reboot lands. The control is also the workaround: pre-disabling the watchdogs before xharness installs.

The app writes a marker file to a host path passed with `--set-env` (xharness uninstalls the app when the run ends).

**Lost app** means all of: no marker, `FBSOpenApplicationServiceErrorDomain, code=4` in the xharness/mlaunch output, and `FBSApplicationLibrary) returned nil` in `simctl spawn log show` read back after the run. Other missing-marker launches are counted separately as other launch failures (the control fails on any).

## CI

Per load level (idle, CPU and disk stressed), 8 shards of 6 bug and control pairs run in parallel. Each shard fails only on harness or invariant errors (reboot checks). The `aggregate` job pools every shard and gates on the symptom: at least 5 lost apps pooled in the bug leg against 0 in the control, with the one-sided Fisher exact p reported (5 vs 0 gives p of about 0.02 to 0.03). With fewer, the verdict line reads `NOT REPRODUCED k/N vs m/N` and the job fails. Logs, `simctl log show` output and per-second state samples are uploaded as artifacts.

## Root cause and recommended fix

mlaunch (closed source, tracked with label `mlaunch` in dotnet/macios) runs `Services.DisableSimulatorWatchdogsAsync`, which edits the springboard and frontboard plists and reboots the simulator via `SimulatorDevice.RebootAsync`, on the launch after xharness already installed the app (`BaseOrchestrator.cs:323` installs, `AppRunnerBase.cs:311` `Boot()` is a no-op, then the launch).

Recommended: disable the watchdogs before xharness installs (or when the simulator is first booted), so no reboot happens between install and launch.

Related: dotnet/maui#30795 (same symptom, closed by a retry in dotnet/maui#30796), dotnet/macios#25290 (different failure after the same reboot).
