-- Airborne heading test for the JPCreate2.5 F6F on computer 25.
local noseAxes = {
    ["+x"] = {1, 0}, ["-x"] = {-1, 0},
    ["+z"] = {0, 1}, ["-z"] = {0, -1},
}
local throttleSide, rollRight, rollLeft, pitchUp, pitchDown = "front", "right", "left", "top", "bottom"
local maxBank, maxPull = 65, 14
local nearNorth, headingTolerance, minCorrectionBank, rolloutLead = 20, 1, 16, 0.35
local cruiseBankRate = 30
local duration, interval = 60, 0.05
local modemSide, protocol = "right", "f6f-remote-v1"
local minTrackSpeed, trackRateTime = 20, 0.2
local trackRecoverySpeed = 24
local driftThreshold, confirmationTicks = 2, 3
local sendInterval, rudderDeadband, rudderLimit, rudderRate = 0.1, 2, 5, 20

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function rotation()
    local q = ship.getQuaternion()
    assert(q and finite(q.x) and finite(q.y) and finite(q.z) and finite(q.w), "Invalid ship quaternion")
    local length = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
    assert(finite(length) and length > 0, "Invalid ship quaternion length")
    return q.x/length, q.y/length, q.z/length, q.w/length
end

-- CC:VS returns a ship-to-world quaternion. Rotate local directions, including local up.
local function rotate(qx, qy, qz, qw, x, y, z)
    local tx, ty, tz = 2*(qy*z-qz*y), 2*(qz*x-qx*z), 2*(qx*y-qy*x)
    return x + qw*tx + qy*tz - qz*ty,
        y + qw*ty + qz*tx - qx*tz,
        z + qw*tz + qx*ty - qy*tx
end

local function heading(x, z)
    return math.deg(math.atan2(x, -z)) % 360
end

local function signedAngle(degrees)
    return (degrees + 180) % 360 - 180
end

local function checkSouth()
    local qx, qy, qz, qw = rotation()
    local _, upY = rotate(qx, qy, qz, qw, 0, 1, 0)
    assert(upY >= math.cos(math.rad(20)), "Level the plane and point its nose south before checking")
    local bestAxis, bestHeading, closest = nil, nil, math.huge
    for name, axis in pairs(noseAxes) do
        local x, _, z = rotate(qx, qy, qz, qw, axis[1], 0, axis[2])
        local direction = heading(x, z)
        local distance = math.abs(direction - 180)
        if distance < closest then
            bestAxis, bestHeading, closest = name, direction, distance
        end
    end
    assert(closest <= 20, "Point the nose closer to south before checking")
    print(("Local nose %s points %.1f deg (south = 180). If the nose is visibly south, use this command airborne:")
        :format(bestAxis, bestHeading))
    print("f6fTurnNorth run " .. bestAxis)
end

local function attitude(axis)
    local qx, qy, qz, qw = rotation()
    local fx, fy, fz = rotate(qx, qy, qz, qw, axis[1], 0, axis[2])
    local ux, uy, uz = rotate(qx, qy, qz, qw, 0, 1, 0)
    local horizontal = math.sqrt(fx*fx + fz*fz)
    assert(horizontal >= 0.1, "Nose is too close to vertical to measure heading")
    local rx, rz = -fz/horizontal, fx/horizontal
    local omega = ship.getOmega()
    assert(omega and finite(omega.x) and finite(omega.y) and finite(omega.z), "Invalid ship angular velocity")
    -- Differentiate atan2(fx, -fz) using the world-space nose velocity omega cross forward.
    local headingRate = -omega.y + fy*(omega.x*fx + omega.z*fz)/(horizontal*horizontal)
    return heading(fx, fz), math.deg(math.atan2(ux*rx + uz*rz, uy)),
        math.deg(math.atan2(fy, horizontal)),
        math.deg(omega.x*fx + omega.y*fy + omega.z*fz),
        math.deg(omega.x*rx + omega.z*rz), math.deg(headingRate)
end

local function splitOutput(value, positiveSide, negativeSide)
    redstone.setAnalogOutput(positiveSide, math.floor(clamp(value, 0, 15) + 0.5))
    redstone.setAnalogOutput(negativeSide, math.floor(clamp(-value, 0, 15) + 0.5))
