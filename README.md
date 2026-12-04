# macios-mlaunch-watchdog-reboot-repro

xharness installs an app on an already-booted iOS simulator, then `mlaunch --launchsimbundleid` disables the simulator watchdogs, which reboots the simulator right after the install. The app is then sometimes not found at launch (`FBSOpenApplicationServiceErrorDomain` code 4, `HE0042`, xharness exit 83). The reboot is deterministic; its link to the lost app is what this repo measures.

CI: (run link added after the first run)
Upstream issue: (to be filed)

## Repro

On a Mac with Xcode 27.2 and the iOS simulator runtimes:

```sh
dotnet workload install ios --version 11.0.100.1
dotnet tool restore
dotnet build -c Debug
./scripts/run-all.sh 15 false results bin/Debug/net11.0-ios/iossimulator-arm64/WatchdogRepro.app
python3 scripts/assert-and-summarize.py results/results.jsonl 15 results/summary.md
```

## Versions

- .NET SDK 11.0.100, iOS workload set 11.0.100.1
- `Microsoft.DotNet.XHarness.CLI` 11.0.0-prerelease.26569.1 (bundles mlaunch; xharness main 3aef03a84)
- Xcode 27.2, newest general iOS simulator runtime on the `xcode-27` runner

## Legs

Each iteration creates a fresh simulator, boots it, runs `xharness apple run` on a tiny app that writes a marker file and exits, and samples the simulator state and `launchd_sim` pid once per second. The app never runs from user code that could affect the simulator.

| Leg | What differs | Expected |
|---|---|---|
| Bug (`default`) | xharness installs onto the freshly booted simulator | Booted, Shutting Down, Booted (new `launchd_sim` pid) right after the install, every iteration |
| Control (`predisabled`) | mlaunch first launches Settings, so the watchdogs are already disabled and that reboot has happened before the install | No reboot after the install; the app always runs |

The control is also the workaround: pre-disabling the watchdogs before xharness installs. Whether that prevents lost apps depends on the bug leg's lost-app count, which is reported but not asserted because it is probabilistic. The matrix runs the legs on an idle and on a CPU and disk stressed host, where the failures cluster.

CI is green only when every bug iteration shows the reboot after a successful install, no control iteration does, and the control app always runs. The job summary lists expected against observed per leg, including the bug leg's `app did not run` count. Logs, simulator log streams and per-second state samples are uploaded as artifacts.

## Root cause and recommended fix

mlaunch (closed source, tracked with label `mlaunch` in dotnet/macios) runs `Services.DisableSimulatorWatchdogsAsync`, which edits the springboard and frontboard plists and reboots the simulator via `SimulatorDevice.RebootAsync`, on the launch after xharness already installed the app (`BaseOrchestrator.cs:323` installs, `AppRunnerBase.cs:311` `Boot()` is a no-op, then the launch).

Recommended: disable the watchdogs before xharness installs (or when the simulator is first booted), so no reboot happens between install and launch.

Related: dotnet/maui#30795 (same symptom, closed by a retry in dotnet/maui#30796), dotnet/macios#25290 (different failure after the same reboot).
