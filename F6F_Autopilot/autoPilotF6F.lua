-- JPCreate2.5 F6F autopilot. See autoPilotF6F.config.lua.
local programUpdate = "F6F program updated 2026-12-24 05:53:45 UTC"
local CELL = 8
local TICK = 0.05
local RADAR_SCAN_INTERVAL = 0.2
local RADAR_FIX_MAX_AGE_MS = 600
local RADAR_APPROACH_LOSS_MS = 1200
local RADAR_MAX_CLIMB_PITCH = 45
local RADAR_DIVE_OFFSET = 8
local RADAR_MIN_ENTRY_RANGE = 160
local RADAR_RETRY_RANGE = 355
local RADAR_MAX_ATTEMPTS = 3
local COURSE_REACQUIRE_ERROR = 20
local TURN_REACQUIRE_ERROR = 6
local RECOVERY_STOPPED_MS = 1000
local AIR = { ["minecraft:air"] = true, ["minecraft:cave_air"] = true, ["minecraft:void_air"] = true }
local AXES = { ["+x"] = {x=1,y=0,z=0}, ["-x"] = {x=-1,y=0,z=0},
    ["+z"] = {x=0,y=0,z=1}, ["-z"] = {x=0,y=0,z=-1} }
local FACING = {east=AXES["+x"], west=AXES["-x"], south=AXES["+z"], north=AXES["-z"],
    up={x=0,y=1,z=0}, down={x=0,y=-1,z=0}}
local POSITIVE_FACING = {x="east",y="up",z="south"}

local function clamp(n, low, high) return math.max(low, math.min(high, n)) end
local function signedAngle(n) return (n + 180) % 360 - 180 end
local function heading(x, z) return math.deg(math.atan2(-x, z)) end
local function length(x, z) return math.sqrt(x*x + z*z) end
local function direction(yaw) return {x=-math.sin(math.rad(yaw)), z=math.cos(math.rad(yaw))} end
local function advance(pos, dir, distance) return {x=pos.x+dir.x*distance, z=pos.z+dir.z*distance} end
local function key(x, z) return x .. ":" .. z end
local function finite(n) return type(n) == "number" and n > -math.huge and n < math.huge end

local function validate(c, surveying)
    local function number(name, minimum, maximum, integer)
        local n = c[name]
        assert(finite(n) and n >= minimum and n <= maximum and (not integer or n % 1 == 0),
            "Set " .. name .. " in autoPilotF6F.config.lua (" .. minimum .. " to " .. maximum .. ")")
    end
    for _, name in ipairs({"targetX", "targetZ"}) do number(name, -29999000, 29999000, true) end
    for _, name in ipairs({"runwayHeading", "approachHeading"}) do number(name, -360, 360) end
    for _, name in ipairs({"climbDistance", "diveEntryDistance", "alignmentDistance", "turnRadius",
        "recoveryDistance", "approachWidth", "waypointRadius"}) do number(name, 1, 2000) end
    for _, name in ipairs({"rotationSpeed", "cruiseSpeed", "minTurnSpeed", "minDiveSpeed", "maxDiveSpeed"}) do
        number(name, 1, 250)
    end
    for _, name in ipairs({"approachHeight", "recoveryLoss", "aircraftRadius", "aircraftDepth",
        "clearanceMargin", "turnFloorMargin", "altitudeTolerance"}) do number(name, 1, 384) end
    number("maxBank", 11, 85)
    for _, name in ipairs({"rotationPitch", "climbPitch", "divePitch", "recoveryPitch",
        "turnPull", "trackTolerance", "bankTolerance"}) do number(name, 1, 60) end
    for _, name in ipairs({"rollGain", "rollDamping", "pitchGain", "pitchDamping", "throttleGain"}) do
        number(name, 0, 20)
    end
    for _, name in ipairs({"takeoffTimeout", "flightTimeout", "recoveryTimeout"}) do number(name, 1, 600) end
    for _, name in ipairs({"cruiseThrottle", "diveThrottle"}) do number(name, 0, 15, true) end
    number("controlDelay", TICK, 5)
    number("stableTicks", 1, 100, true)
    number("releaseTolerance", 1, 64)
    number("fineRadius", 1, 64, true)
    number("pulseTicks", 1, 20, true)
    number("maxSurveyCells", 1, 8000, true)
    number("surveySampleSpacing", 32, 2000)
    number("surveyEstimateMargin", 1, 384)
    number("surveyLookaheadSeconds", 1, 20)
    number("minY", -2048, 2046, true)
    number("maxY", c.minY + 1, 2047, true)
    assert(c.fineRadius >= math.ceil(c.releaseTolerance) + 1, "Fine survey must cover the release tolerance")
    assert(c.minDiveSpeed < c.maxDiveSpeed and c.cruiseSpeed >= c.minTurnSpeed,
        "Check the calibrated speed limits")
    assert(c.approachHeight > c.recoveryLoss + c.aircraftDepth + c.clearanceMargin,
        "Approach height must exceed the pullout allowance")
    assert(type(c.dimension) == "string" and c.dimension:match("^[%w_.-]+:[%w_./-]+$"), "Invalid dimension")
    assert(AXES[c.forward], "Invalid aircraft forward axis")
    if surveying then return end
    assert(type(c.releaseEnabled) == "boolean", "Set releaseEnabled to true or false")
    if c.flatTerrainMode then
        assert(c.flightOnly and (not c.releaseEnabled or c.coordinate),
            "Flat terrain release requires a coordinate mission")
        assert(finite(c.targetY), "Flat terrain mode requires targetY")
        number("flatMinimumAboveTarget", 1, 384)
    end
    assert(not c.flightOnly or not c.releaseEnabled or c.coordinate,
        "Flight-only release requires a coordinate mission")
    assert(type(c.rack) == "table" and FACING[c.rack.facing], "Invalid Warium rack facing")
    for _, axis in ipairs({"x", "y", "z"}) do
        local n = c.rack[axis]
        assert(c.flightOnly or (finite(n) and n % 1 == 0 and math.abs(n) <= 128), "Set rack." .. axis .. " to a block offset")
    end
    local seen = {}
    for _, name in ipairs({"rollLeft", "rollRight", "pitchUp", "pitchDown", "release", "throttle", "secondRelease"}) do
        local side = c.outputs[name]
        if side ~= nil or (name ~= "throttle" and name ~= "secondRelease") then
            assert(({left=true,right=true,top=true,bottom=true,front=true,back=true})[side] and not seen[side],
                "Assign a different redstone side to " .. name)
            seen[side] = true
        end
    end
end

local function telemetry(c)
    local pos = ship.getWorldspacePosition()
    local vel = ship.getVelocity()
    local omega = ship.getOmega()
    local m = ship.getTransformationMatrix()
    local axis = AXES[c.forward]
    local fx = m[1][1]*axis.x + m[1][3]*axis.z
    local fy = m[2][1]*axis.x + m[2][3]*axis.z
    local fz = m[3][1]*axis.x + m[3][3]*axis.z
    local yaw, speed = heading(fx, fz), length(vel.x, vel.z)
    local right = direction(yaw + 90)
    local roll = math.deg(math.atan2(m[1][2]*right.x + m[3][2]*right.z, m[2][2]))
    local forwardLength = math.sqrt(fx*fx + fy*fy + fz*fz)
    assert(finite(pos.x) and finite(pos.y) and finite(pos.z) and finite(speed) and finite(vel.y)
        and finite(roll) and finite(forwardLength) and forwardLength > 0
        and finite(omega.x) and finite(omega.y) and finite(omega.z), "Invalid ship telemetry")
    return {pos=pos, vel=vel, omega=omega, yaw=yaw, speed=speed, roll=roll,
        forward={x=fx/forwardLength,y=fy/forwardLength,z=fz/forwardLength},
        track=speed >= 3 and heading(vel.x, vel.z) or yaw, pitch=math.deg(math.atan2(fy, length(fx, fz))),
        pitchRate=math.deg(omega.x*right.x + omega.z*right.z),
        rollRate=math.deg(omega.x*fx + omega.y*fy + omega.z*fz) / forwardLength}
end

local function routeFor(c, start, initialTrack)
    local target = c.coordinate or {x=c.targetX + 0.5, z=c.targetZ + 0.5}
    local approach = direction(c.approachHeading)
    local takeoff = direction(initialTrack or c.runwayHeading)
    local entry = advance(target, approach, -c.diveEntryDistance)
    local align = advance(entry, approach, -c.alignmentDistance)
    local gate = advance(start, takeoff, c.climbDistance)
    local recovery = advance(target, approach, c.recoveryDistance + c.maxDiveSpeed*c.controlDelay)
    if not c.flightOnly then
        assert(length(gate.x-align.x, gate.z-align.z) > c.waypointRadius, "Climb gate and alignment waypoint overlap")
    end
    return {target=target, entry=entry, align=align, gate=gate, recovery=recovery, approach=approach,
        startTrack=initialTrack or c.runwayHeading,
        segments={{start,gate,c.approachWidth},{gate,align,c.turnRadius*2},{align,entry,c.turnRadius},
            {entry,recovery,c.approachWidth}}}
end

local function distanceToSegment(x, z, a, b)
    local dx, dz = b.x-a.x, b.z-a.z
    local t = clamp(((x-a.x)*dx + (z-a.z)*dz) / math.max(dx*dx + dz*dz, 1), 0, 1)
    return length(x-a.x-t*dx, z-a.z-t*dz)
end

