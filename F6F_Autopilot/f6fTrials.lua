-- Exploratory closed-loop scenarios. These perturb an observed flight and
-- are synthetic coverage, independent of the aircraft calibration metrics.
local trials = {}

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key,item in pairs(value) do result[key] = copy(item) end
    return result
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
    while time-first.time < 120 do
        local row = copy(last)
        time,now = time+0.05,now+50
        row.time,row.now,row.tick = time,now,#rows+1
        row.physicsDt,row.control_gap_s = 0.05*ratio,0.05
        rows[#rows+1] = row
    end
    if options.radar then
        result.offset,result.fixedPitch = 8,nil
        local target = result.target
        for _,row in ipairs(rows) do
            local elapsed = row.time-first.time
            row.radar = {available=true,sampledAt=row.now,
                position={x=target.x+elapsed*(options.targetSpeed or 0),y=target.y,z=target.z}}
            if options.stale and elapsed >= options.stale then
                row.radar.available = false
                row.radar.sampledAt = first.now+options.stale*1000
            end
        end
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
    return result
end

function trials.run(run,fit,candidate,simulate,summarize,selected,strength,extra)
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
        end
    end
    print("Synthetic scenario summary")
    for _,score in ipairs(scores) do
        print(("%s: %d/%d release/recovery, %d/%d safe completions"):format(
            score.name,score.success,score.count,score.safe,#cases))
    end
end

return trials
