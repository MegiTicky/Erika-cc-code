-- Run from F6F_Autopilot using desktop Lua 5.1.
local service = dofile("f6fService.lua")
local utc = 1700000000000
local fields = {"1","f6f_42",tostring(utc+60000),"2","63","0","0","launch","pasted-dry"}
assert(not assert(service.assignment(fields,utc)).formation,"Nine fields must remain a single flight")
fields[10] = "12"
assert(not service.assignment(fields,utc),"Half a formation assignment must be rejected")
fields[11] = tostring(utc+25000)
local request = assert(service.assignment(fields,utc),"Valid formation assignment rejected")
assert(request.formation.halfWidth == 12 and request.formation.entryAt == utc+25000 and request.dryRun)
fields[8] = "prepare"
assert(service.assignment(fields,utc).formation.entryAt == utc+25000)
for _, source in ipairs({"existing","pasted","test"}) do
    fields[9] = source
    assert(not service.assignment(fields,utc),"Formation allowed from "..source)
end
fields[9] = "pasted-dry"
for _, width in ipairs({"0","-1","inf","1e500"}) do
    fields[10] = width
    assert(not service.assignment(fields,utc),"Invalid lane width accepted")
end
fields[10] = "12"
for _, timestamp in ipairs({"0","-1","1.5","1e500"}) do
    fields[11] = timestamp
    assert(not service.assignment(fields,utc),"Invalid entry timestamp accepted")
end
local storageEnv = setmetatable({commands={exec=function()
    return true,{"value: '1|f6f_42|1700000060000|2|63|0|0|launch|pasted-dry||'"}
end}}, {__index=_G})
local storageService = setfenv(assert(loadfile("f6fService.lua")),storageEnv)()
assert(not storageService.assignment(storageService.get("ships.s13.assignment"),utc),
    "Blank formation fields must not silently turn into a single-flight assignment")
print("F6F formation assignment checks passed")

