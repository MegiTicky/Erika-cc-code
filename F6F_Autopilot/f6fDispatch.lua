-- Edit these settings on the ground Command Computer.
local cfg = {
    dimension = "minecraft:overworld",
    teams = {Blue=true, Red=true},
    schematic = "Aircraft_F6F_autobomber_system.vschem",
    spawnY = 150,
    spawnRadius = 800,
    area = {minX=3300,maxX=6600,minZ=4700,maxZ=7900},
    pasteYawOffset = 0, -- Stable system schematic test orientation.
    teleportEulerOffset = -90,
    launchSpeed = 40,
    validatedSchematic = true,
}

local mode, argument, shipArgument = ...
local root = fs.getDir(shell.getRunningProgram())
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
    and service.number(cfg.teleportEulerOffset,-360,360)
    and service.number(cfg.spawnY,-40,295) and cfg.spawnY%1 == 0
    and service.number(cfg.spawnRadius,400,2500) and service.number(cfg.launchSpeed,35,65)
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
local job, sessions = nil, {}
local dim = "execute in " .. cfg.dimension .. " run "
local function run(command) return commands.exec(dim .. command) end
local function tell(player,message)
    if player then commands.exec("tellraw "..player.." "..textutils.serializeJSON(message)) end
end

local function save()
    local tmp = stateFile..".new"
    local file = assert(fs.open(tmp,"w"))
    file.write(textutils.serialize(job or false))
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
    assert(saved == false or type(saved) == "table" and type(saved.chunks) == "table"
        and type(saved.id) == "string" and saved.id:match("^f6f_%d+$"),"Invalid dispatcher journal")
    job = saved or nil
end

local function setPhase(phase)
    job.phase = phase
    save()
end

local function releaseTickets(keep)
    for key,chunk in pairs(job.chunks) do
        if not keep[key] then
            local pos = ("%d %d"):format(chunk.x,chunk.z)
            if not run("forceload query "..pos) or run("forceload remove "..pos) then
                job.chunks[key] = nil
                save()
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
            if not job.chunks[key] and not run("forceload query "..pos) then
                job.chunks[key] = {x=tx,z=tz}
                save()
                assert(run("forceload add "..pos),"Could not force-load chunk "..pos)
            end
        end
    end
    releaseTickets(keep)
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
            showFeedback("vs set-static "..name.." true")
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
    if service.number(tonumber(fields[1]),now-2000,now) and service.number(x,-worldLimit,worldLimit)
        and service.number(y,-2048,2047) and service.number(z,-worldLimit,worldLimit) then
        return {x=x,y=y,z=z}
    end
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
    service.set("ships.s"..job.ship..".assignment",service.version,job.id,job.expiry,
        ("%.5f"):format(target.x),("%.5f"):format(target.y),("%.5f"):format(target.z),
        ("%.5f"):format(job.heading),phase,job.testFlight and "test" or job.existing and "existing" or "pasted")
end

local function finish(reason)
    job.reason = reason
    setPhase("cleanup")
end

local function prepare()
    if job.existing then
        job.ship, job.heading = job.existing, 0
        setPhase("dispatching")
        return
    end
    if not radar then return finish("Automatic VMod spawning needs a radar to confirm the new ship. Existing mode works without one.") end
    if not spawnReady then return finish(calibrationMessage) end
    for _=1,12 do
        local angle = math.random()*2*math.pi
        local x = math.floor(job.target.x+cfg.spawnRadius*math.cos(angle)+0.5)
        local z = math.floor(job.target.z+cfg.spawnRadius*math.sin(angle)+0.5)
        if inArea(x,z,64) then
            leaseAround(x,z)
            sleep(0.5)
            local baseline = nearby(x,z,48)
            if next(baseline) == nil and spawnClear(x,cfg.spawnY,z) then
                job.spawn = {x=x,y=cfg.spawnY,z=z}
                job.baseline = baseline
                job.heading = service.heading(job.target.x-x,job.target.z-z)
                job.placeUntil = service.now()+12000
                setPhase("placing")
                run("vmod schem load-from-sever "..cfg.schematic)
                run(("vmod schem place %d %d %d (0 %.3f 0) %s"):format(
                    x,cfg.spawnY,z,-job.heading+cfg.pasteYawOffset,job.id))
                return
            end
        end
    end
    finish("No clear spawn at Y "..cfg.spawnY)
