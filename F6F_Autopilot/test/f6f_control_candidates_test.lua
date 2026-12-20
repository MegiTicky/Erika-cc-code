-- Run from F6F_Autopilot with desktop Lua 5.1.
local candidates = dofile("f6fControlCandidates.lua")
local file = assert(io.open("autoPilotF6F.lua","rb"))
local source = file:read("*a")
file:close()
local config = dofile("autoPilotF6F.config.lua")
assert(candidates.build(source,"baseline") == source)
assert(not pcall(candidates.build,source,"unknown"))
assert(not pcall(candidates.build,"unexpected controller","speed_pd"))
for _,value in ipairs({-1,math.huge,0/0,"1"}) do
    assert(not pcall(candidates.build,source,"speed_pd",value))
end

local function controller(name,strength,forecast)
    local variant = candidates.build(source,name,strength)
    local chunk, changed = variant:gsub("main%(%.%.%.%)%s*$","return setControls")
    assert(changed == 1)
    local outputs = {}
    local env = setmetatable({f6fForecastControls=forecast,redstone={setAnalogOutput=function(side,value)
        assert(value >= 0 and value <= 15 and value%1 == 0)
        outputs[side] = value
    end}},{__index=_G})
    return setfenv(assert(loadstring(chunk,name)),env)(),outputs
end

local count = 0
for _,name in ipairs(candidates.names) do
    assert(candidates.build(source,name) == candidates.build(source,name,1))
    for _,strength in ipairs({0,0.25,0.5,1,2}) do
        local controls,outputs = controller(name,strength)
        for _,speed in ipairs({0,20,40,80,160}) do
            for _,error in ipairs({-80,-5,0,5,80}) do
                local state = {speed=speed,roll=error,pitch=error,pitchRate=4,rollRate=-3}
                controls(config,state,0,0,15,0,false)
                assert(outputs[config.outputs.rollLeft]*outputs[config.outputs.rollRight] == 0)
                assert(outputs[config.outputs.pitchUp]*outputs[config.outputs.pitchDown] == 0)
                assert(outputs[config.outputs.release] == nil)
                controls(config,state,0,0,15,0,true)
                assert(outputs[config.outputs.rollLeft] == 0 and outputs[config.outputs.rollRight] == 0)
                count = count+1
            end
        end
    end
end

local baseline,baselineOutputs = controller("baseline")
local zero,zeroOutputs = controller("speed_pd",0)
local fallback,fallbackOutputs = controller("model_predictive")
local state = {speed=80,roll=-4,pitch=3,pitchRate=2,rollRate=-3}
baseline(config,state,3,-2,15,1,false)
zero(config,state,3,-2,15,1,false)
fallback(config,state,3,-2,15,1,false)
for side,value in pairs(baselineOutputs) do
    assert(zeroOutputs[side] == value)
    assert(fallbackOutputs[side] == value)
end

local calls = 0
local predictive,outputs = controller("model_predictive",1,function(aileron,elevator,seconds)
    assert(aileron >= -15 and aileron <= 15 and elevator >= -15 and elevator <= 15)
    assert(seconds == 0.3)
    calls = calls+1
    return aileron,elevator,0,0
end)
state = {speed=40,roll=0,pitch=0,pitchRate=0,rollRate=0}
predictive(config,state,6,-9,15,0,false)
assert(calls == 22)
assert(outputs[config.outputs.rollRight] == 6 and outputs[config.outputs.rollLeft] == 0)
assert(outputs[config.outputs.pitchDown] == 9 and outputs[config.outputs.pitchUp] == 0)
calls = 0
predictive(config,state,6,-9,15,0,true)
assert(calls == 11)
assert(outputs[config.outputs.rollRight] == 0 and outputs[config.outputs.rollLeft] == 0)
print("Control candidate regression passed: "..count.." states, strength, fallback and predictive minimization")
