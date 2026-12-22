-- Exploratory closed-loop scenarios. These perturb an observed flight and
-- are synthetic coverage, independent of the aircraft calibration metrics.
local trials = {}

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key,item in pairs(value) do result[key] = copy(item) end
    return result
end

local function radarFix(origin, now, startedAt, options)
    local elapsed = now-startedAt
    local interval = options.scanInterval or 200
    local available = not options.stale or elapsed < options.stale*1000
    local scanTime = available and elapsed or math.min(elapsed,options.stale*1000-1)
    local sampled = math.floor(scanTime/interval)*interval
    local fix = {available=available,sampledAt=startedAt+sampled,
        position={x=origin.x+sampled/1000*(options.targetSpeed or 0),y=origin.y,z=origin.z}}
    if options.deckProfile and not options.missingGeometry then
        local halfYaw = math.rad(45)
        fix.rotation = {x=0,y=math.sin(halfYaw),z=0,w=math.cos(halfYaw)}
        fix.scale = {x=1,y=1,z=1}
        fix.size = {x=120,y=6,z=30}
    end
    return fix
end

local function scenario(run, options)
    local result = copy(run)
    result.name = run.name.." / "..options.name
    if options.start then
        local rows = {}
        for _,row in ipairs(result.rows) do
            if row.time >= options.start then rows[#rows+1] = row end
        end
        result.rows = rows
        result.groundStart = false
    end
    local rows = result.rows
    for i,row in ipairs(rows) do row.tick = i end
    local first = rows[1]
    if options.range then
        local target = result.target
        local dx,dz = first.x-target.x,first.z-target.z
        local distance = math.sqrt(dx^2+dz^2)
        first.x,first.z = target.x+dx/distance*options.range,target.z+dz/distance*options.range
    end
    first.y = first.y+(options.height or 0)
    first.bank = first.bank+(options.bank or 0)
    first.heading = first.heading+(options.course or 0)
    first.track = first.track+(options.course or 0)
    first.speed = first.speed+(options.speed or 0)
    first.vx = -first.speed*math.sin(math.rad(first.track))
    first.vz = first.speed*math.cos(math.rad(first.track))
    local last = rows[#rows]
    local duration = 0
    for i=2,#rows do duration = duration+rows[i].physicsDt end
    local ratio = duration/(last.time-first.time)
    local time,now = last.time,last.now
    while time-first.time < options.duration do
        local row = copy(last)
        time,now = time+0.05,now+50
        row.time,row.now,row.tick = time,now,#rows+1
        row.physicsDt,row.control_gap_s = 0.05*ratio,0.05
        rows[#rows+1] = row
    end
    if options.jitter then
        for i=2,#rows-1,4 do
            local delay = math.min(20,math.floor((rows[i+1].now-rows[i].now)/2))
            rows[i].now = rows[i].now+delay
            rows[i].time = rows[i].time+delay/1000
            local shifted = math.min(rows[i+1].physicsDt/2,delay*ratio/1000)
            rows[i].physicsDt = rows[i].physicsDt+shifted
            rows[i+1].physicsDt = rows[i+1].physicsDt-shifted
        end
    end
    if options.radar then
        result.offset,result.fixedPitch = 8,nil
        result.simulateShipTravel = true
        for _,row in ipairs(rows) do
            row.radar = radarFix(result.target,row.now,first.now,options)
        end
    end
    return result
end

function trials.run(run,fit,candidate,simulate,summarize,describeAttempts,selected,strength,extra)
    assert(run.fixedPitch and run.groundStart and run.target,"Trials require a fixed-coordinate runway flight")
    local config = dofile("autoPilotF6F.config.lua")
    local starts = {}
    for _,row in ipairs(run.rows) do
        if row.y >= 140 and not starts.approach then starts.approach = row.time end
        if row.phase == "CRUISE" and not starts.cruise then starts.cruise = row.time end
    end
    assert(starts.approach and starts.cruise,"Trials require a complete approach")
    local cases = {
        {name="runway"},
        {name="timing jitter",jitter=true},
        {name="airborne",start=starts.approach},
        {name="high",start=starts.approach,height=20},
        {name="low",start=starts.approach,height=-20},
        {name="left course",start=starts.approach,course=-15},
        {name="right course",start=starts.approach,course=15},
        {name="left bank",start=starts.approach,bank=-15},
        {name="right bank",start=starts.approach,bank=15},
        {name="slower",start=starts.approach,speed=-5},
        {name="faster",start=starts.approach,speed=5},
        {name="short approach",start=starts.cruise},
        {name="radar stationary",start=starts.approach,radar=true},
        {name="radar moving",start=starts.approach,radar=true,targetSpeed=1},
        {name="radar rejoin after bad entry",start=starts.approach,radar=true,range=156,bank=24},
        {name="moving radar rejoin after bad entry",start=starts.approach,radar=true,range=156,bank=-24,targetSpeed=1},
        {name="radar expires",start=starts.approach,radar=true,stale=1},
    }
    local names = selected and {selected} or require("f6fControlCandidates").names
    if extra then
        cases = {}
        for _,radar in ipairs({false,true}) do
            local mode = radar and "radar" or "fixed"
            for _,sign in ipairs({-1,1}) do
                for _,offset in ipairs({5,10,15}) do
                    cases[#cases+1] = {name=mode.." combined "..sign*offset,start=starts.approach,
                        radar=radar,height=sign*offset,course=-sign*offset/2,bank=sign*offset,
                        speed=sign*offset/5,jitter=true}
                end
            end
        end
    end
    local scores = {}
    for _,name in ipairs(names) do
        local controller = candidate(name,strength)
        local score = {name=name,success=0,count=0,safe=0}
        scores[#scores+1] = score
        for _,options in ipairs(cases) do
            options.duration = config.flightTimeout+config.recoveryTimeout+1
            local case = scenario(run,options)
            local report = simulate(case,controller,fit)
            local summary = summarize(report)
            local dropped = summary.drop ~= nil
            local clearance = report.rows[#report.rows].data.clearance
            for _,row in ipairs(report.rows) do
                if row.phase == "DIVE" or row.phase == "RECOVER" then
                    clearance = math.min(clearance,row.s.y-(run.target.y-1)-config.aircraftDepth)
                end
            end
            local complete = report.result == "Recovery complete. Manual control."
            local safe = complete and clearance >= config.flatMinimumAboveTarget
            local miss = dropped and summary.drop.data.miss
            if dropped and options.targetSpeed then
                local d = summary.drop.data
                local impactTime = summary.drop.time-case.rows[1].time+d.flightTime
                local dx = d.hit.x-(run.target.x+impactTime*options.targetSpeed)
                miss = math.sqrt(dx^2+(d.hit.z-run.target.z)^2)
            end
            local success = dropped and miss <= run.target.tolerance and safe
            if options.stale then
                assert(not dropped,"Stale radar produced a release")
            else
                score.count = score.count+1
            end
            if success then score.success = score.success+1 end
            if safe then score.safe = score.safe+1 end
            local status = success and "released/recovered" or (safe and "recovered" or "incomplete")
            print(("%s | %s | %s | miss %s | %s | %s | dive/recovery clearance %.1f"):format(name,options.name,
                status,
                dropped and ("%.2f"):format(miss) or "-",
                report.result,summary.recovery and summary.recovery.decision or "no recovery",clearance))
            if options.radar and summary.hasAttemptData then describeAttempts(summary) end
        end
    end
    print("Synthetic scenario summary")
    for _,score in ipairs(scores) do
        print(("%s: %d/%d release/recovery, %d/%d safe completions"):format(
            score.name,score.success,score.count,score.safe,#cases))
    end
end

-- Supply known aircraft states through a complete mission to verify the
-- ComputerCraft controller independently of the fitted movement model.
local function retryFixture(options,config)
    local origin = {x=0,y=config.targetY+1,z=0}
    local altitude = config.targetY+142
    local rows = {}
    local function flightSample(row,range,height,track,vertical,pitch,bank,offset)
        row.range,row.y = range,height
        local point = row.radar and row.radar.position or origin
        row.x,row.z = point.x+(offset or 0),point.z-range
        row.speed,row.vy = 40,vertical
        row.track,row.heading,row.pitch,row.bank = track,track,pitch,bank
        row.vx,row.vz = -row.speed*math.sin(math.rad(track)),row.speed*math.cos(math.rad(track))
        row.pitch_rate,row.roll_rate = 0,0
        return row
    end
    for tick=1,(config.flightTimeout+config.recoveryTimeout+1)*20 do
        local now = (tick-1)*50
        rows[tick] = flightSample({tick=tick,time=now/1000,now=now,control_gap_s=0.05,
            radar=radarFix(origin,now,0,options)},225,altitude,0,0,0,0)
    end
    local sentAbort
    local function event(previous)
        if options.abort and not sentAbort and previous and previous.data.commandPhase == "RECOVER" then
            sentAbort = true
            return "char","a"
        end
    end
    local function script(input,previous)
        local row = copy(input)
        local phase = previous and previous.data.commandPhase or "CLIMB"
        local attempt = previous and previous.data.attempt or 1
        local range = previous and previous.s.range or 225
        if phase == "RECOVER" then
            return flightSample(row,range,altitude,0,1,10,0)
        end
        if phase == "EXTEND" then
            return flightSample(row,range+2,altitude,180,0,0,0)
        end
        if phase == "DIVE" then
            row.diveTicks = (previous.s.diveTicks or 0)+1
            local height = math.max(118,previous.s.y-1.1)
            local pulloutTest = options.pullout and attempt == 1
            local nearFloor = pulloutTest and row.diveTicks == 4
            if nearFloor then height = 104.2 end
            if (pulloutTest and row.diveTicks >= 5) or range <= 35 then height = 102 end
            local track = (row.diveTicks <= 2 or nearFloor) and -10 or 0
            return flightSample(row,range-2,height,track,-22,-35,0,options.offset)
        end
        if options.holdOnRetry and attempt == 2 then
            return flightSample(row,350,altitude,90,0,0,0)
        end
        if phase == "TURN" and (options.reject or options.badFirst and attempt == 1) then
            return flightSample(row,158,altitude-12,-18,-1,0,24)
        end
        return flightSample(row,range-2,altitude,0,0,0,0)
    end
    if options.coordinate then
        for _,row in ipairs(rows) do row.radar = nil end
        origin.tolerance = config.releaseTolerance
    end
    return {name=options.name,rows=rows,offset=8,simulateShipTravel=not options.coordinate,dryRun=not options.latch,
        coordinate=options.coordinate,target=options.coordinate and origin or nil,
        deckProfile=options.deckProfile,script=script,event=event}
end

function trials.coordinate(controller,simulate,describe)
    local config = {spawnY=150,spawnRadius=800}
    local base = retryFixture({name="coordinate launch"},dofile("autoPilotF6F.config.lua"))
    local point = {x=121.25,y=8,z=-107.75,tolerance=20}
    local altitude = point.y-1+142
    for _,row in ipairs(base.rows) do
        row.radar = nil
        row.x,row.y,row.z = point.x,config.spawnY,point.z-config.spawnRadius
    end
    base.target,base.coordinate,base.offset = point,true,8
    base.script = function(row,previous)
        local phase = previous and previous.data.commandPhase or "CLIMB"
        local range = previous and previous.data.distance-2 or config.spawnRadius
        row.x,row.z = point.x,point.z-range
        if phase == "DEPART" then row.z = previous.s.z+2 end
        row.y = previous and altitude or config.spawnY
        if phase == "DIVE" then
            row.y,row.vy,row.pitch = 105,-20,-35
        elseif phase == "RECOVER" then
            row.y,row.vy,row.pitch = 150,1,10
        end
        return row
    end
    local report = simulate(base,controller)
    local summary = describe("Y 150 fixed-coordinate start",report)
    assert(math.abs(report.rows[1].data.distance-config.spawnRadius) < 0.01,"Wrong coordinate range")
    assert(summary.dive and report.result == "Recovery complete. Manual control.","Coordinate mission did not dive and recover")
    assert(report.virtualPulses == 0,"Coordinate run sent a release pulse")
    local straightScript = base.script
    for _,offset in ipairs({-6,6}) do
        base.script = function(row,previous)
            local sample = straightScript(row,previous)
            sample.x = point.x+offset
            return sample
        end
        local offsetRun = simulate(base,controller)
        local lateCruise
        for _,sample in ipairs(offsetRun.rows) do
            if sample.data.commandPhase == "CRUISE" and sample.data.distance <= 200 then
                lateCruise = sample.data
                break
            end
        end
        assert(lateCruise and lateCruise.bank*offset > 0 and lateCruise.rudder*offset > 0,
            "Fixed-coordinate cruise stopped correcting inside 200 blocks")
        assert(math.abs(lateCruise.bank) <= 6 and offsetRun.virtualPulses == 0)
    end
    base.script = straightScript
    base.disposable = true
    local departure = simulate(base,controller)
    local firstDeparture, lastDeparture
    for _,sample in ipairs(departure.rows) do
        if sample.data.commandPhase == "DEPART" then
            firstDeparture, lastDeparture = firstDeparture or sample, sample
        end
    end
    local distance = firstDeparture and lastDeparture.s.z-firstDeparture.s.z or -1
    assert(departure.result == "Departure complete." and departure.virtualPulses == 0
        and math.abs(distance-498) < 0.01,
        ("Dry-run disposal did not finish its 500-block departure: %s, last sample %.1f")
            :format(departure.result,distance))
    local movingScript = base.script
    base.script = function(row,previous)
        if previous and previous.data.commandPhase == "DEPART" then row.z = previous.s.z; return row end
        return movingScript(row,previous)
    end
    assert(simulate(base,controller).result == "Departure timed out.","Departure did not time out")
    base.script,base.disposable = movingScript,nil
    print("  Disposable coordinate flight completed 500-block departure with release disabled.")
    base.groundStart = true
    local airborneScript = base.script
    base.script = function(row,previous)
        if not previous or previous.data.commandPhase == "TAKEOFF" then
            row.y, row.z = point.y+5,point.z-config.spawnRadius+math.max(0,row.tick-1)
            row.speed = math.min(30,(row.tick-1)*5)
            row.vz = row.speed
            return row
        end
        local sample = airborneScript(row,previous)
        if row.tick <= 12 then sample.y = point.y+7 end
        return sample
    end
    local ground = simulate(base,controller)
    assert(ground.events[1].phase == "TAKEOFF" and ground.rows[1].data.throttle == 15,
        "Ground coordinate mission did not start its takeoff roll")
    local groundSummary = describe("Runway fixed-coordinate start",ground)
    local peakClimb = 0
    for _,sample in ipairs(ground.rows) do
        if sample.phase == "CLIMB" then peakClimb = math.max(peakClimb,sample.data.pitch) end
    end
    assert(peakClimb == 45,"Coordinate climb did not use the stationary ship pitch limit")
    assert(groundSummary.dive and ground.result == "Recovery complete. Manual control." and ground.virtualPulses == 0,
        "Ground coordinate mission did not recover with release disabled")
    print(("    peak climb command %.0f degrees"):format(peakClimb))
    for _,scenario in ipairs({
        {name="coordinate retry after pullout",coordinate=true,pullout=true,attempts=2,drop=true},
        {name="coordinate physical release after retry",coordinate=true,pullout=true,attempts=2,drop=true,latch=true},
        {name="coordinate attempt limit",coordinate=true,reject=true,attempts=3},
    }) do
        local retry = simulate(retryFixture(scenario,dofile("autoPilotF6F.config.lua")),controller)
        local result = describe(scenario.name,retry)
        assert(#result.attempts == scenario.attempts and retry.result == "Recovery complete. Manual control.",
            "Coordinate retry did not complete")
        assert((result.drop ~= nil) == (scenario.drop == true) and retry.virtualPulses == (scenario.latch and 1 or 0),
            "Unexpected coordinate retry release result")
    end
    print("Deterministic fixed-coordinate flights and retries passed.")
end

function trials.retry(controller,simulate,describe)
    local config = dofile("autoPilotF6F.config.lua")
    local deck = {minX=-55,maxX=55,minZ=20,maxZ=45,deckY=0}
    local scenarios = {
        {name="rejected entry then release",badFirst=true,attempts=2,drop=true},
        {name="pullout then one release pulse",pullout=true,attempts=2,drop=true,latch=true,targetSpeed=1},
        {name="three rejected entries",reject=true,attempts=3},
        {name="deadline shared across retries",badFirst=true,holdOnRetry=true,attempts=2},
        {name="manual abort during pullout",badFirst=true,abort=true,attempts=1},
        {name="radar expiry during dive",stale=1.25,attempts=1},
        {name="offset deck beyond point tolerance",deckProfile=deck,offset=30,attempts=1,drop=true},
        {name="outside deck within point tolerance",deckProfile=deck,attempts=3},
        {name="unavailable deck geometry",deckProfile=deck,missingGeometry=true,attempts=3},
    }
    for _,options in ipairs(scenarios) do
        local run = retryFixture(options,config)
        local report = simulate(run,controller)
        local summary = describe(options.name,report)
        local function expect(condition,message)
            assert(condition,options.name .. " - " .. message)
        end
        expect(not report.exhausted,"scripted horizon exhausted")
        expect(#summary.attempts == options.attempts,"unexpected attempt count")
        expect((summary.drop ~= nil) == (options.drop == true),"unexpected release decision")
        expect(report.virtualPulses == (options.latch and 1 or 0),"unexpected release output pulse count")
        local decisions = 0
        for _,attempt in ipairs(summary.attempts) do
            if attempt.drop then decisions = decisions+1 end
            if attempt.dive then
                expect(attempt.dive.data.stable >= config.stableTicks,"dive started without stable ticks")
            end
        end
        for number=2,#summary.attempts do
            expect(summary.attempts[number].first.data.distance >= 355,"returned before extending 355 blocks")
        end
        expect(decisions == (options.drop and 1 or 0),"unexpected number of attempts with a release decision")
        if options.reject or options.badFirst then
            expect(not summary.attempts[1].dive,"unstable entry entered DIVE")
        end
        if options.reject then
            local retry = summary.attempts[3].retry
            expect(retry and retry.decision == "Attempt limit reached","third failure did not close the retry sequence")
        end
        if options.abort then
            local retry = summary.attempts[1].retry
            expect(retry and retry.decision == "Cancelled: manual abort","manual abort did not cancel the pending retry")
        end
        if options.pullout then
            expect(summary.attempts[1].recovery.decision == "pullout clearance limit","first attempt did not reach pullout")
            expect(summary.attempts[1].peakBank >= 11,"early diving course correction did not use its authority")
            local earlyCorrection, nearFloor
            for _,row in ipairs(report.rows) do
                if row.data.attempt == 1 and row.s.diveTicks == 1 then earlyCorrection = row end
                if row.data.attempt == 1 and row.s.diveTicks == 4 then nearFloor = row end
            end
            expect(earlyCorrection and earlyCorrection.data.impactSteeringError > 0 and earlyCorrection.data.bank > 0,
                "bank did not correct the lateral impact error")
            expect(nearFloor and nearFloor.data.impactSteeringError > 0 and nearFloor.data.bank == 0,
                "wings were not commanded level near pullout")
        end
        if options.holdOnRetry then
            local deadline = summary.attempts[2].recovery
            expect(deadline.decision == "flight timeout" and deadline.time < config.flightTimeout+0.1,
                "retry incorrectly reset the mission deadline")
        end
        if options.stale then
            expect(summary.dive and summary.recovery.decision == "radar fix expired","radar expiry did not end a dive")
            for _,row in ipairs(report.rows) do
                if row.phase == "DIVE" and row.radar and not row.radar.available then
                    expect(row.data.impactSteeringError == nil,"stale radar drove impact steering")
                end
            end
        end
        if options.deckProfile and options.drop then
            local data = summary.drop.data
            expect(data.deckInside and data.miss > config.releaseTolerance,"release did not exercise large deck acceptance")
        elseif options.deckProfile and not options.missingGeometry then
            local insidePointTolerance
            for _,row in ipairs(report.rows) do
                local data = row.data
                if data.deckInside == false and tonumber(data.miss) and data.miss <= config.releaseTolerance then
                    insidePointTolerance = true
                    break
                end
            end
            expect(insidePointTolerance,"fixture did not cross outside the deck within point tolerance")
        elseif options.drop then
            expect(summary.drop.data.footprintMode == "point" and summary.drop.data.miss <= config.releaseTolerance,
                "unconfigured target did not keep point tolerance")
        end
        print(("    release output pulses %d"):format(report.virtualPulses))
    end
    print("Deterministic JPCreate2.5 retry and footprint scenarios passed.")
end

return trials
