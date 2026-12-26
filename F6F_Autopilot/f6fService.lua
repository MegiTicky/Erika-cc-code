local service = {version=1, channel=48161, storage="f6f:coordinate_service"}

function service.now() return os.epoch("utc") end

function service.number(n, low, high)
    return type(n) == "number" and n >= low and n <= high
end

function service.id(value)
    if type(value) == "number" then
        if not service.number(value, 0, 9007199254740991) or value % 1 ~= 0 then return end
        value = ("%.0f"):format(value)
    end
    if type(value) == "string" and value:match("^%d+$") then return value:gsub("^0+(%d)", "%1") end
end

function service.token()
    return ("%d_%08x_%08x"):format(service.now(), math.random(0,0x7ffffffe), math.random(0,0x7ffffffe))
end

function service.heading(dx, dz) return math.deg(math.atan2(-dx, dz)) end

function service.raycast(origin, direction, distance, sample)
    local cell, nextEdge, step, delta = {},{},{},{}
    local axes = {"x","y","z"}
    for _,axis in ipairs(axes) do
        local start, velocity = origin[axis],direction[axis]
        cell[axis] = math.floor(start)
        step[axis] = velocity < 0 and -1 or 1
        delta[axis] = velocity == 0 and math.huge or math.abs(1/velocity)
        nextEdge[axis] = velocity == 0 and math.huge
            or (cell[axis]+(velocity > 0 and 1 or 0)-start)/velocity
    end
    local t = 0
    while t <= distance do
        local result = sample(cell.x,cell.y,cell.z)
        if result == "unloaded" then return end
        if result == "hit" then
            local point = {}
            for _,axis in ipairs(axes) do
                point[axis] = math.min(cell[axis]+0.9999,math.max(cell[axis]+0.0001,origin[axis]+direction[axis]*t))
            end
            return point
        end
        t = math.min(nextEdge.x,nextEdge.y,nextEdge.z)
        if t == math.huge then return end
        for _,axis in ipairs(axes) do
            if nextEdge[axis] <= t then
                cell[axis] = cell[axis]+step[axis]
                nextEdge[axis] = nextEdge[axis]+delta[axis]
            end
        end
    end
end

function service.set(path, ...)
    local fields = {...}
    for i,value in ipairs(fields) do
        assert(type(value) == "number" or type(value) == "string", "Invalid storage field")
        fields[i] = tostring(value)
        assert(fields[i]:match("^[%w_.%-]+$"), "Invalid storage field")
    end
    assert(commands.exec(("data modify storage %s %s set value '%s'"):format(
        service.storage, path, table.concat(fields, "|"))),
        "Cannot write command storage " .. path)
end

function service.get(path)
    local ok, lines = commands.exec(("data get storage %s %s"):format(service.storage, path))
    if not ok or type(lines) ~= "table" then return end
    local data = table.concat(lines," "):match([[['"]([%w_.|%-]+)['"]%s*$]])
    if not data or data:sub(1,1) == "|" or data:sub(-1) == "|" or data:find("||",1,true) then return end
    local fields = {}
    for value in data:gmatch("[^|]+") do fields[#fields+1] = value end
    return fields
end

function service.pasteRequest(name)
    return type(name) == "string" and name:match("^(f6f_%d+)%-%d*$")
end

function service.reportTestPaste(name, shipId)
    local request = service.pasteRequest(name)
    if not request then return end
    local path = "testPastes."..request
    local expiry = service.get(path..".expiry")
    local now = service.now()
    if not expiry or not service.number(tonumber(expiry[1]),now,now+300000) then return end
    -- Keep late reports from recreating storage after the dispatcher cleans up.
    commands.exec(("execute if data storage %s %s.expiry run data modify storage %s %s.roms.s%s set value '%s'")
        :format(service.storage,path,service.storage,path,shipId,name))
end

function service.testPasteShips(request)
    local ok,lines = commands.exec(("data get storage %s testPastes.%s.roms"):format(service.storage,request))
    if not ok then return {} end
    local ships = {}
    for shipId,name in table.concat(lines," "):gmatch("s(%d+):%s*['\"]([%w_-]+)['\"]") do
        if service.pasteRequest(name) == request then ships[shipId] = name end
    end
    return ships
end

function service.assignment(fields, now)
    if not fields or (#fields ~= 9 and #fields ~= 11) or tonumber(fields[1]) ~= service.version then return end
    local expiry, x, y, z, heading = tonumber(fields[3]), tonumber(fields[4]), tonumber(fields[5]),
        tonumber(fields[6]), tonumber(fields[7])
    if not fields[2]:match("^f6f_%d+$") or not service.number(expiry,now,now+300000)
        or not service.number(x,-29999000,29999000) or not service.number(y,-64,320)
        or not service.number(z,-29999000,29999000) or not service.number(heading,-360,360)
        or (fields[8] ~= "prepare" and fields[8] ~= "launch")
        or (fields[9] ~= "existing" and fields[9] ~= "pasted" and fields[9] ~= "test"
            and fields[9] ~= "pasted-dry") then return end
    local formation
    if #fields == 11 then
        local halfWidth, entryAt = tonumber(fields[10]), tonumber(fields[11])
        if (fields[9] ~= "pasted" and fields[9] ~= "pasted-dry")
            or not (halfWidth and halfWidth > 0 and halfWidth < math.huge)
            or not service.number(entryAt,1,9007199254740991) or entryAt%1 ~= 0 then return end
        formation = {halfWidth=halfWidth,entryAt=entryAt}
    end
    return {id=fields[2], expiry=expiry, coordinate={x=x,y=y,z=z}, heading=heading,
        phase=fields[8], existing=fields[9] == "existing", formation=formation,
        dryRun=fields[9] == "test" or fields[9] == "pasted-dry", testDeparture=fields[9] == "pasted-dry"}
end

return service