end

local function cruiseBank(distance, direction, bank, correcting, rollOut, canStart, dt)
    local reason
    if correcting and (distance <= headingTolerance or rollOut or direction ~= correcting or distance > nearNorth) then
        correcting = nil
        if distance > nearNorth then
            reason = "outside_fine_range"
        elseif distance <= headingTolerance then
            reason = "within_tolerance"
        elseif rollOut then
            reason = "predicted_rollout"
        else
            reason = "error_reversed"
        end
    elseif not correcting and canStart then
        correcting = direction
        reason = "three_same_side_updates"
    end
    -- Meet the acquisition bank at 20 degrees and taper to zero near alignment.
    local target = correcting and correcting*1.15*nearNorth*(distance-headingTolerance)/
        (nearNorth-headingTolerance) or 0
    local step = cruiseBankRate*clamp(dt, 0, interval)
    return bank + clamp(target-bank, -step, step), correcting, reason
end

local function run(axis, romID, bankOnly, waypoint)
    local timeoutTimer, controlTimer
    local log
    local opened, modemReady, sequence = false, false, 0
    local function send(power, rudder)
        sequence = sequence + 1
        assert(rednet.isOpen(modemSide) and rednet.send(romID, {
            throttle = power, rudder = rudder, sentAt = os.epoch("utc"), sequence = sequence,
        }, protocol), "Right modem could not send")
    end

    local ok, reason = pcall(function()
        if romID then
            redstone.setAnalogOutput(throttleSide, 0)
            if not rednet.isOpen(modemSide) then
                rednet.open(modemSide)
                opened = true
            end
            modemReady = true
        end
        local start = os.epoch("utc")
        local desiredCourse = 0
        if waypoint then
            local position = ship.getWorldspacePosition()
            assert(position and finite(position.x) and finite(position.z), "Invalid ship position")
            local dx, dz = waypoint.x-position.x, waypoint.z-position.z
            assert(finite(dx) and finite(dz) and (dx ~= 0 or dz ~= 0), "Choose a waypoint away from the plane")
            desiredCourse = heading(dx, dz)
            local path = ("f6f_cruise_%d.csv"):format(start)
            log = assert(fs.open(path, "w"))
            log.writeLine("elapsed_s,bearing_deg,track_deg,error_deg,bank_deg,command_bank_deg,speed_blocks_s,course_rate_deg_s,state,event")
            print(("Holding %.1f deg for 60 seconds. Log: %s"):format(desiredCourse, path))
        end
        local nextLog = 0
        local oppositeTurn
        local holdingHeading = false
        local driftDirection, driftTicks, driftWasLarge = nil, 0, false
        local previousTrack, previousSample, lastSend
        local lastBank, correcting, lastControl, lastState = 0, nil, nil, nil
        local trackRate, rudder = 0, 0
        local smoothWaypoint = waypoint and not waypoint.baseline
        local cruiseReady, reacquiring, trackTicks = false, false, 0
        timeoutTimer = os.startTimer(duration)

        while true do
            local elapsed = (os.epoch("utc") - start)/1000
            if elapsed >= duration then return "60 seconds elapsed" end
            local yaw, roll, pitch, rollRate, pitchRate, headingRate = attitude(axis)
            local track, speed, slip, rudderTarget, trackEvent
            local course, courseRate = yaw, headingRate
            if romID then
                local velocity = ship.getVelocity()
                assert(velocity and finite(velocity.x) and finite(velocity.z), "Invalid ship velocity")
                speed = math.sqrt(velocity.x*velocity.x + velocity.z*velocity.z)
                -- After cruise begins, require a sustained speed recovery before trusting track again.
                if cruiseReady and not previousTrack and speed >= trackRecoverySpeed then
                    trackTicks = trackTicks + 1
                else
                    trackTicks = 0
                end
                if speed >= minTrackSpeed and (not cruiseReady or previousTrack or trackTicks >= confirmationTicks) then
                    track = heading(velocity.x, velocity.z)
                    slip = signedAngle(track - yaw)
                    local dt = previousSample and elapsed - previousSample or 0
                    if dt > 0 then
                        local rate = signedAngle(track - previousTrack)/dt
                        trackRate = trackRate + dt/(trackRateTime+dt)*(rate-trackRate)
                    end
                    course, courseRate = track, trackRate
                    if not bankOnly then
                        local magnitude = clamp((math.abs(slip)-rudderDeadband)*0.5, 0, rudderLimit)
                        rudderTarget = slip >= 0 and magnitude or -magnitude
                    end
                else
                    trackRate = 0
                end
                if (track ~= nil) ~= (previousTrack ~= nil) then
                    oppositeTurn, driftDirection, driftTicks = nil, nil, 0
                    correcting = nil
                    if cruiseReady then trackEvent = track and "track_recovered" or "track_lost" end
                end
                previousTrack, previousSample = track, track and elapsed or nil
            end
            local error = signedAngle(desiredCourse - course)
            local distance = math.abs(error)
            -- Pick a side once near due south so small heading changes do not flip the bank.
            if distance < 170 then oppositeTurn = nil end
            if distance >= 175 and not oppositeTurn then
                oppositeTurn = (error == -180 or error > 0) and 1 or -1
            end
            local bank = 0
            local fineCorrection = distance <= nearNorth
            local rollOut = fineCorrection and courseRate*error > 0 and
                math.abs(courseRate)*rolloutLead >= distance
            local errorSide = error > 0 and 1 or -1
            local direction = oppositeTurn or errorSide
            local wingsLevel = math.abs(roll) <= 3 and math.abs(rollRate) < 10
            local state, reason
            if cruiseReady and not track then
                holdingHeading, reacquiring = true, false
                state = "track_wait"
            elseif cruiseReady and not reacquiring then
                local settled = lastBank == 0 and wingsLevel
                if not correcting and settled and distance >= driftThreshold and not rollOut then
                    local large = not fineCorrection
                    driftTicks = errorSide == driftDirection and large == driftWasLarge and driftTicks + 1 or 1
                    driftDirection, driftWasLarge = errorSide, large
                else
                    driftDirection, driftTicks = nil, 0
                end
                if driftTicks >= confirmationTicks and not fineCorrection then
                    reacquiring, holdingHeading = true, false
                    driftDirection, driftTicks = nil, 0
                    reason = "three_same_side_updates"
                else
                    bank, correcting, reason = cruiseBank(distance, errorSide, lastBank, correcting, rollOut,
                        driftTicks >= confirmationTicks, lastControl and elapsed-lastControl or interval)
                    holdingHeading = bank == 0 and not correcting
                    state = correcting and "correct" or (holdingHeading and wingsLevel and "hold" or "settle")
                end
            end
            if not state then
                if holdingHeading then
                    -- Wait for the wings to settle and for drift to persist on one side.
                    if distance >= driftThreshold and not rollOut and wingsLevel then
                        driftTicks = errorSide == driftDirection and driftTicks + 1 or 1
                        driftDirection = errorSide
                        if driftTicks >= confirmationTicks then holdingHeading = false end
                    else
                        driftDirection, driftTicks = nil, 0
                    end
                elseif distance <= headingTolerance or rollOut then
                    holdingHeading = true
                    driftDirection, driftTicks = nil, 0
                end
                if not holdingHeading then
                    local minimumBank = fineCorrection and minCorrectionBank or 0
                    bank = direction*clamp(distance*1.15, minimumBank, maxBank)
                elseif smoothWaypoint and track and distance <= driftThreshold and wingsLevel then
                    cruiseReady, reacquiring = true, false
                    driftDirection, driftTicks = nil, 0
                    reason = "cruise_ready"
                end
                state = not fineCorrection and "acquire" or (holdingHeading and "hold" or "correct")
            end
            if log then
                local events = {}
                if state ~= lastState then events[#events+1] = (lastState or "start") .. "_to_" .. state end
                if reason then events[#events+1] = reason end
                if trackEvent then events[#events+1] = trackEvent end
                log.writeLine(("%.3f,%.3f,%s,%+.3f,%+.3f,%+.3f,%.2f,%+.3f,%s,%s"):format(
                    elapsed, desiredCourse, track and ("%.3f"):format(track) or "", error, roll, bank, speed,
                    courseRate, state, table.concat(events, "/")))
            end
            lastBank, lastControl, lastState = bank, elapsed, state
            local pull = 0
            if bank*roll > 0 then
                pull = maxPull*clamp((math.min(math.abs(bank), math.abs(roll))-10)/(maxBank-10), 0, 1)
            end
            if (os.epoch("utc") - start)/1000 >= duration then return "60 seconds elapsed" end

            local rollOutput = 0.65*(bank-roll) - 0.15*rollRate
            if holdingHeading and math.abs(roll) <= 1.5 and math.abs(rollRate) <= 5 then
                rollOutput = 0
            end
            splitOutput(rollOutput, rollRight, rollLeft)
            splitOutput(-pitch - 0.15*pitchRate + pull, pitchUp, pitchDown)
            if romID then
                local sendTime = os.epoch("utc")
                if not lastSend or sendTime-lastSend >= sendInterval*1000 then
                    local step = rudderRate*sendInterval
                    rudder = rudderTarget and rudder + clamp(rudderTarget-rudder, -step, step) or 0
                    send(8, rudder)
                    lastSend = sendTime
                end
            else
                redstone.setAnalogOutput(throttleSide, 8)
            end
            if elapsed >= nextLog then
                if romID then
                    print(("%02ds hdg %05.1f trk %s slip %s bank %+.1f->%+.1f rud %+.1f")
                        :format(math.floor(elapsed), yaw, track and ("%05.1f"):format(track) or "slow",
                            slip and ("%+.1f"):format(slip) or "--", roll, bank, rudder))
                else
                    print(("%02ds  heading %05.1f  error %+.1f  bank %+.1f -> %+.1f")
                        :format(math.floor(elapsed), yaw, error, roll, bank))
                end
                nextLog = math.floor(elapsed) + 1
            end

            controlTimer = os.startTimer(interval)
            while true do
                local event, value = os.pullEventRaw()
                if event == "terminate" or (event == "char" and value:lower() == "a") then
                    return "Turn stopped by pilot"
                end
                if event == "timer" then
                    if value == timeoutTimer then return "60 seconds elapsed" end
                    if value == controlTimer then
                        controlTimer = nil
                        break
                    end
                end
            end
        end
    end)

    for _, side in ipairs({throttleSide, rollRight, rollLeft, pitchUp, pitchDown}) do
        redstone.setAnalogOutput(side, 0)
    end
    if modemReady and not pcall(send, 0, 0) then
        print("Neutral command could not be sent. ROM watchdog will cut throttle.")
    end
    if opened and rednet.isOpen(modemSide) then rednet.close(modemSide) end
    if controlTimer then os.cancelTimer(controlTimer) end
    if timeoutTimer then os.cancelTimer(timeoutTimer) end
    if log then log.close() end
    if not ok then error(reason, 0) end
    print(reason .. ". Manual control.")
end

local mode, argument, option, coordinateZ, variant = ...
local axis = noseAxes[argument or "+x"]
local romID = tonumber(argument)
local validROM = romID and romID >= 0 and romID < 65533 and romID % 1 == 0
local waypointX, waypointZ = tonumber(option), tonumber(coordinateZ)
if mode == "check" and argument == "south" then
    checkSouth()
elseif mode == "run" and axis then
    run(axis)
elseif mode == "remote" and validROM and
    (option == nil or option == "bank-only") then
    run(noseAxes["+x"], romID, option == "bank-only")
elseif mode == "waypoint" and validROM and finite(waypointX) and finite(waypointZ) and
    (variant == nil or variant == "baseline") then
    run(noseAxes["+x"], romID, false, {x=waypointX, z=waypointZ, baseline=variant == "baseline"})
else
    print("Usage: f6fTurnNorth check south | f6fTurnNorth run [+x|-x|+z|-z]")
    print("       f6fTurnNorth remote <rom-id> [bank-only]")
    print("       f6fTurnNorth waypoint <rom-id> <x> <z> [baseline]")
end
