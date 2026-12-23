-- Exercise the production mission control block with the bundled controller.
local function read(path)
    local file = assert(io.open(path,"r"))
    local text = file:read("*a")
    file:close()
    return text
end
local mission = read("autoPilotF6F.lua")
local start = assert(mission:find("            local surfaces\n",1,true))
local finish = assert(mission:find("            local left, right, up, down = setControls",start,true))
local controlBlock = mission:sub(start,finish-1)
local controller = dofile("f6fAttitude.lua")
local function clamp(n,low,high) return math.max(low,math.min(high,n)) end
local function wrap(n) return (n+180)%360-180 end
local function orientation(heading,pitch)
    local h,p = math.rad(-90-heading)/2,math.rad(pitch)/2
    return {x=math.sin(h)*math.sin(p),y=math.sin(h)*math.cos(p),
        z=math.cos(h)*math.sin(p),w=math.cos(h)*math.cos(p)}
end
local sent
local env = setmetatable({
    c={attitude=controller,maxBank=85,maxDiveSpeed=81,minTurnSpeed=35,controlDelay=0.3,
        diveEntryDistance=190,clearanceMargin=5,turnFloorMargin=20},
    s={speed=40,yaw=-90,track=-90,omega={x=0,y=0,z=0},
        vel={x=40,y=0,z=0},pos={x=0,y=150,z=0}},
    targetAvailable=true,approachSteering=false,phase="TURN",targetDistance=800,
    clearance=100,desiredPitch=24,desiredTrack=30,gap=0.05,
    attitudeSpeedTrim=0,throttle=0,bank=0,now=100,
    clamp=clamp,signedAngle=wrap,approachOrientation=orientation,
    ship={getQuaternion=function() return {x=0,y=0,z=0,w=1} end},
    link={update=function(now,throttle,slip,rudder)
        sent={throttle=throttle,rudder=rudder}
        return rudder,throttle,now
    end},
}, {__index=_G})
local step = assert(loadstring(controlBlock.."\nreturn surfaces"))
setfenv(step,env)
local result = assert(step())
assert(env.desiredPitch == 0,"TURN must keep the tested level-pitch reference")
assert(math.abs(env.bank) <= 70,"TURN must use the tested bank limit")
assert(sent.throttle == 15 and sent.rudder == 0,"Send tested speed hold and neutral rudder")
assert(env.attitudeStep,"Controller must remain active")
env.s.speed,env.s.vel.x = 32,32
env.desiredPitch = 24
assert(step(),"A speed dip below 35 must preserve the controller")
assert(env.desiredPitch == 0)
env.phase = "DIVE"
assert(step() == nil and env.attitudeStep == nil,"DIVE must use mission guidance")
local boot = read("f6fBoot.lua")
assert(boot:find('files[#files+1] = "f6fAttitude.lua"',1,true),"Main ROM bundle requires controller")
assert(boot:find('version = version or "f6f-v0.1.8"',1,true))
print("F6F production rollout pitch, speed, bank, handoff and ROM bundle checks passed")
