-- Run from F6F_Autopilot with desktop Lua 5.1.
local function replay(options)
    local c = dofile("autoPilotF6F.config.lua")
    c.loadSurveyChunks = options.loadChunks
    c.flightOnly = options.flightOnly or false
    c.targetY = nil
    c.maxBank = 40
    c.targetX, c.targetZ = 0, 0
    c.runwayHeading, c.approachHeading = 0, 0
    c.climbDistance, c.diveEntryDistance, c.alignmentDistance, c.turnRadius = 40, 35, 25, 12
    c.rotationSpeed, c.cruiseSpeed, c.minTurnSpeed, c.minDiveSpeed, c.maxDiveSpeed = 20, 28, 18, 20, 45
    c.approachHeight, c.recoveryLoss, c.recoveryDistance = 30, 7, 24
    c.aircraftRadius, c.aircraftDepth, c.clearanceMargin = 4, 2, 5
    c.minY, c.maxY, c.stableTicks, c.forward = 60, 110, 2, "+z"
    c.rack = {x=1,y=0,z=0,facing="down",block="wario:super_heavy_bomb"}
    c.releaseEnabled = options.enabled or false
    c.waypointRadius, c.approachWidth, c.releaseTolerance = 12, 12, 3

    -- Each row is COM telemetry at a simulated game tick, in X/Y/Z order.
    local frames = {
        {x=.5,y=66,z=-140,speed=0},
        {x=.5,y=66,z=-135,speed=15},
        {x=.5,y=66,z=-131,speed=21},
        {x=.5,y=94,z=-99,speed=28},
        {x=.5,y=94,z=-75,speed=28},
        {x=.5,y=94,z=-65,speed=28},
        {x=.5,y=94,z=-51,speed=28},
        {x=.5,y=94,z=-34,speed=28},
        {x=.5,y=options.low and 80 or 85,z=-22,speed=options.fast and 46 or 28,vy=-11,pitch=-24},
        {x=.5,y=79,z=-17,speed=28,vy=-11,pitch=-24},
        {x=.5,y=86,z=-10,speed=28,vy=5,pitch=12},
        {x=.5,y=94,z=0,speed=28,vy=5,pitch=14},
    }
    if options.turn then
        frames[5].vx = 26*options.turn
        frames[5].roll = 24*options.turn
    end
    local index, timer, pulseCount, loadedChecks = 1, 0, 0, 0
    local log, outputs, throttle = {}, {}, {}
    local turn, climb
    local air, stone, leaves = {name="minecraft:air"}, {name="minecraft:stone"}, {name="minecraft:oak_leaves"}
    local env = setmetatable({}, {__index=_G})
    env.fs = {combine=function() return "autoPilotF6F.config.lua" end, getDir=function() return "" end}
    env.shell = {getRunningProgram=function() return "autoPilotF6F.lua" end}
    env.loadfile = function() return function() return c end end
    env.read = function() return c.releaseEnabled and "RELEASE" or "" end
    env.print = function(message) log[#log+1] = message end
    env.redstone = {
        setAnalogOutput=function(side,value)
            outputs[side] = value
            if side == c.outputs.throttle then throttle[index] = value end
        end,
        setOutput=function(side,value)
            outputs[side] = value and 15 or 0
            if side == c.outputs.release and value then pulseCount = pulseCount + 1 end
        end,
    }
    local forced, loadedOnce
    env.commands = {
        exec=function(command)
            if command:find("forceload add",1,true) then
                assert(options.loadChunks and not forced)
                forced, loadedOnce = true, true
                return true
            elseif command:find("forceload remove",1,true) then
                assert(forced)
                forced = false
                return true
            end
            assert(command:match("^execute in minecraft:overworld if loaded "))
            loadedChecks = loadedChecks+1
            if options.loadChunks then return loadedOnce end
            return not options.unloaded
        end,
        getBlockInfos=function(x0,y0,z0,x1,y1,z1)
            local blocks = {}
            for y=y0,y1 do for z=z0,z1 do for x=x0,x1 do
                local leaf = options.canopy and x == 4 and z == -12 and y == 87
                blocks[#blocks+1] = leaf and leaves or (y <= 63 and stone or air)
            end end end
            assert(#blocks <= 4096)
            return blocks
        end,
        getBlockPosition=function() return 1000,100,1000 end,
        getBlockInfo=function(x,y,z)
            assert(x == 1001 and z == 1000)
            if y == 99 then return options.blocked and stone or air end
            return {name="wario:super_heavy_bomb",state={facing="down"}}
        end,
    }
    env.ship = {
        getWorldspacePosition=function() return frames[index] end,
        getVelocity=function() return {x=frames[index].vx or 0,y=frames[index].vy or 0,z=frames[index].speed} end,
        getOmega=function() return {x=0,y=0,z=0} end,
        getTransformationMatrix=function()
            local pitch = math.rad(frames[index].pitch or 0)
            if frames[index].roll then
                local roll = math.rad(frames[index].roll)
                return {{math.cos(roll),-math.sin(roll),0},{math.sin(roll),math.cos(roll),0},{0,0,1}}
            end
            return {{1,0,0},{0,math.cos(pitch),math.sin(pitch)},{0,-math.sin(pitch),math.cos(pitch)}}
        end,
        getQuaternion=function()
            local pitch = math.rad(frames[index].pitch or 0)/2
            return {x=-math.sin(pitch),y=0,z=0,w=math.cos(pitch)}
        end,
        transformPositionToWorld=function(x,y,z)
            assert(x == 1001.5 and y == 99.1 and z == 1000.5)
            local pos = frames[index]
            return {x=pos.x,y=pos.y-1,z=pos.z}
        end,
    }
    env.os = {
        startTimer=function(delay) assert(delay == .05); timer=timer+1; return timer end,
        pullEventRaw=function()
            if options.climb and index == 1 then climb = {pitch=outputs.top, throttle=outputs.front} end
            if options.abort and index == 8 then options.abort = false; return "char", "a" end
            if index == 5 and options.turn then
                turn = {left=outputs.left,right=outputs.right,up=outputs.top,down=outputs.bottom}
            end
            index = index+1
            if frames[index] then return "timer",timer end
            return "terminate"
        end,
    }
    local program = setfenv(assert(loadfile("autoPilotF6F.lua")),env)
    if options.climb then
        c.targetX, c.runwayHeading, c.rotationSpeed = nil, nil, nil
        c.airStartSeconds = 0.1
        env.commands = nil
    end
    local mode = options.mode or "mission"
    if options.climb then mode = nil end
    local success, err = pcall(program,mode)
    assert(not forced, "Survey left a temporary chunk loaded")
    for _, value in pairs(outputs) do assert(value == 0, "Output left on after exit") end
    return success, err, table.concat(log,"\n"), pulseCount, throttle, loadedChecks, turn, climb
end

local ok, err, log, pulses, throttle = replay({})
assert(ok,err)
assert(throttle[2] == 15, "Takeoff did not hold full throttle before rotation")
assert(log:find("DIVE") and log:find("dry%-run release") and log:find("Recovery complete"),log)
assert(pulses == 0)

ok, err, log, pulses = replay({flightOnly=true})
assert(ok,err)
assert(log:find("DIVE") and log:find("pullout clearance limit") and pulses == 0,log)

for _, direction in ipairs({-1,1}) do
    local success, why, _, _, _, _, turn = replay({turn=direction})
    assert(success,why)
    local bankSide = direction == 1 and "right" or "left"
    assert(turn[bankSide] > 0 and turn.up > 0 and turn.down == 0,
        "Established bank did not add pitch-up in the " .. bankSide .. " turn")
end

ok, err, log, pulses = replay({enabled=true})
assert(ok,err)
assert(log:find("RECOVER %- released") and log:find("Recovery complete"),log)
assert(pulses == 1)

ok, err, log, pulses = replay({enabled=true,abort=true})
assert(ok,err)
assert(log:find("DIVE") and log:find("manual abort") and pulses == 0,log)

ok, err, log, pulses = replay({enabled=true,fast=true})
assert(ok,err)
assert(log:find("dive speed limit") and pulses == 0,log)

ok, err, log, pulses = replay({enabled=true,low=true})
assert(ok,err)
assert(log:find("pullout clearance limit") and pulses == 0,log)

ok, err, log, pulses = replay({enabled=true,blocked=true})
assert(not ok and err:find("air one block below") and pulses == 0,tostring(err))

ok, err = replay({mode="survey",canopy=true})
assert(not ok and err:find("corridor needs more terrain clearance"),tostring(err))

ok, err = replay({mode="survey",unloaded=true})
assert(not ok and err:find("unloaded"),tostring(err))

ok, err = replay({mode="survey",loadChunks=true})
assert(ok,err)

local loadedChecks
ok, err, log, pulses, _, loadedChecks = replay({mode="inspect"})
assert(ok and log:find("Command Computer in shipyard") and pulses == 0 and loadedChecks == 0,tostring(err))

local _, climb
ok, err, log, pulses, _, loadedChecks, _, climb = replay({climb=true})
assert(ok,err)
assert(climb.pitch > 0 and climb.throttle == 15 and pulses == 0 and loadedChecks == 0)
assert(log:find("Manual control",1,true),log)

print("F6F autopilot scripted flight tests passed")