end

local function placement()
    local p = job.spawn
    local candidates = nearby(p.x,p.z,48)
    for id in pairs(job.baseline or {}) do candidates[id] = nil end
    local id,pos = next(candidates)
    if id and not next(candidates,id) and math.abs(pos.y-p.y) <= 24 then
        if run("vs set-static "..job.id.." true") then
            job.ship = id
            setPhase("booting")
            assign("prepare")
            return
        end
        if service.now() > job.placeUntil then
            return finish("Radar saw ship "..id..", but the static hold failed. Use spawn-test target "..id..".")
        end
    end
    if service.now() > job.placeUntil then finish("Radar did not confirm a single new ship near the paste point") end
end

local function launch(status)
    if not status or status[2] ~= "ready" or
        not service.number(tonumber(status[3]),service.now()-1500,service.now()) then return end
    local p = job.spawn
    local yaw = math.rad(job.heading)
    setPhase("launching")
    local selector = "@v[id="..job.ship..",limit=1]"
    assert(run("vs set-static "..selector.." false"),"Could not release static hold")
    assert(run(("vs teleport %s %d %d %d (0 %.3f 0) (%.5f 0 %.5f)"):format(
        selector,p.x,p.y,p.z,-job.heading+cfg.teleportEulerOffset,-math.sin(yaw)*cfg.launchSpeed,
        math.cos(yaw)*cfg.launchSpeed)), "Could not set airborne launch velocity")
    assign("launch")
    setPhase("in_flight")
end

