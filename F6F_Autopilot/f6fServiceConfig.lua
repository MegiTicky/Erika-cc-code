return {
    dimension = "minecraft:overworld",
    teams = {Blue=true, Red=true},
    schematic = "Aircraft_F6F_autobomber_v0.2.7_coordinate.vschem",
    spawnY = 150,
    spawnRadius = 800,
    -- Local JPCreate2.5 test area around the recorded flight sites.
    area = {minX=3300,maxX=6600,minZ=4700,maxZ=7900},
    -- Calibrate the VMod rotation on a release-disconnected paste.
    pasteYawOffset = nil,
    teleportEulerOffset = -90, -- VS positive yaw rotates the local +X nose toward world -Z.
    launchSpeed = 40,
    validatedSchematic = false,
}
