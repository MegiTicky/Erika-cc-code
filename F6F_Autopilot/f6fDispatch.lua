-- Edit these settings on the ground Command Computer.
local cfg = {
    dimension = "minecraft:overworld",
    teams = {Blue=true, Red=true},
    schematic = "Aircraft_F6F_autobomber_system.vschem",
    spawnY = 150,
    spawnRadius = 800,
    area = {minX=3300,maxX=6600,minZ=4700,maxZ=7900},
    pasteYawOffset = 0, -- Stable system schematic test orientation.
    validatedSchematic = true,
    releaseEnabled = true,
    fleetLaneSpacing = 48, -- Blocks; verify schematic envelope and measured drift in game.
    fleetLaneHalfWidth = 7,
}

local mode, argument, shipArgument = ...
local fleet = type(mode) == "table" and mode.fleet and mode
if fleet then mode = nil end
local root = fleet and fleet.root or fs.getDir(shell.getRunningProgram())
local service = assert(loadfile(fs.combine(root,"f6fService.lua")))()
local existing = mode == "existing" and service.id(argument)
local testShip = mode == "spawn-test" and argument == "target" and service.id(shipArgument)
assert(mode ~= "spawn-test" or not argument or argument == "flight" or testShip,
    "Usage: f6fDispatch spawn-test [flight | target <ship-id>]")
local testFlight = mode == "spawn-test" and (argument == "flight" or testShip)
assert(not mode or mode == "validate" or mode == "spawn-test" or existing,
    "Usage: f6fDispatch [validate | spawn-test [flight] | existing <ship-id>]")
assert(commands,"Run on the ground Command Computer")
assert(cfg.dimension:match("^[%w_.-]+:[%w_./-]+$") and cfg.schematic:match("^[%w_.%-]+%.vschem$"),
    "Invalid dimension or server schematic name")
local area = cfg.area
local worldLimit = 29999000
local function inArea(x,z,margin)
    return area and service.number(x,area.minX+margin,area.maxX-margin)
        and service.number(z,area.minZ+margin,area.maxZ-margin)
end
local configured = type(area) == "table"
    and service.number(area.minX,-worldLimit,worldLimit) and service.number(area.maxX,area.minX,worldLimit)
    and service.number(area.minZ,-worldLimit,worldLimit) and service.number(area.maxZ,area.minZ,worldLimit)
    and service.number(cfg.spawnY,-40,295) and cfg.spawnY%1 == 0
    and service.number(cfg.spawnRadius,400,2500)
local spawnReady = cfg.validatedSchematic and service.number(cfg.pasteYawOffset,-360,360)
local calibrationMessage = "Automatic spawn needs a verified test paste. Set pasteYawOffset and validatedSchematic in f6fDispatch.lua, or start with existing <ship-id>."
if mode == "validate" then
    assert(configured,"Check the settings at the top of f6fDispatch.lua")
    print(("Dispatcher configured for radius %d, spawn Y %d"):format(cfg.spawnRadius,cfg.spawnY))
    if not spawnReady then print(calibrationMessage) end
    return
end
assert(configured,"Check the settings at the top of f6fDispatch.lua")
if not existing and not spawnReady then print(calibrationMessage) end
local radar = peripheral.find("sp_radar")
local objectives = {use="f6f_spy",confirm="f6f_go",cancel="f6f_cancel"}
local item = [[minecraft:spyglass{display:{Name:'{"text":"F6F Spotter","italic":false}'},f6f_spotter:1b}]]
local stateFile = "/f6f-dispatch.state"
local heartbeatTimeout = 10000
local job, sessions, cleanup, batch = nil, {}, {}, nil
local fleetGap, fleetDisplacement = 3000,120
local fleetRegisterTimeout, fleetStartTimeout = 30000,30000
local dim = "execute in " .. cfg.dimension .. " run "
local function run(command) return commands.exec(dim .. command) end
local function tell(player,message)
    if player then commands.exec("tellraw "..player.." "..textutils.serializeJSON(message)) end
end

local function save()
    local tmp = stateFile..".new"
    local file = assert(fs.open(tmp,"w"))
    file.write(textutils.serialize({active=not batch and job or false,cleanup=cleanup,batch=batch}))
    file.close()
    local previous = stateFile..".prev"
    if fs.exists(previous) then fs.delete(previous) end
    if fs.exists(stateFile) then fs.move(stateFile,previous) end
    fs.move(tmp,stateFile)
end

local found = fs.exists(stateFile) and stateFile or stateFile..".prev"
if fs.exists(found) then
    local file = assert(fs.open(found,"r"))
    local saved = textutils.unserialize(file.readAll())
    file.close()
    if type(saved) == "table" and type(saved.cleanup) == "table" then
        batch, cleanup, saved = saved.batch, saved.cleanup, saved.active
    end
    assert(saved == false or type(saved) == "table" and type(saved.chunks) == "table"
        and type(saved.id) == "string" and saved.id:match("^f6f_%d+$"),"Invalid dispatcher journal")
    job = saved or nil
