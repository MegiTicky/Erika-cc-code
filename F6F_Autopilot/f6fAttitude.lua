-- Standalone airborne attitude controller for the F6F's local +X nose.
local attitude = {}
local rad, deg = math.rad, math.deg

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local function vector(value)
    return type(value) == "table" and finite(value.x) and finite(value.y) and finite(value.z)
end

local function clamp(value, low, high)
    return math.max(low,math.min(high,value))
end

local function wrap(degrees)
    return (degrees+180)%360-180
end

local function smoothstep(low, high, value)
    local t = clamp((value-low)/(high-low),0,1)
    return t*t*(3-2*t)
end

local function normalize(q)
    if not vector(q) or not finite(q.w) then return end
    local scale = math.max(math.abs(q.x),math.abs(q.y),math.abs(q.z),math.abs(q.w))
    if scale == 0 then return end
    local x,y,z,w = q.x/scale,q.y/scale,q.z/scale,q.w/scale
    local length = math.sqrt(x*x+y*y+z*z+w*w)
    return x/length,y/length,z/length,w/length
end

local function nose(q)
    local x,y,z,w = normalize(q)
    if not x then return end
    return 1-2*(y*y+z*z),2*(x*y+w*z),2*(x*z-w*y),x,y,z,w
end

-- World headings match the F6F logs (0 south, +90 west). Bank is measured
-- against world vertical, as in the live autopilot and fitted model.
function attitude.measure(q, omega)
    local fx,fy,fz,x,y,z,w = nose(q)
    if not fx or not vector(omega) then return end
    local horizontal = math.sqrt(fx*fx+fz*fz)
    if horizontal < 0.05 then return end
    local rx,rz = -fz/horizontal,fx/horizontal
    local ux,uy,uz = 2*(x*y-w*z),1-2*(x*x+z*z),2*(y*z+w*x)
    local across = ux*rx+uz*rz
    local yawRate = -omega.y+fy*(omega.x*fx+omega.z*fz)/(horizontal*horizontal)
    local pitchRate = omega.x*rx+omega.z*rz
    local rollRate = omega.x*fx+omega.y*fy+omega.z*fz
    local bankRate = (horizontal*(rollRate+fy*yawRate)+across*uy*fy*pitchRate/horizontal)
        /(across^2+uy^2)
    return {
        heading=deg(math.atan2(-fx,fz)), pitch=deg(math.atan2(fy,horizontal)),
        bank=deg(math.atan2(across,uy)), bankRate=deg(bankRate),
        headingRate=deg(yawRate),pitchRate=deg(pitchRate),rollRate=deg(rollRate),
    }
end

-- The target's projection onto the plane across the nose is expressed in
-- the two axes of a wings-level aircraft at the current heading and pitch.
local function turnProjection(current, heading, pitch, turnSide)
    local delta, elevation = rad(wrap(heading-current.heading)),rad(pitch)
    local h,s = math.cos(rad(current.pitch)),math.sin(rad(current.pitch))
    local forward = math.cos(delta)*math.cos(elevation)
    local vertical = math.sin(elevation)
    local up = h*vertical-s*forward
    local right = math.sin(delta)*math.cos(elevation)
    if turnSide then right = turnSide*math.abs(right) end
    local ahead = h*forward+s*vertical
    local length = math.sqrt(up*up+right*right)
    local angle = deg(math.atan2(length,ahead))
    if length < 1e-6 then
        if ahead >= 0 then return 0,0,0,0,0,0,0 end
        up,right,length = 0,turnSide or 1,1
    end
    -- Convert true rotation about the nose into the bank coordinate used by
    -- measure(). Conversely, recover true roll for the actuator projections.
    local bank = deg(math.atan2(right,h*up))
    local roll = math.atan2(h*math.sin(rad(current.bank)),math.cos(rad(current.bank)))
    local bodyUp = (up*math.cos(roll)+right*math.sin(roll))/length
    local bodyRight = (right*math.cos(roll)-up*math.sin(roll))/length
    return bank,bodyUp,angle*bodyRight,math.sin(roll),angle,up/length,right/length
end

