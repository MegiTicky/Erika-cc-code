# JPCreate2.5 F6F simulator

Computer 25 can fly and log the current radar mission with the release output held off. From the same in-game takeoff setup, run:

```text
autoPilotF6F <ship-id> dry-run
```

The controller writes `f6f_dry_run_<timestamp>.csv`. It records the virtual release decision and uses that decision to enter the normal recovery. Use **A** to abort into recovery or **Ctrl+T** to return control immediately. A dry run requires enough ComputerCraft disk space to write its trace.

Run `autoPilotF6F dry-run` to collect the same telemetry on the original fixed-coordinate steep dive. It reads the target from `autoPilotF6F.config.lua` and uses the fixed-coordinate approach and dive checks.

The onboard dry run uses quaternion roll and pitch control during eligible
TURN, ALIGN, and CRUISE ticks, before close-in approach. The terminal shows
`quaternion approach` while it is active. Compare against the previous surface
controller with `lua f6fSim.lua attitude-approach <flight.csv> [fit.csv ...]`.
The simulator runs the mission with release disabled. Without fit logs, both
controllers receive the same recorded poses to check engagement and fallback.
With fit logs, each controller drives its own simulated aircraft.

## Replay and fit on the desktop

Run this in PowerShell from `F6F_Autopilot` with Lua 5.1 on the PATH:

```powershell
$logDir = 'C:\Users\lauya\curseforge\minecraft\Instances\JPCreate2.5\saves\world\computercraft\computer\25'
$completed = Join-Path $logDir 'f6f_drop_1797687409136.csv'
$missed = Join-Path $logDir 'f6f_drop_1797687337051.csv'
$fit = @(Get-ChildItem -LiteralPath $logDir -File -Filter 'f6f_*.csv' |
    Where-Object { $_.Name -match '^f6f_(drop|dry_run)_\d+\.csv$' -and $_.FullName -notin @($completed, $missed) } |
    ForEach-Object FullName)

lua f6fSim.lua replay $completed --details
lua f6fSim.lua validate $completed $missed @fit
lua f6fSim.lua html $missed 'f6f-flight-replay.html' @fit
```

Use `replay` on an 8° radar or 35° fixed-coordinate steep-dive CSV to compare logged phases, outputs, and decisions against the Lua controller. The optional `--details` shows each differing tick. Older logs estimate pitch rate from adjacent rows, reconstruct radar timing from the recorded messages, and hold the estimated remote throttle between sends. Dry-run logs capture the pitch rate, full radar coordinates and fix timestamp when applicable, and transmitted throttle and timestamp. The ROM receiver sends no actuator feedback.

Use `validate` to fit runway acceleration and airborne dynamics from the supplied training logs. Holdouts are used only for validation. The simulator runs the Lua controller with simulated ComputerCraft I/O, the case's radar and timer schedule, and its first measured aircraft state. The forecast metrics integrate over recorded command holds separately from the closed-loop runs. Forecasts stop at the end of a case's recorded samples. Keep original CSV names so their timestamps can be read.

The controller clock uses recorded UTC time. Aircraft integration estimates physics time per interval from recorded displacement and velocity, so a slow game tick does not advance the physics by the entire wall-clock gap. The aircraft fit includes airspeed-dependent control authority, flight-path angle, and a stronger aileron response at larger commands. The validation report and animation flag model samples beyond the fitted speed, pitch, or bank range.

The `html` command writes a self-contained animation with synchronized elevation-distance and plan views, a time slider, and playback speed. Cumulative horizontal distance is the elevation view's horizontal axis. Supplying separate fit logs overlays predicted aircraft motion on the recorded flight. The circle marks the configured target tolerance in plan view. Existing output files are protected against overwriting.

Controller reliability changes include a return to bank-and-pull when final-approach track error exceeds 20°, elapsed-time takeoff/flight/recovery timeouts, and a return to manual control after one second of near-zero motion during recovery.

Append `--candidate path\to\autoPilotF6F.lua` to compare a controller file with the baseline on identical starts. The two held-out runs and the high and banked cases in the fit set are printed side by side. Compare release decisions and predicted miss with dive-entry state, track and bank, and pullout altitude loss. The simulator uses the current Small Bomb predictor and reports its predicted impact. A Minecraft pass supplies actual flight and impact observations.

### Initial validation budgets

| Horizon | Pitch | Bank | Track | Horizontal speed | Altitude |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 second | 5° | 6° | 4° | 5 blocks/s | 5 blocks |
| 3 seconds | 10° | 12° | 8° | 8 blocks/s | 15 blocks |

For the full run, the check allows 0.75 s at rotation and dive entry, 10 blocks in dive-entry altitude and pullout altitude loss, 5 blocks/s in dive-entry speed, and 8° in dive-entry pitch and bank. Release decision, recovery reason, and completion should agree on both holdouts. If these checks fail, use the replay and collect a dry-run trace before choosing tuning changes.
