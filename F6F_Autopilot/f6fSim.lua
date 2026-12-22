-- Run from F6F_Autopilot with desktop Lua 5.1. Reads game logs without modifying them.
local aircraft = require("f6fAircraftModel")
local defaultController = "autoPilotF6F.lua"
local rad, deg = math.rad, math.deg

local function angle(value)
    return (value+180)%360-180
end

local function csv(line)
    local fields, pieces, quoted = {},{},false
    local index = 1
    while index <= #line do
        local char = line:sub(index,index)
        if char == '"' and quoted and line:sub(index+1,index+1) == '"' then
            pieces[#pieces+1] = '"'
            index = index+1
        elseif char == '"' then
            quoted = not quoted
        elseif char == "," and not quoted then
            fields[#fields+1] = table.concat(pieces)
            pieces = {}
        else
            pieces[#pieces+1] = char
        end
        index = index+1
    end
    if quoted then return end
    fields[#fields+1] = table.concat(pieces)
    return fields
end

local function readRun(path)
    local file = assert(io.open(path,"r"))
    local headers = assert(csv(assert(file:read("*l"))))
    local name = path:match("[^/\\]+$")
    local start = tonumber(name:match("_(%d+)%.csv$")) or 0
    local run = {name=name, rows={}, events={}}
    local radar, lastSend, sentThrottle
    for line in file:lines() do
        local values = csv(line)
        if values and #values == #headers then
            local row = {}
            for i,key in ipairs(headers) do row[key] = tonumber(values[i]) or values[i] end
            local phase, decision = row.phase,row.decision
            assert(type(row.seconds)=="number","Missing CSV time in " .. name)
            if phase == "START" then
                if decision == "Trial controller: radar_pd" then run.trial = true end
                if decision == "Radar ship travel prediction enabled" then run.simulateShipTravel = true end
                run.offset = tonumber(decision:match("LOS plus (%d+) degrees")) or run.offset
                run.fixedPitch = tonumber(decision:match("dive entry %d+, pitch %-(%d+),")) or run.fixedPitch
                run.dryRun = run.dryRun or decision:find("dry run. Release output disabled.",1,true) ~= nil
                local x,z,y,tolerance = decision:match("Steep dive drop, target X ([-%d.]+) Z ([-%d.]+), impact surface Y ([-%d.]+), tolerance ([%d.]+)")
                if x then
                    run.target = {x=tonumber(x),y=tonumber(y),z=tonumber(z),tolerance=tonumber(tolerance)}
                end
                x,y,z = decision:match("^Stationary ship profile at X ([-%d.]+) Y ([-%d.]+) Z ([-%d.]+)$")
                if x then
                    run.coordinate = true
                    run.target.x,run.target.y,run.target.z = tonumber(x),tonumber(y),tonumber(z)
                end
                local id,minX,maxX,minZ,maxZ,deckY = decision:match(
                    "^Radar deck ship (%d+), minX ([^,]+), maxX ([^,]+), minZ ([^,]+), maxZ ([^,]+), deckY (%S+)$")
                if id then
                    run.radarId = id
                    run.deckProfile = {minX=tonumber(minX),maxX=tonumber(maxX),minZ=tonumber(minZ),
                        maxZ=tonumber(maxZ),deckY=tonumber(deckY)}
                end
            elseif phase == "RADAR" then
                local status,x,y,z = decision:match("Ship %d+ (%a+) X ([-%d.]+) Y ([-%d.]+) Z ([-%d.]+)")
                if status then
                    radar = {available=true,position={x=tonumber(x),y=tonumber(y),z=tonumber(z)},
                        sampledAt=start+math.floor(row.seconds*1000+0.5)}
                elseif radar and decision:find(" lost:",1,true) then
                    radar = {available=false,position=radar.position,sampledAt=radar.sampledAt}
                end
            elseif type(row.x) == "number" then
                local controlTime = tonumber(row.control_epoch_ms)
                row.time = controlTime and (controlTime-start)/1000 or row.seconds
                row.now = controlTime or start+math.floor(row.seconds*1000+0.5)
                row.exactRate = tonumber(row.pitch_rate) ~= nil
                if tonumber(row.radar_epoch_ms) then
                    row.radar = {sampledAt=row.radar_epoch_ms,available=row.radar_available == 1,
                        position={x=row.radar_x,y=row.radar_y,z=row.radar_z}}
                    if tonumber(row.radar_qw) then
                        row.radar.rotation = {x=row.radar_qx,y=row.radar_qy,z=row.radar_qz,w=row.radar_qw}
                    end
                    if tonumber(row.radar_scale_x) then
                        row.radar.scale = {x=row.radar_scale_x,y=row.radar_scale_y,z=row.radar_scale_z}
                    end
                    if tonumber(row.radar_size_x) then
                        row.radar.size = {x=row.radar_size_x,y=row.radar_size_y,z=row.radar_size_z}
                    end
                else
                    row.radar = radar
                end
                if tonumber(row.remote_throttle) then
                    sentThrottle = row.remote_throttle
                elseif not lastSend or row.now-lastSend >= 100 then
                    lastSend, sentThrottle = row.now,row.throttle_cmd
                end
                row.controls = {elevator=row.pitch_up_out-row.pitch_down_out,aileron=row.roll_right_out-row.roll_left_out,
                    rudder=row.rudder_cmd,throttle=sentThrottle}
                assert(row.tick == #run.rows+1,"Missing control sample before tick " .. row.tick .. " in " .. name)
                assert(#run.rows == 0 or row.time >= run.rows[#run.rows].time,"Nonmonotonic sample time in " .. name)
                run.rows[#run.rows+1] = row
            else
                run.events[#run.events+1] = row
                if phase == "END" then run.result = decision end
            end
        end
    end
    file:close()
    local rows = run.rows
    assert(#rows >= 2 and (rows[1].radar or (run.fixedPitch or run.coordinate) and run.target),
        "Expected a steep dive CSV with flight samples: " .. name)
    run.groundStart = rows[1].phase == "TAKEOFF"
    run.liftoff = run.groundStart and #rows+1 or 1
    for i,row in ipairs(rows) do
        if not run.rollStart and row.speed >= 1 then run.rollStart = i end
        if i < run.liftoff and (row.phase ~= "TAKEOFF" or
            (row.speed >= 15 and math.abs(row.y-rows[1].y) > 0.5 and math.abs(row.vy) >= 1)) then
            run.liftoff = i
        end
        row.airborne = i >= run.liftoff
        if not row.exactRate then
            local before, after = rows[math.max(1,i-1)],rows[math.min(#rows,i+1)]
            local dt = after.time-before.time
            row.pitch_rate = dt > 0 and angle(after.pitch-before.pitch)/dt or 0
        end
        if i > 1 then
            local previous = rows[i-1]
            local dt = row.time-previous.time
            local vx,vy,vz = (row.vx+previous.vx)/2,(row.vy+previous.vy)/2,(row.vz+previous.vz)/2
            local speedSquared = vx*vx+vy*vy+vz*vz
            local physicsDt = speedSquared > 100 and
                ((row.x-previous.x)*vx+(row.y-previous.y)*vy+(row.z-previous.z)*vz)/speedSquared or dt
            -- VS physics time can advance less than UTC when the game is busy.
            row.physicsDt = math.max(0,math.min(dt*1.3,physicsDt))
        end
    end
    return run
end

-- Invert telemetry() using the F6F's +X nose convention.
local function shipFor(getState)
    return {
        getWorldspacePosition=function()
            local s = getState()
            return {x=s.x,y=s.y,z=s.z}
        end,
        getVelocity=function()
            local s = getState()
            return {x=s.vx,y=s.vy,z=s.vz}
        end,
        getOmega=function()
            local s = getState()
            local yaw, pitch = rad(s.heading),rad(s.pitch)
            local rate, roll = rad(s.pitch_rate),rad(s.roll_rate)
            return {x=-rate*math.cos(yaw)-roll*math.sin(yaw)*math.cos(pitch),
                y=roll*math.sin(pitch),
                z=-rate*math.sin(yaw)+roll*math.cos(yaw)*math.cos(pitch)}
        end,
        getTransformationMatrix=function()
            local s = getState()
            local h,p = rad(s.heading),rad(s.pitch)
            -- telemetry measures bank against world vertical, whose projection
            -- onto the aircraft's up axis is cos(pitch) * cos(body bank).
            local measured = rad(s.bank)
            local b = math.atan2(math.sin(measured)*math.cos(p),math.cos(measured))
            local sh,ch = math.sin(h),math.cos(h)
            local sp,cp = math.sin(p),math.cos(p)
            local sb,cb = math.sin(b),math.cos(b)
            return {
                {-sh*cp,sh*sp*cb-ch*sb,-ch*cb-sh*sp*sb},
                {sp,cp*cb,-cp*sb},
                {ch*cp,-ch*sp*cb-sh*sb,-sh*cb+ch*sp*sb},
            }
        end,
    }
end

local function advance(fit, state, controls, dt)
    while dt > 1e-9 do
        local step = math.min(dt,0.05)
        state = aircraft.advance(fit,state,controls,step)
        dt = dt-step
    end
    return state
end

local function loadController(controller,env)
    local source, name
    if type(controller)=="table" then
        source,name = controller.source,controller.name
    else
        local file = assert(io.open(controller,"r"))
        source,name = file:read("*a"),controller
        file:close()
    end
    local chunk, changed = source:gsub("main%(%.%.%.%)%s*$",
        "return {flight=runFlight, route=routeFor, remote=remoteLink, configure=configureSteepDive, predict=predictSmallBomb}")
    assert(changed == 1,"Unexpected controller entry point in " .. name)
    return setfenv(assert(loadstring(chunk,"@" .. name)),env)()
end

local function simulate(run, controller, fit)
    assert(run.offset == 8 or run.fixedPitch == 35 and not run.rows[1].radar,
        "Replay expects an 8-degree radar or 35-degree fixed-coordinate log: " .. run.name)
    local c = dofile("autoPilotF6F.config.lua")
    assert(c.forward == "+x" and c.flatTerrainMode and c.flightOnly and c.remoteComputer,
        "Simulator expects the flat JPCreate2.5 F6F radar configuration")
    c.dryRun = run.dryRun
    c.releaseEnabled = not run.dryRun
    c.simulateShipTravel = run.simulateShipTravel
    c.trial = controller == defaultController and run.trial or false
    c.radarShipDecks = {}
    local rows = run.rows
    local simulated, events, ticks, pulseCount = {},{},{},0
    local outOfEnvelope, airborneSamples = 0,0
    local current = rows[1]
    local now = current.now-math.floor(current.control_gap_s*1000+0.5)
    local index = 0
    local output, remote, modem = {},{throttle=0,rudder=0},false
    local radar, radarSample = nil,current.radar
    local function updateRadar(sample)
        radarSample = sample
        radar.available,radar.sampledAt,radar.position = sample.available,sample.sampledAt,sample.position
        radar.rotation,radar.scale,radar.size = sample.rotation,sample.scale,sample.size
    end
    if radarSample then
        radar = {id=run.radarId or "42"}
        updateRadar(radarSample)
        if run.deckProfile then
            c.radarShipDecks = {[radar.id]=run.deckProfile}
            c.shipFootprint = dofile("f6fShipFootprint.lua")
        end
    else
        local target = run.target
        c.targetX, c.targetY, c.targetZ = target.x-0.5,target.y-1,target.z-0.5
        c.releaseTolerance = target.tolerance
        if run.coordinate then
            c.coordinate = target
            c.disposable = run.disposable
            radar = {fixed=true,position=target}
        end
    end
    if fit then
        current = {}
        if run.groundStart then
            assert(fit.rollDelay and fit.ground,"Runway calibration required for a ground start")
            current.rollAt = rows[1].time+fit.rollDelay
        end
        for key,value in pairs(rows[1]) do current[key] = value end
    end
    local function getControls()
        local function analog(name) return output[c.outputs[name]] or 0 end
        return {aileron=analog("rollRight")-analog("rollLeft"),elevator=analog("pitchUp")-analog("pitchDown"),
            throttle=remote.throttle,rudder=remote.rudder}
    end
    local env = setmetatable({print=function() end},{__index=_G})
    if fit then
        -- Forecast using only the inexpensive global dynamics. The test
        -- aircraft independently retains local corrections from calibration.
        local forecastFit = setmetatable({residuals=false},{__index=fit})
        env.f6fForecastControls = function(aileron,elevator,seconds)
            local controls = getControls()
            controls.aileron,controls.elevator = aileron,elevator
            local forecast = advance(forecastFit,current,controls,seconds)
            return forecast.bank,forecast.pitch,forecast.roll_rate,forecast.pitch_rate
        end
    end
    env.ship = shipFor(function() return current end)
    local attitudeTrials, previousHeading, currentPose, yawRate
    if run.attitudeApproach ~= false and not run.script then
        c.attitude = require("f6fAttitude")
        attitudeTrials = require("f6fAttitudeScenarios")
        previousHeading = current.heading
        local legacyOmega = env.ship.getOmega
        env.ship.getQuaternion = function()
            if index ~= run.invalidAttitudeAt then return currentPose end
        end
        env.ship.getOmega = function()
            local omega = legacyOmega()
            local heading,pitch = rad(current.heading),rad(current.pitch)
            local correction = (yawRate or 0)*math.sin(pitch)*math.cos(pitch)
            -- Add yaw perpendicular to the nose so pitch and roll projections
            -- seen by the existing guidance are preserved.
            omega.x = omega.x-correction*math.sin(heading)
            omega.y = omega.y-(yawRate or 0)*math.cos(pitch)^2
            omega.z = omega.z+correction*math.cos(heading)
            return omega
        end
    end
    env.redstone = {
        setAnalogOutput=function(side,value) output[side] = value end,
        setOutput=function(side,value)
            assert(side == c.outputs.release,"Unexpected digital output in simulation")
            if value then
                assert(not run.dryRun,"Dry run activated the virtual release output")
                pulseCount = pulseCount+1
            end
        end,
    }
    env.rednet = {
        isOpen=function() return modem end,
        open=function() modem = true end,
        close=function() modem = false end,
        send=function(_,message) remote = message; return true end,
    }
    env.os = {
        epoch=function() return now end,
        startTimer=function() return 1 end,
        pullEventRaw=function()
            local previous = simulated[#simulated]
            if run.event then
                local kind,argument = run.event(previous)
                if kind then return kind,argument end
            end
            index = index+1
            local row = rows[index]
            if not row then
                -- END has no telemetry. Keep replay bounded to measured states.
                -- In calibration animations only, allow an ongoing pullout to
                -- finish using nominal 20 Hz updates after the CSV ends.
                if fit and fit.calibration and previous and (previous.data.commandPhase or previous.phase) == "RECOVER"
                    and index <= #rows+c.recoveryTimeout*20 then
                    now = now+50
                    current = advance(fit,current,getControls(),0.05)
                    current.time = rows[#rows].time+(index-#rows)/20
                    return "timer",1
                end
                return "terminate"
            end
            now = row.now
            if run.script then
                current = run.script(row,previous)
            elseif not fit then
                current = row
            elseif index > 1 then
                current = advance(fit,current,getControls(),row.physicsDt)
                current.time = row.time
            end
            if attitudeTrials then
                currentPose = attitudeTrials.orientation(current.heading,current.pitch,current.bank)
                local dt = row.physicsDt or row.control_gap_s
                yawRate = dt and dt > 0 and rad(angle(current.heading-previousHeading))/dt or nil
                previousHeading = current.heading
            end
            if radar and not radar.fixed then
                updateRadar(row.radar)
            end
            return "timer",1
        end,
    }
    local api = loadController(controller,env)
    api.configure(c,radar ~= nil)
    local route = api.route(c,current,current.track)
    local link = api.remote(c.remoteComputer)
    local function log(tick,phase,decision,data)
        local entry = {tick=tick,phase=phase,decision=decision or "",time=current.time,s=current,data=data,radar=radarSample}
        if data then
            simulated[#simulated+1] = entry
            ticks[tick] = entry
            if fit and current.airborne then
                airborneSamples = airborneSamples+1
                for field,bounds in pairs(fit.envelope) do
                    if current[field] < bounds.min or current[field] > bounds.max then
                        outOfEnvelope = outOfEnvelope+1
                        break
                    end
                end
            end
        else
            events[#events+1] = entry
        end
    end
    local result = api.flight(c,route,{},nil,c.targetY+c.approachHeight,{stats={}},
        run.groundStart,link,true,log,radar)
    link.close()
    return {rows=simulated,events=events,ticks=ticks,virtualPulses=pulseCount,result=result,
        bankTolerance=c.bankTolerance,
        outOfEnvelope=outOfEnvelope,airborneSamples=airborneSamples,
        exhausted=index > #rows and result == "Manual control requested"}
end

local function release(decision)
    return decision:find("^release pulse sent") or decision:find("^dry%-run release")
end

local function traceRelease(run,report,predict)
    for _,row in ipairs(report.rows) do
        if release(row.decision) then
            local s = row.s
            local radar = row.radar
            local target = radar and radar.position or run.target
            local h,p = rad(s.heading),rad(s.pitch)
            local state = {pos=s,vel={x=s.vx,y=s.vy,z=s.vz},
                forward={x=-math.sin(h)*math.cos(p),y=math.sin(p),z=math.cos(h)*math.cos(p)}}
            local path = {}
            local function record(tick,x,y,z)
                path[#path+1] = {time=row.time+tick/20,x=x,y=y,z=z}
            end
            local loggedHit = row.data.hit
            local hit,ticks = predict(state,loggedHit and loggedHit.y or target.y,record)
            if loggedHit and row.data.flightTime then
                hit,ticks = loggedHit,row.data.flightTime*20
            end
            if hit then
                record(ticks,hit.x,hit.y,hit.z)
                report.bomb,report.target = path,target
            end
            return
        end
    end
end

local function observed(run)
    local report = {rows={},ticks={},events=run.events,result=run.result}
    for _,r in ipairs(run.rows) do
        local entry = {tick=r.tick,phase=r.phase,decision=r.decision,time=r.time,s=r,
            data={s={pos=r},miss=r.miss,floor=r.pullout_y,error=r.track_error,attempt=tonumber(r.attempt),
                clearance=tonumber(r.clearance),commandPhase=r.command_phase,steeringError=tonumber(r.steering_error),
                bank=tonumber(r.bank_cmd),pitch=tonumber(r.pitch_cmd)}}
        report.rows[#report.rows+1] = entry
        report.ticks[r.tick] = entry
    end
    return report
end

local function htmlString(value)
    local escapes = {['"']='\\"',['\\']='\\\\',['<']='\\u003c'}
    return '"' .. tostring(value or ""):gsub('[%z\1-\31"\\<]',function(char)
        return escapes[char] or ("\\u%04x"):format(char:byte())
    end) .. '"'
end

local function exportHtml(run,path,fit,controller,scenario)
    local predict = loadController(controller or defaultController,setmetatable({},{__index=_G})).predict
    local target = run.rows[1].radar and run.rows[1].radar.position or run.target
    local series = {{label="Recorded flight",report=observed(run)}}
    if scenario then
        series = {scenario}
    elseif fit then
        local label = "Aircraft model"
        if controller then label = label.." / "..controller.name end
        series[#series+1] = {label=label,report=simulate(run,controller or defaultController,fit)}
    end
    local payload = {}
    for _,trace in ipairs(series) do
        local report = trace.report
        traceRelease(run,report,predict)
        local samples, markers, bomb = {},{},{}
        local distance = 0
        local last, lowest, releaseDistance, miss
        for index,row in ipairs(report.rows) do
            local s = row.s
            if last then distance = distance+math.sqrt((s.x-last.x)^2+(s.z-last.z)^2) end
            last = s
            local prediction = ""
            if trace.position and row.data.flightTime then
                prediction = (",%.4f"):format(row.data.flightTime)
                local ship = row.data.projectedShip
                if ship then prediction = prediction..(",%.4f,%.4f"):format(ship.x,ship.z) end
            end
            samples[#samples+1] = ("[%.3f,%.4f,%.4f,%.4f,%.4f,%.3f,%.3f,%s,%s,%.3f,%.3f,%.3f%s]"):format(
                row.time,s.x,s.y,s.z,distance,s.speed,s.track,htmlString(row.phase),htmlString(row.decision),
                s.pitch,s.heading,s.bank,prediction)
            if row.phase == "DIVE" and not markers.dive then markers.dive = index-1 end
            if release(row.decision) and not markers.release then
                markers.release, releaseDistance = index-1,distance
                miss = tonumber(row.data.miss)
            end
            if row.phase == "RECOVER" then
                markers.recovery = markers.recovery or index-1
                if not lowest or s.y < lowest then lowest, markers.lowest = s.y,index-1 end
            end
        end
        last, distance = nil,releaseDistance or 0
        for _,point in ipairs(report.bomb or {}) do
            if last then distance = distance+math.sqrt((point.x-last.x)^2+(point.z-last.z)^2) end
            bomb[#bomb+1] = ("[%.3f,%.4f,%.4f,%.4f,%.4f]"):format(point.time,point.x,point.y,point.z,distance)
            last = point
        end
        local markerFields = {}
        for _,name in ipairs({"dive","release","recovery","lowest"}) do
            if markers[name] then markerFields[#markerFields+1] = htmlString(name)..":"..markers[name] end
        end
        local ship = {}
        if trace.position then
            local duration = math.max(last and last.time or 0,report.rows[#report.rows].time)
            for i=0,math.ceil(duration*20) do
                local t = math.min(i/20,duration)
                local pos = trace.position(t)
                ship[#ship+1] = ("[%.4f,%.4f,%.4f,%.4f]"):format(t,pos.x,pos.y,pos.z)
            end
        end
        local seriesTarget = report.target or target
        payload[#payload+1] = ("{\"label\":%s,\"result\":%s,\"outOfEnvelope\":%d,\"airborneSamples\":%d," ..
            "\"target\":[%.6f,%.6f,%.6f],\"markers\":{%s},\"miss\":%s,\"samples\":[%s],\"bomb\":[%s]%s}"):format(
            htmlString(trace.label),htmlString(report.exhausted and "Recorded timeline ended" or report.result),
            report.outOfEnvelope or 0,report.airborneSamples or 0,seriesTarget.x,seriesTarget.y,seriesTarget.z,
            table.concat(markerFields,","),miss and ("%.3f"):format(miss) or "null",
            table.concat(samples,","),table.concat(bomb,","),
            trace.position and ',"ship":['..table.concat(ship,",")..']' or "")
    end
    local data = ("{\"name\":%s,\"calibration\":%s,\"target\":[%.6f,%.6f,%.6f],\"tolerance\":%.3f,\"series\":[%s]}"):format(
        htmlString(run.name),fit and fit.calibration and "true" or "false",target.x,target.y,target.z,run.target and run.target.tolerance or 20,
        table.concat(payload,","))
    assert(path:lower():match("%.html$"),"HTML export path must end in .html")
    local existing = io.open(path,"r")
    if existing then existing:close(); error("HTML output already exists: " .. path,0) end
    local template = assert(io.open("f6fSimView.html","rb"))
    local page = template:read("*a")
    template:close()
    local output = assert(io.open(path,"wb"))
    assert(output:write((page:gsub("__FLIGHT_DATA__",function() return data end,1))))
    assert(output:close())
    print("Flight animation written to " .. path)
end

local function summarize(report)
    local transitions, takeoffTime, dive, best, eligible, drop, recover = {},nil,nil,nil,nil,nil,nil
    local lowest, minAltitude, groundStart, recoveryEnded
    local attempts, hasAttemptData = {},false
    local function getAttempt(row)
        local number = row and row.data.attempt
        if number then hasAttemptData = true end
        number = number or 1
        attempts[number] = attempts[number] or {}
        return attempts[number]
    end
    for _,event in ipairs(report.events) do
        if event.decision == "phase entered" or event.phase == "EXTEND"
            or event.phase == "RECOVER" and not event.decision:find("pulse ended",1,true) then
            transitions[#transitions+1] = event.phase
            if event.phase == "TAKEOFF" then groundStart = true end
            if event.phase == "RECOVER" and not recover then recover = event end
        end
        if event.phase == "RETRY" or event.phase == "RECOVER" and not event.decision:find("pulse ended",1,true) then
            local sample = report.ticks[event.tick]
            if not sample and tonumber(event.tick) then sample = report.ticks[event.tick-1] end
            local attempt = getAttempt(sample)
            if event.phase == "RECOVER" then attempt.recovery = event
            else attempt.retry = event end
        end
    end
    for _,row in ipairs(report.rows) do
        local attempt = getAttempt(row)
        attempt.first,attempt.last = attempt.first or row,row
        if groundStart and row.phase == "CLIMB" and not takeoffTime then takeoffTime = row.time end
        if row.phase == "DIVE" then
            dive,attempt.dive = dive or row,attempt.dive or row
            if (row.data.commandPhase or row.phase) == "DIVE" then
                attempt.peakBank = math.max(attempt.peakBank or 0,math.abs(row.data.bank))
            end
        end
        local commandPhase = row.data.commandPhase or row.phase
        if (commandPhase == "DIVE" or commandPhase == "RECOVER" or commandPhase == "EXTEND") and row.data.clearance then
            attempt.clearance = math.min(attempt.clearance or math.huge,row.data.clearance)
        end
        if row.phase == "DIVE" and type(row.data.miss) == "number" then
            if not best or row.data.miss < best.data.miss then best = row end
            if report.bankTolerance and math.abs(row.s.bank) <= report.bankTolerance then
                attempt.bankQualifiedMiss = math.min(attempt.bankQualifiedMiss or math.huge,row.data.miss)
            end
            if row.decision == "waiting for closer prediction" or release(row.decision) then
                if not eligible or row.data.miss < eligible.data.miss then eligible = row end
                attempt.releaseWindowSamples = (attempt.releaseWindowSamples or 0)+1
            end
        end
        if release(row.decision) then drop,attempt.drop = row,row end
        if recover and row.tick == recover.tick then
            minAltitude,lowest = row.s.y,row.s.y
        elseif minAltitude and not recoveryEnded then
            if commandPhase == "RECOVER" then lowest = math.min(lowest,row.s.y)
            else recoveryEnded = true end
        end
    end
    return {transitions=transitions,rotation=takeoffTime,dive=dive,best=best,eligible=eligible,drop=drop,
        recovery=recover,loss=minAltitude and minAltitude-lowest,attempts=attempts,hasAttemptData=hasAttemptData}
end

local function describeAttempts(summary)
    for number,attempt in ipairs(summary.attempts) do
        local dive = attempt.dive
        local entry = dive and ("entry %.2fs, Y %.1f, speed %.1f, pitch %+.1f, bank %+.1f, course error %+.1f, "..
            "pitch cmd %+.1f, peak bank cmd %.1f"):format(
                dive.time,dive.s.y,dive.s.speed,dive.s.pitch,dive.s.bank,
                dive.data.steeringError or dive.data.error,dive.data.pitch,attempt.peakBank or 0)
            or "no dive"
        local clearance = attempt.clearance and ("min clearance %.1f"):format(attempt.clearance) or "min clearance unavailable"
        local outcome = attempt.recovery and attempt.recovery.decision or "no samples"
        if not attempt.recovery and attempt.last then
            outcome = attempt.last.decision ~= "" and attempt.last.decision or "last phase " .. attempt.last.phase
        end
        if attempt.drop then outcome = attempt.drop.decision end
        if attempt.retry then outcome = outcome .. " / " .. attempt.retry.decision end
        print(("    attempt %d | %s | %s | %s"):format(number,entry,clearance,outcome))
        if attempt.bankQualifiedMiss then
            print(("      best miss within bank limit %.2f | %d release-eligible samples")
                :format(attempt.bankQualifiedMiss,attempt.releaseWindowSamples or 0))
        end
    end
end

local function describe(label, report)
    local summary = summarize(report)
    print(("  %s | %s | %s"):format(label,table.concat(summary.transitions," > "),
        report.exhausted and "recorded horizon exhausted" or report.result or "no END row"))
    if summary.rotation then print(("    rotation %.2fs"):format(summary.rotation)) end
    local dive = summary.dive
    if dive then
        local s = dive.s
        print(("    dive %.2fs: Y %.1f, speed %.1f, vY %.1f, pitch %+.1f, bank %+.1f, track error %+.1f")
            :format(dive.time,s.y,s.speed,s.vy,s.pitch,s.bank,dive.data.error))
    end
    local window = summary.drop or summary.eligible or summary.best
    if window then
        local s,d = window.s,window.data
        local margin = tonumber(d.floor) and s.y-d.floor or 0
        print(("    %s %.2fs: miss %.2f, track %+.2f, bank %+.2f, floor margin %.2f (%s)")
            :format(summary.drop and "release" or summary.eligible and "eligible window" or "closest prediction",
                window.time,d.miss,d.error,s.bank,margin,window.decision))
    end
    if summary.recovery then
        print(("    recovery: %s%s"):format(summary.recovery.decision,summary.loss and
            (", %.1f blocks altitude lost"):format(summary.loss) or ""))
    end
    if report.outOfEnvelope and report.outOfEnvelope>0 then
        print(("    extrapolation: %d of %d airborne samples outside fitted speed, pitch or bank range")
            :format(report.outOfEnvelope,report.airborneSamples))
    end
    if summary.hasAttemptData then describeAttempts(summary) end
    return summary
end

local function replay(run, controller, detail)
    local report = simulate(run,controller)
    local count, phases, decisions, controls, missing, missDiff, missCount = 0,0,0,0,0,0,0
    for _,row in ipairs(run.rows) do
        local sample = report.ticks[row.tick]
        if not sample then
            missing = missing+1
        else
            count = count+1
            local d = sample.data
            local phaseDiff = sample.phase ~= row.phase
                or row.command_phase and row.command_phase ~= "" and d.commandPhase ~= row.command_phase
                or tonumber(row.attempt) and d.attempt ~= row.attempt
            local decisionDiff = sample.decision ~= row.decision
            local controlDiff = d.left ~= row.roll_left_out or d.right ~= row.roll_right_out or
                d.up ~= row.pitch_up_out or d.down ~= row.pitch_down_out or d.throttle ~= row.throttle_cmd or
                math.abs(d.rudder-row.rudder_cmd) > 0.001 or math.abs(d.pitch-row.pitch_cmd) > 0.002 or
                math.abs(d.bank-row.bank_cmd) > 0.002
            if phaseDiff then phases = phases+1 end
            if decisionDiff then decisions = decisions+1 end
            if controlDiff then controls = controls+1 end
            if d.miss and tonumber(row.miss) then
                missDiff,missCount = math.max(missDiff,math.abs(d.miss-row.miss)),missCount+1
            end
            if detail and (phaseDiff or decisionDiff or controlDiff) then
                print(("    tick %d | %s/%s | %s / %s | roll %+.0f/%+.0f elev %+.0f/%+.0f rudder %+.2f/%+.2f power %.0f/%.0f")
                    :format(row.tick,row.phase,sample.phase,row.decision,sample.decision,
                        row.controls.aileron,d.right-d.left,row.controls.elevator,d.up-d.down,row.controls.rudder,d.rudder,
                        row.throttle_cmd,d.throttle))
            end
        end
    end
    print(run.name)
    describe("recorded",observed(run))
    describe("replay",report)
    print(("  compared %d ticks: %d phase, %d decision, %d control mismatches, %d missing; max miss delta %.3f (%d pairs)")
        :format(count,phases,decisions,controls,missing,missDiff,missCount))
    print(("  virtual release pulses: %d"):format(report.virtualPulses))
    if not run.rows[1].exactRate then
        print("  Legacy log: pitch rate estimated from samples, radar timestamps and remote send cadence approximated.")
    end
end

local function fullRunChecks(run,closedLoop,closedSummary)
    local recorded = summarize(observed(run))
    local outside = {}
    local function compare(label,a,b,budget)
        if not a or not b or math.abs(a-b) > budget then outside[#outside+1] = label end
    end
    if run.groundStart then compare("rotation time",recorded.rotation,closedSummary.rotation,0.75) end
    if recorded.dive and closedSummary.dive then
        local actual,predicted = recorded.dive,closedSummary.dive
        compare("dive time",actual.time,predicted.time,0.75)
        compare("dive height",actual.s.y,predicted.s.y,10)
        compare("dive speed",actual.s.speed,predicted.s.speed,5)
        compare("dive pitch",actual.s.pitch,predicted.s.pitch,8)
        compare("dive bank",actual.s.bank,predicted.s.bank,8)
    elseif recorded.dive or closedSummary.dive then
        outside[#outside+1] = "dive entry"
    end
    if (recorded.drop ~= nil) ~= (closedSummary.drop ~= nil) then outside[#outside+1] = "release decision" end
    if recorded.recovery then
        if not closedSummary.recovery or recorded.recovery.decision ~= closedSummary.recovery.decision then
            outside[#outside+1] = "recovery reason"
        end
        compare("pullout altitude loss",recorded.loss,closedSummary.loss,10)
    end
    if closedLoop.exhausted or closedLoop.result ~= run.result then outside[#outside+1] = "mission completion" end
    print("  closed-loop check: " .. (#outside == 0 and "within budget" or table.concat(outside,", ")))
    return #outside == 0
end

local function windows(fit,run,horizon,diveOnly,interval)
    local rows = run.rows
    local fields = {"pitch","bank","track","speed","y"}
    local totals, count, nextStart = {0,0,0,0,0},0,-math.huge
    for i,row in ipairs(rows) do
        local withinInterval = not interval or row.time >= interval.first and row.time+horizon <= interval.last
        if row.airborne and row.speed >= 15 and row.time >= nextStart and withinInterval and
            (not diveOnly or row.phase == "DIVE") then
            local predicted, j = row,i
            while rows[j+1] and rows[j+1].airborne and rows[j+1].speed >= 15 and
                rows[j].time < row.time+horizon do
                local dt = rows[j+1].time-rows[j].time
                if dt > 0.18 then break end
                predicted = advance(fit,predicted,rows[j].controls,rows[j+1].physicsDt)
                j = j+1
            end
            if rows[j].time >= row.time+horizon and (not interval or rows[j].time <= interval.last) then
                count = count+1
                for k,field in ipairs(fields) do
                    local error = predicted[field]-rows[j][field]
                    if field == "track" then error = angle(error) end
                    totals[k] = totals[k]+error*error
                end
            end
            nextStart = row.time+0.5
        end
    end
    local errors = {}
    for i,total in ipairs(totals) do errors[i] = count > 0 and math.sqrt(total/count) or math.huge end
    return errors,count
end

local function blockedValidation(run)
    local start = assert(run.rows[run.liftoff],"Blocked validation requires airborne telemetry").time
    local finish = run.rows[#run.rows].time
    local folds, buffer = 6,3
    print("Blocked same-flight validation: " .. run.name)
    print(("%d contiguous airborne test blocks with a %.0fs training gap on each side."):format(folds,buffer))
    for _,residuals in ipairs({false,true}) do
        local totals = {{0,0,0,0,0},{0,0,0,0,0}}
        local counts = {0,0}
        print(residuals and "Global model with local residual correction" or "Global model")
        for fold=1,folds do
            local first = start+(finish-start)*(fold-1)/folds
            local last = start+(finish-start)*fold/folds
            local fit = aircraft.fit({run},{residuals=residuals,exclude=function(_,a,b)
                return a.airborne and b.time >= first-buffer and a.time <= last+buffer
            end})
            for index,horizon in ipairs({1,3}) do
                local errors,count = windows(fit,run,horizon,false,{first=first,last=last})
                if count > 0 then
                    print(("  Fold %d, %ds, %d windows: pitch %.2f, bank %.2f, track %.2f, speed %.2f, Y %.2f")
                        :format(fold,horizon,count,unpack(errors)))
                    for i,value in ipairs(errors) do totals[index][i] = totals[index][i]+value^2*count end
                    counts[index] = counts[index]+count
                else
                    print(("  Fold %d, %ds: no complete windows"):format(fold,horizon))
                end
            end
        end
        for index,horizon in ipairs({1,3}) do
            local count, errors = counts[index],totals[index]
            if count > 0 then
                for i,value in ipairs(errors) do errors[i] = math.sqrt(value/count) end
                print(("  %ds aggregate RMSE (%d windows): pitch %.2f, bank %.2f, track %.2f, speed %.2f, Y %.2f")
                    :format(horizon,count,unpack(errors)))
            end
        end
    end
end

local function validate(holdouts,training,candidate,baseline)
    local fit = aircraft.fit(training)
    print(("Fit %d logs, %d runway and %d airborne sample pairs.")
        :format(#training,fit.groundSamples,fit.airSamples))
    if fit.ground then
        print(("Median runway roll delay %.2fs, liftoff %.1f blocks/s."):format(fit.rollDelay,fit.liftoffSpeed))
    end
    for _,field in ipairs({"speed","pitch","bank"}) do
        local bounds = fit.envelope[field]
        print(("  %s fit range %.1f to %.1f"):format(field,bounds.min,bounds.max))
    end
    local supported = true
    local budgets = {{5,6,4,5,5},{10,12,8,8,15}}
    for _,run in ipairs(holdouts) do
        replay(run,baseline,false)
        for h,horizon in ipairs({1,3}) do
            for _,diveOnly in ipairs({false,true}) do
                local errors,count = windows(fit,run,horizon,diveOnly)
                local pass = count > 0
                for i,limit in ipairs(budgets[h]) do pass = pass and errors[i] <= limit end
                supported = supported and pass
                local scope = diveOnly and "dive-start" or "airborne"
                if count == 0 then
                    print(("  %ds %s held-input RMSE: no complete windows"):format(horizon,scope))
                else
                    print(("  %ds %s held-input RMSE (%d windows): pitch %.1f, bank %.1f, track %.1f, speed %.1f, Y %.1f | %s")
                        :format(horizon,scope,count,errors[1],errors[2],errors[3],errors[4],errors[5],
                            pass and "within budget" or "outside budget"))
                end
            end
        end
        local closedLoop = simulate(run,baseline,fit)
        local closedSummary = describe("closed loop",closedLoop)
        supported = fullRunChecks(run,closedLoop,closedSummary) and supported
        if candidate then describe("candidate",simulate(run,candidate,fit)) end
    end
    local high,banked,highest,steepest
    for _,run in ipairs(training) do
        if (run.offset == 8 or run.fixedPitch == 35 and not run.rows[1].radar) and run.result then
            for _,row in ipairs(run.rows) do
                if row.phase == "DIVE" then
                    if not highest or row.y > highest then high,highest = run,row.y end
                    if not steepest or math.abs(row.bank) > steepest then banked,steepest = run,math.abs(row.bank) end
                    break
                end
            end
        end
    end
    for _,scenario in ipairs({{name="high",run=high},{name="banked",run=banked}}) do
        local run = scenario.run
        if run then
            print(("Additional %s case (in fit): %s"):format(scenario.name,run.name))
            describe("recorded",observed(run))
            describe("closed loop",simulate(run,baseline,fit))
            if candidate then describe("candidate",simulate(run,candidate,fit)) end
        end
    end
    print(supported and "Held-out validation budgets met. Confirm any candidate in Minecraft before adopting it."
        or "Aircraft validation budgets missed. Treat candidate results as exploratory and collect a dry-run trace.")
end

local function candidate(name,strength)
    local file = assert(io.open(defaultController,"r"))
    local source = file:read("*a")
    file:close()
    return {name=name,source=require("f6fControlCandidates").build(source,name,strength)}
end

-- Seed both controllers with a measured rollout. After the first tick only
-- the control clock and radar sampling cadence come from the recording.
local function compareApproach(source,baseline,attempt)
    local handoff,entry
    for _,row in ipairs(source.rows) do
        if (tonumber(row.attempt) or 1) == attempt then
            if row.phase == "CRUISE" then handoff = handoff or row end
            if row.phase == "DIVE" then entry = row; break end
        end
    end
    assert(handoff and entry and handoff.radar,"Expected a radar CRUISE and DIVE on the requested attempt")
    local first = handoff.tick
    -- Include the banked turn before the recorded wings-level command.
    while first > 1 and source.rows[first-1].time >= handoff.time-2
        and source.rows[first-1].phase == "TURN" do
        first = first-1
    end
    local start = source.rows[first]
    assert(start.phase == "TURN" and start.airborne,"Expected an airborne turn before the handoff")
    local target = start.radar.position
    local bearing = deg(math.atan2(start.x-target.x,target.z-start.z))
    local fit = aircraft.fit({source})
    local function describeState(time,bank,distance,error)
        return ("%.2fs bank %+.1f error %+.2f offset %.2f blocks"):format(
            time,bank,error,distance*math.abs(math.sin(rad(error))))
    end
    local function measured(row)
        return describeState(row.time,row.bank,row.distance,row.track_error)
    end
    print(("Same-flight fit, stationary radar, attempt %d, airborne restart at %.2fs"):format(attempt,start.time))
    print("recorded | CRUISE "..measured(handoff).." | DIVE "..measured(entry))
    local run = {name=source.name,offset=source.offset,rows={},dryRun=true,simulateShipTravel=true}
    for i=first,#source.rows do
        local row = source.rows[i]
        if row.time > entry.time+3 then break end
        local fix = assert(row.radar,"Missing radar sample during approach")
        run.rows[#run.rows+1] = {time=row.time,now=row.now,physicsDt=row.physicsDt,
            radar={sampledAt=fix.sampledAt,available=fix.available,position=target}}
    end
    function run.event(previous)
        if previous and (previous.phase == "DIVE" or previous.phase == "RECOVER"
            or previous.data.commandPhase == "EXTEND") then
            return "terminate"
        end
    end
    local function compare(label,controller)
        local report = simulate(run,controller,fit)
        local turn,cruise,dive
        for _,row in ipairs(report.rows) do
            if row.phase == "TURN" then turn = true end
            if row.phase == "CRUISE" then cruise = cruise or row end
            if row.phase == "DIVE" then dive = row end
        end
        assert(turn,"Airborne restart did not exercise TURN")
        local function state(row)
            if not row then return "absent" end
            return describeState(row.time,row.s.bank,row.data.distance,row.data.error)
        end
        local outcome = state(dive)
        if not dive then
            local recovery = summarize(report).recovery
            outcome = (recovery and recovery.decision or "horizon exhausted").." at "..state(report.rows[#report.rows])
        end
        print(label.." | CRUISE "..state(cruise).." | DIVE "..outcome)
    end
    for _,sign in ipairs({1,-1}) do
        for _,delta in ipairs({0,-3,3}) do
            local initial = run.rows[1]
            for key,value in pairs(start) do
                if key ~= "radar" then initial[key] = value end
            end
            -- Mirror the roll and sideslip about the initial line of sight.
            initial.bank,initial.roll_rate = sign*start.bank,sign*start.roll_rate
            initial.track = angle(bearing+sign*angle(start.track-bearing)+delta)
            initial.heading = angle(bearing+sign*angle(start.heading-bearing)+delta)
            initial.vx = -initial.speed*math.sin(rad(initial.track))
            initial.vz = initial.speed*math.cos(rad(initial.track))
            local label = ("%s course %+.0f"):format(sign == 1 and "original" or "mirrored",delta)
            compare(label.." baseline",baseline)
            compare(label.." current",defaultController)
        end
    end
end

local command = arg[1]
if command == "attitude-approach" then
    local run = readRun(assert(arg[2],"Supply a flight CSV"))
    run.dryRun = true
    local fitRuns = {}
    for i=3,#arg do fitRuns[#fitRuns+1] = readRun(arg[i]) end
    local fit = #fitRuns > 0 and aircraft.fit(fitRuns) or nil
    local function measure(label,report)
        local count,sample,approach,track2,alt2,peakBank = 0,nil,0,0,0,0
        local altitude = dofile("autoPilotF6F.config.lua").targetY+142
        if not run.rows[1].radar then altitude = run.target.y-1+142 end
        local phases,lastPhase = {},nil
        for index,row in ipairs(report.rows) do
            local d = row.data
            if d.commandPhase ~= lastPhase then
                lastPhase = d.commandPhase
                phases[#phases+1] = lastPhase
            end
            if d.attitudeControl then
                assert(d.commandPhase == "TURN" or d.commandPhase == "ALIGN" or d.commandPhase == "CRUISE" or d.commandPhase == "DIVE" or d.commandPhase == "EXTEND")
                assert(math.abs(d.bank) <= 55+1e-9 and d.gap <= 0.3)
                count,sample = count+1,sample or index
            end
            if d.commandPhase == "TURN" or d.commandPhase == "ALIGN" or d.commandPhase == "CRUISE" or d.commandPhase == "DIVE" or d.commandPhase == "EXTEND" then
                approach = approach+1
                track2,alt2 = track2+d.error^2,alt2+(row.s.y-altitude)^2
                peakBank = math.max(peakBank,math.abs(row.s.bank))
            end
        end
        assert(report.virtualPulses == 0)
        print(("%s | quaternion %d/%d ticks | bearing-track RMS %.2f deg | altitude RMS %.2f blocks | peak bank %.2f deg | %s | %s")
            :format(label,count,approach,math.sqrt(track2/math.max(1,approach)),math.sqrt(alt2/math.max(1,approach)),
                peakBank,table.concat(phases," -> "),report.result))
        return sample
    end
    run.attitudeApproach = false
    measure("Fallback",simulate(run,defaultController,fit))
    run.attitudeApproach = true
    local sample = measure("Quaternion",simulate(run,defaultController,fit))
    if not sample then
        print("This flight did not meet the quaternion approach conditions.")
        return
    end
    run.invalidAttitudeAt = sample
    local invalid = simulate(run,defaultController,fit)
    assert(not invalid.rows[sample].data.attitudeControl,"Invalid quaternion did not fall back")
    run.invalidAttitudeAt = nil
    local now,gap = run.rows[sample].now,run.rows[sample].control_gap_s
    if sample == 1 then
        run.rows[sample].control_gap_s = 0.301
    else
        run.rows[sample].now = run.rows[sample-1].now+301
    end
    run.event = function(previous)
        if previous and previous.tick == sample then return "terminate" end
    end
    local delayed = simulate(run,defaultController,fit)
    run.rows[sample].now,run.rows[sample].control_gap_s = now,gap
    local delayedSample = delayed.ticks[sample]
    if delayedSample then
        assert(delayedSample.data.gap > 0.3 and not delayedSample.data.attitudeControl,
            "Delayed sample did not fall back")
    else
        assert(delayed.result ~= "Manual control requested","Delayed sample was not exercised")
    end
    print("Invalid quaternion and delayed control fallback passed.")
    return
end
if command == "approach" then
    compareApproach(readRun(assert(arg[2],"Supply a radar CSV")),assert(arg[3],"Supply a baseline controller"),
        assert(tonumber(arg[4] or "1"),"Supply a numeric attempt"))
    return
end
if command == "moving" or command == "straight" then
    local source = readRun(assert(arg[2],"Supply an 8-degree radar CSV"))
    local fit = aircraft.fit({source})
    fit.calibration = true
    local predict = loadController(defaultController,setmetatable({},{__index=_G})).predict
    local first
    for i,row in ipairs(source.rows) do
        if row.phase == "DIVE" then first = i; break end
    end
    assert(first and source.rows[first].radar,"Expected a recorded radar dive")
    local leadIn = tonumber(arg[7] or "6")
    assert(leadIn and leadIn >= 0,"Expected nonnegative approach duration")
    local earliest = source.rows[first].time-leadIn
    while first > source.liftoff and source.rows[first-1].time >= earliest do
        first = first-1
    end
    local start = source.rows[first]
    local origin = start.radar.position
    local heading = rad(start.track)
    local speed = tonumber(arg[5] or "5")
    assert(speed and speed >= 0 and speed < math.huge,"Expected nonnegative speed")
    local selected = arg[3] or "cross"
    local interval = tonumber(arg[6] or "200")
    assert(interval and interval >= 0 and interval < math.huge,"Expected nonnegative scan interval in ms")
    local found = false
    local scenarios = {"stationary","cross","reverse","away"}
    if command == "straight" then
        scenarios[#scenarios+1] = "toward"
    else
        scenarios[#scenarios+1] = "accelerate"
        scenarios[#scenarios+1] = "turn"
    end
    for _,name in ipairs(scenarios) do
        local function position(t)
            local along,across = 0,0
            if name == "cross" then across = speed*t
            elseif name == "reverse" then across = -speed*t
            elseif name == "away" then along = speed*t
            elseif name == "toward" then along = -speed*t
            elseif name == "accelerate" then
                across = speed*(t <= 4 and t*t/8 or t-2)
            elseif name == "turn" then
                local rate = rad(12)
                across = speed*math.sin(rate*t)/rate
                along = speed*(1-math.cos(rate*t))/rate
            end
            return {x=origin.x+across*math.cos(heading)-along*math.sin(heading),
                y=origin.y,z=origin.z+across*math.sin(heading)+along*math.cos(heading)}
        end
        local run = {name=source.name,offset=source.offset,rows={},dryRun=true,simulateShipTravel=command == "moving"}
        for i=first,#source.rows do
            local row = {}
            for key,value in pairs(source.rows[i]) do row[key] = value end
            row.time = (row.now-start.now)/1000
            row.tick = #run.rows+1
            local elapsed = row.now-start.now
            local scan = interval == 0 and elapsed or math.floor(elapsed/interval)*interval
            row.radar = {available=true,sampledAt=start.now+scan,position=position(scan/1000)}
            run.rows[row.tick] = row
        end
        if command == "straight" then
            local baseline = simulate(run,defaultController,fit)
            traceRelease(run,baseline,predict)
            local hit = baseline.bomb and baseline.bomb[#baseline.bomb]
            local ship = hit and position(hit.time)
            print(name.." before: "..(hit and ("%.2f blocks"):format(
                math.sqrt((hit.x-ship.x)^2+(hit.z-ship.z)^2)) or "no drop"))
            run.simulateShipTravel = true
        end
        local report = simulate(run,defaultController,fit)
        local summary = summarize(report)
        traceRelease(run,report,predict)
        local diveStart, diveEnd, peakCommandedBank
        for _,row in ipairs(report.rows) do
            if row.phase == "DIVE" then
                diveStart = diveStart or row
                diveEnd = row
                local commandedBank = row.data.bank
                if type(commandedBank) == "number" then
                    peakCommandedBank = math.max(peakCommandedBank or 0,math.abs(commandedBank))
                end
            end
        end
        if diveStart and diveEnd then
            local courseChange = angle(diveEnd.s.track-diveStart.s.track)
            local bankChange = diveEnd.s.bank-diveStart.s.bank
            print(("  approach course %+.1f deg, dive course %+0.1f deg, bank %+0.1f deg%s"):format(
                angle(diveStart.s.track-start.track),courseChange,bankChange,
                peakCommandedBank and (", peak commanded bank %.1f deg"):format(peakCommandedBank) or ""))
        end
        local label = name == "stationary" and name or name.." / "..speed.." blocks/s"
        if report.bomb then
            local hit = report.bomb[#report.bomb]
            local ship = position(hit.time)
            local miss = math.sqrt((hit.x-ship.x)^2+(hit.z-ship.z)^2)
            label = ("%s | radar miss %.2f | crossing miss %.2f"):format(label,summary.drop.data.miss,miss)
            label = label..(" | flight %.2fs"):format(hit.time-summary.drop.time)
        else
            label = label.." | "..(summary.recovery and summary.recovery.decision or report.result)
        end
        print(label)
        if name == selected then
            found = true
            if arg[4] and arg[4] ~= "-" then
                exportHtml(run,arg[4],fit,nil,{label=label,report=report,position=position})
            end
        end
    end
    assert(found,"Unknown moving scenario")
    return
end
if command == "calibrate" or command == "trials" then
    local run = readRun(assert(arg[2],"Supply a complete dry-run CSV"))
    local fit = aircraft.fit({run})
    fit.calibration = true
    print("Exploratory same-flight calibration: " .. run.name)
    if command == "trials" then
        require("f6fTrials").run(run,fit,candidate,simulate,summarize,describeAttempts,arg[3],tonumber(arg[4]),arg[5]=="extra")
    else
        local controller = candidate(arg[4] or (run.trial and "radar_pd" or "baseline"),tonumber(arg[5]))
        for _,horizon in ipairs({1,3}) do
            for _,dive in ipairs({false,true}) do
                local errors,n = windows(fit,run,horizon,dive)
                print(("%ds %s (%d windows) RMSE pitch %.2f bank %.2f track %.2f speed %.2f Y %.2f")
                    :format(horizon,dive and "dive" or "air",n,unpack(errors)))
            end
        end
        local report = simulate(run,controller,fit)
        fullRunChecks(run,report,describe(controller.name,report))
        if arg[3] and arg[3] ~= "-" then exportHtml(run,arg[3],fit,controller) end
    end
    return
end
if command == "replay" and arg[2] then
    local controller, detail, i = defaultController,false,3
    while i <= #arg do
        if arg[i] == "--controller" then
            controller = assert(arg[i+1],"Missing replay controller path")
            i = i+1
        else
            assert(arg[i] == "--details","Unexpected replay option " .. arg[i])
            detail = true
        end
        i = i+1
    end
    replay(readRun(arg[2]),controller,detail)
elseif command == "retry" then
    require("f6fTrials").retry(arg[2] or defaultController,simulate,describe)
elseif command == "coordinate" then
    require("f6fTrials").coordinate(defaultController,simulate,describe)
elseif command == "blocked" and arg[2] then
    blockedValidation(readRun(arg[2]))
elseif command == "html" and arg[2] and arg[3] then
    local run = readRun(arg[2])
    local training, used = {},{[run.name]=true}
    for i=4,#arg do
        local sample = readRun(arg[i])
        assert(not used[sample.name],"Duplicate or held-out fit log: " .. sample.name)
        used[sample.name] = true
        training[#training+1] = sample
    end
    exportHtml(run,arg[3],#training > 0 and aircraft.fit(training) or nil)
elseif command == "validate" and arg[2] and arg[3] and arg[4] then
    local holdouts = {readRun(arg[2]),readRun(arg[3])}
    local used = {[holdouts[1].name]=true,[holdouts[2].name]=true}
    assert(holdouts[1].name ~= holdouts[2].name,"Holdout logs must be distinct")
    local training,candidate,baseline = {},nil,defaultController
    local i = 4
    while i <= #arg do
        if arg[i] == "--candidate" then
            candidate = assert(arg[i+1],"Missing candidate controller path")
            i = i+2
        elseif arg[i] == "--baseline" then
            baseline = assert(arg[i+1],"Missing baseline controller path")
            i = i+2
        else
            local run = readRun(arg[i])
            assert(not used[run.name],"Duplicate or held-out fit log: " .. run.name)
            used[run.name] = true
            training[#training+1] = run
            i = i+1
        end
    end
    assert(#training > 0,"Supply calibration logs after the two holdout logs")
    validate(holdouts,training,candidate,baseline)
else
    io.stderr:write("Usage:\n  lua f6fSim.lua replay <steep-dive.csv> [--details] [--controller <controller.lua>]\n",
        "  lua f6fSim.lua retry [controller.lua]\n",
        "  lua f6fSim.lua coordinate\n",
        "  lua f6fSim.lua attitude-approach <flight.csv> [fit.csv ...]\n",
        "  lua f6fSim.lua approach <radar.csv> <baseline-controller.lua> [attempt]\n",
        "  lua f6fSim.lua moving <radar.csv> [scenario] [output.html|-] [speed] [scan-ms] [approach-seconds]\n",
        "  lua f6fSim.lua straight <radar.csv> [cross|reverse|away|toward|stationary] [output.html|-] [speed] [scan-ms] [approach-seconds]\n",
        "  lua f6fSim.lua blocked <flight.csv>\n",
        "  lua f6fSim.lua calibrate <flight.csv> [output.html|-] [variant] [strength]\n",
        "  lua f6fSim.lua trials <flight.csv> [variant] [strength]\n",
        "  lua f6fSim.lua html <steep-dive.csv> <output.html> [fit.csv ...]\n",
        "  lua f6fSim.lua validate <completed.csv> <missed.csv> <fit.csv>... [--baseline <controller.lua>] [--candidate <controller.lua>]\n")
    os.exit(2)
end