function attitude.new(options)
    options = options or {}
    local projectedTurn = options.projectedTurn
    local rolloutTaper = projectedTurn and options.rolloutTaper
    local maxBank = options.maxBank or 55
    local minPitch,maxPitch = options.minPitch or -25,options.maxPitch or 25
    local headingGain = options.headingGain or (projectedTurn and 2 or 1.1)
    local rolloutLead = options.rolloutLead or (projectedTurn and 0.45 or 0.35)
    local referenceFilter = options.referenceFilter or 0.13
    local referenceRateSmoothing = options.referenceRateSmoothing or 0.13
    local headingAccelLead = options.headingAccelLead or 0.65
    local headingAccelFilter = options.headingAccelFilter or 0.12
    local turnAuthority = options.turnAuthority or (projectedTurn and 30 or 25)
    local pitchGain = options.pitchGain or 2.4
    local pitchIntegral = options.pitchIntegral or 1.4
    local turnPull = options.turnPull or 6
    local rudderSign = options.rudderSign or (projectedTurn and 1 or 0)
    local maxTurnRudder = clamp(options.maxTurnRudder or 0,0,30)
    local maxTurnElevator = clamp(options.maxTurnElevator or 15,0,15)
    local rollDamping = projectedTurn and 0.45 or 0.26
    local previousHeading, previousPitch, turnSide
    local turnAltitude
    local headingRate,pitchRate = 0,0
    local smoothedHeadingRate,smoothedPitchRate,headingLead = 0,0,0
    local headingTrim,pitchTrim = 0,0

    local function unavailable(reason)
        previousHeading,previousPitch,turnSide = nil,nil,nil
        headingRate,pitchRate = 0,0
        smoothedHeadingRate,smoothedPitchRate,headingLead = 0,0,0
        headingTrim,pitchTrim = 0,0
        turnAltitude = nil
        return nil,reason
    end

    local function referenceRate(delta, previous, limit, dt)
        if math.abs(delta) > 4 then return 0 end
        return clamp(previous+dt/(referenceFilter+dt)*(delta/dt-previous),-limit,limit)
    end

    local function step(state, desiredQuaternion, dt, motion)
        if not finite(dt) or dt <= 0 or dt > 0.3 then return unavailable("invalid sample interval") end
        if type(state) ~= "table" or not vector(state.velocity)
            or (state.position ~= nil and not vector(state.position)) then
            return unavailable("invalid aircraft state")
        end
        local current = attitude.measure(state.orientation,state.angularVelocity)
        if not current or not finite(current.headingRate) or not finite(current.pitchRate)
            or not finite(current.bankRate) then return unavailable("invalid aircraft attitude") end
        local fx,fy,fz = nose(desiredQuaternion)
        if not fx then return unavailable("invalid desired quaternion") end
        local horizontal = math.sqrt(fx*fx+fz*fz)
        local heading = horizontal >= 0.05 and deg(math.atan2(-fx,fz)) or previousHeading or current.heading
        local pitch = clamp(deg(math.atan2(fy,horizontal)),minPitch,maxPitch)
        local velocity = state.velocity
        local speed = math.sqrt(velocity.x^2+velocity.z^2)
        if not finite(speed) then return unavailable("invalid aircraft speed") end

        local headingChanged,pitchChanged = false,false
        if previousHeading then
            local headingChange = wrap(heading-previousHeading)
            local pitchChange = pitch-previousPitch
            headingChanged,pitchChanged = math.abs(headingChange) > 4,math.abs(pitchChange) > 4
            if headingChanged then headingTrim = 0 end
            headingRate = referenceRate(headingChange,headingRate,20,dt)
            pitchRate = referenceRate(pitchChange,pitchRate,15,dt)
            local blend = dt/(referenceRateSmoothing+dt)
            smoothedHeadingRate = headingChanged and 0 or smoothedHeadingRate+blend*(headingRate-smoothedHeadingRate)
            smoothedPitchRate = pitchChanged and 0 or smoothedPitchRate+blend*(pitchRate-smoothedPitchRate)
        end
        previousHeading,previousPitch = heading,pitch

        -- Optional derivatives describe the desired nose direction, in degrees/s
        -- and degrees/s². Keep estimating rates in case the caller stops sending them.
        local targetHeadingRate,targetPitchRate = smoothedHeadingRate,smoothedPitchRate
        local newHeadingLead
        if type(motion) == "table" then
            if horizontal >= 0.05 and not headingChanged and finite(motion.headingRate) then
                targetHeadingRate = clamp(motion.headingRate,-20,20)
                if finite(motion.headingAccel) then
                    newHeadingLead = clamp(headingAccelLead*motion.headingAccel,-6,6)
                end
            end
            if not pitchChanged and finite(motion.pitchRate) then
                targetPitchRate = clamp(motion.pitchRate,-15,15)
            end
        end
        headingLead = newHeadingLead and headingLead+dt/(headingAccelFilter+dt)*(newHeadingLead-headingLead) or 0
        if horizontal < 0.05 then targetHeadingRate = 0 end
        if (pitch == minPitch and targetPitchRate < 0) or (pitch == maxPitch and targetPitchRate > 0) then
            targetPitchRate = 0
        end

        local error = wrap(heading-current.heading)
        if math.abs(error) < 165 then turnSide = nil end
        if math.abs(error) >= 175 and not turnSide then
            turnSide = (error == -180 or error > 0) and 1 or -1
        end
        if turnSide then error = turnSide*math.abs(error) end
        local turnScale = turnAuthority/math.max(0.5,speed/40)
        local bankLimit = maxBank*clamp((speed-15)/10,0,1)
        local availableRate = turnScale*math.sin(rad(bankLimit))
        local demand = targetHeadingRate+headingGain*error+headingTrim+headingLead
        -- Learn steady heading bias after rollout, when trim cannot prolong the turn.
        if math.abs(error) < 2 and math.abs(current.headingRate-targetHeadingRate) < 0.5
            and math.abs(current.bank) < 5 and math.abs(demand) < availableRate then
            headingTrim = clamp(headingTrim+0.28*error*dt,-5,5)
        end
        -- Anticipate the heading accumulated while the present bank rolls out.
        local headingAdvance = rolloutLead*(current.headingRate-targetHeadingRate)
        if rolloutTaper then
            -- Approximate the bank contribution during a damped rollout.
            local bankAngle = rad(current.bank)
            local frequency = 4.5
            local bankYaw = turnScale*math.sin(bankAngle)
            local rollTravel = turnScale*rad(clamp(current.bankRate,-90,90))/frequency^2
            local correction = (2/frequency-rolloutLead)*bankYaw+math.cos(bankAngle)*rollTravel
            headingAdvance = headingAdvance+smoothstep(5,45,math.abs(current.bank))*clamp(correction,-8,8)
        end
        local predictedError = error-headingAdvance
        local desiredRate = targetHeadingRate+headingGain*predictedError+headingTrim+headingLead
        local bank = deg(math.asin(clamp(desiredRate,-availableRate,availableRate)/turnScale))
        local turnBlend,pullBlend,rudder = 0,0,0
        if projectedTurn then
            local captureBankLimit = math.min(bankLimit,55)
            bank = clamp(deg(desiredRate/turnScale),-captureBankLimit,captureBankLimit)
            local direction = error < 0 and -1 or 1
            local remaining = math.min(math.abs(error),direction*predictedError)
            turnBlend = smoothstep(8,24,remaining)*smoothstep(15,25,speed)
            local projectedBank,alignment,sideError,rollSin,noseError,noseUp,noseRight =
                turnProjection(current,heading,pitch,turnSide)
            projectedBank = clamp(projectedBank,-bankLimit,bankLimit)
            bank = bank+turnBlend*(projectedBank-bank)
            pullBlend = turnBlend*smoothstep(0.65,0.95,alignment)
            if rolloutTaper then
                local noseRate = math.cos(rad(current.pitch))*(current.headingRate-targetHeadingRate)*noseRight
                    +(current.pitchRate-targetPitchRate)*noseUp
                pullBlend = pullBlend*smoothstep(8,24,noseError-0.7*math.max(0,noseRate))
            end

            local position = state.position
            local altitudeWeight = 1-smoothstep(1,4,math.abs(pitch))
            local holdTurnAltitude = position and altitudeWeight > 0 and turnBlend > 0
            turnAltitude = holdTurnAltitude and (turnAltitude or position.y) or nil
            if maxTurnRudder > 0 and speed >= 15 then
                local smallLimit = math.min(maxTurnRudder,5)
                local smallRudder = clamp(0.8*predictedError,-smallLimit,smallLimit)
                local largeRudder = 0.8*sideError
                if turnAltitude then
                    -- Body-right tips downward as right bank increases.
                    -- Opposite rudder then contributes to nose-up motion.
                    local altitudeCorrection = 0.35*(turnAltitude-position.y)-0.8*velocity.y
                    largeRudder = largeRudder-altitudeWeight*rollSin
                        *clamp(altitudeCorrection,-maxTurnRudder,maxTurnRudder)
                end
                largeRudder = clamp(largeRudder,-maxTurnRudder,maxTurnRudder)
                rudder = rudderSign*(smallRudder+turnBlend*(largeRudder-smallRudder))*smoothstep(15,25,speed)
            end
        end
        local authority = clamp(40/math.max(20,speed),0.55,1.5)
        local bankError = wrap(bank-current.bank)
        -- Soften roll-rate feedback and aileron output near the commanded bank.
        local aileronLimit, damping = 15, rollDamping
        if rolloutTaper then
            local largeCorrection = smoothstep(8,25,math.abs(bankError))
            aileronLimit = 5+10*largeCorrection
            damping = 0.18+(rollDamping-0.18)*largeCorrection
        end
        local rollOut = authority*(1.15*bankError-damping*current.bankRate)
        local pull = turnPull*(1-math.cos(rad(current.bank)))
        local pitchError = pitch-current.pitch
        local pitchOut = authority*(pitchGain*pitchError+0.38*(targetPitchRate-current.pitchRate)+pull)+pitchTrim
        pitchOut = pitchOut+pullBlend*(maxTurnElevator-pitchOut)
        if math.abs(pitchOut) < 15 or pitchOut*pitchError < 0 then
            pitchTrim = clamp(pitchTrim+(1-pullBlend)*pitchIntegral*pitchError*dt,-13,13)
        end
        if not projectedTurn and speed >= 20 then
            local slip = wrap(deg(math.atan2(-velocity.x,velocity.z))-current.heading)
            rudder = rudderSign*(slip > 0 and clamp((slip-2)*0.5,0,5) or clamp((slip+2)*0.5,-5,0))
        end
        return {
            aileron=math.floor(clamp(rollOut,-aileronLimit,aileronLimit)+0.5),
            elevator=math.floor(clamp(pitchOut,-15,15)+0.5),
            rudder=rudder,
        }, {heading=heading,pitch=pitch,bank=bank,turnBlend=turnBlend,pullBlend=pullBlend}
    end

    return {step=step}
end

attitude.step = attitude.new().step
return attitude
