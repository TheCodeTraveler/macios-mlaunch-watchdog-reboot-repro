# macios-mlaunch-watchdog-reboot-repro

On a fresh, already-booted iOS simulator, `xharness apple run` installs the app and then mlaunch reboots the simulator to turn off its watchdogs. The reboot comes right after the install, in every bug iteration and in no control iteration. It ends xharness's simulator log stream, so the app's own log lines never reach xharness's log-stream file, and it adds about 1.5 to 2 minutes to the launch step on GitHub's `xcode-27` runners (run 5: 107 s against 10 s; run 4: 143 s against 14 s). Turning the watchdogs off before the install (the control case) avoids the reboot between the install and the launch. A third case, reported only, tests whether `xharness apple run --reset-simulator` works around it. It does not (see "Is `--reset-simulator` a workaround?").

CI: [run 5](https://github.com/TheCodeTraveler/macios-mlaunch-watchdog-reboot-repro/actions/runs/47587041979) (green, 15 iterations per case; runs 2-4 are linked below)
Upstream issue: [dotnet/xharness#1840](https://github.com/dotnet/xharness/issues/1840)

## Repro

On a Mac with Xcode 27.2 and the iOS simulator runtimes. Prerequisites: .NET SDK 11.0.100, `jq` and Python 3. `dotnet workload install` needs `sudo` when the SDK lives in /usr/local/share/dotnet; `repro.sh` skips it when `dotnet workload list` already shows `ios`.

```sh
./repro.sh
```

`./repro.sh [rounds] [stress] [reset]` (defaults 3, false and false) installs the workload, restores, builds, runs the bug and control cases once each per round (and the reset case as well when the third argument is `true`) and prints the pooled verdict. It prints `CONFIRMED` when every bug iteration rebooted after the install and no control iteration did. A second argument `true` adds CPU and disk load; CI does not use it.

The reset case runs xharness's `--reset-simulator`, which kills CoreSimulatorService and the simulator app on the Mac. Leave it off on a Mac whose other simulators you are using. CI always runs it.

## Observed vs expected

- Observed:
  - xharness logs "already booted", installs the app and logs `Launching the app`.
  - Seconds later xharness's log-stream `simctl` process exits (137 in most iterations, sometimes 143, or 89 when the reboot cancels the stream's start), the simulator shuts down and boots with a new `launchd_sim` pid, and the app runs only after that.
  - xharness's output shows none of mlaunch's watchdog lines, so the gap is unexplained to users.
  - Run 5, 5 shards of 3 rounds (15 bug and 15 control iterations; example: [job `repro (shard 1)`](https://github.com/TheCodeTraveler/macios-mlaunch-watchdog-reboot-repro/actions/runs/47587041979/job/145884394411), `default-1`):

    | | Bug | Control |
    |---|---|---|
    | Reboot after the install | 15/15 | 0/15 |
    | Log stream's `simctl` exit in the launch step | 15/15 (all 137) | 0/15 |
    | Install to the log stream's simctl exit, seconds | median 7 (3-13) | none |
    | Launch step, seconds | median 107 (79-249) | median 10 (6-32) |
    | Install to xharness end, seconds | median 113 (88-267) | median 13 (9-47) |
    | App's line in `xharness/WatchdogRepro.log` | 0/15 | 15/15 |
    | mlaunch's watchdog lines in xharness's output | 0/15 | 0/15 |

  - Run 4, no-added-load shards 1-8 (48 bug and 48 control iterations):

    | | Bug | Control |
    |---|---|---|
    | Reboot after the install | 48/48 | 0/48 |
    | Install to the log stream's simctl exit, seconds | median 7 (2-25) | none |
    | Launch step, seconds | median 143 (88-198) | median 14 (8-22) |
    | Install to xharness end, seconds | median 158 (94-207) | median 20 (10-47) |
    | App's line in `xharness/WatchdogRepro.log` | 0/48 | 48/48 |

- xharness exited 0 in all 30 run 5 bug and control iterations. Both cases logged `Failed to determine the exit code` for all three logs and then `0 assumed`, so this repo shows no effect on the exit code.
- Expected: no reboot between the install and the launch, the app's lines in xharness's log-stream file, and a launch step of seconds.

Scope: a fresh, already-booted simulator only. The watchdog settings persist, so a simulator that is reused pays once. The control moves the reboot ahead of the install; on a fresh simulator it does not remove it. The reset case erases the simulator. This repo's simulators never have the watchdogs off before xharness, so the repo does not show whether an erase turns them back on. The times are CI's.

## Versions

- .NET SDK 11.0.100, iOS workload set 11.0.100.1 (installs `Microsoft.NET.Sdk.iOS` 27.2.11039)
- `Microsoft.DotNet.XHarness.CLI` 11.0.0-prerelease.26569.1 (bundles mlaunch; xharness main 3aef03a84ca48d693e99157858c6d5d1f0b9ee57)
- mlaunch 1.1.156 (`mlaunch --version` prints `Xamarin.Launcher 1.1.156 (refs/heads/main: b025e66)`)
- Runner image `xcode-27-arm64` 20261123.0387.2, macOS 27.0.1 (26A434), Xcode 27.2 (27B52), 3 vCPU
- iOS 27.2 simulator runtime (`com.apple.CoreSimulator.SimRuntime.iOS-27-2`), iPhone 18 Pro device type

## Cases

Each iteration creates a fresh simulator, boots it, reboots it once, launches and closes Settings, then runs `xharness apple run` on a tiny app that writes a marker file and exits, and samples the simulator state and `launchd_sim` pid about every 2 s while the simulator is up (one `simctl` query, then a 1 s sleep). Around a reboot or a reset, `simctl` stalls and the gaps grow: the largest gap inside the xharness window was 38-200 s in the bug case (median 75 s) and 70-321 s in the reset case, against 3-17 s in the control (run 5; run 4's bug case with no added load: 46-139 s). A sample counts as a reboot when the simulator is `Shutting Down`, `Shutdown` or `Booting`, or when its `launchd_sim` pid differs from the previous sample's. The first comparison uses a pid read just before the second boot, so a reboot that falls between two samples still counts.

One discarded warm-up iteration runs first on each runner, so the runtime's first boot and mlaunch's first run do not fall in the first bug iteration. Its files stay in the artifacts, not in `results.jsonl`, and each iteration records whether the simulator app is running before xharness starts (reported only). Xcode 27.2 has no Simulator.app; its simulator app is DeviceHub.app (bundle ID `com.apple.dt.Devices`), which mlaunch opens itself.

| Case | What differs | Checked |
|---|---|---|
| Bug (`default`) | The second boot is a plain reboot; xharness then installs, and mlaunch reboots again to disable the watchdogs | A reboot before the install and another right after it, every iteration. The reboot after the install is also checked a second way: a `Process simctl exited with` line (xharness's log stream ending: 137, 143 or 89) between `Launching the app` and mlaunch's exit, in every installed iteration |
| Control (`predisabled`) | The second boot is mlaunch's watchdog-disable reboot (mlaunch is started with Settings in the background; the repro waits for the new boot, stops mlaunch, waits for the boot to finish, then launches and closes Settings itself) | A reboot before the install; none after it, and no `Process simctl exited with` line during the launch |
| Reset (`reset`, reported only) | The same simulator as the bug case; xharness runs with `--reset-simulator` | Reported: a reboot during the launch step, the log stream's exit before mlaunch's launch ends, the app's line in `xharness/WatchdogRepro.log`, mlaunch's watchdog lines in xharness's output, and the times |

All three cases launch and close Settings on their second boot, then install. The only difference between the bug and control cases is whether the watchdogs were already off, so mlaunch reboots after the install in the bug case only. The control is also the workaround (run mlaunch once with any app before xharness installs, wait for its reboot, then run xharness). On a fresh simulator it moves the reboot ahead of the install; it does not remove it.

The reset case is a workaround test. It is reported and never gated: the verdict is still bug against control. A harness error in it still makes the run `INVALID`.

What the option does, by the code: `--reset-simulator` kills CoreSimulatorService and the simulator app, erases the simulator, boots and shuts it down, and leaves it shut down before the install (permalinks under "Root cause"). mlaunch's `--installsim` then boots the shut-down simulator and installs; in run 5 it left the simulator booted in 14/14 (dotnet/maui#21080's 2024 log shows it shut down again). `Boot()` still saw the `Shutdown` state the reset had set, so xharness's boot step runs `mlaunch --launchsimulator` with `-v -v` and a 30 s limit on that booted simulator. mlaunch reboots it to turn the watchdogs off in 14/14, and its own lines ("watchdogs are not disabled", "Shutting down simulator...", "Successfully disabled simulator watchdogs") reach xharness's output in this case only. At the end xharness kills CoreSimulatorService and the simulator app again instead of uninstalling.

After a reset iteration the repo waits for `simctl` to respond and reopens the simulator app, so the next case starts as it would without a reset before it. Each iteration records which case ran before it (`previous-case.txt`).

The watcher's samples are also split at the install, at `Launching the app` and at mlaunch's exit, because in the reset case the simulator goes down and boots between the install and the launch step, and xharness's cleanup shuts it down before xharness ends. A restart in a window is a shutdown after the simulator was up, or a new `launchd_sim` pid; a `Booting` sample alone does not count.

The app writes a marker file to a host path passed with `--set-env` (xharness uninstalls the app when the run ends, except in the reset case, where it kills CoreSimulatorService instead).

## Verdict

Each shard and the pooled `aggregate` job use the same checks. Exit 0 only for `CONFIRMED`.

- `INVALID`, checked first:
  - a harness error;
  - a bug or control count that is not the expected one;
  - a bug or control iteration whose install never showed, even after the one rerun;
  - an installed iteration with no reboot before the install (every case reboots before it by design);
  - an installed iteration without its install-to-xharness-end time.

  These apply to the reset case too (its count, harness errors, the reboot before the install and the time), except that an install that never shows in the reset case is reported, not `INVALID`: there the install runs on a simulator that xharness has just reset, and that case is not rerun.
- `NOT CONFIRMED`: an installed bug iteration without the reboot after the install (the watcher's samples and a `simctl` exit inside the launch step), or an installed control iteration with either.
- `CONFIRMED`: neither of the above.

Reported, never gated:

- install to xharness end, launch step and install to the log stream's `simctl` exit (median, range, count);
- the one-sided Fisher exact p for the reboot split;
- whether the app ran, and whether its line reached xharness's log-stream file (out of the iterations where the app ran);
- every launch outcome in all three cases: lost app, lost app with the sim log incomplete, xharness timeout and other launch failure;
- a shutdown or reboot after the launch step, install reruns, Settings hangs, whether DeviceHub.app was running, the load average and the pre-disable mlaunch line counts;
- how many simulators were booted just before xharness started (a second one would add load, for example one booted by reopening the simulator app after a reset);
- the end-to-end time, the second boot step, the xharness run, the install step, the reset step and xharness's boot step (30 s limit);
- the watcher's state at the install and at `Launching the app`, and restarts between the install and the launch step, during it and after it;
- mlaunch's watchdog lines in xharness's output, the log stream's first exit code, and the case that ran before each iteration.

**Lost app** means all of: no marker, `FBSOpenApplicationServiceErrorDomain, code=4` in the xharness/mlaunch output, and `FBSApplicationLibrary) returned nil for "com.example.watchdogrepro"` in a narrow `simctl spawn log show` read back after the run. Without that line because the query did not finish, the iteration is `lost app (sim log incomplete)`, a separate row. xharness runs with `--timeout 00:10:00`; a timeout is its own row. Other missing-marker launches are other launch failures.

## Time end to end

Every case gets an end-to-end time: the control's watchdog step (from starting mlaunch to the boot finishing) plus the xharness run; for the bug and reset cases the xharness run alone, because the reset happens inside xharness. The harness's plain reboot and the Settings check are left out.

- The bug and reset cases run xharness at the same point, after the second boot and the Settings check, so they compare like for like.
- The control against the bug case does not. The control's mlaunch reboot runs right after the first boot. In run 5 the control's watchdog step took a median of 294 s, against 203 s for the bug's plain reboot at the same point (about 91 s more), and the same reboot inside the bug's launch step cost about 97 s (107 against 10 s). In run 4 with no added load, the control's watchdog step took a median of 370 s until the new boot was seen. So the end-to-end difference between them mostly measures where the reboot falls, and this repo makes no saving or loss claim for the control. Wherever it falls, the reboot costs about 1.5 minutes on these runners (run 5).

Run 5, 15 iterations per case, median (range):

| | Bug | Control | Reset |
|---|---|---|---|
| End to end, s | 145 (107-325) | 348 (228-535) | 602 (443-697) |
| Second boot step, s (the control's is its watchdog step) | 203 (111-438) | 294 (188-462) | 166 (93-412) |
| xharness run, s | 145 (107-325) | 41 (26-90) | 602 (443-697) |
| Launch step, s | 107 (79-249) | 10 (6-32) | 16.5 (7-62), n 8 |
| Install step, s | 25 (14-38) | 21 (12-34) | 124 (90-250), n 14 |

The reset case's launch step covers only the 8 launches that went ahead (of 14 installed). The reboot already happened in xharness's boot step, before the launch step, and the launch timeout cancelled the other 6 launches 0-3 s in (see below). Like for like, reset takes about 457 s (median) longer than the bug case.

## Is `--reset-simulator` a workaround?

No (run 5, 15 reset iterations, from CI's raw logs):

- **The reboot still happens.** It moves from the launch step into xharness's boot step, before the log stream starts. `--installsim` left the reset simulator booted (14/14 installs), and `mlaunch --launchsimulator` then rebooted it to turn the watchdogs off in 14/14.
- **The boot step failed in 14/14** ("Failed to boot the simulator"): its 30 s limit hit in 12, and xharness's launch timeout cut it short in 2. Its wall time was a median of 97 s (11-127).
- **The log stream survives** in the runs whose launch went ahead (8 of 14 installed): the launch step took a median of 16.5 s (7-62), and the app's line reached `xharness/WatchdogRepro.log` in 7 of 8. The one miss logged its line 2 s before mlaunch exited, and xharness stopped the stream right after.
- **It costs time and runs.** Reset step 328 s (231-409), install 124 s (90-250), xharness run 602 s (443-697) against 145 s (107-325) in the bug case. 8 of 15 hit this repo's 10-minute `--launch-timeout`, and 7 of them failed (6 with exit 83, 1 with exit 90). xharness exits: 0 in 8, 83 in 6, 90 in 1.
- **The log stream's early exit (6 of 14) is not a reboot sign.** All 6 `simctl` 137 exits come 0-3 s after the boot step ended, in the 6 runs that failed with exit 83 after the launch timeout fired.
- **Side effects:** it kills CoreSimulatorService and the simulator app on the whole Mac, erases the simulator and skips the uninstall.

So this repo makes no workaround claim for it.

## CI

- Every run, push or dispatch, runs 5 shards of 3 rounds; a round runs the bug, control and reset cases once each (15 iterations per case), unless a manual dispatch sets `rounds_per_shard`. A README-only push runs nothing.
- Each shard has a discarded warm-up. The order of the three cases rotates each round, so each case goes first once in every 3 rounds.
- xharness gets 25 min in the reset case and 15 min in the others, because `--reset-simulator` adds an erase and up to three boots before the launch.
- CI adds no host load.
- Added load went along with a longer install-to-reboot gap: install to the log stream's `simctl` exit had a median of 18 s, range 8-135, with added load, against a median of 7 s, range 2-25, without (run 4, 8 shards each).
- Added load also went along with every install or launch timeout seen over runs 2, 3 and 4: 6 of 128 counted iterations with added load (plus 2 warm-ups) and 0 of 128 without, bug and control counted together. Run 5 added no load, and its 8 timeouts were all in the reset case (0 in bug and control).
- The runner is a busy 3-CPU VM, so each iteration's measured 1-minute load average is printed in the summaries. Each iteration records `uptime` before the launch.
- The reboot-after-install check covers the install through the end of the xharness run; a later shutdown is reported in its own row.
- A Settings launch that hangs for 2 minutes is retried once on a fresh simulator and counted in its own row.
- An iteration whose xharness console never shows the install runs once more on a fresh simulator, in the bug and control cases. The first try's folder is kept as `<case>-<i>-install-hang`, and the rerun is counted in its own row. An iteration still not installed after the rerun makes the run `INVALID`. The reset case is not rerun: a missing install there is reported, and a rerun would add an estimated 45 minutes or more to a shard.
- `steps.log` has an epoch per step.
- The `aggregate` job needs all 5 shards with full counts for all three cases and prints the pooled verdict with the Fisher p (15 vs 0 gives about 6e-9).
- Logs, `simctl log show` output and per-second state samples are uploaded as artifacts.

## The lost app was not reproduced on CI

This repo first set out to show that the reboot makes the app go missing at launch (code 4, `HE0042`, xharness exit 83, `FBSApplicationLibrary) returned nil`). That was seen in about 1 of 9 local device-test runs under heavy host load, about 1 s after the install (local runs only, no public artifact; the symptom is dotnet/maui#30795).

On CI it did not happen:

- Runs 2-4: 0 lost apps in 127 installed bug iterations and 0 in 127 installed controls over runs [2](https://github.com/TheCodeTraveler/macios-mlaunch-watchdog-reboot-repro/actions/runs/47472979423), [3](https://github.com/TheCodeTraveler/macios-mlaunch-watchdog-reboot-repro/actions/runs/47495701640) and [4](https://github.com/TheCodeTraveler/macios-mlaunch-watchdog-reboot-repro/actions/runs/47510964287), with and without added load. The one-sided 95% upper bound on the rate is 2.3%.
- Run 4 with no added load, shards 1-8: 0 of 48 vs 0 of 48.
- Run 5: 0 of 15 bug and 0 of 15 control iterations.
- A raw search of runs 2-5's logs for `FBSOpenApplicationServiceErrorDomain`, `HE0042` and `returned nil for` finds no file.
- On CI the reboot came 2-25 s after the install with no added load and 8-135 s with added load (run 4; run 5: 3-13 s), against about 1 s in local runs, so CI may not reach that timing.

So this repo claims only the reboot, the lost log stream and the time. Lost apps are still counted in every run.

## Root cause and recommended fix

Where the reboot comes from (xharness at `3aef03a84ca48d693e99157858c6d5d1f0b9ee57`):

- xharness uninstalls the app, then installs it with `mlaunch --installsim`: [`BaseOrchestrator.cs#L316-L323`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/Orchestration/BaseOrchestrator.cs#L316-L323), [`AppInstaller.cs#L54`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/AppOperations/AppInstaller.cs#L54).
- `Boot()` returns early for a simulator that is already booted, so nothing turns the watchdogs off first: [`SimulatorDevice.cs#L161-L175`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.iOS.Shared/Hardware/SimulatorDevice.cs#L161-L175), called from [`AppRunnerBase.cs#L311`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/AppOperations/AppRunnerBase.cs#L311).
- xharness starts its app log stream (`simctl spawn <udid> log stream`) once and never restarts it: [`AppRunnerBase.cs#L321-L355`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/AppOperations/AppRunnerBase.cs#L321-L355).
- It then logs `Launching the app` and runs `mlaunch --launchsimbundleid`: [`AppRunner.cs#L273`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/AppOperations/AppRunner.cs#L273). That launch reboots the simulator.

mlaunch is [closed source](https://github.com/dotnet/macios/blob/0badf7e52438255b3ff44d8910e502153214d0c1/tools/mlaunch/README.md#L4) (issues carry the label `mlaunch` in dotnet/macios). The shipped `Xamarin.Hosting.dll` names `Services.DisableSimulatorWatchdogsAsync`, `SimulatorDevice.RebootAsync` and the `FBLaunchWatchdogScale` keys. mlaunch's own words in the control's pre-disable step (run with `-v`): "watchdogs are not disabled", "Shutting down simulator...", `xcrun simctl shutdown`, "Successfully disabled simulator watchdogs", then `xcrun simctl boot <udid> --disabledJob=com.apple.backboardd`.

With `--reset-simulator`:

- After the device is found, xharness resets the simulator and returns `SIMULATOR_FAILURE` if that throws: [`BaseOrchestrator.cs#L282-L306`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/Orchestration/BaseOrchestrator.cs#L282-L306).
- `PrepareSimulator` kills CoreSimulatorService and the simulator app, erases (shutdown, erase, boot, shutdown, 1 min each, failures ignored), boots once more if `TCC.db` is missing, kills again and shuts down: [`SimulatorDevice.cs#L50-L66`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.iOS.Shared/Hardware/SimulatorDevice.cs#L50-L66), [`SimulatorDevice.cs#L68-L102`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.iOS.Shared/Hardware/SimulatorDevice.cs#L68-L102), [`SimulatorDevice.cs#L104-L159`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.iOS.Shared/Hardware/SimulatorDevice.cs#L104-L159).
- There is no uninstall first, and the install runs on the shut-down simulator: [`BaseOrchestrator.cs#L316-L323`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/Orchestration/BaseOrchestrator.cs#L316-L323).
- `Boot()` then runs `mlaunch --launchsimulator` with `-v -v` and a 30 s limit: [`SimulatorDevice.cs#L161-L196`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.iOS.Shared/Hardware/SimulatorDevice.cs#L161-L196).
- At the end xharness kills CoreSimulatorService and the simulator app again: [`BaseOrchestrator.cs#L369-L375`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/Orchestration/BaseOrchestrator.cs#L369-L375), [`BaseOrchestrator.cs#L569-L589`](https://github.com/dotnet/xharness/blob/3aef03a84ca48d693e99157858c6d5d1f0b9ee57/src/Microsoft.DotNet.XHarness.Apple/Orchestration/BaseOrchestrator.cs#L569-L589).

Recommended:

- Turn the watchdogs off before `InstallApp` and before the log stream starts. That is an mlaunch step xharness runs while it prepares a booted simulator, or `--installsim` doing the check. `mlaunch --launchsimulator` already reboots a booted simulator to turn the watchdogs off (14/14 in the reset case), so xharness could run it before `InstallApp`, also for a simulator that is already booted (for example from `Boot()`, without its early return). Its 30 s limit would need to grow (hit in 12 of 14). This moves the reboot; it does not remove it.
- Or restart the log stream when it exits during the run.

Workaround today: the control's step. Run `mlaunch --launchsimbundleid com.apple.Preferences --device :v2:udid=<udid> --sdkroot "$(xcode-select -p)"` once, wait for the reboot to finish, stop mlaunch, then run xharness. `--reset-simulator` is not a workaround (see above).

## Related

- dotnet/macios#25290: the same reboot, a different failure (the simulator stayed shut down). Fixed in mlaunch 1.1.113 through dotnet/xharness#1591.
- dotnet/maui#30795: the lost-app symptom, closed with a retry in dotnet/maui#30796.
- dotnet/maui#21080: an mlaunch log that turns the watchdogs off on an unbooted simulator, with no reboot.