-- Only completed 8x8 scans are inserted in map. Sparse samples never imply coverage.
local CACHE_ROOT = "f6f_terrain_cache"
local function surveyCache(c)
    local signature = ("v2_%s_%d_%d_%d_%d_%d"):format(
        c.dimension:gsub("[^%w]", "_"),c.minY,c.maxY,c.targetX,c.targetZ,c.fineRadius)
    local folder = fs.combine(CACHE_ROOT, signature)
    fs.makeDir(folder)
    local map, activeChunk = {}, nil
    local stats = {scanned=0,cached=0,started=os.epoch("utc"),error=nil}
    local function filename(x,z) return fs.combine(folder, ("%d_%d.dat"):format(x,z)) end
    local function fineCell(x,z)
        local x0,z0=x*CELL,z*CELL
        return x0 <= c.targetX+c.fineRadius and x0+CELL-1 >= c.targetX-c.fineRadius
            and z0 <= c.targetZ+c.fineRadius and z0+CELL-1 >= c.targetZ-c.fineRadius
    end
    local function get(x,z)
        local id = key(x,z)
        if map[id] then return map[id] end
        local path = filename(x,z)
        if not fs.exists(path) then return nil end
        local f = fs.open(path,"r")
        if not f then return nil end
        local data = f.readAll(); f.close()
        local ok, cell = pcall(textutils.unserialize,data)
        if not ok or type(cell) ~= "table" or cell.x ~= x or cell.z ~= z or
            not finite(cell.top) or cell.top < c.minY or cell.top > c.maxY+1 or
            (fineCell(x,z) and type(cell.columns) ~= "table") then return nil end
        if cell.columns then
            for i=1,CELL*CELL do
                local y=cell.columns[i]
                if y ~= nil and (not finite(y) or y < c.minY or y > c.maxY+1) then return nil end
            end
        end
        map[id]=cell; stats.cached=stats.cached+1
        return cell
    end
    local function cleanup()
        if activeChunk then
            local chunk = activeChunk
            assert(commands.exec(("execute in %s run forceload remove %d %d"):format(c.dimension,chunk.x,chunk.z)),
                ("Could not release survey chunk X %d Z %d"):format(chunk.x,chunk.z))
            activeChunk=nil
        end
    end
    local function scan(x,z)
        local cached=get(x,z)
        if cached then return cached end
        local x0,z0=x*CELL,z*CELL
        local chunkX,chunkZ=math.floor(x0/16)*16,math.floor(z0/16)*16
        local prefix="execute in " .. c.dimension
        local check=("%s if loaded %d %d %d"):format(prefix,chunkX,c.minY,chunkZ)
        local ok, result=pcall(function()
            if not commands.exec(check) then
                assert(c.loadSurveyChunks,("Survey chunk unloaded at X %d Z %d"):format(chunkX,chunkZ))
                if commands.exec(("%s run forceload add %d %d"):format(prefix,chunkX,chunkZ)) then
                    activeChunk={x=chunkX,z=chunkZ}
                end
                local loaded=false
                for attempt=1,40 do
                    if commands.exec(check) then loaded=true; break end
                    sleep(0.25)
                end
                assert(loaded,("Could not load survey chunk X %d Z %d"):format(chunkX,chunkZ))
            end
            local cell={x=x,z=z}
            local fine=fineCell(x,z)
            if fine then cell.columns={} end
            local remaining=CELL*CELL
            for top=c.maxY,c.minY,-64 do
                local bottom=math.max(c.minY,top-63)
                local readOk,blocks=pcall(commands.getBlockInfos,x0,bottom,z0,x0+CELL-1,top,z0+CELL-1,c.dimension)
                assert(readOk and type(blocks)=="table" and #blocks==CELL*CELL*(top-bottom+1),
                    ("Unreadable survey cell X %d Z %d"):format(x0,z0))
                for n=#blocks,1,-1 do
                    local block=blocks[n]
                    assert(type(block)=="table" and type(block.name)=="string","Invalid terrain block result")
                    if not AIR[block.name] then
                        local y=bottom+math.floor((n-1)/(CELL*CELL))+1
                        cell.top=cell.top or y
                        if not fine then break end
                        local column=(n-1)%(CELL*CELL)+1
                        if not cell.columns[column] then cell.columns[column]=y; remaining=remaining-1 end
                    end
                end
                if (not fine and cell.top) or remaining==0 then break end
            end
            cell.top=cell.top or c.minY
            local path=filename(x,z)
            local tmp=path .. ".tmp"
            local f=assert(fs.open(tmp,"w"),"Cannot write terrain cache")
            f.write(textutils.serialize(cell)); f.close()
            if fs.exists(path) then fs.delete(path) end
            fs.move(tmp,path)
            map[key(x,z)]=cell
            stats.scanned=stats.scanned+1
            return cell
        end)
        cleanup()
        if not ok then error(result,0) end
        return result
    end
    local function needed(a,b,radius)
        local list={}
        local buffer=radius+CELL*math.sqrt(2)/2
        for x=math.floor((math.min(a.x,b.x)-buffer)/CELL),math.floor((math.max(a.x,b.x)+buffer)/CELL) do
            for z=math.floor((math.min(a.z,b.z)-buffer)/CELL),math.floor((math.max(a.z,b.z)+buffer)/CELL) do
                if distanceToSegment((x+0.5)*CELL,(z+0.5)*CELL,a,b)<=buffer and not get(x,z) then
                    list[#list+1]={x=x,z=z}
                end
            end
        end
        table.sort(list,function(u,v)
            return length((u.x+0.5)*CELL-a.x,(u.z+0.5)*CELL-a.z) <
                length((v.x+0.5)*CELL-a.x,(v.z+0.5)*CELL-a.z)
        end)
        return list
    end
    return {map=map,get=get,scan=scan,needed=needed,cleanup=cleanup,stats=stats}
end

local function initialSurvey(c,route,survey)
    local highest=-math.huge
    local function sample(x,z)
        local cell=survey.scan(math.floor(x/CELL),math.floor(z/CELL))
        highest=math.max(highest,cell.top)
    end
    sample(c.targetX,c.targetZ)
    for _,segment in ipairs(route.segments) do
        local a,b=segment[1],segment[2]
        local count=math.max(1,math.ceil(length(b.x-a.x,b.z-a.z)/c.surveySampleSpacing))
        for i=0,count do
            local t=i/count
            sample(a.x+(b.x-a.x)*t,a.z+(b.z-a.z)*t)
        end
    end
    local start=route.segments[1][1]
    local runwayEnd=advance(start,direction(route.startTrack),32)
    local required=survey.needed(start,runwayEnd,c.aircraftRadius)
    for _,cell in ipairs(required) do survey.scan(cell.x,cell.z) end
    return highest,runwayEnd
end

local function columnTop(cells, x, z)
    local cell = cells[key(math.floor(x/CELL), math.floor(z/CELL))]
    if not cell then return nil end
    if not cell.columns then return cell.top, false end
    return cell.columns[z % CELL*CELL + x % CELL + 1] or -math.huge, true
end

local function corridorTop(cells, a, b, radius)
    local highest = -math.huge
    local buffer = radius + CELL*math.sqrt(2)/2
    for x = math.floor((math.min(a.x,b.x)-buffer)/CELL), math.floor((math.max(a.x,b.x)+buffer)/CELL) do
        for z = math.floor((math.min(a.z,b.z)-buffer)/CELL), math.floor((math.max(a.z,b.z)+buffer)/CELL) do
            if distanceToSegment((x+0.5)*CELL, (z+0.5)*CELL, a, b) <= buffer then
                local cell = cells[key(x,z)]
                if not cell then return nil end
                highest = math.max(highest, cell.top)
            end
        end
    end
    return highest
end

-- Test every crossed X/Z column along a projectile tick, including fast horizontal motion.
local function impactSegment(cells, x, y, z, dx, dy, dz)
    local t, ix, iz = 0, math.floor(x), math.floor(z)
    local sx, sz = dx < 0 and -1 or 1, dz < 0 and -1 or 1
    local tx = dx == 0 and math.huge or (ix + (sx == 1 and 1 or 0) - x)/dx
    local tz = dz == 0 and math.huge or (iz + (sz == 1 and 1 or 0) - z)/dz
    local dtx = dx == 0 and math.huge or 1/math.abs(dx)
    local dtz = dz == 0 and math.huge or 1/math.abs(dz)
    while t <= 1 do
        local stop = math.min(tx,tz,1)
        local top, exact = columnTop(cells,ix,iz)
        if not top then return nil, true end
        if math.min(y+dy*t,y+dy*stop) <= top then
            if not exact then return nil, true end
            local hit = dy < 0 and clamp((top-y)/dy,t,stop) or t
            return {x=x+dx*hit, y=y+dy*hit, z=z+dz*hit}
        end
        if stop == 1 then break end
        if tx <= stop then ix, tx = ix+sx, tx+dtx end
        if tz <= stop then iz, tz = iz+sz, tz+dtz end
        t = stop
    end
end

local function traceImpact(cells, p, dx, dy, dz, flatY, observe, crossing)
    local x, y, z = p.x, p.y, p.z
    if crossing then crossing(0,x,y,z) end
    for tick = 1, 240 do
        if observe then observe(tick-1,x,y,z) end
        if crossing then
            local hit, hitTick, inside = crossing(tick,x+dx,y+dy,z+dz)
            if hit then return hit,hitTick,inside end
        elseif flatY then
            if y+dy <= flatY then
                local fraction = (flatY-y)/dy
                return {x=x+dx*fraction,y=flatY,z=z+dz*fraction},tick-1+fraction
            end
        else
            local hit, unknown = impactSegment(cells,x,y,z,dx,dy,dz)
            if hit then return hit,tick end
            if unknown then return nil end
        end
        x, y, z = x+dx, y+dy, z+dz
        dx, dy, dz = dx*0.99, dy*0.99-0.05, dz*0.99
    end
end

local function predict(cells, s, rack, facing)
    local p = ship.transformPositionToWorld(rack.x+0.5,rack.y-0.9,rack.z+0.5)
    local q = ship.getQuaternion()
    -- Quaternion rotation for the Warium impulse. VS scales the position but only rotates velocity.
    local tx = 2*(q.y*facing.z-q.z*facing.y)
    local ty = 2*(q.z*facing.x-q.x*facing.z)
    local tz = 2*(q.x*facing.y-q.y*facing.x)
    local rx, ry, rz = p.x-s.pos.x, p.y-s.pos.y, p.z-s.pos.z
    local w = s.omega
    local dx = 0.2*(facing.x+q.w*tx+q.y*tz-q.z*ty) + (s.vel.x+w.y*rz-w.z*ry)*TICK
    local dy = 0.2*(facing.y+q.w*ty+q.z*tx-q.x*tz) + (s.vel.y+w.z*rx-w.x*rz)*TICK
    local dz = 0.2*(facing.z+q.w*tz+q.x*ty-q.y*tx) + (s.vel.z+w.x*ry-w.y*rx)*TICK
    return traceImpact(cells,p,dx,dy,dz)
end

local function predictSmallBomb(s, flatY, observe, crossing)
    -- Keep the center-of-gravity approximation from the frozen drop. VS inheritance is provisional.
    return traceImpact(nil,s.pos,s.vel.x*TICK+0.2*s.forward.x,
        s.vel.y*TICK+0.2*s.forward.y,s.vel.z*TICK+0.2*s.forward.z,flatY,observe,crossing)
end

local RADAR_DIVE_DESCENT_ACCEL = 20 -- Rounded up from the measured descent response, blocks/s^2.

local function projectedPulloutMargin(y, vy, baseFloor, controlDelay, seconds)
    local descent = math.max(0,-vy)
    local futureDescent = descent+RADAR_DIVE_DESCENT_ACCEL*seconds
    local futureY = y-(descent+futureDescent)*seconds*0.5
    return futureY-baseFloor-futureDescent*controlDelay
end

local function nextSmallBombMiss(target, hit, now, previous, oldest)
    if not previous or not oldest or now <= previous.at or previous.at <= oldest.at
        or now-previous.at > 2*TICK*1000 or previous.at-oldest.at > 2*TICK*1000 then return end
    local step = TICK*1000/(now-oldest.at)
    return length(hit.x+(hit.x-oldest.x)*step-target.x,hit.z+(hit.z-oldest.z)*step-target.z)
end

local function rackBlock(c, rack, offset)
    return commands.getBlockInfo(rack.x,rack.y+offset,rack.z,c.dimension)
end

local function verifyRack(c, rack)
    local block = rackBlock(c,rack,0)
    local state = block.state or {}
    assert(rackBlock(c,rack,-1).name == "minecraft:air", "Warium requires ordinary air one block below the rack")
    -- Read the real rack even in dry runs where a dummy replaces the bomb.
    if c.releaseEnabled then
        assert(block.name == c.rack.block, "Configured bomb is absent from the rack")
        local facing = state.facing or POSITIVE_FACING[state.axis] or "north"
        assert(facing == c.rack.facing, "Configured rack facing differs from block state")
    end
end

local function setControls(c, s, bank, pitch, throttle, pull, quietRoll, attitude, elevator, resetAt)
    local rollOut = c.rollGain*(bank-s.roll) - c.rollDamping*s.rollRate
    if quietRoll then rollOut = 0 end
    local pitchOut = c.pitchGain*(pitch-s.pitch) - c.pitchDamping*s.pitchRate + (pull or 0)
    if attitude then
        rollOut,pitchOut = attitude.aileron,attitude.elevator
    elseif c.dryRun and c.trial then
        local authority = clamp((40/math.max(20,s.speed))^2,0.3,2)
        rollOut,pitchOut = authority*rollOut,authority*pitchOut
    end
    local resetStarted
    if elevator then
        local forwardSpeed = s.vel.x*s.forward.x+s.vel.z*s.forward.z
        if not resetAt or elevator.used or pitchOut > -14.5 or forwardSpeed < 12
            or s.vel.y < 0 or s.pitch < 8 or s.pitch-pitch < 10 then
            elevator.since,elevator.neutral = nil,nil
        elseif elevator.neutral then
            elevator.neutral,elevator.used = nil,true
            pitchOut = 6
        elseif not elevator.since or s.pitch <= elevator.baseline-2 then
            elevator.since,elevator.baseline = resetAt,s.pitch
        elseif resetAt-elevator.since >= 1000 then
            elevator.neutral,resetStarted = true,true
            pitchOut = 0
        end
    end
    local out = c.outputs
    local function split(n, positive, negative)
        local pos, neg = math.floor(clamp(n,0,15)+0.5), math.floor(clamp(-n,0,15)+0.5)
        redstone.setAnalogOutput(positive,pos)
        redstone.setAnalogOutput(negative,neg)
        return pos, neg
    end
    local right, left = split(rollOut,out.rollRight,out.rollLeft)
    local up, down = split(pitchOut,out.pitchUp,out.pitchDown)
    if throttle ~= nil then redstone.setAnalogOutput(out.throttle,math.floor(clamp(throttle,0,15)+0.5)) end
    return left, right, up, down, resetStarted
end

local function approachOrientation(heading, pitch)
    local h,p = math.rad(-90-heading)/2,math.rad(pitch)/2
    local sh,ch,sp,cp = math.sin(h),math.cos(h),math.sin(p),math.cos(p)
    return {x=sh*sp,y=sh*cp,z=ch*sp,w=ch*cp}
end

local function clearOutputs(c)
    for _, side in pairs(c.outputs) do redstone.setAnalogOutput(side,0) end
end

local function remoteLink(id)
    assert(finite(id) and id >= 0 and id < 65533 and id % 1 == 0, "Invalid remoteComputer ID")
    local opened = not rednet.isOpen("right")
    if opened then rednet.open("right") end
    local sequence, lastSend, rudder, sentThrottle, sentAt = 0, nil, 0, nil, nil
    local function send(throttle, angle)
        sequence = sequence+1
        sentAt = os.epoch("utc")
        assert(rednet.isOpen("right") and rednet.send(id, {
            throttle=throttle, rudder=angle, sentAt=sentAt, sequence=sequence,
        }, "f6f-remote-v1"), "Right modem could not send to ROM " .. id)
    end
    return {
        update=function(now, throttle, slip, approachRudder)
            if not lastSend or now-lastSend >= 100 then
                if approachRudder or slip then
                    local target = approachRudder or clamp((math.abs(slip)-2)*0.5,0,5)*(slip < 0 and -1 or 1)
                    rudder = rudder+clamp(target-rudder,-2,2) -- 20 degrees/s at 10 updates/s
                else
                    rudder = 0
                end
                sentThrottle = math.floor(clamp(throttle,0,15)+0.5)
                send(sentThrottle,rudder)
                lastSend = now
            end
            return rudder,sentThrottle,sentAt
        end,
        close=function()
            if not pcall(send,0,0) then print("ROM neutral send failed. Receiver watchdog will cut throttle.") end
            if opened and rednet.isOpen("right") then rednet.close("right") end
        end,
    }
end

-- The north test uses a fixed bearing. For a live waypoint, measure how fast the error closes.
local function coordinatedBank(state, error, usingTrack, gap, s, maxBank, stationaryApproach)
    local distance = math.abs(error)
    if state.usingTrack ~= usingTrack then
        state.previousError, state.errorRate, state.opposite = nil, 0, nil
        state.driftDirection, state.driftTicks = nil, 0
    end
    if state.previousError and gap > 0 then
        local rate = signedAngle(error-state.previousError)/gap
        state.errorRate = state.errorRate + gap/(0.2+gap)*(rate-state.errorRate)
    end
    state.previousError, state.usingTrack = error, usingTrack
    if distance < 170 then state.opposite = nil end
    if distance >= 175 and not state.opposite then
        state.opposite = (error == -180 or error > 0) and 1 or -1
    end
    local direction = error > 0 and 1 or -1
    -- A brief drop in waypoint error can otherwise level the wings with 10 degrees still to go.
    -- The F6F keeps turning while the wings level. On a stationary radar
    -- approach allow extra time when the measured bank is still substantial.
    local early = stationaryApproach and usingTrack and s.roll*direction > 12
    local rollOut = distance <= (early and 8 or 4) and state.errorRate*error < 0
        and math.abs(state.errorRate)*(early and 0.65 or 0.35) >= distance
    if state.holding then
        local wingsSettled = math.abs(s.roll) <= 3 and math.abs(s.rollRate) < 10
        local driftingAway = distance >= TURN_REACQUIRE_ERROR and state.errorRate*error >= 0
        if distance >= 2 and not rollOut and (wingsSettled or driftingAway) then
            state.driftTicks = state.driftDirection == direction and state.driftTicks+1 or 1
            state.driftDirection = direction
            if state.driftTicks >= 3 then state.holding = false end
        else
            state.driftDirection, state.driftTicks = nil, 0
        end
    elseif distance <= 1 or rollOut then
        state.holding = true
        state.driftDirection, state.driftTicks = nil, 0
    end
    if state.holding then return 0, math.abs(s.roll) <= 1.5 and math.abs(s.rollRate) <= 5 end
    -- Start at 16 degrees for fine corrections and build to 32 by 10 degrees off course.
    local minimumBank = 16 + 16*clamp((distance-2)/8,0,1)
    return (state.opposite or direction)*clamp(math.max(distance*1.15,minimumBank),0,maxBank), false
end

local function openDropLog(dryRun,requireLog)
    local start = os.epoch("utc")
    local name = (dryRun and "f6f_dry_run_%d.csv" or "f6f_drop_%d.csv"):format(start)
    local file, err = fs.open(name,"w")
    if not file then
        print("Could not open drop log: " .. tostring(err))
        return
    end
    local active = true
    local function write(line, flush)
        if not active then return end
        local ok, why = pcall(function()
            file.writeLine(line)
            if flush then file.flush() end
        end)
        if not ok then
            active = false
            print("Drop log stopped: " .. tostring(why))
            if requireLog then error(why,0) end
        end
    end
    local header = "seconds,tick,phase,decision,x,y,z,vx,vy,vz,speed,track,heading,pitch,bank,distance,track_error,pullout_y,impact_x,impact_y,impact_z,impact_s,miss,stable_ticks,clearance,control_gap_s,bank_cmd,pitch_cmd,roll_rate,roll_left_out,roll_right_out,pitch_up_out,pitch_down_out,rudder_cmd,throttle_cmd"
    if dryRun then
        header = header .. ",control_epoch_ms,pitch_rate,radar_epoch_ms,radar_available,radar_x,radar_y,radar_z,remote_throttle,remote_send_epoch_ms"
    end
    header = header .. ",attempt,command_phase,steering_error"
    header = header .. ",footprint_mode,deck_inside,radar_ship_id,radar_qx,radar_qy,radar_qz,radar_qw,radar_scale_x,radar_scale_y,radar_scale_z,radar_size_x,radar_size_y,radar_size_z,impact_steering_error,bearing_feedforward_deg_s"
    local opened, why = pcall(write,header,true)
    if not opened then
        pcall(file.close)
        error(why,0)
    end
    print("Drop log: " .. name)
    return function(tick, phase, decision, data)
        local prefix = ('%.3f,%s,%s,"%s",'):format((os.epoch("utc")-start)/1000,tick or "",phase,
            tostring(decision or ""):gsub('"','""'):gsub('[\r\n]+',' '))
        local fields = {}
        if data then
            local s, hit = data.s, data.hit
            fields = {s.pos.x,s.pos.y,s.pos.z,s.vel.x,s.vel.y,s.vel.z,s.speed,s.track,s.yaw,s.pitch,s.roll,
                data.distance,data.error,data.floor,hit and hit.x,hit and hit.y,hit and hit.z,data.flightTime,data.miss,
                data.stable,data.clearance,data.gap,data.bank,data.pitch,s.rollRate,data.left,data.right,
                data.up,data.down,data.rudder,data.throttle}
        end
        for i=1,31 do
            local format = dryRun and (i <= 11 or i == 25) and "%.9g" or "%.3f"
            fields[i] = finite(fields[i]) and format:format(fields[i]) or ""
        end
        if dryRun then
            local radar = data and data.radar
            local pos = radar and radar.position
            local extra = {data and data.now,data and data.s.pitchRate,radar and radar.sampledAt,
                radar and (radar.available and 1 or 0),pos and pos.x,pos and pos.y,pos and pos.z,
                data and data.sentThrottle,data and data.lastSend}
            for i=1,9 do
                local format = (i == 2 or i >= 5 and i <= 7) and "%.17g" or "%.0f"
                fields[31+i] = finite(extra[i]) and format:format(extra[i]) or ""
            end
        end
        fields[#fields+1] = data and data.attempt or ""
        fields[#fields+1] = data and data.commandPhase or ""
        fields[#fields+1] = data and finite(data.steeringError) and ("%.3f"):format(data.steeringError) or ""
        fields[#fields+1] = data and data.footprintMode or ""
        fields[#fields+1] = data and data.deckInside ~= nil and (data.deckInside and 1 or 0) or ""
        local radar = data and data.radar
        fields[#fields+1] = radar and radar.id or ""
        local rotation = radar and type(radar.rotation) == "table" and radar.rotation
        local scale = radar and type(radar.scale) == "table" and radar.scale
        local size = radar and type(radar.size) == "table" and radar.size
        local geometry = {rotation and rotation.x,rotation and rotation.y,rotation and rotation.z,rotation and rotation.w,
            scale and scale.x,scale and scale.y,scale and scale.z,size and size.x,size and size.y,size and size.z}
        for i=1,10 do
            fields[#fields+1] = finite(geometry[i]) and ("%.17g"):format(geometry[i]) or ""
        end
        fields[#fields+1] = data and finite(data.impactSteeringError) and ("%.3f"):format(data.impactSteeringError) or ""
        fields[#fields+1] = data and finite(data.bearingFeedForward) and ("%.3f"):format(data.bearingFeedForward) or ""
        write(prefix .. table.concat(fields,","),not data or tick % 20 == 0)
    end, function()
        local ok, why = pcall(file.close)
        if not ok then print("Could not close drop log: " .. tostring(why)) end
    end, start
end

local function decimalShipId(id)
    local normalized = tostring(id):gsub("^0+(%d)", "%1")
    return normalized
end

local function scanRadarTarget(radar, target)
    local sampledAt = os.epoch("utc")
    local ok, results = pcall(radar.scanForShips, 2500)
    if not ok or type(results) ~= "table" then
        target.available = false
        return "radar scan failed"
    end
    for _, contact in ipairs(results) do
        if type(contact) == "table" and decimalShipId(contact.id) == target.id then
            local pos = contact.pos
            if type(pos) == "table" and finite(pos.x) and finite(pos.y) and finite(pos.z) then
                target.position = {x=pos.x, y=pos.y, z=pos.z}
                target.rotation, target.scale, target.size = contact.rotation, contact.scale, contact.size
                target.sampledAt, target.available = sampledAt, true
                return
            end
            target.available = false
            return "invalid radar coordinates"
        end
    end
    target.available = false
    return "ship not found in radar scan"
end

local function updateShipMotion(motion, radar)
    local time = radar.sampledAt
    if motion.time == time then return end
    local dt = motion.time and (time-motion.time)/1000
    local pos = radar.position
    if dt and dt > 0 and dt < RADAR_FIX_MAX_AGE_MS/1000 then
        local blend = dt/(0.25+dt)
        local vx, vz = (pos.x-motion.x)/dt, (pos.z-motion.z)/dt
        -- Require two consecutive moving scans before responding to a position jump.
        local active = length(vx,vz) > 0.5
        motion.confirmed = motion.active and active
        if not motion.active or not active then motion.vx, motion.vz = 0, 0 end
        motion.active = active
        motion.vx = motion.vx+blend*(vx-motion.vx)
        motion.vz = motion.vz+blend*(vz-motion.vz)
    else
        motion.confirmed, motion.active = false, false
        motion.vx, motion.vz = 0, 0
    end
    motion.time, motion.x, motion.z = time, pos.x, pos.z
end

local function runFlight(c, route, map, rack, altitude, survey, groundStart, link, smallBombDrop, log, radarTarget)
    local levelDrop = smallBombDrop and c.smallBombLevelDrop
    local virtualRelease = c.dryRun or c.releaseEnabled == false
    local formation, reportedDive = c.formation, false
    local deckProfile = radarTarget and c.radarShipDecks and c.radarShipDecks[radarTarget.id]
    local approachAltitudeTolerance = levelDrop and 20 or c.altitudeTolerance
    local altitudeGain = radarTarget and 0.75 or (levelDrop and 0.55 or 0.35)
    local approachSteering, passedCloseToTarget = false, false
    local holdApproachTrack = false
    local phase, totalTicks, stable = groundStart and "TAKEOFF" or "CLIMB", 0, 0
    local attempt, retryPending, extendRange = 1, false, nil
    local releaseTicks, secondReleaseTicks, releaseDone = 0, 0, false
    local secondReleaseAt
    local diveStartedAt
    local minimumDiveSeconds = smallBombDrop and c.smallBombMinimumDiveSeconds or 0
    local maximumReleaseY = smallBombDrop and c.smallBombMaximumReleaseHeight
        and c.targetY+1+c.smallBombMaximumReleaseHeight
    local recoveryAltitude = smallBombDrop and c.smallBombRecoveryHeight
        and c.targetY+c.smallBombRecoveryHeight or altitude
    local recoverTrack, recoverHeight, closestPrediction
    local departureOrigin, departureAborted
    local previousPrediction, oldestPrediction, predictionHeight
    local dropClimbPitch = radarTarget and c.climbPitch or 8
    local flat = c.flatTerrainMode
    local flatFloor = flat and (c.targetY+c.flatMinimumAboveTarget+c.aircraftDepth)
    local clearedStart = not groundStart and not c.freshPaste
    local turnState = {}
    local attitudeStep, fleetAttitudeEngaged
    local elevator = {}
    local attitudeSpeedTrim = 0
    local shipMotion = {}
    local startedAt = os.epoch("utc")
    local entryAt = formation and formation.entryAt
    -- A schedule already expired at startup is stale. If we fall behind an
    -- initially usable schedule, keep flying and ask for catch-up speed instead.
    local paceMax = math.min(60,c.maxDiveSpeed)
    if not finite(entryAt) or entryAt <= startedAt or paceMax < 30 then entryAt = nil end
    local phaseStartedAt, stoppedSince = startedAt, nil
    local function enter(nextPhase, reason)
        phase, stable = nextPhase, 0
        phaseStartedAt = os.epoch("utc")
        print(nextPhase .. (reason and " - " .. reason or ""))
        if log then log(totalTicks,phase,reason or "phase entered") end
    end
    local function startRelease()
        releaseDone = true
        if virtualRelease then return end
        redstone.setOutput(c.outputs.release,true)
        releaseTicks = c.pulseTicks
        if c.outputs.secondRelease then secondReleaseAt = os.epoch("utc")+200 end
    end
    local function releasePending()
        return releaseTicks > 0 or secondReleaseAt ~= nil or secondReleaseTicks > 0
    end
    local function cancelRetry(reason)
        if retryPending then
            retryPending = false
            if log then log(totalTicks,"RETRY","Cancelled: "..reason) end
        end
    end
    local function recover(s, reason, height, retryable)
        retryPending = not formation and radarTarget and retryable and not releaseDone and attempt < RADAR_MAX_ATTEMPTS
        recoverTrack, recoverHeight = s.track, math.max(recoveryAltitude,height or recoveryAltitude)
        stoppedSince = nil
        enter("RECOVER",reason)
        if not formation and log and radarTarget and retryable and not releaseDone and attempt >= RADAR_MAX_ATTEMPTS then
            log(totalTicks,"RETRY","Attempt limit reached")
        end
        if smallBombDrop and not releaseDone then
            print(closestPrediction and ("No drop. Closest prediction was %.1f blocks off."):format(closestPrediction)
                or "No drop. No impact prediction reached the release checks.")
        end
    end
    local timer = os.startTimer(TICK)
    local lastControl, maxControlGap = os.epoch("utc"), 0
    local recentControlGaps = {}
    if log then log(0,phase,"phase entered") end
    while true do
        local event, id = os.pullEventRaw()
        if event == "terminate" then return "Manual control requested" end
        if event == "char" and id:lower() == "a" then
            if phase == "TAKEOFF" then return "Takeoff aborted. Manual control." end
            if phase == "DEPART" then return "Departure interrupted." end
            departureAborted = true
            secondReleaseAt = nil
            if phase == "RECOVER" then cancelRetry("manual abort")
            else recover(telemetry(c),"manual abort") end
        elseif event == "timer" and id == timer then
            local now = os.epoch("utc")
            local gap = (now-lastControl)/1000
            lastControl, maxControlGap = now, math.max(maxControlGap,gap)
            survey.stats.maxControlGap = maxControlGap
            local s = telemetry(c)
            survey.position, survey.track, survey.speed, survey.phase = s.pos, s.track, s.speed, phase
            totalTicks = totalTicks+1
            local controlInterval = math.max(TICK,gap)
            if radarTarget then
                recentControlGaps[(totalTicks-1)%20+1] = gap
                for _, recentGap in ipairs(recentControlGaps) do
                    controlInterval = math.max(controlInterval,recentGap)
                end
            end
            local targetAvailable = true
            local radarSnapshot
            if radarTarget and not radarTarget.fixed and (c.dryRun or deckProfile) then
                radarSnapshot = {id=radarTarget.id,position=radarTarget.position,sampledAt=radarTarget.sampledAt,
                    available=radarTarget.available,rotation=radarTarget.rotation,scale=radarTarget.scale,size=radarTarget.size}
            end
            if radarTarget and radarTarget.fixed then
                route.target = radarTarget.position
            elseif radarTarget and not releaseDone and (phase ~= "RECOVER" or retryPending) then
                local age = now-radarTarget.sampledAt
                targetAvailable = radarTarget.available and age >= 0 and age < RADAR_FIX_MAX_AGE_MS
                if targetAvailable then updateShipMotion(shipMotion,radarTarget)
                else shipMotion = {} end
                route.target = radarTarget.position
                -- A slow scan can finish just after the control tick. Wait wings-level
                -- on the approach, while keeping the dive and release freshness limit.
                local lossLimit = phase == "DIVE" and RADAR_FIX_MAX_AGE_MS or RADAR_APPROACH_LOSS_MS
                if age >= lossLimit then
                    if phase == "TAKEOFF" then return "Radar fix expired during takeoff" end
                    if phase == "RECOVER" then cancelRetry("radar fix expired")
                    else recover(s,"radar fix expired") end
                end
            end
            if releaseTicks > 0 then
                releaseTicks = releaseTicks-1
                if releaseTicks == 0 then
                    redstone.setOutput(c.outputs.release,false)
                    if log then log(totalTicks,phase,"release pulse ended") end
                end
            end
            if secondReleaseTicks > 0 then
                secondReleaseTicks = secondReleaseTicks-1
                if secondReleaseTicks == 0 then
                    redstone.setOutput(c.outputs.secondRelease,false)
                    if log then log(totalTicks,phase,"second release pulse ended") end
                end
            end
            if secondReleaseAt and now >= secondReleaseAt then
                redstone.setOutput(c.outputs.secondRelease,true)
                secondReleaseAt, secondReleaseTicks = nil, c.pulseTicks
                if log then log(totalTicks,phase,"second release pulse sent") end
            end
            local crossTrack = (s.pos.x-route.target.x)*route.approach.z - (s.pos.z-route.target.z)*route.approach.x
            local beforeTarget = (route.target.x-s.pos.x)*route.approach.x + (route.target.z-s.pos.z)*route.approach.z
            local targetDX, targetDZ = route.target.x-s.pos.x, route.target.z-s.pos.z
            local targetDistance = length(targetDX,targetDZ)
            local targetBearing = targetDistance > 0.01 and heading(targetDX,targetDZ) or s.track
            local targetError = signedAngle(targetBearing-s.track)
            local steeringError = targetError
            local moving = shipMotion.confirmed and length(shipMotion.vx,shipMotion.vz) > 0.5
            -- Match the ship's sideways speed while closing along the radar bearing.
            if moving and s.speed >= 20 and targetDistance > 1 then
                local lateral = (targetDX*shipMotion.vz-targetDZ*shipMotion.vx)/targetDistance
                steeringError = signedAngle(targetError+math.deg(math.asin(clamp(lateral/s.speed,-0.5,0.5))))
            end
            local sidewaysOffset = targetDistance*math.abs(math.sin(math.rad(targetError)))
            local closingSpeed = targetDistance > 0.01 and
                (targetDX*s.vel.x+targetDZ*s.vel.z)/targetDistance or 0
            local relativeClosingSpeed = closingSpeed
            if moving and targetDistance > 0.01 then
                relativeClosingSpeed = closingSpeed-(targetDX*shipMotion.vx+targetDZ*shipMotion.vz)/targetDistance
            end
            local courseError = radarTarget and steeringError or targetError
            local desiredTrack, desiredPitch, bank, pull = route.startTrack, 0, 0, 0
            if formation and targetAvailable and phase == "CLIMB" then desiredTrack = targetBearing end
            local climbLimit = c.climbPitch
            if radarTarget then
                local authority = clamp((s.speed-c.rotationSpeed)/math.max(1,c.minTurnSpeed-c.rotationSpeed),0,1)
                climbLimit = c.rotationPitch+(c.climbPitch-c.rotationPitch)*authority
            end
            local altitudePitch = clamp((altitude-s.pos.y)*altitudeGain-s.vel.y*0.6,-c.climbPitch,climbLimit)
            local entryStable
            local dropFloor, dropHit, dropTime, dropMiss, dropDecision
            local projectedShip, deckInside
            local impactSteeringError
            if not targetAvailable and phase ~= "DIVE" and phase ~= "RECOVER" then
                dropDecision = "waiting for radar fix"
            end
            local cruisePower = c.cruiseThrottle + c.throttleGain*(c.cruiseSpeed-s.speed)
            local throttle = cruisePower
            local lookahead = advance(s.pos,direction(s.track),s.speed*c.controlDelay)
            local localTop = flat and c.targetY or corridorTop(map,s.pos,lookahead,c.aircraftRadius)
            local clearance = localTop and s.pos.y-c.aircraftDepth-localTop or -math.huge
            local delayLoss = math.max(0,-s.vel.y)*c.controlDelay
            local radarPulloutFloor = radarTarget and flatFloor+c.recoveryLoss+delayLoss

            if flat and s.pos.y > flatFloor then clearedStart = true end
            if phase ~= "TAKEOFF" and (phase ~= "RECOVER" or retryPending) then
                local fault, faultHeight
                if survey.stats.error then fault = "terrain scanner failed: " .. survey.stats.error
                elseif phase ~= "DEPART" and now-startedAt >= c.flightTimeout*1000 then fault = "flight timeout"
                elseif not localTop then fault = "outside surveyed terrain"
                elseif flat and clearedStart and s.pos.y <= flatFloor+delayLoss then
                    fault, faultHeight = "flat altitude floor",flatFloor+c.recoveryLoss+delayLoss
                elseif not flat and phase ~= "CLIMB" and clearance <= c.clearanceMargin+delayLoss then
                    fault, faultHeight = "low terrain clearance",localTop+c.aircraftDepth+c.clearanceMargin
                elseif radarTarget and phase ~= "DIVE" and s.speed > c.maxDiveSpeed then
                    fault = "dive speed limit"
                end
                if fault then
                    if phase == "DEPART" then return "Departure stopped: "..fault end
                    if phase == "RECOVER" then cancelRetry(fault)
                    else recover(s,fault,faultHeight) end
                end
            end

            local radarPitch, losPitch
            if radarTarget and targetAvailable then
                losPitch = math.deg(math.atan2(route.target.y-s.pos.y,targetDistance))
                radarPitch = math.min(losPitch+RADAR_DIVE_OFFSET,0)
            end

            if phase == "TAKEOFF" then
                if survey.stats.error then return "Terrain scanner failed during takeoff: " .. survey.stats.error end
                if gap > c.controlDelay then return "Flight control delayed during takeoff" end
                if not localTop then return "Takeoff corridor outside surveyed terrain" end
                if now-phaseStartedAt >= c.takeoffTimeout*1000 then return "Rotation speed not reached" end
                throttle = 15
                if s.speed >= c.rotationSpeed then
                    enter("CLIMB")
                    if c.onAirborne then c.onAirborne() end
                    desiredPitch = smallBombDrop and math.min(c.rotationPitch,dropClimbPitch) or c.rotationPitch
                end
            elseif phase == "CLIMB" then
                if smallBombDrop then
                    desiredPitch = math.min(altitudePitch,dropClimbPitch)
                else
                    desiredPitch = s.pos.y < altitude-2*c.altitudeTolerance and (c.missionClimbPitch or c.climbPitch)
                        or altitudePitch
                end
                if s.pos.y >= altitude-c.altitudeTolerance and clearance >= c.turnFloorMargin+c.clearanceMargin then
                    enter("TURN")
                    if c.flightOnly then desiredTrack = signedAngle(s.track+courseError) end
                end
            elseif phase == "EXTEND" then
                desiredPitch = altitudePitch
                if targetAvailable then
                    if targetDistance >= RADAR_RETRY_RANGE and relativeClosingSpeed < 0 and s.speed >= c.minTurnSpeed
                        and targetDistance > extendRange then
                        attempt = attempt+1
                        turnState = {}
                        enter("TURN")
                        desiredTrack = signedAngle(s.track+courseError)
                        desiredPitch = math.min(altitudePitch,dropClimbPitch)
                    else
                        extendRange = targetDistance
                    end
                end
            elseif c.flightOnly and (phase == "TURN" or phase == "CRUISE") then
                desiredPitch = smallBombDrop and math.min(altitudePitch,dropClimbPitch) or altitudePitch
                desiredTrack = signedAngle(s.track+courseError)
                local aligned = targetAvailable and math.abs(courseError) <= c.trackTolerance and
                    math.abs(s.roll) <= c.bankTolerance and
                    (radarTarget or math.abs(s.pos.y-altitude) <= approachAltitudeTolerance) and
                    s.speed >= c.minDiveSpeed and s.speed <= c.maxDiveSpeed and relativeClosingSpeed > 0 and
                    (not radarTarget or s.pos.y > radarPulloutFloor)
                if aligned then stable=stable+1 else stable=0 end
                if phase == "TURN" and aligned then
                    enter("CRUISE")
                    stable=1
                    approachSteering = not formation and smallBombDrop
                elseif phase == "CRUISE" and targetAvailable and math.abs(courseError) > c.trackTolerance*(link and 1 or 2) then
                    enter("TURN")
                end
                if not radarTarget and not levelDrop and targetAvailable and targetDistance <= c.diveEntryDistance then
                    entryStable = stable
                    if phase ~= "CRUISE" or stable < c.stableTicks then
                        recover(s,"approach not stable at entry")
                    else
                        local recoveryEnd = advance(route.target,direction(targetBearing),
                            c.recoveryDistance+c.maxDiveSpeed*c.controlDelay)
                        local diveTop = flat and c.targetY or corridorTop(map,s.pos,recoveryEnd,c.aircraftRadius)
                        if not diveTop then recover(s,"dive corridor not surveyed")
                        elseif altitude <= (flat and flatFloor or diveTop+c.aircraftDepth+c.clearanceMargin)+c.recoveryLoss then
                            recover(s,"dive corridor too high")
                        else enter("DIVE") end
                    end
                end
            elseif phase == "TURN" or phase == "ALIGN" then
                desiredPitch = altitudePitch
                local dx, dz = route.align.x-s.pos.x, route.align.z-s.pos.z
                if phase == "TURN" and (length(dx,dz) <= c.waypointRadius or
                    (beforeTarget <= c.diveEntryDistance+c.alignmentDistance and math.abs(crossTrack) < c.approachWidth)) then
                    enter("ALIGN")
                end
                if phase == "TURN" then
                    desiredTrack = heading(dx,dz)
                else
                    local correction = math.deg(math.atan2(crossTrack,math.max(c.waypointRadius,s.speed*2)))
                    desiredTrack = c.approachHeading + clamp(correction,-35,35)
                    if math.abs(crossTrack) <= c.approachWidth and
                        math.abs(signedAngle(c.approachHeading-s.track)) <= c.trackTolerance and
                        math.abs(s.roll) <= c.bankTolerance and math.abs(s.pos.y-altitude) <= c.altitudeTolerance and
                        s.speed >= c.minDiveSpeed and s.speed <= c.maxDiveSpeed then stable = stable + 1 else stable = 0 end
                    if beforeTarget <= c.diveEntryDistance then
                        local diveTop = flat and c.targetY or corridorTop(map,route.entry,route.recovery,c.aircraftRadius)
                        if not diveTop then recover(s,"dive corridor not surveyed")
                        elseif altitude <= (flat and flatFloor or diveTop+c.aircraftDepth+c.clearanceMargin)+c.recoveryLoss then
                            recover(s,"dive corridor too high")
                        elseif stable >= c.stableTicks then enter("DIVE") else recover(s,"approach not stable at entry") end
                    end
                end
            end

            if formation and (phase == "TURN" or phase == "CRUISE") and targetAvailable then
                if phase == "CRUISE" and stable >= c.stableTicks
                    and targetDistance <= c.diveEntryDistance and targetDistance >= RADAR_MIN_ENTRY_RANGE then
                    entryStable = stable
                    enter("DIVE")
                end
            elseif not formation and radarTarget and targetAvailable and (phase == "TURN" or phase == "CRUISE")
                and targetDistance <= c.diveEntryDistance then
                if phase == "CRUISE" and stable >= c.stableTicks and targetDistance >= RADAR_MIN_ENTRY_RANGE then
                    entryStable = stable
                    if log then
                        log(totalTicks,"ENTRY",("Range %.2f, LOS pitch %.2f, commanded pitch %.2f")
                            :format(targetDistance,losPitch,radarPitch))
                    end
                    enter("DIVE")
                elseif targetDistance <= RADAR_MIN_ENTRY_RANGE then
                    dropDecision = "approach not stable at entry"
                    recover(s,dropDecision,nil,true)
                else
                    dropDecision = "waiting for approach alignment"
                end
            end

            local samplePhase = phase
            local checkSmallBomb = levelDrop and phase == "CRUISE" and not releaseDone
            if levelDrop and releaseDone and not releasePending() then
                return "Level release complete. Manual control."
            end
            if levelDrop and not releaseDone and (phase == "TURN" or phase == "CRUISE") then
                passedCloseToTarget = passedCloseToTarget or targetDistance <= 48
                if passedCloseToTarget and (targetDistance < 1 or (s.speed >= 20 and closingSpeed <= 0)) then
                    recover(s,"level approach missed")
                    checkSmallBomb = false
                end
            end
            if phase == "DIVE" then
                diveStartedAt = diveStartedAt or now
                local reserve = c.recoveryDistance + s.speed*c.controlDelay
                local endPoint = advance(s.pos,direction(s.track),reserve)
                local top = flat and c.targetY or corridorTop(map,s.pos,endPoint,c.aircraftRadius)
                local floor = top and (flat and flatFloor or top+c.aircraftDepth+c.clearanceMargin)+c.recoveryLoss+delayLoss
                desiredTrack = c.flightOnly and targetBearing or c.approachHeading
                desiredPitch = radarTarget and (radarPitch or 0) or -c.divePitch
                throttle = math.min(c.diveThrottle,cruisePower)
                dropFloor = floor
                if not floor or s.pos.y <= floor then
                    dropDecision = "pullout clearance limit"
                    recover(s,dropDecision,floor,floor and s.speed <= c.maxDiveSpeed)
                elseif s.speed > c.maxDiveSpeed or (not radarTarget and s.speed < c.minDiveSpeed) then
                    dropDecision = "dive speed limit"
                    recover(s,dropDecision)
                elseif (c.flightOnly and targetAvailable and (targetDistance < 1 or relativeClosingSpeed <= 0)) or
                    (not c.flightOnly and (beforeTarget <= 0 or math.abs(crossTrack) > c.approachWidth)) then
                    dropDecision = "approach missed"
                    recover(s,dropDecision,nil,true)
                elseif smallBombDrop then
                    checkSmallBomb = true
                elseif not c.flightOnly then
                    local hit, ticks = predict(map,s,rack,FACING[c.rack.facing])
                    if hit then
                        local miss = length(hit.x-route.target.x,hit.z-route.target.z)
                        if totalTicks % 5 == 0 or miss <= c.releaseTolerance then
                            print(("Impact %.1f %.1f %.1f, %.1f blocks off, %dt"):format(hit.x,hit.y,hit.z,miss,ticks))
                        end
                        if not releaseDone and miss <= c.releaseTolerance and
                            math.abs(signedAngle(c.approachHeading-s.track)) <= c.trackTolerance and
                            math.abs(s.roll) <= c.bankTolerance and s.pitch <= -c.divePitch*0.5 and s.vel.y < 0 then
                            startRelease()
                            recover(s,c.releaseEnabled and "released" or "dry-run release",floor)
                        end
                    end
                end
            end
            if checkSmallBomb and targetAvailable then
                c.sampleBombs = true
                local impactHeight = radarTarget and route.target.y or c.targetY+1
                -- Radar ship heights fluctuate slightly even while stationary.
                -- Anchor the history height until its accumulated change is
                -- meaningful, while predicting against the current height.
                if not deckProfile and (not predictionHeight or math.abs(predictionHeight-impactHeight) > 0.01) then
                    if predictionHeight and log and c.bombRecorder then
                        log(totalTicks,"PREDICTION",("History reset: surface Y %.17g to %.17g"):format(predictionHeight,impactHeight))
                    end
                    previousPrediction, oldestPrediction, predictionHeight = nil, nil, impactHeight
                end
                local hit, ticks, deckMotion
                dropDecision = "no predicted impact"
                if deckProfile then
                    deckMotion = c.simulateShipTravel and moving and shipMotion or nil
                    local crossing, reason = c.shipFootprint.newCrossing(deckProfile,radarSnapshot,now,deckMotion)
                    if crossing then
                        hit,ticks,deckInside = predictSmallBomb(s,nil,nil,crossing)
                        dropDecision = "no predicted deck crossing"
                    else
                        dropDecision = reason
                    end
                elseif not radarTarget or s.pos.y > impactHeight then
                    hit, ticks = predictSmallBomb(s,impactHeight)
                end
                if hit then
                    dropTime = ticks*TICK
                    local destination = route.target
                    if c.simulateShipTravel and moving then
                        local seconds = dropTime+math.max(0,now-radarTarget.sampledAt)/1000
                        projectedShip = {x=destination.x+shipMotion.vx*seconds,
                            z=destination.z+shipMotion.vz*seconds}
                        destination = projectedShip
                    end
                    local dx,dz = hit.x-destination.x,hit.z-destination.z
                    local miss = length(dx,dz)
                    if not formation and radarTarget and phase == "DIVE" and not deckProfile then
                        -- Positive bank turns towards the aircraft's right.
                        local right = direction(s.track+90)
                        local lateralMiss = dx*right.x+dz*right.z
                        local travel = length(hit.x-s.pos.x,hit.z-s.pos.z)
                        impactSteeringError = -math.deg(math.atan2(lateralMiss,math.max(25,travel)))
                    end
                    local reference, prediction = destination, hit
                    if c.simulateShipTravel then
                        -- Compare successive misses in the moving ship's frame.
                        reference, prediction = {x=0,z=0}, {x=dx,z=dz}
                    end
                    local nextMiss
                    if not deckProfile then
                        nextMiss = nextSmallBombMiss(reference,prediction,now,previousPrediction,oldestPrediction)
                        oldestPrediction, previousPrediction = previousPrediction, {x=prediction.x,z=prediction.z,at=now}
                    end
                    local nearPullout = dropFloor and s.pos.y+s.vel.y*math.max(TICK,gap) <= dropFloor
                    if radarTarget then
                        nearPullout = projectedPulloutMargin(s.pos.y,s.vel.y,flatFloor+c.recoveryLoss,
                            c.controlDelay,controlInterval) <= 0
                    end
                    local waitingForDiveTime = diveStartedAt and now-diveStartedAt < minimumDiveSeconds*1000
                    dropHit, dropMiss = hit,miss
                    closestPrediction = math.min(closestPrediction or miss,miss)
                    if totalTicks % 5 == 0 then
                        print(("Small Bomb predicted X %.1f Z %.1f (%.1f blocks off)"):format(hit.x,hit.z,miss))
                    end
                    if releaseDone then dropDecision = "already released"
                    elseif deckProfile and not deckInside then dropDecision = "outside ship deck"
                    elseif not deckProfile and miss > c.releaseTolerance then dropDecision = "outside impact tolerance"
                    -- The radar impact estimate already includes lateral miss.
                    -- Bearing error grows rapidly as the remaining range shrinks.
                    elseif not radarTarget and math.abs(targetError) > c.trackTolerance then dropDecision = "track error"
                    elseif math.abs(s.roll) > c.bankTolerance then dropDecision = "bank limit"
                    elseif levelDrop and stable < c.stableTicks then dropDecision = "level approach not stable"
                    elseif levelDrop and (math.abs(s.pitch) > 5 or math.abs(s.vel.y) > 3) then
                        dropDecision = "aircraft not level"
                    elseif not radarTarget and not levelDrop and s.pitch > -c.divePitch*0.5 then dropDecision = "pitch not steep enough"
                    elseif not levelDrop and s.vel.y >= 0 then dropDecision = "not descending"
                    elseif maximumReleaseY and s.pos.y > maximumReleaseY then
                        dropDecision = "above maximum release height"
                    elseif waitingForDiveTime and not nearPullout then
                        dropDecision = "waiting for minimum dive time"
                    elseif nextMiss and nextMiss < miss and not nearPullout then
                        dropDecision = "waiting for closer prediction"
                    else
                        startRelease()
                        if c.bombRecorder then
                            local sent = os.epoch("utc")
                            local recordPrediction = predictSmallBomb
                            local recordTarget = {x=route.target.x,y=impactHeight,z=route.target.z}
                            if deckProfile then
                                recordTarget = {x=destination.x,y=hit.y,z=destination.z}
                                recordPrediction = function(state, _, observe)
                                    local crossing = assert(c.shipFootprint.newCrossing(deckProfile,radarSnapshot,now,deckMotion))
                                    return predictSmallBomb(state,nil,observe,crossing)
                                end
                            end
                            local ok,err = pcall(c.bombRecorder.release,s,recordTarget,recordPrediction,sent)
                            if not ok then print("Bomb trace failed: "..tostring(err)) end
                            if log then
                                log(totalTicks,"PREDICTION",("%s at %.0f ms, next miss %s, near pullout %s")
                                    :format(virtualRelease and "Virtual release" or "Release",sent,
                                        nextMiss and ("%.3f"):format(nextMiss) or "unavailable",tostring(nearPullout)))
                            end
                        end
                        dropDecision = nearPullout and (waitingForDiveTime or (nextMiss and nextMiss < miss))
                            and "release pulse sent before pullout" or "release pulse sent"
                        if virtualRelease then
                            dropDecision = dropDecision:gsub("release pulse sent","dry-run release")
                        end
                        print(("%s predicted X %.1f Y %.1f Z %.1f, %.2fs, miss %.1f")
                            :format(virtualRelease and "DRY RUN" or "DROP",hit.x,hit.y,hit.z,ticks*TICK,miss))
                        if not levelDrop then
                            recover(s,virtualRelease and "Small Bomb dry-run release" or "Small Bomb release pulse sent",dropFloor)
                        end
                    end
                else
                    previousPrediction, oldestPrediction = nil, nil
                end
            else
                previousPrediction, oldestPrediction = nil, nil
                if checkSmallBomb then dropDecision = "radar target unavailable" end
            end
            if phase == "RECOVER" then
                if (flat or clearance >= c.clearanceMargin) and s.pos.y >= recoverHeight-c.altitudeTolerance
                    and s.vel.y >= 0 and math.abs(s.roll) <= c.bankTolerance and not releasePending() then
                    if not retryPending then
                        if not c.disposable then return "Recovery complete. Manual control." end
                        if departureAborted then return "Departure interrupted." end
                        if not releaseDone then return "Recovered without release." end
                        departureOrigin = s.pos
                        enter("DEPART")
                    elseif targetAvailable and s.speed >= c.minTurnSpeed then
                        retryPending, extendRange = false, targetDistance
                        approachSteering, holdApproachTrack = false, false
                        diveStartedAt, closestPrediction = nil, nil
                        previousPrediction, oldestPrediction, predictionHeight = nil, nil, nil
                        turnState = {}
                        enter("EXTEND")
                    end
                end
                if s.speed < 1 and math.abs(s.vel.y) < 1 then
                    stoppedSince = stoppedSince or now
                    if now-stoppedSince >= RECOVERY_STOPPED_MS then
                        return "Aircraft stopped moving during recovery. Manual control."
                    end
                else
                    stoppedSince = nil
                end
                if now-phaseStartedAt >= c.recoveryTimeout*1000 then return "Recovery timed out. Manual control." end
            end
            local quietRoll, slip, approachRudder
            if phase == "RECOVER" then
                desiredTrack, desiredPitch, throttle = recoverTrack, c.recoveryPitch, 15
            elseif phase == "DEPART" then
                if length(s.pos.x-departureOrigin.x,s.pos.z-departureOrigin.z) >= 500 then
                    return "Departure complete."
                end
                if now-phaseStartedAt >= 30000 then return "Departure timed out." end
                desiredPitch = clamp((recoverHeight-s.pos.y)*altitudeGain-s.vel.y*0.6,-c.climbPitch,climbLimit)
                bank = clamp(signedAngle(recoverTrack-s.track)*0.5,-c.bankTolerance,c.bankTolerance)
                if s.speed >= 20 then slip = signedAngle(s.track-s.yaw) end
            elseif not targetAvailable and phase ~= "DIVE" then
                approachRudder = 0
                holdApproachTrack, turnState = false, {}
            elseif phase == "TURN" or phase == "ALIGN" or phase == "CRUISE" or phase == "EXTEND" then
                local clearanceAuthority = clamp((clearance-c.clearanceMargin)/c.turnFloorMargin,0,1)
                local bankLimit = c.maxBank
                if phase == "EXTEND" then
                    desiredTrack, desiredPitch = signedAngle(targetBearing+180), altitudePitch
                end
                if approachSteering and math.abs(courseError) > COURSE_REACQUIRE_ERROR then
                    approachSteering, holdApproachTrack, turnState = false, false, {}
                    if log then log(totalTicks,"STEERING","reacquiring course with bank-and-pull") end
                end
                if approachSteering then
                    local reliableTrack = s.speed >= 20
                    if reliableTrack and closingSpeed > 0 and targetDistance <= 200 and not moving then
                        holdApproachTrack = sidewaysOffset <= 8 or (holdApproachTrack and sidewaysOffset < 10)
                    else
                        holdApproachTrack = false
                    end
                    approachRudder = 0
                    if moving and reliableTrack then
                        bank = clamp(steeringError*3,-20,20)*clearanceAuthority
                    elseif reliableTrack and not holdApproachTrack and math.abs(targetError) > 1 then
                        local gain = radarTarget and c.dryRun and c.trial and 1.5 or 0.75
                        bank = clamp(targetError*gain,-6,6)*clearanceAuthority
                        approachRudder = clamp(targetError*0.25,-2,2)*clearanceAuthority
                    end
                elseif link or phase == "EXTEND" then
                    bankLimit = math.min(65,c.maxBank)
                    local usingTrack = s.speed >= 20
                    local course = usingTrack and s.track or s.yaw
                    local stationaryApproach = radarTarget and phase == "TURN" and not moving
                    bank, quietRoll = coordinatedBank(turnState,signedAngle(desiredTrack-course),usingTrack,gap,s,bankLimit,stationaryApproach)
                    -- Match the north test at usable track speed while retaining altitude clearance limits.
                    bank = bank * math.min(clamp((s.speed-15)/5,0,1),clearanceAuthority)
                    if usingTrack then slip = signedAngle(s.track-s.yaw) end
                    if phase == "TURN" then
                        -- Keep the tested turn power ceiling.
                        if usingTrack then
                            throttle = math.min(8,cruisePower)
                        else
                            throttle = 15
                        end
                        if math.abs(bank) > 10 then desiredPitch = 0 end
                    end
                else
                    local authority = math.min(clamp((s.speed-c.minTurnSpeed)/5,0,1),clearanceAuthority)
                    bank = clamp(signedAngle(desiredTrack-s.track)*0.85,-bankLimit,bankLimit)*authority
                end
                if bank*s.roll > 0 then
                    pull = c.turnPull*clamp((math.min(math.abs(s.roll),math.abs(bank))-10)/(bankLimit-10),0,1)
                    if smallBombDrop and s.pitch > 12 then pull = 0 end
                end
            elseif phase == "DIVE" then
                if radarTarget then
                    approachRudder = 0
                    if targetAvailable then
                        local bankLimit = 7+5*clamp((s.pos.y-dropFloor)/20,0,1)
                        if impactSteeringError then
                            -- Roll level ahead of the pullout floor to give the
                            -- measured bank time to settle inside the release limit.
                            local authority = clamp((s.pos.y-dropFloor-5)/20,0,1)
                            -- Keep the radar bearing correction as the primary
                            -- alignment term. The impact estimate is an extra
                            -- bounded lead term, not a replacement for bearing.
                            local alignmentError = steeringError +
                                signedAngle(targetError-steeringError)*0.75 +
                                impactSteeringError*0.5
                            steeringError = signedAngle(alignmentError)
                            bank = clamp(steeringError*3,-bankLimit,bankLimit)*authority
                        elseif moving then
                            bank = clamp(steeringError*3,-bankLimit,bankLimit)
                        elseif math.abs(targetError) > 1 then
                            bank = clamp(targetError*0.75,-bankLimit,bankLimit)
                            approachRudder = clamp(targetError*0.4,-4,4)
                        end
                    end
                else
                    bank = clamp(signedAngle(desiredTrack-s.track)*0.5,-c.bankTolerance,c.bankTolerance)
                end
            else
                bank = clamp(signedAngle(desiredTrack-s.yaw)*0.5,-8,8)
            end
            local paceSpeed
            if entryAt and targetAvailable and (phase == "CLIMB" or phase == "TURN" or phase == "CRUISE") then
                local seconds = (entryAt-now)/1000
                local remaining = math.max(0,targetDistance-c.diveEntryDistance)
                local paceMin = math.max(30,c.minTurnSpeed)
                if phase == "CRUISE" then
                    -- Slow down farther out, but build speed for a valid dive entry.
                    local readiness = 1-clamp(remaining/c.diveEntryDistance,0,1)
                    paceMin = 30+readiness*math.max(0,c.minDiveSpeed-30)
                end
                if paceMin <= paceMax then
                    paceSpeed = seconds > 0 and clamp(remaining/seconds,paceMin,paceMax) or paceMax
                end
            elseif phase ~= "TAKEOFF" and phase ~= "RECOVER" and s.speed >= c.cruiseSpeed then
                throttle = 0
            end
            local surfaces, bearingFeedForward
            if c.attitude and targetAvailable
                and (not approachSteering or (c.coordinate and phase == "CRUISE"))
                and (phase == "TURN" or phase == "ALIGN" or phase == "CRUISE"
                    or (formation and phase == "CLIMB"))
                and targetDistance > c.diveEntryDistance
                and s.speed >= (attitudeStep and 20 or c.minTurnSpeed) and s.speed <= c.maxDiveSpeed
                and clearance >= c.clearanceMargin+c.turnFloorMargin and math.abs(desiredPitch) <= 25
                and gap > 0 and gap <= math.min(c.controlDelay,0.3) then
                attitudeStep = attitudeStep or c.attitude.new({projectedTurn=true,rolloutTaper=true,
                    maxBank=math.min(c.maxBank,70),maxTurnElevator=15,maxTurnRudder=0}).step
                -- Preserve the existing ground-track error when commanding the nose.
                local referenceTrack = c.coordinate and phase == "CRUISE" and targetBearing or desiredTrack
                local noseHeading = s.yaw+signedAngle(referenceTrack-s.track)
                local attitudePitch = phase == "TURN" and 0 or desiredPitch
                local attitudeMotion
                if c.coordinate and (phase == "TURN" or phase == "CRUISE") then
                    -- Feed the fixed-coordinate bearing rate into the quaternion controller.
                    -- heading(dx,dz) = atan2(-dx,dz), so d(heading)/dt follows this sign.
                    local bearingRate = math.deg((targetDZ*s.vel.x-targetDX*s.vel.z)
                        /(targetDX*targetDX+targetDZ*targetDZ))
                    if finite(bearingRate) then attitudeMotion = {headingRate=bearingRate} end
                end
                local reference = approachOrientation(noseHeading,attitudePitch)
                local measured, orientation = pcall(ship.getQuaternion)
                if measured then
                    local result,demand = attitudeStep({
                        orientation=orientation,angularVelocity=s.omega,velocity=s.vel,position=s.pos,
                    },reference,gap,attitudeMotion)
                    if result then
                        surfaces,bank,desiredPitch = result,demand.bank,attitudePitch
                        bearingFeedForward = attitudeMotion and attitudeMotion.headingRate
                        if formation and not fleetAttitudeEngaged then
                            fleetAttitudeEngaged = true
                            local message = "Fleet quaternion guidance engaged in " .. phase
                            if log then log(totalTicks,"STEERING",message) else print(message) end
                        end
                    end
                end
            end
            if surfaces then
                -- Match the flight test's speed hold and neutral rudder.
                local speedError = (paceSpeed or math.min(46.9,c.maxDiveSpeed))-s.speed
                local speedDemand = 10+speedError+attitudeSpeedTrim
                if (speedDemand < 15 or speedError < 0) and (speedDemand > 0 or speedError > 0) then
                    attitudeSpeedTrim = clamp(attitudeSpeedTrim+0.5*speedError*gap,-10,5)
                end
                throttle = clamp(10+speedError+attitudeSpeedTrim,0,15)
                approachRudder = 0
            else
                attitudeStep,attitudeSpeedTrim = nil,0
                if paceSpeed and not (phase == "TURN" and link and s.speed < 20) then
                    local limit = phase == "TURN" and link and 8 or 15
                    throttle = clamp(c.cruiseThrottle+c.throttleGain*(paceSpeed-s.speed),0,limit)
                end
            end
            local rudder, sentThrottle, lastSend
            if link then
                rudder, sentThrottle, lastSend = link.update(now,throttle,slip,approachRudder)
            end
            local localThrottle
            if not link then localThrottle = throttle end
            -- Try the reset during transit only, never during takeoff, dive, or pullout.
            local resetAt = (phase == "TURN" or phase == "CRUISE") and not releaseDone
                and clearance > c.clearanceMargin+c.turnFloorMargin and gap <= c.controlDelay and now or nil
            local left, right, up, down, resetStarted =
                setControls(c,s,bank,desiredPitch,localThrottle,pull,quietRoll,surfaces,elevator,resetAt)
            if resetStarted then
                local message = "Pitch-down reset: no nose-down response at forward speed"
                print(message)
                if log then log(totalTicks,"STEERING",message) end
            end
            if formation and phase == "DIVE" and not reportedDive then
                reportedDive = true
                if c.onDiveEntry then c.onDiveEntry(os.epoch("utc")) end
            end
            if log then
                log(totalTicks,samplePhase,dropDecision,{s=s,distance=targetDistance,error=targetError,floor=dropFloor,
                    hit=dropHit,flightTime=dropTime,projectedShip=projectedShip,miss=dropMiss,stable=entryStable or stable,clearance=clearance,gap=gap,
                    bank=bank,pitch=desiredPitch,left=left,right=right,up=up,down=down,rudder=rudder,
                     throttle=math.floor(clamp(throttle,0,15)+0.5),now=now,radar=radarSnapshot,
                     sentThrottle=sentThrottle,lastSend=lastSend,attempt=radarTarget and attempt or nil,
                     commandPhase=phase,steeringError=radarTarget and targetAvailable and steeringError or nil,
                    impactSteeringError=impactSteeringError,bearingFeedForward=bearingFeedForward,
                     footprintMode=deckProfile and "deck" or "point",deckInside=deckInside})
            end
            if totalTicks % 20 == 0 then
                print(("%s X %.0f Y %.0f Z %.0f spd %.1f vY %.1f track %.0f bank %.0f pitch %.0f clear %.0f")
                    :format(phase,s.pos.x,s.pos.y,s.pos.z,s.speed,s.vel.y,s.track,s.roll,s.pitch,clearance))
                if c.flightOnly and (phase == "TURN" or phase == "CRUISE" or phase == "DIVE") then
                    print(("Target bearing %.0f track %.0f error %.0f dist %.0f")
                        :format(targetBearing,s.track,targetError,targetDistance))
                end
                if link then
                    print(("Nose %.0f track %.0f bank cmd %+.0f rudder %+.1f thr %d")
                        :format(s.yaw,s.track,bank,rudder,math.floor(clamp(throttle,0,15)+0.5)))
                end
            end
            timer = os.startTimer(TICK)
        end
    end
end

local function climbFromAir(c)
    local out = c.outputs
    local duration = c.airStartSeconds or 5
    assert(AXES[c.forward], "Invalid aircraft forward axis")
    assert(finite(duration) and duration >= TICK and duration <= 60, "Set airStartSeconds between 0.05 and 60")
    assert(finite(c.climbPitch) and c.climbPitch > 0 and c.climbPitch <= 60, "Set a positive climbPitch")
    local sides = {left=true,right=true,top=true,bottom=true,front=true,back=true}
    assert(sides[out.throttle] and sides[out.pitchUp] and out.throttle ~= out.pitchUp
        and out.release ~= out.throttle and out.release ~= out.pitchUp, "Check throttle and pitch-up wiring")
    print(("Airborne climb for %.1f seconds. Press A or Ctrl+T to stop."):format(duration))
    local ok, err = pcall(function()
        local remaining = math.ceil(duration / TICK)
        while remaining > 0 do
            local s = telemetry(c)
            local pitch = c.pitchGain*(c.climbPitch-s.pitch) - c.pitchDamping*s.pitchRate
            redstone.setAnalogOutput(out.pitchUp,math.floor(clamp(pitch,0,15)+0.5))
            redstone.setAnalogOutput(out.throttle,15)
            local timer = os.startTimer(TICK)
            while true do
                local event, value = os.pullEventRaw()
                if event == "terminate" or (event == "char" and value:lower() == "a") then return end
                if event == "timer" and value == timer then break end
            end
            remaining = remaining - 1
        end
    end)
    redstone.setAnalogOutput(out.pitchUp,0)
    redstone.setAnalogOutput(out.throttle,0)
    if not ok then error(err,0) end
    print("Manual control.")
end

local function testTurn(c, side)
    assert(side == "left" or side == "right", "Usage: autoPilotF6F turn left|right")
    assert(c.outputs.throttle, "Local turn test requires a dedicated throttle output")
        local start = telemetry(c)
    local minSpeed = c.minTurnSpeed or 3
    assert(start.speed >= minSpeed, ("Reach %.0f blocks/s before starting the turn"):format(minSpeed))
    local target = start.track + (side == "right" and 90 or -90)
    local stable = 0
    local ok, result = pcall(function()
        for tick = 1, 300 do
            local s = telemetry(c)
            local errorDeg = signedAngle(target-s.track)
            local bank = clamp(errorDeg*1.15,-c.maxBank,c.maxBank)
            local pull = 0
            if bank*s.roll > 0 then
                pull = c.turnPull*clamp((math.min(math.abs(s.roll),math.abs(bank))-10)/(c.maxBank-10),0,1)
            end
            local pitch = clamp((start.pos.y-s.pos.y)*0.35-s.vel.y*0.6,-c.climbPitch,c.climbPitch)
            if math.abs(errorDeg) <= 6 and math.abs(s.roll) <= 8 then stable = stable+1 else stable = 0 end
            if stable >= 8 then return "Turn complete" end
            if s.speed < math.max(minSpeed,start.speed*0.65) then return "Turn stopped at the speed floor" end
            if tick % 20 == 1 then
                print(("Track error %.0f, bank %.0f, speed %.1f, altitude change %+.1f")
                    :format(errorDeg,s.roll,s.speed,s.pos.y-start.pos.y))
            end
            setControls(c,s,bank,pitch,15,pull)
            local timer = os.startTimer(TICK)
            while true do
                local event, value = os.pullEventRaw()
                if event == "terminate" or (event == "char" and value:lower() == "a") then return "Turn stopped" end
                if event == "timer" and value == timer then break end
            end
        end
        return "Turn timed out after 15 seconds"
    end)
    for _, name in ipairs({"rollLeft","rollRight","pitchUp","pitchDown","throttle"}) do
        redstone.setAnalogOutput(c.outputs[name],0)
    end
    if not ok then error(result,0) end
    print(result .. ". Manual control.")
end

local function recordFlight(c, duration)
    local seconds = duration == nil and 60 or tonumber(duration)
    assert(finite(seconds) and seconds >= 1 and seconds <= 600, "Usage: autoPilotF6F record [1-600 seconds]")
    local epoch = os.epoch("utc")
    local name = "f6f_manual_flight_" .. epoch .. ".csv"
    local file = assert(fs.open(name,"w"))
    local start = os.clock()
    local ok, err = pcall(function()
        file.writeLine("time,x,y,z,vx,vy,vz,speed,track,yaw,pitch,roll,omega_x,omega_y,omega_z")
        print("Recording to " .. name .. ". Press Ctrl+T to finish early.")
        while os.clock()-start < seconds do
            local s = telemetry(c)
            file.writeLine(("%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.5f,%.5f,%.5f")
                :format(os.clock()-start,s.pos.x,s.pos.y,s.pos.z,s.vel.x,s.vel.y,s.vel.z,s.speed,
                    s.track,s.yaw,s.pitch,s.roll,s.omega.x,s.omega.y,s.omega.z))
            local timer = os.startTimer(TICK)
            while true do
                local event, value = os.pullEventRaw()
                if event == "terminate" then return end
                if event == "timer" and value == timer then break end
            end
        end
    end)
    file.close()
    if not ok then error(err,0) end
    print("Saved " .. name)
end

local function configureSteepDive(c, radar)
    c.smallBombLevelDrop = false
    c.smallBombRecoveryHeight = c.approachHeight
    c.approachHeight, c.diveEntryDistance, c.divePitch = 142, 195, 35
    c.recoveryLoss, c.smallBombMinimumDiveSeconds, c.smallBombMaximumReleaseHeight = 30, 2.5, 100
    if radar then
        c.climbPitch = RADAR_MAX_CLIMB_PITCH
        c.recoveryLoss, c.smallBombMinimumDiveSeconds, c.smallBombMaximumReleaseHeight = 25, 0, nil
    end
end

local function main(mode, side, dropProfile, diveStyle, extra)
    local production = type(mode) == "table" and mode.coordinate and mode
    if production then mode = "dry-run" end
    local trial = mode == "trial"
    if trial then
        assert((side == nil or type(side) == "string" and side:match("^%d+$")) and dropProfile == nil,
            "Usage: autoPilotF6F trial [ship-id]")
        mode,side = side or "dry-run",side and "dry-run" or nil
    end
    local radarShipId, dryRun
    if type(mode) == "string" and mode:match("^%d+$") then
        assert((side == nil or side == "dry-run") and dropProfile == nil, "Usage: autoPilotF6F <ship-id> [dry-run]")
        radarShipId = decimalShipId(mode)
        dryRun = side == "dry-run"
    elseif mode == "dry-run" then
        assert(side == nil,"Usage: autoPilotF6F dry-run")
        dryRun = true
    end
    if mode == nil or radarShipId or dryRun then
        mode, side, dropProfile, diveStyle = "mission", "drop", "dive", "steep"
    end
    assert(mode == "climb" or mode == "turn" or mode == "record" or mode == "mission" or mode == "survey" or mode == "inspect" or mode == "clearcache",
        "Usage: autoPilotF6F [dry-run|<ship-id> [dry-run]|climb|turn left|turn right|record seconds|mission [drop [dive [steep]]]|survey|inspect|clearcache]\n"
        .. "With no arguments, runs mission drop dive steep.")
    local smallBombDrop = mode == "mission" and side == "drop"
    local steepDive = smallBombDrop and dropProfile == "dive" and diveStyle == "steep"
    if mode == "mission" then
        assert((side == nil or smallBombDrop) and (dropProfile == nil or (smallBombDrop and dropProfile == "dive"))
            and (diveStyle == nil or steepDive) and extra == nil,"Usage: autoPilotF6F mission [drop [dive [steep]]]")
    end
    if mode == "clearcache" then
        if fs.exists(CACHE_ROOT) then fs.delete(CACHE_ROOT) end
        print("F6F terrain cache cleared")
        return
    end
    assert(ship,"Run on the onboard F6F computer with CC:VS")
    local programDir = production and assert(production.programDir,"Missing onboard program directory")
        or fs.getDir(shell.getRunningProgram())
    local path = fs.combine(programDir,"autoPilotF6F.config.lua")
    local c = assert(loadfile(path))()
    if dryRun then
        c.dryRun, c.releaseEnabled = true, false
        c.trial = trial
    end
    if dropProfile == "dive" and smallBombDrop then c.smallBombLevelDrop = false end
    if steepDive then configureSteepDive(c,radarShipId or production) end
    if production then
        local point = production.coordinate
        assert(finite(point.x) and finite(point.y) and finite(point.z), "Invalid coordinate")
        c.coordinate = point
        c.targetX, c.targetY, c.targetZ = math.floor(point.x), point.y-1, math.floor(point.z)
        c.flightOnly, c.flatTerrainMode = true, true
        dryRun = production.dryRun == true
        c.dryRun, c.releaseEnabled = dryRun, not dryRun
        c.freshPaste = not production.existing
        c.disposable = c.freshPaste and (not dryRun or production.testDeparture == true)
        if c.freshPaste then c.approachHeading = production.heading end
        if production.formation then
            assert(c.freshPaste,"Formation requires a pasted aircraft")
            c.formation, c.onDiveEntry = production.formation, production.onDiveEntry
        end
    end
    if c.forward == "+x" and type(ship.getQuaternion) == "function" then
        local module = fs.combine(programDir,"f6fAttitude.lua")
        local chunk = fs.exists(module) and loadfile(module)
        if chunk then
            local ok, module = pcall(chunk)
            if ok and type(module) == "table" and type(module.new) == "function" then c.attitude = module end
        end
    end
    if mode == "climb" then return climbFromAir(c) end
    if mode == "turn" then return testTurn(c,side) end
    if mode == "record" then return recordFlight(c,side) end
    assert(commands,"This mode requires the onboard Command Computer")
    if mode == "inspect" then
        assert(AXES[c.forward],"Invalid aircraft forward axis")
        local s = telemetry(c)
        local x,y,z = commands.getBlockPosition()
        print(("Ship centre %.1f %.1f %.1f  Heading %.1f  Pitch %.1f  Bank %.1f  Speed %.1f")
            :format(s.pos.x,s.pos.y,s.pos.z,s.yaw,s.pitch,s.roll,s.speed))
        print(("Command Computer in shipyard: %d %d %d"):format(x,y,z))
        return
    end
    validate(c,mode == "survey")
    if mode ~= "survey" and not c.outputs.throttle then
        assert((production and production.link) or (not production and c.remoteComputer ~= nil),
            "This output configuration requires the tail throttle controller")
    end
    if smallBombDrop then
        assert(c.flightOnly and c.flatTerrainMode,"Small Bomb drop expects the flat direct-flight configuration")
    end
    if mode ~= "survey" and c.releaseEnabled then
        assert(type(c.rack.block) == "string" and c.rack.block:match("^[%w_.-]+:[%w_./-]+$"),
            "Set rack.block to the Warium bomb block registry ID")
    end
    local radar, radarTarget
    if radarShipId then
        c.simulateShipTravel = true
        if c.radarShipDecks ~= nil then
            assert(type(c.radarShipDecks) == "table", "radarShipDecks must be keyed by decimal ship ID strings")
            local deck = c.radarShipDecks[radarShipId]
            if deck ~= nil then
                local module = fs.combine(programDir,"f6fShipFootprint.lua")
                c.shipFootprint = assert(loadfile(module))()
                local valid, reason = c.shipFootprint.validateProfile(deck)
                assert(valid, "Invalid radar deck for ship " .. radarShipId .. ": " .. tostring(reason))
            end
        end
        assert(decimalShipId(ship.getId()) ~= radarShipId, "Cannot track the F6F's own ship ID")
        radar = assert(peripheral.find("sp_radar"), "No SomePeripherals radar attached")
        radarTarget = {id=radarShipId}
        local problem = scanRadarTarget(radar,radarTarget)
        assert(not problem, "Ship " .. radarShipId .. ": " .. tostring(problem))
        assert(os.epoch("utc")-radarTarget.sampledAt < RADAR_FIX_MAX_AGE_MS, "Initial radar fix expired")
    elseif production then
        radarTarget = {fixed=true,position=c.coordinate}
    end
    if mode ~= "survey" then clearOutputs(c) end
    local link, log, closeLog, logStart
    local ok, message = pcall(function()
        if smallBombDrop then
            local requireLog = dryRun and not production
            log, closeLog, logStart = openDropLog(dryRun,requireLog)
            if requireLog then assert(log,"Dry run requires a writable flight log") end
            if dryRun and log then
                log(0,"START",(radarShipId and "Radar" or "Fixed-coordinate") .. " dry run. Release output disabled.")
                if trial then log(0,"START","Trial controller: radar_pd") end
            end
            if log then
                local target = radarTarget and radarTarget.position or {x=c.targetX+0.5,y=c.targetY+1,z=c.targetZ+0.5}
                log(0,"START",("%s drop, target X %.1f Z %.1f, impact surface Y %.0f, tolerance %.1f blocks")
                    :format(steepDive and "Steep dive" or (c.smallBombLevelDrop and "Level" or "Dive"),
                        target.x,target.z,target.y,c.releaseTolerance))
                if production then
                    log(0,"START",("Stationary ship profile at X %.5f Y %.5f Z %.5f"):format(target.x,target.y,target.z))
                elseif radarTarget then
                    log(0,"START","Radar ship travel prediction enabled")
                    local deck = c.radarShipDecks and c.radarShipDecks[radarTarget.id]
                    if deck then
                        log(0,"START",("Radar deck ship %s, minX %.17g, maxX %.17g, minZ %.17g, maxZ %.17g, deckY %.17g")
                            :format(radarTarget.id,deck.minX,deck.maxX,deck.minZ,deck.maxZ,deck.deckY))
                    end
                    log(0,"RADAR",("Ship %s acquired X %.3f Y %.3f Z %.3f, climb cap %d degrees, configured surface Y %.3f")
                        :format(radarTarget.id,target.x,target.y,target.z,c.climbPitch,c.targetY+1))
                end
                if steepDive then
                    local pitch = radarTarget and ("LOS plus %d degrees, limited to level"):format(RADAR_DIVE_OFFSET)
                        or ("-%d"):format(c.divePitch)
                    local releaseHeight = c.smallBombMaximumReleaseHeight and tostring(c.smallBombMaximumReleaseHeight) or "none"
                    log(0,"START",("Approach height %d, dive entry %d, pitch %s, minimum dive %.1fs, recovery height %d, max release height above surface %s, pullout allowance %d")
                        :format(c.approachHeight,c.diveEntryDistance,pitch,c.smallBombMinimumDiveSeconds,
                            c.smallBombRecoveryHeight,releaseHeight,c.recoveryLoss))
                end
            end
        end
        if c.formation and not c.attitude then
            local warning = "Fleet quaternion guidance unavailable; using fallback steering"
            if log then log(0,"START",warning) else print(warning) end
        end
        local start = telemetry(c)
        local route = routeFor(c,start.pos,start.track)
        local flat = c.flatTerrainMode and mode ~= "survey"
        local survey, map, altitude
        if flat then
            survey={stats={started=os.epoch("utc"),scanned=0,cached=0}}
            map={}
            altitude=c.targetY+c.approachHeight
            assert(altitude > c.targetY+c.flatMinimumAboveTarget+c.aircraftDepth+c.recoveryLoss,
                "Approach altitude must exceed flat floor and recovery reserve")
            print(("FLAT MODE: obstacle detection OFF. Assumed surface Y %.0f, minimum underside Y %.0f")
                :format(c.targetY,c.targetY+c.flatMinimumAboveTarget))
            print(("Approach Y %.0f. Verify the runway and route are clear."):format(altitude))
        else
            survey=surveyCache(c)
            print("Terrain cache may be stale after world changes; use clearcache to refresh.")
            print("Sampling route and scanning initial flight corridor...")
            local highest=initialSurvey(c,route,survey)
            map=survey.map
            local targetY=columnTop(map,c.targetX,c.targetZ)
            assert(finite(targetY),"The target column has no surveyed surface")
            altitude=math.max(math.max(targetY,c.targetY or targetY)+c.approachHeight,
                highest+c.surveyEstimateMargin+c.aircraftDepth)
            assert(altitude+c.altitudeTolerance < c.maxY, "Estimated approach altitude exceeds the survey ceiling")
            print(("Target Y %d, sampled max Y %d, estimated approach Y %.1f (obstacles may be missed)")
                :format(targetY,highest,altitude))
            if mode == "survey" then return "Initial survey complete; cache saved" end
        end
        local rack
        if not c.flightOnly then
            local x,y,z = commands.getBlockPosition()
            rack = {x=x+c.rack.x,y=y+c.rack.y,z=z+c.rack.z}
            verifyRack(c,rack)
        end
        if c.releaseEnabled and not production then
            print("Type RELEASE to start the enabled test pass.")
            if read() ~= "RELEASE" then return "Start cancelled" end
            if rack then verifyRack(c,rack) end
        end
        if production then link = production.link end
        local current = telemetry(c)
        route = routeFor(c,current.pos,current.track)
        local groundStart
        if flat then
            groundStart=not c.freshPaste and current.speed < 3 and math.abs(current.vel.y) < 1
            if not groundStart and not c.freshPaste then
                assert(current.pos.y-c.aircraftDepth > c.targetY+c.flatMinimumAboveTarget,
                    "Airborne start is below the flat-mode altitude floor")
            end
        else
            local lookahead=advance(current.pos,direction(current.track),current.speed*c.controlDelay)
            for _,cell in ipairs(survey.needed(current.pos,lookahead,c.aircraftRadius)) do
                survey.scan(cell.x,cell.z)
            end
            current=telemetry(c)
            lookahead=advance(current.pos,direction(current.track),current.speed*c.controlDelay)
            local initialTop=corridorTop(map,current.pos,lookahead,c.aircraftRadius)
            assert(initialTop, "Initial flight corridor is unsurveyed; retry when the aircraft is stationary")
            local clearance=current.pos.y-c.aircraftDepth-initialTop
            groundStart=clearance <= c.clearanceMargin and current.speed < 3 and math.abs(current.vel.y) < 1
            assert(groundStart or clearance > c.clearanceMargin,
                "Aircraft moving too low over terrain for an airborne start")
        end
        if groundStart then print("Ground start: verify runway ahead is clear.") end
        if production then
            if groundStart then
                c.onAirborne = production.onAirborne
                production.onTakeoff()
            else
                production.onAirborne()
            end
        end
        route=routeFor(c,current.pos,current.track)
        print("Press A to abort and recover. Ctrl+T returns manual control immediately.")
        print(groundStart and "TAKEOFF" or "CLIMB")
        if smallBombDrop then
            if radarShipId then
                print(("Small Bomb test: %s output, tracking ship %s"):format(c.outputs.release,radarTarget.id))
            else
                print(("Small Bomb test: %s output, flat impact surface Y %.0f"):format(c.outputs.release,c.targetY+1))
            end
        end
        if c.remoteComputer ~= nil and not production then
            link = remoteLink(c.remoteComputer)
            print("Remote throttle and rudder on ROM " .. c.remoteComputer)
        end
        local message
        local module = fs.combine(programDir,"f6fBombTelemetry.lua")
        if smallBombDrop and not dryRun and logStart and peripheral and parallel
            and (not production or fs.exists(module)) then
            local file = ("f6f_bomb_%d.csv"):format(logStart)
            local ready,recorder,problem = pcall(function()
                local sensor = radar or peripheral.find("sp_radar")
                if not sensor or not sensor.scanForEntities then return nil,"entity radar unavailable" end
                return assert(loadfile(module))().open(file,sensor)
            end)
            if ready and recorder then
                c.bombRecorder = recorder
                print("Bomb trace: "..file)
            else
                print("Bomb trace off: "..tostring(problem or recorder))
            end
        end
        local function bombWorker()
            while true do
                sleep(TICK)
                if c.sampleBombs then
                    local ok,active,problem = pcall(c.bombRecorder.scan)
                    if not ok or not active then
                        if not ok or problem then print("Bomb scan stopped: "..tostring(problem or active)) end
                        -- Only the flight coroutine may finish waitForAny.
                        while true do sleep(1) end
                    end
                end
            end
        end
        local function scanner()
            while true do
                local ok,err=pcall(function()
                    local s=telemetry(c)
                    local forward=advance(s.pos,direction(s.track),math.max(32,s.speed*c.surveyLookaheadSeconds))
                    local todo=survey.needed(s.pos,forward,c.aircraftRadius)
                    if #todo==0 and c.flightOnly then
                        local dx,dz=route.target.x-s.pos.x,route.target.z-s.pos.z
                        local bearing=length(dx,dz)>0.01 and heading(dx,dz) or s.track
                        local finish=advance(route.target,direction(bearing),c.recoveryDistance+c.maxDiveSpeed*c.controlDelay)
                        todo=survey.needed(s.pos,finish,c.aircraftRadius)
                    elseif #todo==0 then todo=survey.needed(route.entry,route.recovery,c.aircraftRadius) end
                    if #todo==0 and not c.flightOnly then todo=survey.needed(route.align,route.entry,c.aircraftRadius) end
                    if #todo>0 then survey.scan(todo[1].x,todo[1].z) end
                end)
                if not ok then
                    survey.stats.error=tostring(err)
                    print("Terrain scan failed: " .. survey.stats.error)
                    while true do sleep(1) end
                end
                sleep(TICK)
            end
        end
        local ok,err=pcall(function()
            if flat then
                local workers = {function()
                    message=runFlight(c,route,map,rack,altitude,survey,groundStart,link,smallBombDrop,log,radarTarget)
                end}
                local function updateTarget()
                    while true do
                        sleep(RADAR_SCAN_INTERVAL)
                        local wasAvailable = radarTarget.available
                        local problem = scanRadarTarget(radar,radarTarget)
                        if log then
                            if not problem then
                                local pos = radarTarget.position
                                local format = c.bombRecorder and "Ship %s %s X %.9f Y %.17f Z %.9f"
                                    or "Ship %s %s X %.3f Y %.3f Z %.3f"
                                log(nil,"RADAR",format:format(radarTarget.id,
                                    wasAvailable and "sample" or "reacquired",pos.x,pos.y,pos.z))
                            elseif wasAvailable then
                                log(nil,"RADAR",("Ship %s lost: %s"):format(radarTarget.id,problem))
                            end
                        end
                    end
                end
                if radarShipId then workers[#workers+1] = updateTarget end
                if c.bombRecorder then workers[#workers+1] = bombWorker end
                if #workers == 1 then workers[1]() else parallel.waitForAny((table.unpack or unpack)(workers)) end
            else
                parallel.waitForAny(function() message=runFlight(c,route,map,rack,altitude,survey,groundStart,link) end,scanner)
            end
        end)
        if not flat then survey.cleanup() end
        local elapsed=math.max(0.001,(os.epoch("utc")-survey.stats.started)/1000)
        print(("Terrain scans %d, cached %d, elapsed %.1fs, max control gap %.2fs")
            :format(survey.stats.scanned,survey.stats.cached,elapsed,survey.stats.maxControlGap or 0))
        if not ok then error(err,0) end
        return message
    end)
    if mode ~= "survey" then clearOutputs(c) end
    if link then link.close() end
    local logged, logError = true, nil
    if log then logged, logError = pcall(log,nil,ok and "END" or "ERROR",message) end
    if closeLog then closeLog() end
    if c.bombRecorder then
        if ok and message == "Recovery complete. Manual control." and c.bombRecorder.pending() then
            print("Manual control. Finishing bomb trace.")
            local success,why = pcall(function()
                while c.bombRecorder.pending() and c.bombRecorder.scan() do sleep(TICK) end
            end)
            if not success then print("Bomb scan stopped: "..tostring(why)) end
        end
        local closed,why = c.bombRecorder.close()
        if not closed then print("Bomb trace close failed: "..tostring(why)) end
    end
    if not ok then error(message,0) end
    if not logged then error(logError,0) end
    print(message)
    if production then production.onComplete(message) end
end

main(...)
