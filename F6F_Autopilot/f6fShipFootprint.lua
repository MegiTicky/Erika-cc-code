-- Deck rectangle geometry for JPCreate2.5 Some Peripherals radar contacts.
local footprint = {}
local secondsPerTick = 0.05
local edgeEpsilon = 1e-7

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local function vector(value)
    return type(value) == "table" and finite(value.x) and finite(value.y) and finite(value.z)
end

function footprint.validateProfile(profile)
    if type(profile) ~= "table" or not finite(profile.minX) or not finite(profile.maxX)
        or not finite(profile.minZ) or not finite(profile.maxZ) or not finite(profile.deckY) then
        return false,"deck profile requires finite minX, maxX, minZ, maxZ, and deckY"
    end
    if profile.minX >= profile.maxX or profile.minZ >= profile.maxZ then
        return false,"deck profile requires increasing X and Z bounds"
    end
    return true
end

-- The first descending crossing returns world coordinates, fractional game ticks, and deck membership.
-- The caller supplies consecutive simulated projectile positions and checks radar freshness.
function footprint.newCrossing(profile,radar,now,motion)
    local valid,reason = footprint.validateProfile(profile)
    if not valid then return nil,reason end
    if type(radar) ~= "table" or radar.available ~= true or not vector(radar.position)
        or not finite(now) or not finite(radar.sampledAt) or radar.sampledAt > now then
        return nil,"deck radar fix unavailable"
    end
    local scale, rotation, size = radar.scale,radar.rotation,radar.size
    if not vector(scale) or math.min(scale.x,scale.y,scale.z) <= 0 or not vector(rotation)
        or not finite(rotation.w) then
        return nil,"deck radar rotation or scale unavailable"
    end
    if size ~= nil and (not vector(size) or size.x <= 0 or size.z <= 0
        or profile.maxX-profile.minX > size.x+1 or profile.maxZ-profile.minZ > size.z+1) then
        return nil,"deck profile exceeds radar ship size"
    end
    if motion ~= nil and (type(motion) ~= "table" or not finite(motion.vx) or not finite(motion.vz)) then
        return nil,"deck radar motion invalid"
    end

    local x,y,z,w = rotation.x,rotation.y,rotation.z,rotation.w
    local norm = math.sqrt(x*x+y*y+z*z+w*w)
    if not finite(norm) or norm < edgeEpsilon then return nil,"deck radar rotation invalid" end
    x,y,z,w = x/norm,y/norm,z/norm,w/norm
    -- Columns of the ship-to-world rotation map world offsets back into the shipyard.
    local xx,xy,xz = 1-2*(y*y+z*z),2*(x*y+w*z),2*(x*z-w*y)
    local yx,yy,yz = 2*(x*y-w*z),1-2*(x*x+z*z),2*(y*z+w*x)
    local zx,zy,zz = 2*(x*z+w*y),2*(y*z-w*x),1-2*(x*x+y*y)
    local age = (now-radar.sampledAt)/1000
    local vx,vz = 0,0
    if motion then vx,vz = motion.vx,motion.vz end
    local origin = radar.position
    local prevTick,prevX,prevY,prevZ,prevLocalX,prevLocalZ,prevHeight

    return function(tick,worldX,worldY,worldZ)
        local elapsed = age+tick*secondsPerTick
        local dx,dy,dz = worldX-origin.x-vx*elapsed,worldY-origin.y,worldZ-origin.z-vz*elapsed
        local localX = (xx*dx+xy*dy+xz*dz)/scale.x
        local localZ = (zx*dx+zy*dy+zz*dz)/scale.z
        local height = (yx*dx+yy*dy+yz*dz)/scale.y-profile.deckY

        if prevHeight and prevHeight >= 0 and height <= 0 and height < prevHeight then
            local fraction = prevHeight/(prevHeight-height)
            local hitX,hitZ = prevLocalX+(localX-prevLocalX)*fraction,prevLocalZ+(localZ-prevLocalZ)*fraction
            local inside = hitX >= profile.minX-edgeEpsilon and hitX <= profile.maxX+edgeEpsilon
                and hitZ >= profile.minZ-edgeEpsilon and hitZ <= profile.maxZ+edgeEpsilon
            return {x=prevX+(worldX-prevX)*fraction,y=prevY+(worldY-prevY)*fraction,z=prevZ+(worldZ-prevZ)*fraction},
                prevTick+(tick-prevTick)*fraction,inside
        end
        prevTick,prevX,prevY,prevZ = tick,worldX,worldY,worldZ
        prevLocalX,prevLocalZ,prevHeight = localX,localZ,height
    end
end

return footprint