end
assert(not batch or fleet, "A fleet is pending; run f6fDispatchFleet resume")
assert(not fleet or not job, "Finish the existing single-aircraft dispatch first")

local function fleetLog(event, member, value)
    local line = ('%.0f,%s,%s,"%s"'):format(service.now(),event,member and member.id or "",
        (tostring(value or ""):gsub('"','""'):gsub('[\r\n]',' ')))
    print(line)
    local file = fs.open("/"..batch.id.."_fleet.csv","a")
    if file then file.writeLine(line); file.close() end
end

local function stopPastes(reason)
    if not batch or batch.stopped or batch.next > #batch.jobs then return end
    batch.stopped = true
    fleetLog("launch_stop",nil,reason)
    save()
end

local function setPhase(phase)
    job.phase = phase
    save()
    if batch then fleetLog("phase",job,phase) end
end

local function releaseTickets(tickets,keep)
    for key,chunk in pairs(tickets) do
        if not keep[key] then
            local nextOwner
            if batch then
                for _,member in ipairs(batch.jobs) do
                    if member.phase ~= "retired" and member.keep and member.keep[key] then
                        nextOwner = member
                        break
                    end
                end
            end
            local pos = ("%d %d"):format(chunk.x,chunk.z)
            if nextOwner then
                nextOwner.chunks[key],tickets[key] = chunk,nil
                save()
            else
                local loaded,lines = run("forceload query "..pos)
                local absent = not loaded and type(lines) == "table"
                    and table.concat(lines," "):find("is not marked for force loading",1,true)
                if absent or run("forceload remove "..pos) then
                    tickets[key] = nil
                    save()
                end
            end
        end
    end
end

local function leaseAround(x,z)
    local keep = {}
    local cx,cz = math.floor(x/16)*16,math.floor(z/16)*16
    for dx=-32,32,16 do
        for dz=-32,32,16 do
            local tx,tz = cx+dx,cz+dz
            local key = tx..":"..tz
            keep[key] = true
            local pos = ("%d %d"):format(tx,tz)
            if not job.chunks[key] then
                for _,pending in pairs(cleanup) do
                    if pending.chunks[key] then
                        job.chunks[key], pending.chunks[key] = pending.chunks[key], nil
                        save()
                        break
                    end
                end
                if not run("forceload query "..pos) then
                    job.chunks[key] = {x=tx,z=tz}
                    save()
                    assert(run("forceload add "..pos),"Could not force-load chunk "..pos)
                end
            end
        end
    end
    if batch then job.keep = keep end
    releaseTickets(job.chunks,keep)
end

local function nearby(x,z,distance)
    local result = {}
    if not radar then return result end
    local ships = assert(radar.scanForShips(9999),"Radar scan failed")
    for _,candidate in ipairs(ships) do
        local id,p = service.id(candidate.id),candidate.pos
        if id and p and (p.x-x)^2+(p.z-z)^2 <= distance^2 then result[id] = p end
    end
    return result
end

local function testPosition()
    local x,y,z = commands.getBlockPosition()
    y = y+10
    local block = commands.getBlockInfo(x,y,z,cfg.dimension)
    assert(block and (block.name == "minecraft:air" or block.name == "minecraft:cave_air"
        or block.name == "minecraft:void_air"),"Clear the block 10 above the computer before testing")
    return x,y,z
end

local function showFeedback(command)
    local ok,lines = run(command)
    print(("%s -> %s"):format(command,ok and "ok" or "FAILED"))
    if type(lines) == "table" then
        for _,line in ipairs(lines) do print("  "..tostring(line)) end
    elseif lines ~= nil then
        print("  "..tostring(lines))
    end
    return ok
end

if mode == "spawn-test" and not testFlight then
    assert(not job,"Wait for the active F6F request to finish")
    assert(radar,"Connect an sp_radar to confirm the test paste")
    local x,y,z = testPosition()
    local baseline = nearby(x,z,48)
    local name = "f6f_test_"..service.now()
    print(("Test paste %s at %d %d %d"):format(name,x,y,z))
    showFeedback("vmod schem load-from-sever "..cfg.schematic)
    showFeedback(("vmod schem place %d %d %d (0 0 0) %s"):format(x,y,z,name))
    local deadline = service.now()+12000
    repeat
        sleep(0.25)
        local candidates = nearby(x,z,48)
        for id in pairs(baseline) do candidates[id] = nil end
        local id,pos = next(candidates)
        if id and not next(candidates,id) and math.abs(pos.y-y) <= 24 then
            print(("Radar confirmed ship %s at %.1f %.1f %.1f"):format(id,pos.x,pos.y,pos.z))
            return
        end
    until service.now() >= deadline
    print("Radar did not confirm a single new ship. Check the command output above.")
    return