local function worker()
    local now = service.now()
    if job.phase == "cleanup" then
        if job.ship then run("data remove storage "..service.storage.." ships.s"..job.ship..".assignment") end
        if job.registration then run("data remove storage "..service.storage.." testPastes."..job.id) end
        releaseTickets({})
        if not next(job.chunks) then
            tell(job.player,{text=job.reason,color=job.success and "green" or "yellow"})
            print(job.id..": "..job.reason)
            job = nil
            save()
        end
        return
    end
    if now > job.expiry then
        if job.phase == "registering" then
            return finish("No paired main ROM registered for paste "..job.id.."- before the deadline.")
        end
        if job.testFlight and job.ship then
            return finish("No target acknowledgement. Retry with spawn-test target "..job.ship..".")
        end
        return finish("F6F request expired. Check the aircraft in game.")
    end
    if job.phase == "accepted" then return prepare() end
    if job.phase == "placing" then
        if job.testFlight then return finish("This paste used the old radar test. Run spawn-test flight for a fresh paste.") end
        return placement()
    end
    if job.registration then
        local ships = service.testPasteShips(job.id)
        local id = next(ships)
        local second = id and next(ships,id)
        if second then
            return finish(("Multiple main ROMs registered for the paste (%s, %s)."):format(id,second))
        end
        if job.phase == "registering" then
            if not id then return end
            if not job.firstReportAt then
                job.firstReportAt = now
                save()
                print(("Main ROM registered as ship %s. Checking for other reports."):format(id))
            end
            if now-job.firstReportAt < 2000 then return end
            local pending = service.assignment(service.get("ships.s"..id..".assignment"),now)
            if pending and pending.id ~= job.id then return finish("Ship "..id.." already has a pending assignment.") end
            if not showFeedback("vs set-static @v[id="..id..",limit=1] true") then
                return finish("Main ROM registered, but the static hold failed for ship "..id..".")
            end
            job.ship = id
            setPhase("booting")
            print(("Sending the test target to ship %s."):format(id))
            assign("prepare")
            return
        end
    end
    local status = service.get("ships.s"..job.ship..".status")
    if status and status[1] ~= job.id then status = nil end
    if status and (status[2] == "recovered" or status[2] == "failed") then
        job.success = status[2] == "recovered"
        return finish((job.success and "Recovered. Manual control." or "F6F stopped.")..
            " Last position "..table.concat(status,", ",3))
    end
    if job.existing and (job.phase == "dispatching" or job.phase == "booting") then
        if not status or job.phase == "booting" then assign("launch") end
        setPhase("in_flight")
        return
    end
    if job.phase == "booting" then
        -- VMod can unfreeze after placement, so reassert the hold during boot.
        if not job.targetOnly then
            assert(run("vs set-static @v[id="..job.ship..",limit=1] true"),"Could not maintain static hold")
        end
        local pending = service.get("ships.s"..job.ship..".assignment")
        if not pending or pending[2] ~= job.id then assign("prepare") end
        if job.testFlight then
            if status and status[2] == "target_received" then
                job.success = true
                local positionStatus = job.targetOnly and "." or " and is held for manual positioning."
                return finish(("Ship %s received target %s%s"):format(
                    job.ship,table.concat(status,", ",3),positionStatus))
            end
            return
        end
        return launch(status)
    end
    -- An interrupted launch is never repeated. If the aircraft was released, track it.
    local last = job.last or job.spawn
    local pos = not job.existing and (reportedPosition(job.ship) or (last and nearby(last.x,last.z,140)[job.ship]))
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
            local yawOffset = cfg.pasteYawOffset or 0
            job = {id=("f6f_%d"):format(now),target=target,heading=heading,chunks={},phase="accepted",
                expiry=now+240000,testFlight=true,registration=true,spawn={x=x,y=y,z=z}}
            save()
            local ok,err = pcall(function()
                leaseAround(x,z)
                sleep(0.5)
                service.set("testPastes."..job.id..".expiry",job.expiry)
                setPhase("registering")
                local pasteName = job.id.."-"
                print(("Test paste %s at %d %d %d; target %.1f %.1f %.1f"):format(
                    pasteName,x,y,z,target.x,target.y,target.z))
                showFeedback("vmod schem load-from-sever "..cfg.schematic)
                showFeedback(("vmod schem place %d %d %d (0 %.3f 0) %s"):format(x,y,z,-heading+yawOffset,pasteName))
                print("Waiting for the pasted main ROM to pair and register.")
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
        elseif session and not (existing or spawnReady) then
            tell(player,{text=calibrationMessage,color="yellow"})
        elseif session then
            local acceptedAt = service.now()
            job = {id=("f6f_%d"):format(acceptedAt),target=session.point,player=player,chunks={},
                phase="accepted",expiry=acceptedAt+240000,existing=existing or nil}
            save()
            sessions[player] = nil
            tell(player,{text="F6F preparing. Bomb release enabled.",color="green"})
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

commands.exec("scoreboard objectives add "..objectives.use.." minecraft.used:minecraft.spyglass")
for _,objective in ipairs({objectives.confirm,objectives.cancel}) do
    commands.exec("scoreboard objectives add "..objective.." trigger")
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
        sleep(0.2)
    end
end
local function runSpotter()
    while true do
        local ok,err = pcall(function()
            local listed,lines = commands.exec("list")
            local names = listed and type(lines) == "table" and tostring(lines[1]):match(":%s*(.*)$")
            if names then
                for name in names:gmatch("[^,%s]+") do
                    if name:match("^[%w_]+$") then playerTick(name) end
                end
            elseif radar then
                for _,p in ipairs(radar.scanForPlayers(9999) or {}) do
                    if type(p.nickname) == "string" and p.nickname:match("^[%w_]+$") then playerTick(p.nickname) end
                end
            end
        end)
        if not ok then print(tostring(err)) end
        sleep(1)
    end
end
parallel.waitForAny(runWorker,runSpotter)
