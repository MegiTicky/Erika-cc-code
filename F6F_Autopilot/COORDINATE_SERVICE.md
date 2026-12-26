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
f6f/f6fDispatchFleet
f6f/f6fDispatchFleet spotter [heading]
f6f/f6fDispatchFleet coordinate <center-x> <impact-y> <center-z> <heading>
f6f/f6fDispatchFleet resume
```

Spotter is the default. After each fleet run, it waits for another designation;
press Ctrl+T to exit. `coordinate` and `resume` still run once.

In `spotter` mode, an eligible team member uses the same **F6F Spotter**
spyglass and **Confirm** / **Cancel** buttons as single-plane dispatch. The
confirmed world-block hit, including its elevation, is the common target for
all five sorties. Omit the heading to choose a random spawn side; heading 0
approaches from −Z and heading 90 from +X. The offsets distinguish paste
points, not flight lanes. Only the target must be in the configured area. Use
`coordinate` to enter the point and elevation without a spotter.

Both fleet launch modes allow normal in-game release when the onboard checks
pass. The dispatcher starts each paste three seconds after the previous paste
completes, without waiting for registration, flight, or exact-name cleanup.
Spawn points are not pre-checked for blocks or unrelated ships. Each aircraft
has 30 seconds after paste to register and 30 seconds after assignment to report
flight start. `resume` monitors and retries existing cleanup without launching
another aircraft.

The onboard controller steers to the target with the shared quaternion approach
when orientation, speed and clearance allow it. A bad heading or missed
alignment can be corrected in normal flight; neither triggers a lane recovery.
It still needs a stable approach to enter the dive, and terrain safeguards and
physical pullout still apply. Each aircraft paces toward a nominal approach time
with a 30–60 blocks/s cruise target; turn and dive checks retain their own
speed limits. Approach times are staggered by two seconds and are not hard
entry deadlines. The dispatcher CSV records paste, registration, flight-start,
and dive-entry events. The desktop fit does not validate actual VMod paste or
ROM startup.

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
lua test/f6f_fleet_test.lua
lua f6fSim.lua coordinate
lua f6fSim.lua retry
```