end

local function reportedPosition(id)
    local fields = service.get("ships.s"..id..".position")
    if not fields or #fields ~= 4 then return end
    local now = service.now()
    local x,y,z = tonumber(fields[2]),tonumber(fields[3]),tonumber(fields[4])
    local timestamp = tonumber(fields[1])
    if not service.number(timestamp,0,now) then return end
    if timestamp >= now-2000 and service.number(x,-worldLimit,worldLimit)
        and service.number(y,-2048,2047) and service.number(z,-worldLimit,worldLimit) then
        return {x=x,y=y,z=z},timestamp
    end
    return nil,timestamp
end

local function spawnClear(x,y,z)
    for dx=-16,8,8 do
        for dz=-16,8,8 do
            local blocks = commands.getBlockInfos(x+dx,y-24,z+dz,x+dx+7,y+15,z+dz+7,cfg.dimension)
            if type(blocks) ~= "table" or #blocks ~= 2560 then return false end
            for _,block in ipairs(blocks) do
                if block.name ~= "minecraft:air" and block.name ~= "minecraft:cave_air"
                    and block.name ~= "minecraft:void_air" then return false end
            end
        end
    end
    return true
end

local function assign(phase)
    local target = job.target
    local source = job.testFlight and "test" or job.existing and "existing"
        or job.releaseEnabled == false and "pasted-dry" or "pasted"
    local fields = {service.version,job.id,job.expiry,
        ("%.5f"):format(target.x),("%.5f"):format(target.y),("%.5f"):format(target.z),
        ("%.5f"):format(job.heading),phase,source}
    if batch then
        local dx,dz = target.x-job.spawn.x,target.z-job.spawn.z
        local entryAt = job.launchAt+10000+math.floor(math.max(0,math.sqrt(dx*dx+dz*dz)-195)*25)
        fields[10],fields[11] = cfg.fleetLaneHalfWidth,entryAt
        fleetLog("planned_entry",job,entryAt)
    end
    service.set("ships.s"..job.ship..".assignment",(table.unpack or unpack)(fields))
end

local function finish(reason)
    job.reason = reason
    if batch and not job.flightStart then stopPastes(reason) end
    setPhase("cleanup")
end

