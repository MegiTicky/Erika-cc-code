local footprint = dofile("f6fShipFootprint.lua")

local function close(actual,expected)
    assert(math.abs(actual-expected) < 1e-8,("Expected %.8f, got %.8f"):format(expected,actual))
end

local function verifyCrossing(crossing,x,y,z,inside,tick)
    assert(crossing(tick-1,x,y+2,z) == nil,"Trajectory starts above the deck")
    local hit,hitTick,onDeck = crossing(tick+1,x,y-2,z)
    assert(hit and onDeck == inside,"Unexpected deck membership")
    close(hit.x,x)
    close(hit.y,y)
    close(hit.z,z)
    close(hitTick,tick)
end

-- A yawed, non-uniformly scaled deck is offset to one side of the radar pivot.
-- The accepted crossing is over 20 blocks from the pivot in X/Z.
local deck = {minX=12,maxX=28,minZ=-7,maxZ=-2,deckY=2}
local radar = {
    available=true,sampledAt=1000,position={x=100,y=30,z=200},
    rotation={x=0,y=math.sqrt(0.5),z=0,w=math.sqrt(0.5)},scale={x=2,y=0.5,z=3},
    size={x=30,y=9,z=12},
}
verifyCrossing(assert(footprint.newCrossing(deck,radar,1000)),88,31,160,true,8)
verifyCrossing(assert(footprint.newCrossing(deck,radar,1000)),100,31,200,false,8)
verifyCrossing(assert(footprint.newCrossing(deck,radar,1000)),94,31,176,true,8)
local interpolate = assert(footprint.newCrossing(deck,radar,1000))
assert(not interpolate(3,88,32,160))
local fractionalHit,fractionalTick,fractionalInside = interpolate(4,88,28,160)
assert(fractionalInside)
close(fractionalHit.y,31)
close(fractionalTick,3.25)

-- Reject a point inside the enclosing world-axis box but outside the actual rotated rectangle.
radar.position = {x=0,y=0,z=0}
radar.rotation = {x=0,y=math.sin(math.pi/8),z=0,w=math.cos(math.pi/8)}
radar.scale = {x=1,y=1,z=1}
radar.size = nil
deck = {minX=-20,maxX=20,minZ=-2,maxZ=2,deckY=0}
verifyCrossing(assert(footprint.newCrossing(deck,radar,1000)),10,0,10,false,10)

-- Advance only translation from the fix time. A tilted deck crosses at the local surface,
-- with the live ship offset accounting for both the fix age and fractional game ticks.
radar.position = {x=20,y=100,z=40}
radar.rotation = {x=math.sin(math.pi/12),y=0,z=0,w=math.cos(math.pi/12)}
deck = {minX=6,maxX=8,minZ=2,maxZ=4,deckY=5}
local deckWorldY = 100+5*math.cos(math.pi/6)-3*math.sin(math.pi/6)
local deckWorldZ = 40+5*math.sin(math.pi/6)+3*math.cos(math.pi/6)
verifyCrossing(assert(footprint.newCrossing(deck,radar,1200,{vx=4,vz=-6})),
    27+4*0.8,deckWorldY,deckWorldZ-6*0.8,true,12)

local crossing = assert(footprint.newCrossing(deck,radar,1000))
assert(not crossing(0,27,deckWorldY-2,deckWorldZ))
assert(not crossing(1,27,deckWorldY+2,deckWorldZ),"Ascending crossing must not count")
assert(not footprint.newCrossing(deck,radar,999),"Future radar fix must not count")
assert(not footprint.newCrossing(deck,radar,1000,{vx=math.huge,vz=0}))
assert(not footprint.validateProfile({minX=8,maxX=6,minZ=2,maxZ=4,deckY=5}))
assert(not footprint.validateProfile({minX=6,maxX=8,minZ=2,maxZ=4,deckY=0/0}))

radar.size = {x=0,y=9,z=9}
assert(not footprint.newCrossing(deck,radar,1000),"Zero radar size must not count")
radar.size = nil
radar.rotation = nil
assert(not footprint.newCrossing(deck,radar,1000),"A missing rotation must not count")
radar.rotation = {x=0,y=0,z=0,w=0}
assert(not footprint.newCrossing(deck,radar,1000),"A zero quaternion must not count")
radar.rotation.w = 1
radar.scale.z = 0
assert(not footprint.newCrossing(deck,radar,1000),"A nonpositive scale must not count")
radar.scale.z = 1
radar.available = false
assert(not footprint.newCrossing(deck,radar,1000),"An unavailable fix must not count")

print("F6F Minecraft ship deck footprint tests passed")
