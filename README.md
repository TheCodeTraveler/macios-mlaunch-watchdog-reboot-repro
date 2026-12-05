# macios-mlaunch-watchdog-reboot-repro

xharness installs an app on an already-booted iOS simulator, then `mlaunch --launchsimbundleid` disables the simulator watchdogs, which reboots the simulator right after the install. The reboot is deterministic. This repo measures whether the reboot makes the app go missing at launch (`FBSOpenApplicationServiceErrorDomain` code 4, `HE0042`, xharness exit 83), which has been seen in about 1 of 9 runs locally and is not yet proven.

CI: (run link added after the first run)
Upstream issue: (to be filed)

## Repro

On a Mac with Xcode 27.2 and the iOS simulator runtimes. Prerequisites: .NET SDK 11.0.100, `jq` and Python 3. `dotnet workload install` needs `sudo` when the SDK lives in /usr/local/share/dotnet; `repro.sh` skips it when `dotnet workload list` already shows `ios`.

```sh
./repro.sh
```

`./repro.sh [pairs] [stress]` (defaults 6 and false) installs the workload, restores, builds, runs the bug and control cases and prints the pooled verdict. The lost-app verdict needs at least 5 lost apps in the bug case, so a few pairs usually print `NOT REPRODUCED`; CI pools 48 pairs per load level, 96 in all.

## Observed vs expected

- Observed: the simulator reboots between the install and the launch. Sometimes the launch then fails with `FBSOpenApplicationServiceErrorDomain` code 4, `HE0042` and xharness exit 83, with `FBSApplicationLibrary) returned nil` in the simulator log.
- Expected: no reboot after the install, and the app always launches.

## Versions

- .NET SDK 11.0.100, iOS workload set 11.0.100.1 (installs `Microsoft.NET.Sdk.iOS` 27.2.11039)
- `Microsoft.DotNet.XHarness.CLI` 11.0.0-prerelease.26569.1 (bundles mlaunch; xharness main 3aef03a84)
- mlaunch 1.1.156 (`mlaunch --version` prints `Xamarin.Launcher 1.1.156 (refs/heads/main: b025e66)`)
- Xcode 27.2, newest general iOS simulator runtime on the `xcode-27` runner

## Cases

Each iteration creates a fresh simulator, boots it, reboots it once, launches and closes Settings, then runs `xharness apple run` on a tiny app that writes a marker file and exits, and samples the simulator state and `launchd_sim` pid about once per second (gaps of a few seconds inside the xharness window, and longer outside it, occur on the loaded runner).

One discarded warm-up iteration runs first on each runner, so the runtime's first boot and mlaunch's first run do not fall in the first bug iteration. Its files stay in the artifacts, not in `results.jsonl`, and each iteration records whether the simulator app is running before xharness starts (reported only). Xcode 27.2 has no Simulator.app; its simulator app is DeviceHub.app (bundle ID `com.apple.dt.Devices`), which mlaunch opens itself.

| Case | What differs | Checked |
|---|---|---|
| Bug (`default`) | The second boot is a plain reboot; xharness then installs, and mlaunch reboots again to disable the watchdogs | A reboot before the install and another right after it, every iteration |
| Control (`predisabled`) | The second boot is mlaunch's watchdog-disable reboot (mlaunch is started with Settings in the background; the repro waits for the new boot, stops mlaunch, waits for the boot to finish, then launches and closes Settings itself) | A reboot before the install; none after it |

Both cases launch and close Settings on their second boot, then install. The only difference is whether the watchdogs were already off, so mlaunch reboots after the install in the bug case only. The control is also the workaround: pre-disabling the watchdogs before xharness installs.

The app writes a marker file to a host path passed with `--set-env` (xharness uninstalls the app when the run ends).

**Lost app** means all of: no marker, `FBSOpenApplicationServiceErrorDomain, code=4` in the xharness/mlaunch output, and `FBSApplicationLibrary) returned nil for "com.example.watchdogrepro"` in a narrow `simctl spawn log show` read back after the run. Without that line because the query did not finish, the iteration is `lost app (sim log incomplete)`, a separate row. xharness runs with `--timeout 00:10:00` (the launch includes the watchdog reboot, about 2.5 minutes with no added load); a timeout is its own row. Other missing-marker launches are other launch failures. The control fails on any of these rows.

## CI

Every run, push or dispatch, runs the full matrix of 6 pairs per shard unless a manual dispatch sets `pairs_per_shard` (a README-only push runs nothing). The added-load level runs 3 busy loops per CPU plus disk writes. The two cases alternate which goes first each iteration. Each iteration records `uptime` before the launch. Per load level (no added load, or added CPU and disk load; the runner is a busy 3-CPU VM either way, so each iteration's measured 1-minute load average is printed in the summaries), 8 shards of 6 bug and control pairs run in parallel. Each shard fails on harness, count, reboot or dirty-control errors. The reboot-after-install check covers the install through the end of the xharness run; a later shutdown is reported in its own row. A Settings launch that hangs for 2 minutes is retried once on a fresh simulator and counted in its own row; `steps.log` has an epoch per step. The `aggregate` job requires all 8 shards per load level with full counts, pools them and gates on the symptom: at least 5 lost apps pooled in the bug case against 0 in the control, with the one-sided Fisher exact p reported (5 vs 0 gives p of about 0.03). The headline names the deciding condition: `REPRODUCED`, `CONTROL NOT CLEAN`, `NOT REPRODUCED (k < 5 ...)` or `INVALID` (harness, count or reboot-check errors); anything but `REPRODUCED` fails the job. Logs, `simctl log show` output and per-second state samples are uploaded as artifacts.

## Root cause and recommended fix

mlaunch (closed source, tracked with label `mlaunch` in dotnet/macios) runs `Services.DisableSimulatorWatchdogsAsync`, which edits the springboard and frontboard plists and reboots the simulator via `SimulatorDevice.RebootAsync`, on the launch after xharness already installed the app ([`BaseOrchestrator.cs#L323`](https://github.com/dotnet/xharness/blob/3aef03a84/src/Microsoft.DotNet.XHarness.Apple/Orchestration/BaseOrchestrator.cs#L323) installs, [`AppRunnerBase.cs#L311`](https://github.com/dotnet/xharness/blob/3aef03a84/src/Microsoft.DotNet.XHarness.Apple/AppOperations/AppRunnerBase.cs#L311) `Boot()` is a no-op, then the launch). The mlaunch internals come from symbol names and strings in the shipped `Xamarin.Hosting.dll`.
Recommended: disable the watchdogs before xharness installs (or when the simulator is first booted), so no reboot happens between install and launch.

Related: dotnet/maui#30795 (same symptom, closed by a retry in dotnet/maui#30796), dotnet/macios#25290 (different failure after the same reboot).