local function retire()
    local finished = job
    local names = {}
    if job.spawn and not job.testFlight and not job.existing then
        local base = job.id.."-"
        local mainName = job.mainName
        for _,suffix in ipairs({"0","1","2",""}) do
            local name = base..suffix
            if name ~= mainName then names[#names+1] = name end
        end
        if service.pasteRequest(mainName) == job.id then names[#names+1] = mainName end
    end
    cleanup[job.id] = {chunks=job.chunks,names=names,ship=job.ship,spawn=job.spawn ~= nil,
        formation=batch and job.ship or nil}
    if batch then job.phase,job.keep,job.chunks = "retired",nil,{} end
    job = nil
    save()
    return finished
end

local nextCleanup = 0
local function cleanPending()
    local now = service.now()
    if now < nextCleanup then return end
    nextCleanup = now+2000
    for id,pending in pairs(cleanup) do
        local changed = false
        if pending.ship then
            local path = "ships.s"..pending.ship..".assignment"
            local assignment = service.get(path)
            if not assignment or assignment[2] ~= id or run("data remove storage "..service.storage.." "..path) then
                pending.ship = nil
                changed = true
            end
        end
        if pending.formation then
            local path = "ships.s"..pending.formation..".formation"
            local report = service.get(path)
            if not report or report[1] ~= id or run("data remove storage "..service.storage.." "..path) then
                pending.formation,changed = nil,true
            end
        end
        if pending.spawn then
            run("data remove storage "..service.storage.." testPastes."..id)
            pending.spawn = false
            changed = true
        end
        local retry = {}
        for _,name in ipairs(pending.names) do
            if service.pasteRequest(name) == id then
                local ok,lines = run("vs delete "..name)
                -- VS returns the number of matches, including zero for a missing name.
                local feedback = type(lines) == "table" and table.concat(lines," ") or ""
                if not ok and not feedback:match("Deleted 0 ships?") then
                    retry[#retry+1] = name
                    if not pending.warned then
                        print("F6F cleanup will retry "..name..": "..feedback)
                    end
                end
            end
        end
        if #retry ~= #pending.names then changed = true end
        pending.names = retry
        releaseTickets(pending.chunks,{})
        if not pending.ship and not pending.formation and not pending.spawn and #retry == 0 and not next(pending.chunks) then
            cleanup[id] = nil
            if pending.warned then print(id..": Cleanup complete.") end
            changed = true
        elseif not pending.warned then
            pending.warned, changed = true, true
        end
        if changed then save() end
    end
end

local function pasteAircraft(feedback)
    local p = job.spawn
    service.set("testPastes."..job.id..".expiry",job.expiry)
    setPhase("registering")
    local name = job.id.."-"
    if job.testFlight then
        print(("Test paste %s at %d %d %d"):format(name,p.x,p.y,p.z))
        print(("Target %.1f %.1f %.1f"):format(job.target.x,job.target.y,job.target.z))
    end
    feedback("vmod schem load-from-sever "..cfg.schematic)
    local yaw = -job.heading+(cfg.pasteYawOffset or 0)
    if batch then
        job.pasteAt = service.now()
        batch.next = batch.next+1
        save()
        fleetLog("paste",job,("slot=%d x=%d y=%d z=%d yaw=%.3f"):format(job.index,p.x,p.y,p.z,yaw))
    end
    local command = ("vmod schem place %d %d %d (0 %.3f 0) %s"):format(
        p.x,p.y,p.z,yaw,name)
    if batch then
        job.pasteAt = service.now()
        feedback(command)
        job.pasteDoneAt = service.now()
        save()
        fleetLog("registration_wait",job,"Waiting up to 30 s for paired ROM")
    else
        feedback(command)
    end
    print("Waiting for the pasted main ROM to pair and register.")
end

local function prepare()
    if batch then
        local p = job.slot
        leaseAround(p.x,p.z)
        job.checkAt = service.now()+500
        setPhase("slot_check")
        return
    end
    if job.existing then
        job.ship, job.heading = job.existing, 0
        setPhase("dispatching")
        return
    end
    if not spawnReady then return finish(calibrationMessage) end
    for _=1,12 do
        local angle = math.random()*2*math.pi
        local x = math.floor(job.target.x+cfg.spawnRadius*math.cos(angle)+0.5)
        local z = math.floor(job.target.z+cfg.spawnRadius*math.sin(angle)+0.5)
        if inArea(x,z,64) then
            leaseAround(x,z)
            sleep(0.5)
            if spawnClear(x,cfg.spawnY,z) then
                job.spawn = {x=x,y=cfg.spawnY,z=z}
                job.heading = service.heading(job.target.x-x,job.target.z-z)
                return pasteAircraft(showFeedback)
            end
        end
    end
    finish("No clear spawn at Y "..cfg.spawnY)
end

local function fleetTrack(now)
    local pos,timestamp = reportedPosition(job.ship)
    local report = service.get("ships.s"..job.ship..".formation")
    if report and report[1] == job.id then
        local start,entry = tonumber(report[2]),tonumber(report[3])
        if not job.flightStart and service.number(start,job.pasteAt,now) then
            job.flightStart = start
            fleetLog("flight_start",job,start)
            save()
        end
        if not job.diveEntry and job.flightStart and service.number(entry,job.flightStart,now) then
            job.diveEntry = entry
            fleetLog("dive_entry",job,entry)
            save()
        end
    end
    if not pos or not job.flightStart or timestamp < job.flightStart then return end
    job.sample,job.sampleAt = pos,timestamp
    local vx,vz = batch.vx,batch.vz
    local cross = (pos.x-job.target.x)*vz-(pos.z-job.target.z)*vx
    job.maxDrift = math.max(job.maxDrift or 0,math.abs(cross))
    for _,other in ipairs(batch.jobs) do
        local p = other.sample
        if other ~= job and other.phase ~= "retired" and p and math.abs(timestamp-other.sampleAt) <= 500 then
            local distance = math.sqrt((p.x-pos.x)^2+(p.y-pos.y)^2+(p.z-pos.z)^2)
            batch.minSeparation = math.min(distance,batch.minSeparation or math.huge)
        end
    end
end

local function predecessorReleased(previous,now)
    if not previous then return true end
    local pasteAt = previous.pasteDoneAt or previous.pasteAt
    return previous.phase == "retired" and not cleanup[previous.id]
        and pasteAt ~= nil and now-pasteAt >= fleetGap
end

local function worker()
    local now = service.now()
    if job.phase == "cleanup" then
        local finished = retire()
        nextCleanup = 0
        local cleaned,problem = pcall(cleanPending)
        if not cleaned then print(tostring(problem)) end
        local reason = finished.reason
        if cleanup[finished.id] then reason = reason.." Cleanup pending." end
        tell(finished.player,{text=reason,color=finished.success and "green" or "yellow"})
        if batch then fleetLog("aircraft_finished",finished,reason)
        else print(finished.id..": "..reason) end
        return
    end
    if now > job.expiry then
        if job.phase == "registering" then
            return finish("No paired main ROM registered for paste "..job.id.."- before the deadline.")
        end
        if job.targetOnly then
            return finish("No target acknowledgement. Retry with spawn-test target "..job.ship..".")
        end
        return finish("F6F request expired. Check the aircraft in game.")
    end
    if batch and job.phase == "registering" and job.pasteAt
        and now-(job.pasteDoneAt or job.pasteAt) >= fleetRegisterTimeout then
        return finish("Fleet aircraft did not register within 30 seconds of paste")
    end
    if job.phase == "accepted" then return prepare() end
    if batch and job.phase == "slot_check" then
        if now < job.checkAt then return end
        local previous = batch.jobs[job.index-1]
        if not predecessorReleased(previous,now) then return end
        local slot = job.slot
        -- The CraftOS journal serializer rejects shared table references.
        job.spawn = {x=slot.x,y=slot.y,z=slot.z}
        return pasteAircraft(showFeedback)
    end
    if job.phase == "placing" or (job.phase == "booting" and not job.targetOnly and not job.existing) then
        return finish("This request used the previous paste workflow. Start a fresh request.")
    end
    if job.phase == "registering" then
        local ships = service.testPasteShips(job.id)
        local id = next(ships)
        if not id then return end
        local second = next(ships,id)
        if second then
            return finish(("Multiple main ROMs registered for the paste (%s, %s)."):format(id,second))
        end
        local pending = service.assignment(service.get("ships.s"..id..".assignment"),now)
        if pending and pending.id ~= job.id then return finish("Ship "..id.." already has a pending assignment.") end
        job.ship, job.mainName = id, ships[id]
        setPhase("dispatching")
        if batch then fleetLog("registered",job,id) end
        print(("Sending coordinates to ship %s."):format(id))
    end
    if batch and job.launchAt then fleetTrack(now) end
    if batch and job.launchAt and not job.flightStart and now-job.launchAt >= fleetStartTimeout then
        return finish("Fleet ROM did not report flight start within 30 seconds of assignment")
    end
    local status = service.get("ships.s"..job.ship..".status")
    if status and status[1] ~= job.id then status = nil end
    if status and (status[2] == "recovered" or status[2] == "failed") then
        job.success = status[2] == "recovered"
        local reason = job.success and "Recovered. Manual control." or "F6F stopped."
        if job.spawn and not job.testFlight then
            if status[6] == "departed" then reason = "F6F completed its departure."
            elseif status[6] == "departure_timeout" then reason = "F6F departure timed out."
            elseif status[6] == "no_release" then
                reason, job.success = "F6F recovered without release.", false
            else reason = job.success and "F6F recovered." or reason end
        end
        if batch then job.success = job.success and status[6] == "departed" end
        return finish(reason.." Last position "..table.concat(status,", ",3,math.min(#status,5)))
    end
    if job.phase == "dispatching" or (job.existing and job.phase == "booting") then
        if not job.launchAt then job.launchAt = now; save() end
        if not (fleet and fleet.resume) and (not status or job.phase == "booting") then assign("launch") end
        setPhase("in_flight")
        return
    end
    if job.phase == "booting" then
        local pending = service.get("ships.s"..job.ship..".assignment")
        if not pending or pending[2] ~= job.id then assign("prepare") end
        if status and status[2] == "target_received" then
            job.success = true
            return finish(("Ship %s received target %s."):format(job.ship,table.concat(status,", ",3)))
        end
        return
    end
    -- An interrupted launch is never repeated. If the aircraft was released, track it.
    local pos, timestamp = reportedPosition(job.ship)
    local heartbeat = status and (status[2] == "takeoff" or status[2] == "airborne"
        or job.phase == "takeoff" or job.phase == "airborne")
    if heartbeat and (not batch or job.flightStart) then
        if not job.lastContact then
            job.lastContact = now
            if job.phase == "airborne" or job.phase == "takeoff" then
                job.lastContact = timestamp or job.flightStart or job.launchAt or job.expiry-240000
            end
            save()
        end
        if now-math.max(timestamp or 0,job.lastContact) >= heartbeatTimeout then
            return finish("F6F aircraft contact lost.")
        end
    end
    local last = not job.existing and (job.last or job.spawn)
    pos = not job.existing and (pos or (last and nearby(last.x,last.z,140)[job.ship]))
    if pos then
        job.last = pos
        local key = math.floor(pos.x/16)..":"..math.floor(pos.z/16)
        if key ~= job.followed then
            leaseAround(pos.x,pos.z)
            job.followed = key
            save()
        end
    end
    if status and status[2] == "takeoff" and job.phase == "in_flight" then
        setPhase("takeoff")
        tell(job.player,{text="F6F starting runway takeoff.",color="green"})
    elseif status and status[2] == "airborne" and job.phase ~= "airborne" then
        setPhase("airborne")
        tell(job.player,{text="F6F airborne.",color="green"})
        if job.testFlight then print(("Ship %s started airborne guidance."):format(job.ship)) end
    end
end

local function planFleet(center,heading)
    if not center or not service.number(center.y,-64,320) or not inArea(center.x,center.z,0) then
        return nil,"Invalid fleet center"
    end
    local now = service.now()
    heading = heading or math.random()*360
    local yaw = math.rad(heading)
    local vx,vz = -math.sin(yaw),math.cos(yaw)
    local planned = {id=("f6f_fleet_%.0f"):format(now),next=1,jobs={},vx=vx,vz=vz,bearing=heading}
    for index=1,5 do
        local lateral, distance = (index-3)*cfg.fleetLaneSpacing,cfg.spawnRadius+(5-index)*fleetDisplacement
        local anchor = {x=center.x+lateral*vz,z=center.z-lateral*vx}
        local slot = {x=math.floor(anchor.x-distance*vx+0.5),y=cfg.spawnY,
            z=math.floor(anchor.z-distance*vz+0.5)}
        local target = {x=center.x,y=center.y,z=center.z}
        planned.jobs[index] = {id=("f6f_%.0f%d"):format(now,index),index=index,target=target,slot=slot,
            heading=service.heading(target.x-slot.x,target.z-slot.z),chunks={},phase="queued",
            expiry=now+240000,releaseEnabled=false}
    end
    return planned
end

local function startFleet(planned)
    batch = planned
    save()
    local path = "/"..batch.id.."_fleet.csv"
    local log = fs.open(path,"a")
    if log then log.writeLine("dispatcher_utc_ms,event,request_id,value"); log.close() end
    print(log and "Fleet log: "..path or "Fleet log unavailable; showing events on this terminal only.")
    local center = batch.jobs[3].target
    fleetLog("fleet_start",nil,("dry-run center=(%.2f, %.2f, %.2f) batch_bearing=%.2f"):format(
        center.x,center.y,center.z,batch.bearing))
end

local function runFleet()
    local tidyUntil
    while batch or next(cleanup) do
        local active = false
        if batch then
            for _,member in ipairs(batch.jobs) do
                if member.phase ~= "queued" and member.phase ~= "retired" then
                    active,job = true,member
                    local ok,err = pcall(function()
                        if batch.stopped and not job.launchAt and job.phase ~= "cleanup" then
                            finish("Fleet launch cancelled before assignment")
                        else worker() end
                    end)
                    if not ok then
                        fleetLog("dispatcher_error",member,member.phase..": "..tostring(err))
                        stopPastes("dispatcher error")
                        if job and job.phase ~= "cleanup" then finish("Fleet aircraft fault") end
                    end
                    job = nil
                end
                local pending = cleanup[member.id]
                if member.phase == "retired" and pending and not pending.waitLogged then
                    pending.waitLogged = true
                    fleetLog("cleanup_wait",member,"Cleanup pending; retrying. Ctrl+T then resume to monitor cleanup only.")
                    save()
                end
            end
            if not batch.stopped and batch.next <= #batch.jobs then
                local index = batch.next
                local member,previous = batch.jobs[index],batch.jobs[index-1]
                local now = service.now()
                if member.phase == "queued" and predecessorReleased(previous,now) then
                    member.phase,active = "accepted",true
                    member.expiry = now+240000
                    save()
                end
            end
            if not active and (batch.stopped or batch.next > #batch.jobs) then
                local first,last,count = math.huge,0,0
                local pasted,completed = 0,0
                for _,member in ipairs(batch.jobs) do
                    if member.pasteAt then
                        pasted = pasted+1
                        if member.success then completed = completed+1 end
                        fleetLog("max_cross_track",member,("%.2f"):format(member.maxDrift or 0))
                    end
                    if member.diveEntry then
                        first,last,count = math.min(first,member.diveEntry),math.max(last,member.diveEntry),count+1
                    end
                end
                fleetLog("min_separation",nil,batch.minSeparation and ("%.2f"):format(batch.minSeparation) or "unavailable")
                fleetLog("entry_spread",nil,("%d/5 entered; %s"):format(count,count >= 2 and (last-first).." ms" or "unavailable"))
                fleetLog("sortie_results",nil,("pasted=%d completed=%d failed=%d"):format(pasted,completed,pasted-completed))
                batch = nil
                save()
            end
        end
        local ok,err = pcall(cleanPending)
        if not ok then print(tostring(err)) end
        if not batch then
            tidyUntil = tidyUntil or service.now()+10000
            if not next(cleanup) then break end
            if service.now() >= tidyUntil then print("Cleanup pending; run f6fDispatchFleet resume"); break end
        end
        sleep(0.2)
    end
end

if testFlight then
    assert(not job or job.testFlight,"Wait for the active F6F request to finish")
    assert(not testShip or not job or job.ship == testShip,"A different test is still pending")
    if not job then
        local flightConfig = assert(loadfile(fs.combine(root,"autoPilotF6F.config.lua")))()
        local target = {x=flightConfig.targetX+0.5,y=flightConfig.targetY+1,z=flightConfig.targetZ+0.5}
        local now = service.now()
        if testShip then
            local pending = service.assignment(service.get("ships.s"..testShip..".assignment"),now)
            assert(not pending,"Ship already has a pending assignment")
            job = {id=("f6f_%d"):format(now),target=target,heading=0,chunks={},phase="booting",
                expiry=now+240000,testFlight=true,targetOnly=true,ship=testShip}
            save()
            print(("Waiting for ship %s to acknowledge target %.1f %.1f %.1f"):format(testShip,target.x,target.y,target.z))
        else
            local x,y,z = testPosition()
            local heading = service.heading(target.x-x,target.z-z)
            job = {id=("f6f_%d"):format(now),target=target,heading=heading,chunks={},phase="accepted",
                expiry=now+240000,testFlight=true,spawn={x=x,y=y,z=z}}
            save()
            local ok,err = pcall(function()
                leaseAround(x,z)
                sleep(0.5)
                pasteAircraft(showFeedback)
            end)
            if not ok then finish(tostring(err)) end
        end
    elseif job.phase == "accepted" then
        finish("Interrupted test preparation. Run spawn-test flight again.")
    end
    while job do
        local ok,err = pcall(worker)
        if not ok then
            print(tostring(err))
            if job.phase ~= "cleanup" then finish("Test flight stopped. Review the dispatcher terminal.") end
        end
        sleep(0.2)
    end
    return
end

local function hitBy(player)
    local function vector(path)
        local ok,lines = run("data get entity "..player.." "..path)
        local list = ok and table.concat(lines," "):match("%[([^%]]+)%]")
        local values = {}
        if list then
            for entry in list:gmatch("[^,]+") do
                values[#values+1] = tonumber((entry:gsub("[fFdD]%s*$","")))
            end
        end
        return values
    end
    local p,r = vector("Pos"),vector("Rotation")
    if #p ~= 3 or #r ~= 2 then return end
    local yaw,pitch = math.rad(r[1]),math.rad(r[2])
    local loadedChunks, cubes = {},{}
    return service.raycast({x=p[1],y=p[2]+1.62,z=p[3]},
        {x=-math.sin(yaw)*math.cos(pitch),y=-math.sin(pitch),z=math.cos(yaw)*math.cos(pitch)},256,
        function(x,y,z)
            local chunk = math.floor(x/16)..":"..math.floor(z/16)
            if not loadedChunks[chunk] then
                if not run(("execute if loaded %d %d %d"):format(x,y,z)) then return "unloaded" end
                loadedChunks[chunk] = true
            end
            local x0,y0,z0 = math.floor(x/4)*4,math.floor(y/4)*4,math.floor(z/4)*4
            local key = x0..":"..y0..":"..z0
            local blocks = cubes[key]
            if not blocks then
                local ok,result = pcall(commands.getBlockInfos,x0,y0,z0,x0+3,y0+3,z0+3,cfg.dimension)
                if not ok or type(result) ~= "table" or #result ~= 64 then return "unloaded" end
                blocks = result
                cubes[key] = blocks
            end
            local block = blocks[(y-y0)*16+(z-z0)*4+x-x0+1]
            if block.name ~= "minecraft:air" and block.name ~= "minecraft:cave_air"
                and block.name ~= "minecraft:void_air" and not (block.tags and block.tags["minecraft:replaceable"]) then
                return "hit"
            end
        end)
end

local function score(player,objective)
    local ok,lines = commands.exec(("scoreboard players get %s %s"):format(player,objective))
    return ok and tonumber(table.concat(lines," "):match("has (%-?%d+)")) or 0
end
local function clear(player,objective)
    commands.exec(("scoreboard players set %s %s 0"):format(player,objective))
    if objective ~= objectives.use then
        commands.exec(("scoreboard players enable %s %s"):format(player,objective))
    end
end
local function eligible(player)
    for team in pairs(cfg.teams) do
        assert(team:match("^[%w_%-]+$"),"Invalid team")
        if run(("execute if entity @a[name=%s,team=%s,distance=0..]"):format(player,team)) then return true end
    end
end
local confirmedFleet, fleetSpotter
local function playerTick(player)
    if not eligible(player) then sessions[player] = nil; return end
    if not run(("execute if data entity %s Inventory[{id:\"minecraft:spyglass\",tag:{f6f_spotter:1b}}]"):format(player)) then
        run("give "..player.." "..item.." 1")
    end
    local session = sessions[player]
    if score(player,objectives.cancel) ~= 0 or session and session.untilAt < service.now() then
        sessions[player] = nil
        clear(player,objectives.cancel)
        clear(player,objectives.confirm)
        tell(player,{text="Designation cancelled."})
    elseif score(player,objectives.confirm) ~= 0 then
        clear(player,objectives.confirm)
        if job then tell(player,{text="F6F request status: "..job.phase})
        elseif session and fleet then
            sessions[player] = nil
            local planned,reason = planFleet(session.point,fleet.heading)
            if planned then
                confirmedFleet, fleetSpotter = planned, player
            else
                tell(player,{text=reason,color="yellow"})
            end
        elseif session and not (existing or spawnReady) then
            tell(player,{text=calibrationMessage,color="yellow"})
        elseif session then
            local acceptedAt = service.now()
            local releaseEnabled = not not existing or cfg.releaseEnabled == true
            job = {id=("f6f_%d"):format(acceptedAt),target=session.point,player=player,chunks={},
                phase="accepted",expiry=acceptedAt+240000,existing=existing or nil,releaseEnabled=releaseEnabled}
            save()
            sessions[player] = nil
            tell(player,{text=releaseEnabled and "F6F preparing. Bomb release enabled."
                or "F6F preparing. Release disabled.",color="green"})
        end
    elseif score(player,objectives.use) > 0 then
        clear(player,objectives.use)
        if not run(("execute if data entity %s SelectedItem.tag.f6f_spotter"):format(player)) then return end
        local point = hitBy(player)
        if not point or not inArea(point.x,point.z,0) then
            tell(player,{text="No loaded block hit in the configured area.",color="red"})
            return
        end
        sessions[player] = {point=point,untilAt=service.now()+45000}
        clear(player,objectives.confirm)
        clear(player,objectives.cancel)
        tell(player,{{text=("F6F coordinate %.2f, %.2f, %.2f  "):format(point.x,point.y,point.z)},
            {text="[Confirm] ",color="green",clickEvent={action="run_command",value="/trigger "..objectives.confirm.." set 1"}},
            {text="[Cancel]",color="red",clickEvent={action="run_command",value="/trigger "..objectives.cancel.." set 1"}}})
    end
end

local function initSpotter()
    commands.exec("scoreboard objectives add "..objectives.use.." minecraft.used:minecraft.spyglass")
    for _,objective in ipairs({objectives.confirm,objectives.cancel}) do
        commands.exec("scoreboard objectives add "..objective.." trigger")
    end
end
local function runWorker()
    while true do
        if job then
            local ok,err = pcall(worker)
            if not ok then
                print(tostring(err))
                if job.phase ~= "cleanup" then finish("F6F fault. Review the dispatcher terminal.") end
            end
        end
        if next(cleanup) then
            local ok,err = pcall(cleanPending)
            if not ok then print(tostring(err)) end
        end
        sleep(0.2)
    end
end
local function pollSpotter()
    local ok,err = pcall(function()
        local listed,lines = commands.exec("list")
        local names = listed and type(lines) == "table" and tostring(lines[1]):match(":%s*(.*)$")
        if names then
            for name in names:gmatch("[^,%s]+") do
                if name:match("^[%w_]+$") then playerTick(name) end
                if confirmedFleet then return end
            end
        elseif radar then
            for _,p in ipairs(radar.scanForPlayers(9999) or {}) do
                if type(p.nickname) == "string" and p.nickname:match("^[%w_]+$") then playerTick(p.nickname) end
                if confirmedFleet then return end
            end
        end
    end)
    if not ok then print(tostring(err)) end
end
local function runSpotter()
    while true do
        pollSpotter()
        sleep(1)
    end
end

if fleet then
    if batch then
        assert(fleet.resume,"A fleet is pending; run f6fDispatchFleet resume")
        stopPastes("dispatcher restarted")
    elseif not fleet.resume then
        assert(not next(cleanup),"Cleanup pending; run f6fDispatchFleet resume")
        assert(spawnReady,"Fleet dispatch needs calibrated schematic yaw")
        assert(fleet.spotter and fleet.heading == nil or service.number(fleet.heading,-360,360),"Invalid fleet heading")
        assert(service.number(cfg.fleetLaneHalfWidth,4,16) and service.number(cfg.fleetLaneSpacing,
            math.max(40,32+2*cfg.fleetLaneHalfWidth+2),120),"Fleet lane spacing is too small or invalid")
        if fleet.spotter then
            initSpotter()
            print("Waiting for an eligible F6F Spotter to designate and confirm the dry-run fleet center.")
            while not confirmedFleet do
                pollSpotter()
                if not confirmedFleet then sleep(1) end
            end
            startFleet(confirmedFleet)
            tell(fleetSpotter,{text="F6F fleet preparing. Release disabled.",color="green"})
        else
            startFleet(assert(planFleet(fleet.center,fleet.heading)))
        end
    end
    return runFleet()
end

initSpotter()
parallel.waitForAny(runWorker,runSpotter)
