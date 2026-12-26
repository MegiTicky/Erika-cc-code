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
fields[9] = "pasted"
local live = assert(service.assignment(fields,utc),"Live pasted formation rejected")
assert(live.formation.halfWidth == 12 and live.formation.entryAt == utc+25000 and not live.dryRun)
for _, source in ipairs({"existing","test"}) do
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

local function testRom(formation, live)
    local env = setmetatable({}, {__index=_G})
    local now, receiver = utc, nil
    local path = "ships.s13"
    local storage, reports = {}, {}
    storage[path..".assignment"] = table.concat({"1","f6f_42",tostring(utc+60000),"2","63","0","0",
        "launch",live and "pasted" or "pasted-dry", formation and "12" or nil, formation and tostring(utc+25000) or nil},"|")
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
            assert(flight.dryRun == (not live) and flight.testDeparture == (not live))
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
testRom(true,true)
testRom(false)
print("F6F formation ROM forwarding and timing storage checks passed")

local function replay(options)
    local i, now, pulses, entries = 1, utc, {}, {}
    local commands, outputs, lines, logs, steps = {}, {}, {}, {}, {}
    local c = dofile("autoPilotF6F.config.lua")
    c.forward, c.stableTicks, c.releaseTolerance = options.plusX and "+x" or "+z", 2, 20
    local frames = {
        {x=0,y=160,z=-440}, {x=6,y=180,z=-438},
        {x=options.offAxis or 0,y=204,z=-430}, {x=0,y=204,z=-400},
        {x=0,y=204,z=-196}, {x=0,y=204,z=-194,vy=-2,vx=options.unaligned and 14 or nil},
        {x=7,y=options.pullout and 145 or 197,z=-172,vy=-14},
        {x=0,y=171,z=-81,vy=-40}, -- valid virtual release
        {x=options.recoverX or 0,y=204,z=20,vy=1}, {x=6,y=204,z=60}, {x=0,y=204,z=521},
    }
    if options.unaligned then
        table.insert(frames,7,{x=0,y=204,z=-190})
        table.insert(frames,8,{x=0,y=204,z=-185})
    end
    if options.plusX then
        frames[1].vz = 30 -- Rotate below quaternion turn speed.
        frames[2].x = 50
        frames[3].vx, frames[4].vx = 14, 14 -- Turn while still closing on the target.
    end
    frames[4].z = -(options.cruiseRange or 400)
    frames[4].vz = options.cruiseSpeed
    if options.elevator then
        for n=28,1,-1 do
            table.insert(frames,5,{x=0,y=204+n/4,z=-400+2*n,vy=5,
                vz=options.elevator == "backward" and -40 or 40,
                pitch=options.elevator == "responding" and 25-n/3 or 20+n/10})
        end
    end
    if options.live and not options.pullout then
        -- Wait for the original 200 ms second-release delay before departing.
        for _=1,5 do table.insert(frames,9,frames[9]) end
    end
    local env = setmetatable({}, {__index=_G})
    local hasAttitude = options.plusX and not options.noAttitude
    env.fs = {combine=function(_,name) return name end,
        exists=function(name) return hasAttitude and name == "f6fAttitude.lua" end,
        open=function() return {writeLine=function(line) lines[#lines+1]=line end,
            flush=function() end,close=function() end} end}
    env.commands = {}
    env.loadfile = function(path)
        if path == "autoPilotF6F.config.lua" then return function() return c end end
        assert(hasAttitude and path == "f6fAttitude.lua",path)
        return function()
            local attitude = dofile(path)
            return {new=function(config)
                local controller = attitude.new(config)
                return {step=function(state,desired,dt,motion)
                    local result,demand = controller.step(state,desired,dt,motion)
                    steps[i] = {desired=desired,demand=demand,motion=motion}
                    return result,demand
                end}
            end}
        end
    end
    env.print = function(line) logs[#logs+1] = line end
    env.redstone = {setAnalogOutput=function(side,power) outputs[side] = power end,
        setOutput=function(side,value) if value then pulses[side]=(pulses[side] or 0)+1 end end}
    local function pitch() return math.rad(frames[i].pitch or (frames[i].vy and frames[i].vy < 0 and -25 or 0)) end
    env.ship = {getWorldspacePosition=function() return frames[i] end,
        getVelocity=function() return {x=frames[i].vx or 0,y=frames[i].vy or 0,z=frames[i].vz or 40} end,
        getOmega=function() return {x=0,y=0,z=0} end,
        getTransformationMatrix=function()
            local s, c = math.sin(pitch()), math.cos(pitch())
            -- As in the north-turn replay, rotate the +X nose toward +Z by -90 degrees about Y.
            if options.plusX then return {{0,0,-1},{s,c,0},{c,-s,0}} end
            return {{1,0,0},{0,c,s},{0,-s,c}}
        end}
    if options.plusX then
        env.ship.getQuaternion = function()
            local y, z = -math.pi/4, pitch()/2
            return {x=math.sin(y)*math.sin(z),y=math.sin(y)*math.cos(z),
                z=math.cos(y)*math.sin(z),w=math.cos(y)*math.cos(z)}
        end
    end
    env.os = {epoch=function() return now end,startTimer=function() return 1 end,pullEventRaw=function()
        commands[i] = commands[i] or {}
        commands[i].roll = (outputs.right or 0)-(outputs.left or 0)
        commands[i].pitch = (outputs.top or 0)-(outputs.bottom or 0)
        commands[i].pitchUp, commands[i].pitchDown = outputs.top,outputs.bottom
        i = i+1
        now = now+(i == 4 and options.gapAtTurn or 50)
        if frames[i] then return "timer",1 end
        return "terminate"
    end}
    local outcome
    setfenv(assert(loadfile("autoPilotF6F.lua")),env)({coordinate={x=0,y=63,z=0}, heading=0,
        dryRun=not options.live,testDeparture=not options.live,programDir="",
        formation={halfWidth=12,entryAt=options.eta and utc+options.eta},
        onAirborne=function() assert(i==1) end,
        onDiveEntry=function(at) entries[#entries+1] = at end,
        onComplete=function(value) outcome = value end,
        link={update=function(at,throttle,_,rudder)
            rudder = rudder or 0
            commands[i] = {throttle=throttle,rudder=rudder}
            return rudder,throttle,at
        end,close=function() end},
    })
    assert(options.live or not next(pulses),"Formation dry flight pulsed a release output")
    return outcome, commands, entries, table.concat(logs,"\n"), lines, steps, pulses
end

local function assertNoLaneAbort(lines)
    for _, line in ipairs(lines) do
        for _, reason in ipairs({"outside formation lane","formation entry reached during climb",
            "formation approach not stable at entry"}) do
            assert(not line:find(reason,1,true),"Lane metadata aborted target approach: "..line)
        end
    end
end

local outcome, control, entries, trace, lines = replay({eta=3000,offAxis=30})
assertNoLaneAbort(lines)
assert(#entries == 1 and entries[1] == utc+250,"Off-axis flight must reacquire and enter on the actual tick")
assert(control[7].roll > 0,"Fixed-coordinate dive must steer toward the target")
assert(outcome == "Departure complete.",trace)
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

local _, early, earlyEntries = replay({eta=25000,offAxis=30,cruiseSpeed=35})
assert(control[4].throttle > early[4].throttle and early[4].throttle == 5,
    "Slow level cruise must target 30 blocks/s at a measured 35 blocks/s")
assert(earlyEntries[1] == utc+250 and early[6].throttle == control[6].throttle,
    "An early aircraft must enter when physically ready and leave dive power unchanged")

local _, onTime = replay({eta=5000})
local _, closer = replay({eta=5000,cruiseRange=390})
local _, later = replay({eta=5000,gapAtTurn=250})
assert(closer[4].throttle < onTime[4].throttle and onTime[4].throttle < later[4].throttle,
    "Pacing must use range remaining to dive entry and current UTC time")

local late, catchup, lateEntries = replay({eta=100,cruiseSpeed=65})
assert(catchup[4].throttle == 5 and #lateEntries == 1 and late == "Departure complete.",
    "A schedule missed in flight must ask for no more than 60 blocks/s without aborting")
local missing, nominal = replay({})
local stale, expired = replay({eta=-5000})
assert(missing == "Departure complete." and stale == missing and expired[4].throttle == nominal[4].throttle,
    "A schedule already stale at startup must fly the same as a missing ETA")

outcome, _, entries, trace, lines = replay({eta=25000,unaligned=true})
assertNoLaneAbort(lines)
assert(#entries == 1 and entries[1] == utc+350,
    "An unaligned in-range frame must wait for two stable closing frames: "..trace)

outcome, control, entries, trace = replay({eta=25000,pullout=true,recoverX=30})
assert(#entries == 1 and outcome == "Recovered without release."
    and control[7].pitch > 0 and trace:find("pullout clearance limit",1,true)
    and not trace:find("EXTEND",1,true),trace)
print("F6F formation target reacquisition, entry, and dry recovery checks passed")

local liveOutcome, _, liveEntries, liveTrace, _, _, livePulses = replay({eta=25000,live=true})
assert(liveOutcome == "Departure complete." and #liveEntries == 1
    and livePulses.back == 1 and livePulses.front == 1,liveTrace)
local guardedOutcome, _, _, guardedTrace, _, _, guardedPulses = replay({eta=25000,live=true,pullout=true})
assert(guardedOutcome == "Recovered without release." and not next(guardedPulses),guardedTrace)
print("F6F live formation release and pullout checks passed")

local _, westControls, westEntries, westTrace, westLines, west = replay({eta=3000,plusX=true,offAxis=30})
local _, _, _, _, _, east = replay({eta=3000,plusX=true,offAxis=-30})
assert(west[3] and east[3],"Expected shared quaternion guidance during fleet TURN")
assert(west[3].demand.heading > east[3].demand.heading and west[3].motion and east[3].motion,
    "Changing only lateral position must shift the desired quaternion toward the target with bearing feedforward")
assert(west[2] and west[2].demand.heading > 0,"CLIMB must aim the shared quaternion toward the target")
assert(#westEntries == 1 and westEntries[1] == utc+250 and west[4]
    and not west[1] and not west[6] and not west[7] and not west[9],
    "Quaternion approach must not run during takeoff, dive, or departure: "..westTrace)
local _, engagementCount = table.concat(westLines,"\n"):gsub("Fleet quaternion guidance engaged","")
assert(engagementCount == 1,"Log quaternion engagement only once per flight")
local _, gentleControls, _, _, _, gentle = replay({eta=25000,plusX=true,offAxis=30})
assert(gentle[2] and gentleControls[2].throttle < westControls[2].throttle,
    "Quaternion guidance must retain the fleet speed demand")

local delayedOutcome, _, delayedEntries, delayedTrace, _, delayed =
    replay({eta=3000,plusX=true,offAxis=30,gapAtTurn=3386})
assert(delayed[3] and not delayed[4],"A delayed frame must fall back from quaternion guidance")
assert(#delayedEntries == 1 and delayedOutcome == "Departure complete.",
    "A control gap alone must not abort an airborne approach: "..delayedTrace)

local fallbackOutcome, fallbackControls, _, _, fallbackLines, fallback =
    replay({eta=3000,plusX=true,offAxis=30,noAttitude=true})
local _, warningCount = table.concat(fallbackLines,"\n"):gsub("Fleet quaternion guidance unavailable","")
assert(warningCount == 1 and not next(fallback) and fallbackControls[2].roll > 0
    and fallbackOutcome == "Departure complete.","Unavailable quaternion guidance must warn once and keep target steering")

local _, stuckControls, _, _, stuckLines = replay({elevator="stuck"})
local resets = 0
for i=6,31 do
    local before, neutral, pulse, after = stuckControls[i-1],stuckControls[i],stuckControls[i+1],stuckControls[i+2]
    if before.pitchDown == 15 and neutral.pitchUp == 0 and neutral.pitchDown == 0
        and pulse.pitchUp and pulse.pitchUp > 0 and pulse.pitchDown == 0 and after.pitchDown == 15 then
        resets = resets+1
    end
end
assert(resets == 1,"A stuck elevator must neutralize, pulse up once, then resume pitch-down")
assert(table.concat(stuckLines,"\n"):find("Pitch-down reset",1,true),"Log the elevator reset")
for _, mode in ipairs({"responding","backward"}) do
    local _, _, _, _, flightLines = replay({elevator=mode})
    assert(not table.concat(flightLines,"\n"):find("Pitch-down reset",1,true),"Unexpected reset: "..mode)
end
print("F6F formation shared quaternion guidance, safety guards, and fallback checks passed")
