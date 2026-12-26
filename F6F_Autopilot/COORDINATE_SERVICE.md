# F6F coordinate flight service

Coordinate flights activate the bomb release output when the prediction and
flight checks pass. After recovery, a production-spawned aircraft flies
500 blocks on its recovery track before the service removes its VMod islands
by exact paste name. The departure lasts at most 30 seconds. The service
reports the last coordinates. Existing aircraft stay in the world.

## Ground Command Computer

Install `f6fDispatch.lua` and `f6fService.lua` in the same directory.
Edit the operating area and eligible
Minecraft teams at the top of `f6fDispatch.lua`. Keep
one dispatcher running per world. Use a persistent computer because the
dispatcher writes `/f6f-dispatch.state` and its backup.

For the first test, stage the F6F on a clear runway facing down it, or start
while it is already flying. Start both ROMs and find the ship ID from
`ship.getId()` or the VS ship list. Use ROM release `f6f-v0.1.7` or later.

```text
f6f/f6fDispatch existing <ship-id>
```

This mode starts from the aircraft’s current position, heading and velocity.
Leave the existing aircraft free to move with normal ship physics.
The autopilot uses its runway takeoff for a stationary ground start and
enters CLIMB for an airborne start. The controller uses flat terrain mode
with the selected coordinate's elevation, so check the runway and flight
path for obstacles. Use the same flight and tail wiring
as the schematic.

The main ROM bundle includes the tested rollout-and-taper quaternion controller.
Turns use a 70-degree bank cap, level-pitch guidance, 46.9 blocks/s speed hold,
and softened aileron corrections near the commanded bank.

Coordinate flights use the stationary ship flight profile, including the
speed-dependent climb, line-of-sight dive, and up to three approaches on
eligible failures. The designated point remains fixed for the whole flight.

Right-click the **F6F Spotter** spyglass while looking at a loaded world block.
Click **Confirm** to fly to the displayed point. The dispatcher and the
onboard Command Computer exchange assignments and flight status through
Minecraft command storage. The spotter raycast uses world blocks.

## VMod spawn

The dispatcher reads `Aircraft_F6F_autobomber_system.vschem` from the
instance-level `VMod-Schematics` folder. After the paste, the paired main
ROM registers its ship ID and receives the coordinate directly. Guidance
starts in CLIMB from the aircraft’s actual motion under normal physics.

Run `f6fDispatch spawn-test flight` for a fresh paste 10 blocks above the
dispatcher and a dry-run flight to the default coordinate. This mode keeps the
release output disabled. The automatic dispatch uses the configured airspace
and the schematic’s `pasteYawOffset`.

```text
f6f/f6fDispatch validate
f6f/f6fDispatch
```

The spawn defaults are 800 blocks from the marked coordinate and world Y 150.
Only the bearing varies. The dispatcher skips locations with insufficient
clearance.

The dispatcher closes an acknowledged flight after 10 seconds without a
position update. It accepts a new request while failed ship deletions or
chunk-ticket removals retry in the background. Restarting the dispatcher
resumes pending cleanup from its journal.

For an in-game check of automatic deletion, set `releaseEnabled = false`
in the dispatcher and start it in normal mode. Confirm a coordinate with
the spotter and watch for departure and deletion of all three islands.
The `spawn-test` diagnostics keep the pasted aircraft for inspection.

## Five-plane fleet dry run

`f6fDispatchFleet.lua` is a separate ground command; keep it beside
`f6fDispatch.lua` and `f6fService.lua`. Do not run it concurrently with the
single-plane dispatcher. The same onboard bundle handles both assignment
formats; the ROM commands and main/tail pairing version do not change. Each
aircraft does need a bundle that understands the fleet assignment format.

```text
f6f/f6fDispatchFleet dry-run <center-x> <impact-y> <center-z> <heading>
f6f/f6fDispatchFleet resume
```

Heading 0 flies toward +Z; heading 90 flies toward −X. The five parallel
lanes start 48 blocks apart, with a ±7-block corridor around each centerline.
The measured saved wingspan is about 13.3 blocks, but the moving schematic
has not been collision-tested in game. The dispatcher uses 32 blocks as a
provisional aircraft-to-aircraft separation threshold, not a certified margin.
The 15-block virtual effect radius applies around each simulated impact,
not around the lane center or aircraft.

The fleet only accepts dry runs: neither release output fires. It waits for
registration and slot clearance and at least three seconds after the last
paste command returned before placing the next aircraft. A blocked slot,
excess drift, or timing delay stops further pastes; aircraft already assigned
can finish independently. After an interruption, `resume` monitors existing
flights and retries cleanup without launching any more aircraft. The fleet CSV
records paste, registration, flight-start and dive-entry events, plus maximum
cross-track drift, sampled minimum separation and dive-entry spread.

## ROM commands

Main ROM Command Computer:

```text
wget run https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/codex/f6f-coordinate-service/F6F_Autopilot/f6fSetup.lua
```

Tail ROM Turtle:

```text
wget run https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/codex/f6f-coordinate-service/F6F_Autopilot/f6fBoot.lua tail
```

The main ROM checks `f6f-main-release.txt` on each boot and downloads the bundle
from the commit named there. It prints the build commit and the program update
time. Main and tail keep the v0.1.7 pairing version and must be on the same VS
ship. Computer IDs do not need configuration.

To publish a main update, push the tested bundle commit, then update
`f6f-main-release.txt` to its full commit SHA on `codex/f6f-coordinate-service`.
Reboot the main ROM to load it using the same startup command.

The main terminal reports `Tail paired. On standby for coordinate request.`
after the tail acknowledges pairing. The ROM Configuration tab continues to
show `running line 1` while the service is listening.

## Desktop checks

```powershell
lua test/f6f_service_test.lua
lua f6fSim.lua coordinate
lua f6fSim.lua retry
```
