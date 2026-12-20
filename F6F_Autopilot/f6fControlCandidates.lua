-- Desktop-only candidate generation. Returned sources retain mission and release checks.
local candidates = {}

candidates.names = {"baseline", "speed_pd", "coordinated", "rate_preview", "model_predictive", "radar_pd"}

local gains = [[
    -- Compensate for the approximate square-law change in aerodynamic authority.
    local proposedAuthority = clamp((40/math.max(20,s.speed))^2,0.3,2)
    local authority = clamp(1+STRENGTH*(proposedAuthority-1),0.3,2)
    local rollOut = authority*(c.rollGain*(bank-s.roll) - c.rollDamping*s.rollRate)
    if quietRoll then rollOut = 0 end
    local pitchOut = authority*(c.pitchGain*(pitch-s.pitch) - c.pitchDamping*s.pitchRate + (pull or 0))
]]

local preview = [[
    -- Predict short-horizon attitude using measured rates and retain damping.
    local authority = clamp((40/math.max(20,s.speed))^2,0.3,2)
    local predictedRoll = s.roll+s.rollRate*0.20*STRENGTH
    local predictedPitch = s.pitch+s.pitchRate*0.20*STRENGTH
    local rollOut = authority*(c.rollGain*(bank-predictedRoll) - c.rollDamping*s.rollRate*0.5)
    if quietRoll then rollOut = 0 end
    local pitchOut = authority*(c.pitchGain*(pitch-predictedPitch) - c.pitchDamping*s.pitchRate*0.5 + (pull or 0))
]]

local predictive = [[
    local rollOut = c.rollGain*(bank-s.roll) - c.rollDamping*s.rollRate
    if quietRoll then rollOut = 0 end
    local pitchOut = c.pitchGain*(pitch-s.pitch) - c.pitchDamping*s.pitchRate + (pull or 0)
    if type(f6fForecastControls) == "function" then
        local baselineRoll,baselinePitch = clamp(rollOut,-15,15),clamp(pitchOut,-15,15)
        if not quietRoll then
            local bestCost = math.huge
            for output=-15,15,3 do
                local predictedRoll,_,rollRate = f6fForecastControls(output,baselinePitch,0.3)
                local cost = (bank-predictedRoll)^2+0.03*rollRate^2+0.003*output^2
                if cost < bestCost then
                    bestCost,rollOut = cost,output
                end
            end
        end
        local bestCost = math.huge
        for output=-15,15,3 do
            local _,predictedPitch,_,pitchRate = f6fForecastControls(baselineRoll,output,0.3)
            local cost = (pitch-predictedPitch)^2+0.03*pitchRate^2+0.003*output^2
            if cost < bestCost then
                bestCost,pitchOut = cost,output
            end
        end
    end
]]

local originalGains = [[
    local rollOut = c.rollGain*(bank-s.roll) - c.rollDamping*s.rollRate
    if quietRoll then rollOut = 0 end
    local pitchOut = c.pitchGain*(pitch-s.pitch) - c.pitchDamping*s.pitchRate + (pull or 0)
]]

local originalPull = "pull = c.turnPull*clamp((math.min(math.abs(s.roll),math.abs(bank))-10)/(bankLimit-10),0,1)"
local coordinatedPull = [[local supportedBank = math.min(math.abs(s.roll),math.abs(bank),65)
                    local liftDemand = 1/math.cos(math.rad(supportedBank))-1
                    local proposedAuthority = clamp((40/math.max(20,s.speed))^2,0.3,2)
                    local speedAuthority = clamp(1+STRENGTH*(proposedAuthority-1),0.3,2)
                    pull = c.turnPull*clamp(liftDemand*0.7,0,1)*speedAuthority]]

local function replaceOnce(source, old, replacement)
    local first,last = source:find(old,1,true)
    assert(first,"Controller changed around a candidate replacement")
    assert(not source:find(old,last+1,true),"Ambiguous controller candidate replacement")
    return source:sub(1,first-1)..replacement..source:sub(last+1)
end

function candidates.build(source, name, strength)
    assert(type(source) == "string","Expected controller source")
    strength = strength == nil and 1 or strength
    assert(type(strength) == "number" and strength >= 0 and strength < math.huge,
        "Candidate strength must be a finite nonnegative number")
    if name == "baseline" then return source end
    if name == "radar_pd" then
        local scheduled = candidates.build(source,"speed_pd",1)
        local gain = ("%.17g"):format(1.5*strength)
        return replaceOnce(scheduled,"radarTarget and c.dryRun and c.trial and 1.5 or 0.75",
            "radarTarget and "..gain.." or 0.75")
    end
    assert(name == "speed_pd" or name == "coordinated" or name == "rate_preview" or name == "model_predictive",
        "Unknown controller candidate: "..tostring(name))
    -- Normalize source line endings so a Windows checkout matches the Lua literals.
    source = source:gsub("\r\n","\n")
    local controlSource = name == "model_predictive" and predictive or (name == "rate_preview" and preview or gains)
    local strengthText = ("%.17g"):format(strength)
    controlSource = controlSource:gsub("STRENGTH",strengthText)
    source = replaceOnce(source,originalGains,controlSource)
    if name == "coordinated" then
        source = replaceOnce(source,originalPull,coordinatedPull:gsub("STRENGTH",strengthText))
    end
    return "-- Simulator experiment: "..name.."\n"..source
end

return candidates