local function testRom(formation)
    local env = setmetatable({}, {__index=_G})
    local now, receiver = utc, nil
    local path = "ships.s13"
    local storage, reports = {}, {}
    storage[path..".assignment"] = table.concat({"1","f6f_42",tostring(utc+60000),"2","63","0","0",
        "launch","pasted-dry", formation and "12" or nil, formation and tostring(utc+25000) or nil},"|")
    env.fs = {getDir=function() return "" end,combine=function(_,file) return file end}
    env.shell = {getRunningProgram=function() return "f6fRom.lua" end}
    env.ship = {getId=function() return 13 end,getName=function() return "f6f_42-0" end,
        getWorldspacePosition=function() return {x=2,y=150,z=5} end}
    env.os = {epoch=function() return now end,pullEvent=coroutine.yield}
    env.print = function() end
    env.redstone = {setAnalogOutput=function() end}
    env.peripheral = {wrap=function() return {open=function() end,close=function() end,
        transmit=function(channel,reply,msg)
            local response = {ship=msg.ship,release=msg.release,main=msg.main,tail="test-tail",
                kind=msg.kind == "hello" and "offer" or "ack",sequence=msg.sequence}
            assert(coroutine.resume(receiver,"modem_message","right",channel,reply,response))
        end} end}
    env.commands = {exec=function(command)
        local get = command:match("^data get storage f6f:coordinate_service ([%w_.]+)$")
        if get then return storage[get] ~= nil,{"value: '"..(storage[get] or "").."'"} end
        local key,value = command:match("^data modify storage f6f:coordinate_service ([%w_.]+) set value '(.+)'$")
        assert(key,command)
        storage[key] = value
        if key == path..".formation" then reports[#reports+1] = value end
        return true
    end}
    local stop = {}
    env.sleep = function(seconds)
        now = now+seconds*1000
        if seconds == 0.25 then error(stop,0) end
    end
    env.parallel = {waitForAny=function(loop,radio)
        receiver = coroutine.create(radio)
        assert(coroutine.resume(receiver))
        loop()
    end}
    local completed, airborneAt, diveAt
    env.loadfile = function(name)
        if name ~= "autoPilotF6F.lua" then return setfenv(assert(loadfile(name)),env) end
        return function(flight)
            assert((flight.formation ~= nil) == formation,"ROM did not forward formation assignment")
            assert(flight.dryRun and flight.testDeparture)
            if formation then assert(flight.formation.halfWidth == 12 and flight.formation.entryAt == utc+25000) end
            now = now+223
            airborneAt = now
            flight.onAirborne()
            assert(storage[path..".status"] == "f6f_42|airborne")
            if formation then
                diveAt = now+3761
                now = diveAt+10 -- The callback carries the controller's actual transition time.
                flight.onDiveEntry(diveAt)
                flight.onDiveEntry(diveAt+3000)
            end
            flight.onComplete("Departure complete.")
            completed = true
        end
    end
    local ok,why = pcall(env.loadfile("f6fRom.lua"),"main","test")
    assert(not ok and why == stop)
    assert(completed, "ROM did not complete the expected flight callback sequence")
    assert(storage[path..".status"] == "f6f_42|recovered|2.00|150.00|5.00|departed")
    if formation then
        assert(#reports == 2 and reports[1] == ("f6f_42|%.0f|0"):format(airborneAt)
            and reports[2] == ("f6f_42|%.0f|%.0f"):format(airborneAt,diveAt),"Formation UTC reports do not match actual events")
    else
        assert(#reports == 0,"Single flight must not write formation telemetry")
    end
end

testRom(true)
testRom(false)
print("F6F formation ROM forwarding and timing storage checks passed")

local function replay(options)
    local i, now, pulses, entries = 1, utc, 0, {}
    local commands, outputs, lines, logs = {}, {}, {}, {}
    local c = dofile("autoPilotF6F.config.lua")
    c.forward, c.stableTicks, c.releaseTolerance = "+z", 2, 20
    c.minDiveSpeed, c.maxDiveSpeed = options.minSpeed or c.minDiveSpeed, options.maxSpeed or c.maxDiveSpeed
    local frames = {
        {x=0,y=160,z=-440}, {x=6,y=180,z=-438},  -- climb toward the assigned centerline
        {x=0,y=204,z=-430}, {x=0,y=204,z=-400},
        {x=0,y=204,z=-196}, {x=options.atGate or 0,y=204,z=-194,vy=-2},
        {x=options.inDive or 7,y=options.pullout and 145 or 197,z=-172,vy=-14,vx=options.vx},
        {x=0,y=171,z=-81,vy=-40}, -- valid virtual release
        {x=0,y=204,z=20,vy=1}, {x=6,y=204,z=60}, {x=0,y=204,z=521},
    }
    local env = setmetatable({}, {__index=_G})
    env.fs = {combine=function(_,name) return name end,exists=function() return false end,
        open=function() return {writeLine=function(line) lines[#lines+1]=line end,
            flush=function() end,close=function() end} end}
    env.commands = {}
    env.loadfile = function(path) assert(path == "autoPilotF6F.config.lua"); return function() return c end end
    env.print = function(line) logs[#logs+1] = line end
    env.redstone = {setAnalogOutput=function(side,power) outputs[side] = power end,
        setOutput=function(_,value) if value then pulses=pulses+1 end end}
    env.ship = {getWorldspacePosition=function() return frames[i] end,
        getVelocity=function() return {x=frames[i].vx or 0,y=frames[i].vy or 0,z=40} end,
        getOmega=function() return {x=0,y=0,z=0} end,
        getTransformationMatrix=function()
            local pitch = math.rad(frames[i].vy and frames[i].vy < 0 and -25 or 0)
            return {{1,0,0},{0,math.cos(pitch),math.sin(pitch)},{0,-math.sin(pitch),math.cos(pitch)}}
        end}
    env.os = {epoch=function() return now end,startTimer=function() return 1 end,pullEventRaw=function()
        commands[i] = commands[i] or {}
        commands[i].roll = (outputs.right or 0)-(outputs.left or 0)
        commands[i].pitch = (outputs.top or 0)-(outputs.bottom or 0)
        i, now = i+1, now+50
        if frames[i] then return "timer",1 end
        return "terminate"
    end}
    local outcome
    setfenv(assert(loadfile("autoPilotF6F.lua")),env)({coordinate={x=0,y=63,z=0}, heading=0,
        dryRun=true,testDeparture=true,programDir="",
        formation={halfWidth=12,entryAt=utc+options.eta},
        onAirborne=function() assert(i==1) end,
        onDiveEntry=function(at) entries[#entries+1] = at end,
        onComplete=function(value) outcome = value end,
        link={update=function(at,throttle,_,rudder)
            commands[i] = {throttle=throttle,rudder=rudder}
            return rudder,throttle,at
        end,close=function() end},
    })
    assert(pulses == 0,"Formation dry flight pulsed a release output")
    return outcome, commands, entries, table.concat(logs,"\n"), lines
end

local outcome, control, entries, trace, lines = replay({eta=3000})
assert(#entries == 1 and entries[1] == utc+250,"Expected one true dive-entry callback, not the planned UTC")
assert(control[2].roll > 0 and control[2].roll <= 8,"Climb must use a bounded lane correction")
assert(control[4].throttle == 14,"Late cruise must add no more than 4 blocks/s to its demand")
assert(control[7].roll > 0 and control[7].rudder == 0,"Dive must steer toward the lane centerline")
assert(outcome == "Departure complete." and control[10].roll > 0,trace)
local checkedDive, impactColumn = false, nil
for _,line in ipairs(lines) do
    local fields = {}
    for value in (line..","):gmatch("([^,]*),") do fields[#fields+1]=value end
    if fields[1] == "seconds" then
        for column,name in ipairs(fields) do
            if name == "impact_steering_error" then impactColumn = column end
        end
    end
    if fields[2] == "6" and fields[3] == "DIVE" then
        checkedDive = true
        assert(fields[impactColumn] == "", "Formation dive must not apply impact-based steering")
    end
end
assert(checkedDive,"Missing dive guidance log sample")

local _, early = replay({eta=25000})
assert(early[4].throttle == 6,"Early cruise must subtract no more than 4 blocks/s from its demand")
local _, matched = replay({eta=5275})
assert(math.abs(matched[4].throttle-10) < 0.001,"Matching the planned ETA should command nominal cruise")
local _, limitedFast = replay({eta=3000,maxSpeed=42})
local _, limitedSlow = replay({eta=25000,minSpeed=38})
assert(limitedFast[4].throttle == 12 and limitedSlow[4].throttle == 8,
    "ETA correction must respect installed minimum and maximum speeds")

outcome, control, entries, trace = replay({eta=25000,atGate=13})
assert(#entries == 0 and outcome == "Recovered without release.",trace)
assert(control[6].pitch > 0 and control[6].roll > 0 and not trace:find("EXTEND",1,true),trace)
outcome, control, entries, trace = replay({eta=25000,inDive=11.9,vx=2})
assert(#entries == 1 and outcome == "Recovered without release.",trace)
assert(control[7].pitch > 0 and control[7].roll > 0 and not trace:find("EXTEND",1,true),trace)
outcome, _, entries, trace = replay({eta=25000,pullout=true})
assert(#entries == 1 and outcome == "Recovered without release."
    and trace:find("pullout clearance limit",1,true) and not trace:find("EXTEND",1,true),trace)
print("F6F formation lane guidance, cruise ETA, and dry recovery checks passed")
