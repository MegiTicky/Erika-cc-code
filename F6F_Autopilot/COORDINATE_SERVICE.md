# F6F coordinate flight service

The acceptance build runs coordinate flights with release disabled. Disconnect
the release wire on the test aircraft before booting either ROM. A recovered
aircraft stays in the world and the service reports its last coordinates.

## Ground Command Computer

Install `f6fDispatch.lua` and `f6fService.lua` in the same directory.
Attach a Some Peripherals radar for automatic VMod spawning. Edit the operating area and eligible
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

Coordinate flights use the stationary ship flight profile, including the
speed-dependent climb, line-of-sight dive, and up to three approaches on
eligible failures. The designated point remains fixed for the whole flight.

Right-click the **F6F Spotter** spyglass while looking at a loaded world block.
Click **Confirm** to fly to the displayed point. The dispatcher and the
onboard Command Computer exchange assignments and flight status through
Minecraft command storage. The spotter raycast uses world blocks.

## VMod spawn

The launcher reads `Aircraft_F6F_autobomber_v0.2.7_coordinate.vschem` from the
instance-level `VMod-Schematics` folder. The source is
`Aircraft_F6F_autobomber_v0.2.7.vschem`. Grand Operation’s VMod 0.1.3 workflow
loads the filename including `.vschem`, places it with a parenthesized
rotation, and verifies the new ship via radar because the command status alone
is unreliable.

Test-paste the acceptance schematic in the local world. Verify release wiring,
the onboard chunk loader, the redstone boot, the ship’s actual heading after
paste, and its hold and launch behavior. Set `pasteYawOffset` from the measured
heading and set `validatedSchematic = true` after those checks.

```text
f6f/f6fDispatch validate
f6f/f6fDispatch
```

The spawn defaults are 800 blocks from the marked coordinate and world Y 150.
Only the bearing varies. The dispatcher skips locations with insufficient
clearance.

## ROM commands

Main ROM Command Computer:

```text
wget run https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/codex/f6f-coordinate-service/F6F_Autopilot/f6fBoot.lua main
```

Tail ROM Turtle:

```text
wget run https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/codex/f6f-coordinate-service/F6F_Autopilot/f6fBoot.lua tail
```

Reboot both ROMs after updating the bootstrap’s pinned tag. The two ROMs must
be on the same VS ship. Computer IDs do not need configuration.

The main terminal reports `Tail paired. On standby for coordinate request.`
after the tail acknowledges pairing. The ROM Configuration tab continues to
show `running line 1` while the service is listening.

## Desktop checks

```powershell
lua test/f6f_service_test.lua
lua f6fSim.lua coordinate
lua f6fSim.lua retry
```
