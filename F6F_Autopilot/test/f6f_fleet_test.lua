local function exercise(blocked)
    local time, storage, files, tickets, pastes, deleted, log = 100000, {}, {}, {}, {}, {}, {}
    local env = setmetatable({}, {__index=_G})
    local function clone(value)
        if type(value) ~= 'table' then return value end
        local result = {}
        for key,item in pairs(value) do result[key] = clone(item) end
        return result
    end
    env.loadfile = function(path)
        local chunk,err = loadfile(path)
        return chunk and setfenv(chunk,env),err
    end
    env.os = {epoch=function() return time end}
    env.print = function() end
    env.sleep = function(seconds)
        time = time+math.floor(seconds*1000+0.5)
        assert(time < 350000,'Fleet did not finish')
        for _,p in ipairs(pastes) do
            if p.start then
                local prefix = 'ships.s'..p.ship
                local distance = (time-p.start)/25
                storage[prefix..'.position'] = ('%d|%d|150|%.2f'):format(time,p.x,p.z+distance)
                if time >= 129000 and not p.entered then
                    p.entered = true
                    storage[prefix..'.formation'] = ('%s|%d|129000'):format(p.id,p.start)
                end
                if time >= 145000 then storage[prefix..'.status'] = p.id..'|recovered|1|150|3|departed' end
            end
        end
    end
    env.shell = {getRunningProgram=function() return 'f6fDispatchFleet.lua' end}
    env.peripheral = {find=function() return {scanForShips=function() return {} end} end}
    env.textutils = {serialize=clone,unserialize=clone}
    env.fs = {getDir=function() return '' end,combine=function(_,name) return name end,
        exists=function(path) return files[path] ~= nil end,
        move=function(a,b) files[a],files[b]=nil,files[a] end,delete=function(path) files[path]=nil end,
        open=function(path,mode)
            return {write=function(value) files[path]=value end,readAll=function() return files[path] end,
                writeLine=function(line) log[#log+1]=line end,close=function() end}
        end}
    local air = {}
    for i=1,2560 do air[i] = {name='minecraft:air'} end
    env.commands = {getBlockInfos=function(x)
        if blocked and #pastes == 2 then return {} end
        return air
    end,exec=function(command)
        command = command:gsub('^execute in minecraft:overworld run ','')
        local op, pos = command:match('^forceload (%a+) (.+)$')
        if op == 'query' then return tickets[pos],{'is not marked for force loading'} end
        if op == 'add' then tickets[pos] = true; return true end
        if op == 'remove' then tickets[pos] = nil; return true end
        local x,z,id = command:match('^vmod schem place (%d+) 150 (%d+) %(0 [^ ]+ 0%) (f6f_%d+)%-$')
        if id then
            local previous = pastes[#pastes]
            assert(storage['testPastes.'..id..'.expiry'])
            if previous then
                assert(time-previous.paste >= 3000 and previous.start and time-previous.start >= 1200)
                assert(tonumber(z)-previous.z == 120)
            end
            pastes[#pastes+1] = {id=id,paste=time,x=tonumber(x),z=tonumber(z),ship=500+#pastes}
            return false,{'VMod does not acknowledge placement'}
        end
        local request = command:match('^data get storage f6f:coordinate_service testPastes%.(f6f_%d+)%.roms$')
        if request then
            for _,p in ipairs(pastes) do
                if p.id == request and time-p.paste >= 600 then
                    return true,{('s%d: "%s-2"'):format(p.ship,p.id)}
                end
            end
            return false
        end
        local path,value = command:match("^data modify storage f6f:coordinate_service ([%w_.]+) set value '(.+)'$")
        if path then
            storage[path]=value
            for _,p in ipairs(pastes) do
                local prefix = 'ships.s'..p.ship
                if path == prefix..'.assignment' then
                    assert(not p.start)
                    local fields = {}
                    for field in value:gmatch('[^|]+') do fields[#fields+1]=field end
                    assert(fields[2]==p.id and fields[8]=='launch' and fields[9]=='pasted-dry' and #fields==11)
                    assert(tonumber(fields[4])==p.x and tonumber(fields[6])==6100 and tonumber(fields[7])==0)
                    assert(tonumber(fields[10]) > 0 and tonumber(fields[11]) > time)
                    p.start=time
                    storage[prefix..'.status']=p.id..'|airborne'
                    storage[prefix..'.formation']=('%s|%d|0'):format(p.id,time)
                end
            end
            return true
        end
        path = command:match('^data get storage f6f:coordinate_service ([%w_.]+)$')
        if path then return storage[path] ~= nil,{"value: '"..(storage[path] or '').."'"} end
        path = command:match('^data remove storage f6f:coordinate_service ([%w_.]+)$')
        if path then storage[path]=nil; return true end
        local name = command:match('^vs delete (f6f_%d+%-%d*)$')
        if name then deleted[name]=true; return true end
        assert(command:match('^vmod schem load%-from%-sever '),command)
        return true
    end}
    assert(env.loadfile('f6fDispatchFleet.lua'))('dry-run','5000','18','6100','0')
    assert(#pastes == (blocked and 2 or 5))
    local ids, lanes = {}, {}
    for _,p in ipairs(pastes) do
        assert(not ids[p.id] and not lanes[p.x]); ids[p.id],lanes[p.x]=true,true
        assert(deleted[p.id..'-2'] and not storage['ships.s'..p.ship..'.assignment'])
    end
    assert(not next(tickets),'Force-loaded chunks leaked')
    local report=table.concat(log,'\n')
    for _,event in ipairs({'paste','registered','flight_start','dive_entry','min_separation','entry_spread'}) do
        assert(report:find(','..event..',',1,true),event..' not logged')
    end
    if blocked then assert(report:find(',launch_stop,',1,true)) end
end
exercise(false)
exercise(true)
print('Five-plane dry dispatch: launch pacing, unique lanes, telemetry, isolated cleanup, and blocked-slot stop passed.')
