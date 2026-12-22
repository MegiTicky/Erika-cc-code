-- Run from F6F_Autopilot with desktop Lua 5.1.
local attitude = require("f6fAttitude")
local trials = require("f6fAttitudeScenarios")
local pose = trials.orientation
local zero = {x=0,y=0,z=0}

local function close(actual,expected,tolerance)
    assert(math.abs(actual-expected) < (tolerance or 1e-8),("%g differs from %g"):format(actual,expected))
end

local function scale(q,k)
    return {x=k*q.x,y=k*q.y,z=k*q.z,w=k*q.w}
end

local identity = assert(attitude.measure({x=0,y=0,z=0,w=1},zero))
close(identity.heading,-90)
close(identity.pitch,0)
close(identity.bank,0)
for _,heading in ipairs({-179,-90,0,90,179}) do
    for _,pitch in ipairs({-50,0,50}) do
        local a = assert(attitude.measure(pose(heading,pitch,31),zero))
        close(a.heading,heading)
        close(a.pitch,pitch)
        close(a.bank,31)
    end
end

local start,finish = pose(179,12,15),pose(-179,12,15)
local omega = trials.angularVelocity(start,scale(finish,-1),0.05)
local a = assert(attitude.measure(finish,omega))
close(a.headingRate,40)
close(a.pitchRate,0)
close(a.bankRate,0,0.2)
local banked = pose(25,25,55)
local turn = trials.angularVelocity(banked,pose(25.02,25,55),0.001)
local measured = attitude.measure(banked,turn)
close(measured.bankRate,0,0.01)
assert(measured.rollRate < -8)
local level = pose(0,0,0)
local noseUp = trials.angularVelocity(level,pose(0,1,0),0.05)
close(attitude.measure(level,noseUp).pitchRate,20)
for _,pitch in ipairs({-45,0,4,25,45,60}) do
    local dt = 1e-4
    local reference = pose(25,pitch,50)
    local beforeBank = pose(25,pitch,50-10*dt)
    local afterBank = pose(25,pitch,50+10*dt)
    local bankMotion = trials.angularVelocity(beforeBank,afterBank,2*dt)
    close(attitude.measure(reference,bankMotion).bankRate,10,1e-5)

    local beforeCombined = pose(25-20*dt,pitch+8*dt,50-10*dt)
    local afterCombined = pose(25+20*dt,pitch-8*dt,50+10*dt)
    local combinedMotion = trials.angularVelocity(beforeCombined,afterCombined,2*dt)
    local combinedRate = attitude.measure(reference,combinedMotion)
    close(combinedRate.headingRate,20,1e-5)
    close(combinedRate.pitchRate,-8,1e-5)
    close(combinedRate.bankRate,10,1e-5)
end

local step = attitude.new().step
local state = {orientation=pose(0,0,0),velocity={x=0,y=0,z=40},angularVelocity=zero}
local motionStep = attitude.new({headingAccelFilter=0}).step
local withoutMotion,noMotion = attitude.new().step(state,level,0.05)
local withMotion,knownMotion = motionStep(state,level,0.05,{headingRate=4,pitchRate=5})
assert(knownMotion.bank > noMotion.bank and withMotion.elevator > withoutMotion.elevator)
local _,accelerating = motionStep(state,level,0.05,{headingRate=4,headingAccel=4})
assert(accelerating.bank > knownMotion.bank)
local _,bounded = motionStep(state,level,0.05,{headingRate=4,headingAccel=1e20})
local _,boundedReference = motionStep(state,level,0.05,{headingRate=4,headingAccel=6/0.65})
close(bounded.bank,boundedReference.bank,0.01)
local _,fallback = motionStep(state,level,0.05,{headingRate=0/0,pitchRate=math.huge})
close(fallback.bank,noMotion.bank)
local stepTarget = pose(15,8,0)
local jumpOutput,jumpState = motionStep(state,stepTarget,0.05,{headingRate=-20,pitchRate=-15,headingAccel=-50})
local expectedOutput,expectedJump = attitude.new().step(state,stepTarget,0.05)
close(jumpState.bank,expectedJump.bank)
assert(jumpOutput.elevator == expectedOutput.elevator)
local estimated = attitude.new().step
local mixed = attitude.new().step
for i=0,4 do
    local target = pose(3+0.25*i,0,0)
    local _,inferred = estimated(state,target,0.05)
    local _,sample = mixed(state,target,0.05,i < 4 and {headingRate=5} or nil)
    if i == 4 then close(sample.bank,inferred.bank) end
