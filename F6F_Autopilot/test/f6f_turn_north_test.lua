-- Run from F6F_Autopilot with desktop Lua 5.1.
local function orientation(yaw, bank)
    -- Model the +Z nose: yaw about world Y, then bank about aircraft +Z.
    local y, z = math.rad(180-yaw)/2, math.rad(bank or 0)/2
    return {x=math.sin(y)*math.sin(z), y=math.sin(y)*math.cos(z),
        z=math.cos(y)*math.sin(z), w=math.cos(y)*math.cos(z)}
end

local identity = orientation(180)
local function replay(mode, argument, sample, stopEvent, delayTimer, omegaAt, remote)
    local now, timerId, samples, writes = 0, 0, 0, 0
    local timers, outputs, frames, messages = {}, {}, {}, {}
    local env = setmetatable({}, {__index=_G})
    env.print = function(line) messages[#messages+1] = line end
    env.ship = {
        getQuaternion=function() samples=samples+1; return sample(samples) end,
        getOmega=function() return omegaAt and omegaAt(samples) or {x=0,y=0,z=0} end,
    }
    local packets, modemOpen = {}, false
    local logLines, logClosed = {}, false
    if remote then
        env.ship.getVelocity = function() return remote.velocity(samples) end
        env.rednet = {
            isOpen=function(side) assert(side == "right"); return modemOpen end,
            open=function(side) assert(side == "right"); modemOpen=true end,
            close=function(side) assert(side == "right"); modemOpen=false end,
            send=function(id, message, protocol)
                assert(id == 27 and protocol == "f6f-remote-v1" and message.sentAt == now)
                assert(message.sequence == #packets+1 and math.abs(message.rudder) <= 5)
                packets[#packets+1] = message
                if message.throttle == 8 then
                    assert(outputs.front == 0, "Remote mode powered the local throttle")
                    frames[#frames+1] = {left=outputs.left, right=outputs.right, up=outputs.top}
                end
                return true
            end,
        }
        if mode == "waypoint" then
            env.ship.getWorldspacePosition = function() return {x=100, z=100} end
            env.fs = {open=function(path, flags)
                assert(path == "f6f_cruise_0.csv" and flags == "w")
                return {
                    writeLine=function(line) logLines[#logLines+1] = line end,
                    close=function() logClosed = true end,
                }
            end}
        end
    end
    env.redstone = {
        setAnalogOutput=function(side, value)
            assert(side ~= "back" and value >= 0 and value <= 15)
            outputs[side], writes = value, writes+1
            if side == "front" and value == 8 then
                frames[#frames+1] = {left=outputs.left, right=outputs.right, up=outputs.top}
            end
        end,
    }
    env.os = {
        epoch=function() return now end,
        startTimer=function(seconds)
            timerId=timerId+1
            timers[timerId]=now+seconds*1000
            return timerId
        end,
        cancelTimer=function(id) timers[id]=nil end,
        pullEventRaw=function()
            if stopEvent then return stopEvent, "A" end
            if delayTimer then
                now, timers[2] = 60100, nil
                return "timer", 2
            end
            local first, deadline
            for id, time in pairs(timers) do
                if not deadline or time < deadline then first, deadline = id, time end
            end
            assert(first, "Expected a pending timer")
            timers[first], now = nil, deadline
            return "timer", first
        end,
    }
    local program = setfenv(assert(loadfile("f6fTurnNorth.lua")), env)
    local ok, err = pcall(program, mode, argument, remote and remote.option, remote and remote.z,
        remote and remote.variant)
    if mode == "run" or mode == "remote" or mode == "waypoint" then
        for _, side in ipairs({"front", "right", "left", "top", "bottom"}) do
            assert(outputs[side] == 0, side .. " was not cleared")
        end
        assert(next(timers) == nil, "Timer was left active")
    end
    assert(not modemOpen, "Modem was left open")
    if mode == "waypoint" then assert(logClosed, "Cruise log was left open") end
    return ok, err, frames, table.concat(messages, "\n"), writes, now, packets, logLines
end

local function constant(quaternion)
    return function() return quaternion end
end

for yaw, axis in pairs({[0]="-z", [90]="-x", [180]="+z", [270]="+x"}) do
    local ok, err, _, messages, writes = replay("check", "south", constant(orientation(yaw)))
    assert(ok, err)
    assert(writes == 0 and messages:find("f6fTurnNorth run " .. axis, 1, true), messages)
end

for _, case in ipairs({
    {yaw=0, bank=35, own="left", other="right", pull=false},
    {yaw=90, bank=-35, own="left", other="right", pull=true},
    {yaw=270, bank=35, own="right", other="left", pull=true},
    {yaw=180, bank=0, own="right", other="left", pull=false},
}) do
    local ok, err, frames, messages = replay("run", "+z", constant(orientation(case.yaw, case.bank)), "char")
    assert(ok, err)
    assert(messages:find(("heading %05.1f"):format(case.yaw), 1, true), messages)
    assert(frames[1][case.own] > 0 and frames[1][case.other] == 0, messages)
    assert((frames[1].up > 0) == case.pull, messages)
end

local ok, err, frames, messages = replay("run", nil, constant(identity), "char")
assert(ok, err)
assert(messages:find("heading 090.0", 1, true) and frames[1].left > 0, "Expected +X by default")

for _, side in ipairs({-1, 1}) do
    local turnSide = side > 0 and "left" or "right"
    ok, err, frames, messages = replay("run", "+z", constant(orientation(side*3, -side*12)), "char")
    assert(ok, err)
    assert(messages:find(("-> %+.1f"):format(-side*16), 1, true), messages)
    assert(frames[1][turnSide] > 0 and frames[1].up > 0, "Near-north bank and pull did not engage")

    ok, err, frames = replay("run", "+z", function(index)
        if index > 14 then return {} end
        local bank = index >= 6 and index <= 8 and -side*4 or 0
        return orientation(side*3, bank)
    end, nil, nil, function(index)
        if index >= 9 and index <= 11 then
            -- Still rolling, even though the wings have reached level.
            local yaw = math.rad(side*3)
            local rate = math.rad(-side*12)
            return {x=rate*math.sin(yaw), y=0, z=-rate*math.cos(yaw)}
        end
        local approaching = index <= 5 and index % 2 == 1
        return {x=0, y=math.rad(approaching and side*10 or -side*10), z=0}
    end)
    assert(not ok and #frames == 14, err)
    for index = 1, 5 do
        assert(frames[index].left == 0 and frames[index].right == 0, "Rollout threshold chatter restarted the turn")
    end
    for index = 6, 13 do
        assert(frames[index][turnSide] == 0, "Correction restarted before the plane settled and drift persisted")
    end
    assert(frames[14][turnSide] > 0, "Three settled ticks of drift should restart the turn")

    ok, err, frames = replay("run", "+z", constant(orientation(side*0.75)), "char")
    assert(ok, err)
    assert(frames[1].left == 0 and frames[1].right == 0, "Expected wings level within 1 degree")
end

ok, err, frames = replay("run", "+z", function(index)
    if index > 9 then return {} end
    local side = index % 2 == 0 and 1 or -1
    return orientation(index == 1 and 0 or side*2.2, side*1.4)
end)
assert(not ok and #frames == 9, err)
for _, frame in ipairs(frames) do
    assert(frame.left == 0 and frame.right == 0, "Heading jitter or a small bank produced a roll command")
end

local _, now
ok, err, frames, messages, _, now = replay("run", "+z", constant(orientation(0)))
assert(ok, err)
assert(now == 60000 and #frames >= 1199 and #frames <= 1200)
assert(messages:find("60 seconds elapsed", 1, true))
assert(frames[1].left == 0 and frames[1].right == 0)

ok, err, frames = replay("run", "+z", constant(identity), nil, true)
assert(ok, err)
assert(#frames == 1, "Control continued after the wall-clock deadline")

ok, err, frames = replay("run", "+z", function(index) return index == 1 and identity or {} end)
assert(not ok and err:find("Invalid ship quaternion", 1, true) and #frames == 1)

ok, err, frames = replay("run", "+z", function(index)
    return index <= 2 and orientation(index == 1 and 179 or 181) or {}
end)
assert(not ok and #frames == 2 and frames[1].left > 0 and frames[2].left > 0,
    "Heading jitter around south flipped the bank command")

ok, err, _, messages = replay("run", "+z", constant(identity), "terminate")
assert(ok, err)
assert(messages:find("Turn stopped by pilot", 1, true))

local function velocity(track, speed)
    local angle = math.rad(track)
    return {x=math.sin(angle)*speed, z=-math.cos(angle)*speed}
end

-- orientation() models +Z; its +X nose points 90 degrees left of that heading.
local noseNorth = constant(orientation(90))
for _, side in ipairs({-1, 1}) do
    local packets
    ok, err, frames, messages, _, now, packets = replay("remote", "27", noseNorth, "char", nil, nil, {
        velocity=function() return velocity(side*30, 50) end,
    })
    assert(ok, err)
    assert(frames[1][side > 0 and "left" or "right"] > 0, "Bank should correct track even with the nose north")
    assert(packets[1].rudder == side*2 and packets[2].throttle == 0 and packets[2].rudder == 0)
end

local packets
ok, err, frames, messages, _, now, packets = replay("remote", "27", constant(orientation(89)), nil, nil, nil, {
    velocity=function(index)
        if index >= 5 and index <= 6 then return velocity(180, 19) end
        if index >= 10 then return {x=0/0, z=0} end
        return velocity(index >= 7 and 3 or 3.5, 50)
    end,
})
assert(not ok and err:find("Invalid ship velocity", 1, true))
assert(#packets == 6 and math.abs(packets[1].rudder-1.25) < 0.001, "Wrapped slip should be +4.5 degrees")
assert(packets[2].sentAt-packets[1].sentAt == 100)
assert(packets[3].rudder == 0 and frames[3].left == 0 and frames[3].right == 0, "Expected low-speed fallback")
assert(packets[4].rudder > 0 and frames[5].left > 0, "Expected clean track and rudder recovery")
assert(packets[6].rudder == 0 and packets[6].throttle == 0, "Expected neutral after sensor failure")

ok, err, frames, messages, _, now, packets = replay("remote", "27", noseNorth, nil, nil, nil, {
    option="bank-only", velocity=function() return velocity(30, 50) end,
})
assert(ok, err)
assert(now == 60000 and #packets == 601 and frames[1].left > 0)
for index, packet in ipairs(packets) do
    assert(packet.rudder == 0 and packet.throttle == (index == #packets and 0 or 8))
end

local function waypointReplay(tracks, variant, speeds)
    local ok, err, _, _, _, _, packets, lines = replay("waypoint", "27", constant(orientation(180)), nil, nil, nil, {
        option="1000", z="100", variant=variant,
        velocity=function(index)
            -- End this replay on sensor failure and check the same shutdown path as a real failure.
            return tracks[index] and velocity(90+tracks[index], speeds and speeds[index] or 50) or {x=0/0, z=0}
        end,
    })
    assert(not ok and err:find("Invalid ship velocity", 1, true))
    local neutral = packets[#packets]
    assert(neutral.throttle == 0 and neutral.rudder == 0 and #lines == #tracks+1)
    local rows = {}
    for i = 2, #lines do
        local bearing, track, error, bank, rate, state, event =
            lines[i]:match("^[^,]*,([^,]*),([^,]*),([^,]*),[^,]*,([^,]*),[^,]*,([^,]*),([^,]*),(.*)$")
        assert(tonumber(bearing) == 90)
        if track ~= "" then
            assert(math.abs(tonumber(track)-90-tracks[i-1]) < 0.001)
            assert(math.abs(tonumber(error)+tracks[i-1]) < 0.001)
        end
        rows[i-1] = {track=tonumber(track), bank=tonumber(bank), rate=tonumber(rate), state=state, event=event}
    end
    return rows
end

for _, side in ipairs({-1, 1}) do
    local tracks = {0, 3*side, -3*side, 3*side, 3*side, 3*side, 3*side, 0, 0, 0}
    local rows = waypointReplay(tracks)
    for i = 1, 5 do assert(rows[i].bank == 0, "Transient drift commanded bank") end
    assert(rows[6].event == "hold_to_correct/three_same_side_updates" and rows[6].bank*side == -1.5)
    assert(rows[7].bank*side < -1.5 and math.abs(rows[7].bank) < 3)
    assert(rows[8].event == "correct_to_settle/within_tolerance" and rows[8].bank*side < 0)
    assert(rows[9].event == "settle_to_hold" and rows[9].bank == 0)
end

local acquisition = waypointReplay({60})
assert(acquisition[1].bank == -65 and acquisition[1].state == "acquire")
local approachTracks = {3, 3, 3, 0.5, 0}
local baseline = waypointReplay(approachTracks, "baseline")
local approach = waypointReplay(approachTracks)
assert(approach[1].bank == -16, "The original fine correction should finish acquisition")
for i, row in ipairs(approach) do
    assert(row.bank == baseline[i].bank, "The first turn and rollout should match baseline")
end
assert(approach[4].event == "correct_to_hold/cruise_ready")

-- Replay the speed dip and near-reversal logged at 33 s, with the bearing rotated to east.
-- Track was absent in the log below 20 blocks/s, so use arbitrary directions for those samples.
local recovery = waypointReplay(
    {0, 0, 0, 0, 168.550, 173.007, 175.124, 177.339, 0, 0, 0, 0, 0}, nil,
    {50, 8.26, 11.31, 19.09, 22.70, 26.48, 26.24, 22.83, 18.49, 13.01, 25, 25, 25})
assert(recovery[2].event == "hold_to_track_wait/track_lost")
for i = 2, 12 do
    assert(recovery[i].state == "track_wait" and recovery[i].bank == 0 and not recovery[i].track,
        "The speed dip and track jump must leave the wings level")
end
assert(recovery[13].event == "track_wait_to_hold/track_recovered" and recovery[13].rate == 0)

local largeDrift = waypointReplay({0, 80, -70, 80, 80, 80})
for i = 1, 5 do
    assert(largeDrift[i].bank == 0, "A large transient track error must not trigger acquisition")
end
assert(largeDrift[6].bank == -65 and largeDrift[6].event == "hold_to_acquire/three_same_side_updates")
local suddenJump = waypointReplay({0, 3, 3, 80, 3, 0})
assert(suddenJump[4].bank == 0, "Two small errors must not qualify a single large error for acquisition")

print("F6F north-turn, cruise correction, remote rudder and shutdown tests passed")
