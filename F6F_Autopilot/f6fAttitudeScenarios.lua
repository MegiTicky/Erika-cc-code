local scenarios = {}
local ids = {"level","left","right","wrap","reversal","pitch-up","pitch-down","moving","mid-turn"}

function scenarios.multiply(a,b)
    return {
        x=a.w*b.x+a.x*b.w+a.y*b.z-a.z*b.y,
        y=a.w*b.y-a.x*b.z+a.y*b.w+a.z*b.x,
        z=a.w*b.z+a.x*b.y-a.y*b.x+a.z*b.w,
        w=a.w*b.w-a.x*b.x-a.y*b.y-a.z*b.z,
    }
end

function scenarios.angularVelocity(before,after,seconds)
    local delta = scenarios.multiply(after,{x=-before.x,y=-before.y,z=-before.z,w=before.w})
    local sine = math.sqrt(delta.x^2+delta.y^2+delta.z^2)
    if sine < 1e-12 then return {x=0,y=0,z=0} end
    local scale = 2*math.atan2(sine,math.abs(delta.w))/(seconds*sine)
    if delta.w < 0 then scale = -scale end
    return {x=delta.x*scale,y=delta.y*scale,z=delta.z*scale}
end

function scenarios.orientation(heading,pitch,bank)
    local h,p = math.rad(-90-heading)/2,math.rad(pitch)/2
    -- Convert the bank measured against world vertical into rotation about +X.
    local measured = math.rad(bank)
    local b = math.atan2(math.sin(measured)*math.cos(2*p),math.cos(measured))/2
    return scenarios.multiply(scenarios.multiply({x=0,y=math.sin(h),z=0,w=math.cos(h)},
        {x=0,y=0,z=math.sin(p),w=math.cos(p)}),{x=math.sin(b),y=0,z=0,w=math.cos(b)})
end

local function fixed(name,speed,initial,heading,pitch,seconds)
    return {name=name,speed=speed,heading=initial,seconds=seconds,fixed=true,
        target=function() return heading,pitch end}
end

local function scenarioSets(low,middle,high)
    return {
        fixed("Training left",low,40,-15,3,16),
        fixed("Training right",middle,10,95,0,20),
        fixed("Training pitch",high,35,35,-10,10),
        {name="Training sweep",speed=middle,heading=0,seconds=20,
            target=function(t) return 20*math.sin(t/4),6*math.sin(t/3) end},
    },{
        fixed("Level hold",middle,23,23,0,12),
        fixed("Left 65°",low,15,-50,0,20),
        fixed("Right 95°",high,-40,55,0,22),
        fixed("Wrap +179° to −166°",middle,179,-166,0,16),
        fixed("Reversal 180°",middle,-40,140,0,30),
        fixed("Pitch up",low,0,0,10,12),
        fixed("Pitch down",high,0,0,-12,12),
        {name="Moving heading and pitch",speed=middle,heading=-10,seconds=24,
            target=function(t) return -10+30*math.sin(t/5),8*math.sin(t/3.5) end},
        {name="Change mid-turn",speed=middle,heading=0,seconds=24,
            target=function(t) if t < 3 then return 85,4 end; return -45,-4 end},
    }
end

function scenarios.sets(low,middle,high)
    local training, comparison = scenarioSets(low or 37.9,middle or 40.1,high or 58.3)
    for i,scenario in ipairs(comparison) do
        scenario.id = ids[i]
    end
    return training, comparison
end

return scenarios