end
local capture = attitude.new().step
local nearTarget = pose(1,0,0)
state.angularVelocity = {x=0,y=-math.rad(2),z=0}
local _,initialCapture = capture(state,nearTarget,0.05)
for i=1,40 do
    local _,turning = capture(state,nearTarget,0.05)
    close(turning.bank,initialCapture.bank)
end
state.angularVelocity = zero
local _,settled = capture(state,nearTarget,0.05)
local _,trimmed = capture(state,nearTarget,0.05)
assert(trimmed.bank > settled.bank)
state.orientation = pose(7,0,0)
local newTarget = pose(8,0,0)
local _,resetTrim = capture(state,newTarget,0.05)
local _,freshTrim = attitude.new().step(state,newTarget,0.05)
close(resetTrim.bank,freshTrim.bank)
state.orientation = pose(0,0,0)
local output = assert(step(state,pose(35,10,0),0.05))
assert(output.aileron > 0 and output.elevator > 0 and output.rudder == 0)
output = assert(step(state,pose(-35,-10,0),0.05))
assert(output.aileron < 0 and output.elevator < 0)

local other = attitude.new().step
local first,desired = step(state,pose(60,0,30),0.05)
local second,opposite = other(state,scale(pose(60,0,-40),-1e200),0.05)
assert(first.aileron == second.aileron and first.elevator == second.elevator)
close(desired.heading,opposite.heading)
close(desired.pitch,opposite.pitch)
local _,vertical = step(state,pose(-120,90,0),0.05)
close(vertical.heading,60)
assert(vertical.pitch > 0 and vertical.pitch < 90)
assert(not step(state,pose(0,0,0),0.3001))
local _,reset = step(state,pose(-120,90,0),0.05)
close(reset.heading,0)
assert(not step(state,{x=0,y=0,z=0,w=0},0.05))
assert(not step(state,{x=0,y=0,z=0,w=0/0},0.05))
state.position = {x=math.huge,y=0,z=0}
assert(not step(state,pose(0,0,0),0.05))
state.position = nil
state.velocity = {x=-20,y=0,z=40}
assert(step(state,pose(0,0,0),0.05).rudder == 0)
local rudderStep = attitude.new({rudderSign=1}).step
assert(rudderStep(state,pose(0,0,0),0.05).rudder > 0)
state.velocity = {x=20,y=0,z=40}
assert(rudderStep(state,pose(0,0,0),0.05).rudder < 0)

state.orientation = pose(179,0,0)
local _,wrapped = attitude.new().step(state,pose(-170,0,0),0.05)
assert(wrapped.bank > 0)
local _,limited = attitude.new({maxBank=5}).step(state,pose(-170,0,0),0.05)
assert(limited.bank == 5)
local reversal = attitude.new().step
local _,away = reversal(state,pose(-1,40,0),0.05)
local _,dither = reversal(state,pose(-1.1,40,0),0.05)
assert(away.bank*dither.bank > 0)
for _,heading in ipairs({-179,-90,0,90,179}) do
    local demand = assert(step(state,pose(heading,-70,0),0.05))
    assert(math.abs(demand.aileron) <= 15 and demand.aileron%1 == 0)
    assert(math.abs(demand.elevator) <= 15 and demand.elevator%1 == 0)
    assert(math.abs(demand.rudder) <= 5 and demand.throttle == nil)
end
print("F6F attitude conventions, angular rates, command signs, limits and reset passed.")
