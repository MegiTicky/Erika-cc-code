return {
    -- Default airborne climb. Start the program once the plane spawns with forward speed.
    airStartSeconds = 5,

    -- Fixed JPCreate2.5 test site. Headings use 0 = south, 90 = west.
    -- Mission accepts a ground or airborne start; runwayHeading is a legacy fallback.
    dimension = "minecraft:overworld",
    targetX = 4714, targetY = 17, targetZ = 5925,
    runwayHeading = 176, approachHeading = 20,
    climbDistance = 365,              -- From the starting position to the turn gate
    approachHeight = 140,             -- Blocks above the measured target surface
    diveEntryDistance = 160,          -- Blocks before the target along the approach
    alignmentDistance = 135,          -- Straight approach before dive entry
    turnRadius = 80,                  -- Approximate radius from the manual turn

    -- Measure these in manual flight. Speeds are in blocks/second.
    rotationSpeed = 25, cruiseSpeed = 40,
    minTurnSpeed = 35, minDiveSpeed = 35, maxDiveSpeed = 81,
    recoveryLoss = 45, recoveryDistance = 100,
    aircraftRadius = 16, aircraftDepth = 5, -- Provisional bounds, check on the F6F
    clearanceMargin = 12,
    controlDelay = 0.3,               -- Seconds reserved for control and observation delay

    -- Initial tuning for a shallow, unloaded pass. Adjust from recorded flights.
    maxBank = 85, turnPull = 14, turnFloorMargin = 20,
    rotationPitch = 12, climbPitch = 14, missionClimbPitch = 33, divePitch = 24, recoveryPitch = 18,
    approachWidth = 20, waypointRadius = 24, stableTicks = 12,
    trackTolerance = 6, bankTolerance = 8, altitudeTolerance = 8,
    takeoffTimeout = 20, flightTimeout = 120, recoveryTimeout = 20,
    rollGain = 0.65, rollDamping = 0.15,
    pitchGain = 1, pitchDamping = 0.15, throttleGain = 1,
    cruiseThrottle = 10, diveThrottle = 5,
    forward = "+x",
    remoteComputer = 27,             -- Mission throttle and rudder over the right modem
    outputs = {
        rollLeft = "left", rollRight = "right", pitchUp = "top", pitchDown = "bottom",
        release = "back", secondRelease = "front",
    },

    -- Integer block offset from the onboard Command Computer to the Warium block.
    -- Calibrate even for a dry run. Facing is the bomb block's shipyard direction.
    rack = {x = nil, y = nil, z = nil, facing = "down", block = "wario:super_heavy_bomb"},
    releaseEnabled = false,
    flightOnly = true,
    flatTerrainMode = true,           -- Temporary flight test: no obstacle detection
    flatMinimumAboveTarget = 50,      -- Minimum aircraft underside Y above target Y
    releaseTolerance = 20, fineRadius = 21,
    smallBombLevelDrop = true,        -- Hold approach altitude during the Small Bomb pass
    pulseTicks = 2,
    -- Optional measured deck rectangles, keyed by decimal radar ship ID strings.
    -- minX, maxX, minZ, maxZ, and deckY are unscaled shipyard block offsets from
    -- ship.getShipyardPosition() on the configured target ship.
    radarShipDecks = {},

    -- Overworld inclusive build range. The survey reads only the planned corridors.
    minY = -64, maxY = 319, maxSurveyCells = 8000,
    loadSurveyChunks = true,
    surveySampleSpacing = 256,       -- Sparse route estimate, not obstacle clearance
    surveyEstimateMargin = 100,      -- Extra altitude over highest sparse sample
    surveyLookaheadSeconds = 4,      -- Priority scan distance ahead of aircraft
}
