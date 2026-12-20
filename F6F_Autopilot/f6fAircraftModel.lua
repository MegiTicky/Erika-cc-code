-- Empirical dynamics for the JPCreate2.5 F6F. Desktop Lua 5.1.
local model = {}
local rad = math.rad

local function clamp(value, low, high)
    return math.max(low,math.min(high,value))
end

local function angle(value)
    return (value+180)%360-180
end

local function median(values)
    assert(#values > 0,"No samples for a required aircraft response")
    table.sort(values)
    return values[math.floor((#values+1)/2)]
end

local function copy(state)
    local result = {}
    for field,value in pairs(state) do result[field] = value end
    return result
end

-- Each call sees the inputs held after the previous telemetry sample.
local function features(s, u)
    local speed, pitch, bank = s.speed/40, s.pitch/30, s.bank/30
    local elevator, aileron = u.elevator/15, u.aileron/15
    local throttle, rudder = u.throttle/15, u.rudder/5
    local slip = angle(s.heading-s.track)/10
    local q = speed*speed
    local climbAngle = math.atan2(s.vy,s.speed)
    local incidence = math.sin(rad(s.pitch)-climbAngle)*3
    local bankCos = math.cos(rad(s.bank))
    return {
        pitch_rate={1,s.pitch_rate/30,pitch,incidence*q,elevator,elevator*q},
        roll_rate={1,s.roll_rate/30,bank,aileron,aileron*q,rudder,
            aileron*math.max(0,math.abs(aileron)-0.5)},
        speed={1,speed,q,math.sin(climbAngle),throttle,throttle*speed,bank*bank},
        vy={1,s.vy/30,incidence*q*bankCos,q*bankCos,throttle},
        heading={1,math.sin(rad(s.bank))/math.max(0.5,speed),rudder,slip,s.roll_rate/30},
        track={1,math.sin(rad(s.bank))/math.max(0.5,speed),rudder,slip},
    }
end

-- Ridge regression on physically scaled features. The intercept is unpenalized.
local function regression(samples)
    local n = #samples[1].input
    local matrix = {}
    for i=1,n do
        matrix[i] = {}
        for j=1,n+1 do matrix[i][j] = 0 end
        if i > 1 then matrix[i][i] = #samples*0.002 end
    end
    for _,row in ipairs(samples) do
        for i=1,n do
            for j=1,n do
                matrix[i][j] = matrix[i][j]+row.input[i]*row.input[j]
            end
            matrix[i][n+1] = matrix[i][n+1]+row.input[i]*row.output
        end
    end
    for i=1,n do
        local pivot = i
        for j=i+1,n do
            if math.abs(matrix[j][i]) > math.abs(matrix[pivot][i]) then pivot = j end
        end
        matrix[i], matrix[pivot] = matrix[pivot],matrix[i]
        local scale = matrix[i][i]
        assert(math.abs(scale) > 1e-10,"Insufficient variation in fit inputs")
        for j=i,n+1 do matrix[i][j] = matrix[i][j]/scale end
        for row=1,n do
            if row ~= i then
                local coefficient = matrix[row][i]
                for j=i,n+1 do matrix[row][j] = matrix[row][j]-coefficient*matrix[i][j] end
            end
        end
    end
    local coefficients = {}
    for i=1,n do coefficients[i] = matrix[i][n+1] end
    return coefficients
end

local function dot(coefficients, inputs)
    local result = 0
    for i,value in ipairs(coefficients) do result = result+value*inputs[i] end
    return result
end

function model.fit(runs, options)
    options = options or {}
    local ground, delays, liftoffSpeeds = {},{},{}
    local liftoffPitch, liftoffVy, liftoffRates = {},{},{}
    local responses = {pitch_rate={},roll_rate={},speed={},vy={},heading={},track={}}
    local envelope = {speed={},pitch={},bank={}}
    for _,run in ipairs(runs) do
        local rows = run.rows
        if run.groundStart and run.rollStart then
            delays[#delays+1] = rows[run.rollStart].time-rows[1].time
        end
        if run.groundStart and run.liftoff <= #rows then
            liftoffSpeeds[#liftoffSpeeds+1] = rows[run.liftoff].speed
            liftoffPitch[#liftoffPitch+1] = rows[run.liftoff].pitch
            liftoffVy[#liftoffVy+1] = rows[run.liftoff].vy
            liftoffRates[#liftoffRates+1] = rows[run.liftoff].pitch_rate
        end
        for i=1,#rows-1 do
            local s, nextState = rows[i], rows[i+1]
            local dt = nextState.physicsDt
            local command = s.controls
            local included = not options.exclude or not options.exclude(run,s,nextState)
            -- VS frequently advances one physics tick between telemetry rows.
            if included and dt >= 0.015 and dt <= 0.18 then
                if not s.airborne and not nextState.airborne and s.speed >= 1 then
                    ground[#ground+1] = {input={command.throttle/15,command.throttle*s.speed/600},
                        output=(nextState.speed-s.speed)/dt}
                elseif s.airborne and nextState.airborne and s.speed >= 15 and s.speed <= 90
                    and nextState.speed >= 15 and nextState.speed <= 90
                    and math.abs(nextState.speed-s.speed) <= 65*dt
                    and math.abs(nextState.vy-s.vy) <= 100*dt then
                    for field,bounds in pairs(envelope) do
                        bounds.min = math.min(bounds.min or s[field],s[field])
                        bounds.max = math.max(bounds.max or s[field],s[field])
                    end
                    for field,input in pairs(features(s,command)) do
                        local change = nextState[field]-s[field]
                        if field == "heading" or field == "track" then change = angle(change) end
                        local samples = responses[field]
                        samples[#samples+1] = {input=input,output=change/dt}
                    end
                end
            end
        end
    end
    assert(#responses.pitch_rate >= 60,"Need at least 60 airborne calibration samples")
    local fit = {
        ground = #ground >= 6 and regression(ground) or nil,
        rollDelay = #delays > 0 and median(delays) or nil,
        liftoffSpeed = #liftoffSpeeds > 0 and median(liftoffSpeeds) or nil,
        liftoffPitch = #liftoffPitch > 0 and median(liftoffPitch) or nil,
        liftoffVy = #liftoffVy > 0 and median(liftoffVy) or nil,
        liftoffPitchRate = #liftoffRates > 0 and median(liftoffRates) or nil,
        groundSamples = #ground,
        airSamples = #responses.pitch_rate,
        envelope = envelope,
    }
    for field,samples in pairs(responses) do fit[field] = regression(samples) end
    if options.residuals ~= false then
        fit.residuals = {}
        for _,field in ipairs({"pitch_rate","vy","speed"}) do
            local samples = responses[field]
            for _,sample in ipairs(samples) do
                sample.residual = sample.output-dot(fit[field],sample.input)
            end
            fit.residuals[field] = samples
        end
    end
    return fit
end

-- Correct smooth nonlinear pitch/lift/thrust effects only near measured states.
-- The global fit supplies the response beyond the observed feature envelope.
local function response(fit, field, input, state)
    local baseline = dot(fit[field],input)
    local samples = fit.residuals and fit.residuals[field]
    if not samples then return baseline end
    for name,bounds in pairs(fit.envelope) do
        if state[name] < bounds.min or state[name] > bounds.max then return baseline end
    end
    local distances, closest = {},{}
    for _,sample in ipairs(samples) do
        local distance = 0
        for i=2,#input do distance = distance+(sample.input[i]-input[i])^2 end
        if not distances[12] or distance < distances[12] then
            local index = math.min(12,#distances+1)
            while index > 1 and distance < distances[index-1] do
                distances[index], closest[index] = distances[index-1],closest[index-1]
                index = index-1
            end
            distances[index], closest[index] = distance,sample.residual
        end
    end
    local residual, totalWeight = 0,0
    for i,distance in ipairs(distances) do
        local weight = 1/(0.02+distance)
        residual = residual+weight*closest[i]
        totalWeight = totalWeight+weight
    end
    local confidence = math.exp(-distances[1]/0.5)
    return baseline+confidence*residual/totalWeight
end

function model.advance(fit, state, controls, dt)
    local previous = state
    local s = copy(state)
    s.time = s.time+dt
    if s.airborne then
        local input = features(previous,controls)
        for _,field in ipairs({"pitch_rate","roll_rate","speed","vy","heading","track"}) do
            s[field] = previous[field]+response(fit,field,input[field],previous)*dt
        end
        s.pitch_rate = clamp(s.pitch_rate,-160,160)
        s.roll_rate = clamp(s.roll_rate,-200,200)
        s.speed = clamp(s.speed,0,160)
        s.vy = clamp(s.vy,-120,120)
        s.heading, s.track = angle(s.heading),angle(s.track)
        s.pitch = clamp(s.pitch+(previous.pitch_rate+s.pitch_rate)*dt/2,-85,85)
        s.bank = clamp(s.bank+(previous.roll_rate+s.roll_rate)*dt/2,-89,89)
    else
        assert(fit.ground and fit.liftoffSpeed,"Ground-start simulation requires runway calibration")
        if s.time >= s.rollAt then
            local acceleration = dot(fit.ground,{controls.throttle/15,controls.throttle*s.speed/600})
            s.speed = math.max(0,s.speed+acceleration*dt)
        end
        if s.speed >= fit.liftoffSpeed then
            s.airborne = true
            s.pitch, s.pitch_rate = fit.liftoffPitch,fit.liftoffPitchRate
            s.vy = fit.liftoffVy
        end
    end
    s.vx = -s.speed*math.sin(rad(s.track))
    s.vz = s.speed*math.cos(rad(s.track))
    s.x = s.x+(previous.vx+s.vx)*dt/2
    s.y = s.y+(previous.vy+s.vy)*dt/2
    s.z = s.z+(previous.vz+s.vz)*dt/2
    return s
end

return model
