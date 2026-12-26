local function exercise(spotter,scenario)
    local time, storage, files, tickets, pastes, deleted, log = 100000, {}, {}, {}, {}, {}, {}
    local scores, prompts, cancellations, rayReads, randomCalls = {}, 0, 0, 0, 0
    local firstDeleteAt, failedDeletes = nil,0
    local rejectedSortie
    local allowCleanup = false
    local beforeAssignment
    local centerX,centerY,centerZ = spotter and 3350.25 or 5000,spotter and 31.9999 or 18,spotter and 6100.75 or 6100
    local steps = {
        {spy=1}, -- Ineligible to designate.
        {team=true,spy=1}, {team=true,cancel=1,go=1}, {team=true,go=1},
        {team=true,spy=1}, {go=1}, {team=true,go=1}, -- Team lost after designation.
        {team=true,spy=1,x=3350.25}, {team=true,go=1}, -- Center inside the area; lanes outside it.
    }
    local confirmedAt = 100000+(#steps-1)*1000
    local step
    local env = setmetatable({}, {__index=_G})
    env.math = setmetatable({random=function() randomCalls=randomCalls+1; return 0 end}, {__index=math})
    local function clone(value, seen)
        if type(value) ~= 'table' then return value end
        seen = seen or {}
        assert(not seen[value], 'Cannot serialize table with repeated entries')
        seen[value] = true
        local result = {}
        for key,item in pairs(value) do result[key] = clone(item, seen) end
        return result
    end
    env.loadfile = function(path)
        local chunk,err = loadfile(path)
        -- CraftOS injects shell into the entry program, not into loadfile's default environment.
        local loadedEnv = env
        if path == 'f6fDispatch.lua' then
            loadedEnv = setmetatable({}, {__index=function(_,key)
                if key ~= 'shell' then return env[key] end
            end})
        end
        return chunk and setfenv(chunk,loadedEnv),err
    end
    env.os = {epoch=function() return time end}
    local terminal, peakAirborne = {}, 0
    local spotterWaits = 0
    env.print = function(line)
        terminal[#terminal+1] = tostring(line)
        if spotter and tostring(line):find('Waiting for an eligible F6F Spotter',1,true) then
            spotterWaits = spotterWaits+1
            if spotterWaits == 2 then error('Terminated',0) end
        end
    end
    env.sleep = function(seconds)
        time = time+math.floor(seconds*1000+0.5)
        assert(time < 510000,'Fleet did not finish')
        if scenario == 'interrupt' and not allowCleanup and firstDeleteAt then error('Terminated',0) end
        if beforeAssignment and not allowCleanup then
            local p = pastes[1]
            files['/f6f-dispatch.state'] = beforeAssignment
            storage['ships.s'..p.ship..'.assignment'],storage['ships.s'..p.ship..'.status'] = nil,nil
            p.assignedAt = nil
            error('Terminated',0)
        end
        local airborne = 0
        for _,p in ipairs(pastes) do
            if not (scenario == 'no-start' and p == pastes[1]) and p.assignedAt and not p.start and time-p.assignedAt >= 11000 then
                p.start = time
                local prefix = 'ships.s'..p.ship
                storage[prefix..'.status'] = p.id..'|airborne'
                storage[prefix..'.formation'] = ('%s|%d|0'):format(p.id,time)
            end
            if p.start then
                local prefix = 'ships.s'..p.ship
                local distance = (time-p.start)/25
                local drift = p == pastes[1] and time-p.start < 2000 and -20 or 0
                storage[prefix..'.position'] = ('%d|%d|150|%.2f'):format(time,p.x+drift,p.z+distance)
                if time-p.start >= 29000 and not p.entered then
                    p.entered = true
                    storage[prefix..'.formation'] = ('%s|%d|%d'):format(p.id,p.start,time)
                end
                if time-p.start >= 45000 then
                    local outcome = scenario == 'failures' and p == pastes[1] and 'failed|1|150|3|failed'
                        or scenario == 'failures' and p == pastes[2] and 'recovered|1|150|3|departure_timeout'
                        or 'recovered|1|150|3|departed'
                    storage[prefix..'.status'] = p.id..'|'..outcome
                else
                    airborne = airborne+1
                end
            end
        end
        peakAirborne = math.max(peakAirborne,airborne)
    end
    env.shell = {getRunningProgram=function() return 'f6fDispatchFleet.lua' end}
    env.peripheral = {find=function()
        if not spotter then return {scanForShips=function()
            for _,p in ipairs(pastes) do if p.assignedAt then return {} end end
            if allowCleanup and beforeAssignment then return {} end
            error('Unexpected pre-assignment fleet radar scan')
        end} end
    end}
    env.textutils = {serialize=clone,unserialize=clone,serializeJSON=function(message)
        if message[1] then
            prompts = prompts+1
            local expected = step.x and '3350.25' or '5000.25'
            assert(message[1].text:find(expected..', 32.00, 6100.75',1,true),message[1].text)
            assert(message[2].clickEvent.value == '/trigger f6f_go set 1')
            assert(message[3].clickEvent.value == '/trigger f6f_cancel set 1')
        elseif message.text == 'Designation cancelled.' then
            cancellations = cancellations+1
        end
        return '"message"'
    end}
    env.fs = {getDir=function() return '' end,combine=function(_,name) return name end,
        exists=function(path) return files[path] ~= nil end,
        move=function(a,b) files[a],files[b]=nil,files[a] end,delete=function(path) files[path]=nil end,
        open=function(path,mode)
            return {write=function(value)
                    assert(not spotter or time >= confirmedAt,'Journal written before eligible confirmation')
                    files[path]=value
                end,readAll=function() return files[path] end,
                writeLine=function(line) log[#log+1]=line end,close=function() end}
        end}
    local air = {}
    for i=1,2560 do air[i] = {name='minecraft:air'} end
    env.commands = {getBlockInfos=function(x,y,z,x1)
        if x1-x == 3 then
            rayReads = rayReads+1
            local cube = {}
            for i=1,64 do cube[i] = air[i] end
            if y == 28 then
                local blockX = math.floor(step.x or 5000.25)
                cube[3*16+(blockX-x)+1] = {name='minecraft:stone'}
            end
            return cube
        end
        error('Fleet must not probe spawn blocks')
    end,exec=function(command)
        command = command:gsub('^execute in minecraft:overworld run ','')
        if spotter then
            if command == 'list' then
                step = assert(steps[(time-100000)/1000+1],'Expected fleet to start after confirmation')
                scores = {f6f_spy=step.spy,f6f_go=step.go,f6f_cancel=step.cancel}
                return true,{'There are 1 of a max of 20 players online: Pilot'}
            end
            if command:match('^execute if entity @a') then return step.team end
            if command:match('^execute if data entity Pilot ') or command:match('^tellraw Pilot ')
                or command:match('^scoreboard objectives add ') or command:match('^scoreboard players enable ')
                or command:match('^execute if loaded ') then return true end
            local objective = command:match('^scoreboard players get Pilot (%w+_%w+)$')
            if objective then return true,{('Pilot has %d'):format(scores[objective] or 0)} end
            objective = command:match('^scoreboard players set Pilot (%w+_%w+) 0$')
            if objective then scores[objective]=0; return true end
            if command == 'data get entity Pilot Pos' then
                assert(step.spy == 1,'Confirmation must use the saved point, not another look')
                return true,{('Pilot has the following entity data: [%.2fd, 40d, 6100.75d]'):format(step.x or 5000.25)}
            end
            if command == 'data get entity Pilot Rotation' then return true,{'[0f,90f]'} end
        end
        local op, pos = command:match('^forceload (%a+) (.+)$')
        if op == 'query' then return tickets[pos],{'is not marked for force loading'} end
        if op == 'add' then
            if scenario == 'prepare-failure' and not rejectedSortie then
                rejectedSortie = true
                return false
            end
            tickets[pos] = true
            return true
        end
        if op == 'remove' then tickets[pos] = nil; return true end
        local x,z,yaw,id = command:match('^vmod schem place (%d+) 150 (%d+) %(0 ([^ ]+) 0%) (f6f_%d+)%-$')
        if id then
            local previous = pastes[#pastes]
            assert(storage['testPastes.'..id..'.expiry'])
            if previous then
                assert(time-previous.pasteDone >= 3000 and time-previous.pasteDone <= 3200,
                    'Paste did not follow the prior completion by about 3 s')
                assert(tonumber(z)-previous.z == 120)
            end
            local index = #pastes+1+(rejectedSortie and 1 or 0)
            assert(tonumber(x)==math.floor(centerX)+(index-3)*96
                and tonumber(z)==math.floor(centerZ+0.5)-800-(5-index)*120,'Spawn anchor moved')
            if scenario == 'overlap-cleanup' and index == 2 then
                assert(firstDeleteAt and failedDeletes > 0 and not deleted[pastes[1].id..'-2'],
                    'Second paste must occur while the first cleanup is retrying')
            end
            local p = {id=id,paste=time,x=tonumber(x),z=tonumber(z),yaw=tonumber(yaw),ship=499+index}
            pastes[#pastes+1] = p
            time = time+400 -- Synchronous paste command latency, excluded from the following gap.
            p.pasteDone = time
            if scenario == 'overlap-cleanup' and index == 1 then error('Unexpected paste error') end
            return false,{'VMod does not acknowledge placement'}
        end
        local request = command:match('^data get storage f6f:coordinate_service testPastes%.(f6f_%d+)%.roms$')
        if request then
            for _,p in ipairs(pastes) do
                if p.id == request and time-p.pasteDone >= 15000 then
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
                    assert(not p.assignedAt and time-p.pasteDone >= 15000)
                    local fields = {}
                    for field in value:gmatch('[^|]+') do fields[#fields+1]=field end
                    assert(fields[2]==p.id and fields[8]=='launch' and fields[9]=='pasted' and #fields==11)
                    assert(tonumber(fields[4])==centerX and tonumber(fields[5])==centerY
                        and tonumber(fields[6])==centerZ,'Assignment must use the exact confirmed center')
                    local heading = math.deg(math.atan2(p.x-centerX,centerZ-p.z))
                    assert(math.abs(tonumber(fields[7])-heading) <= 0.0000051,'Assignment heading must point to center')
                    assert(math.abs(p.yaw+heading) <= 0.00051,'Paste yaw must use the calibrated target heading')
                    local distance = math.sqrt((math.floor(centerX)-192-centerX)^2
                        +(math.floor(centerZ+0.5)-1280-centerZ)^2)
                    local timeline = spotter and confirmedAt or 100000
                    local nominal = timeline+26000+math.floor((distance-195)*25)+(p.ship-500)*2000
                    assert(tonumber(fields[10]) == 7 and tonumber(fields[11]) == nominal,
                        'Expected nominal approach timing from the batch timeline and sortie offset')
                    local request = assert(env.loadfile('f6fService.lua'))().assignment(fields,time)
                    assert(request and not request.dryRun and request.formation.entryAt == nominal,
                        'Onboard wire parser must receive live formation coordinates and time')
                    p.entryAt = tonumber(fields[11])
                    if scenario == 'interrupt-assignment' then
                        assert(not allowCleanup,'Resume attempted to issue a new launch assignment')
                        beforeAssignment = files['/f6f-dispatch.state']
                    end
                    p.assignedAt=time
                    storage[prefix..'.status']=p.id..'|takeoff'
                end
            end
            return true
        end
        path = command:match('^data get storage f6f:coordinate_service ([%w_.]+)$')
        if path then return storage[path] ~= nil,{"value: '"..(storage[path] or '').."'"} end
        path = command:match('^data remove storage f6f:coordinate_service ([%w_.]+)$')
        if path then storage[path]=nil; return true end
        local name = command:match('^vs delete (f6f_%d+%-%d*)$')
        if name then
            if pastes[1] and name:match('^(f6f_%d+)%-') == pastes[1].id then
                firstDeleteAt = firstDeleteAt or time
                if scenario == 'cleanup-error' and not allowCleanup then error('Temporary delete exception') end
                if time-firstDeleteAt <= 3000 or (scenario == 'no-start' and not allowCleanup) then
                    failedDeletes = failedDeletes+1
                    return false,{'Temporary delete failure'}
                end
            end
            deleted[name]=time
            return true
        end
        assert(command:match('^vmod schem load%-from%-sever '),command)
        return true
    end}
    local dispatch = assert(env.loadfile('f6fDispatchFleet.lua'))
    local oldOK,oldErr = pcall(dispatch,'dry-run','5000','18','6100','0')
    assert(not oldOK and tostring(oldErr):find('Usage:',1,true),'A runtime dry fleet option must not be available')
    if spotter then
        local ok,err = pcall(dispatch)
        assert(not ok and err=='Terminated' and spotterWaits==2,'Expected Spotter to wait for a new mission')
        assert(prompts==3 and cancellations==1 and rayReads==12 and randomCalls==1 and entityScans==1,'Unexpected spotter flow')
        assert(pastes[3].x==3350 and pastes[3].z==5061,'Middle lane not centered on the confirmed hit')
    elseif scenario == 'interrupt-assignment' then
        local ok,err = pcall(dispatch,'coordinate','5000','18','6100','0')
        assert(not ok and err=='Terminated','Expected interruption before assignment')
        allowCleanup = true
        -- A journal written by the old dispatcher still has per-member dry flags and no planned entry.
        for _,member in ipairs(files['/f6f-dispatch.state'].batch.jobs) do
            member.releaseEnabled,member.entryAt = false,nil
        end
        dispatch('resume')
        assert(#pastes==5 and not pastes[1].assignedAt and deleted[pastes[1].id..'-2'],'Resume must only monitor and clean up')
        local console = table.concat(terminal,'\n')
        assert(not console:find('Resume attempted to issue a new launch assignment',1,true),console)
        return
    elseif scenario == 'interrupt' or scenario == 'no-start' then
        local ok,err = pcall(dispatch,'coordinate','5000','18','6100','0')
        if scenario == 'interrupt' then
            assert(not ok and err=='Terminated','Expected Ctrl+T during pending cleanup')
        else
            assert(ok,err)
            local console = table.concat(terminal,'\n')
            assert(console:find('flight start within 30 seconds of assignment',1,true),'Missing startup failure')
            assert(console:find('Cleanup pending; run f6fDispatchFleet resume',1,true),'Missing pending cleanup warning')
        end
        assert(#pastes==5 and not deleted[pastes[1].id..'-2'],'Unresolved cleanup state was not retained')
        ok,err = pcall(dispatch,'coordinate','5000','18','6100','0')
        assert(not ok and tostring(err):find('run f6fDispatchFleet resume',1,true),
            'New fleet must be rejected while prior cleanup is pending')
        allowCleanup = true
        dispatch('resume')
        assert(#pastes==5 and deleted[pastes[1].id..'-2'] and not next(tickets),
            'Resume must finish cleanup without more pastes')
        local _,waits = table.concat(log,'\n'):gsub(',cleanup_wait,','')
        assert(waits==1,'Resume repeated the cleanup_wait log')
        return
    else
        dispatch('coordinate','5000','18','6100','0')
    end
    if scenario == 'cleanup-error' then
        assert(#pastes == 5 and not deleted[pastes[1].id..'-2'],'Expected first cleanup to stay pending')
        for i=2,5 do assert(deleted[pastes[i].id..'-2'],'Cleanup exception blocked another sortie cleanup') end
        allowCleanup = true
        dispatch('resume')
        assert(deleted[pastes[1].id..'-2'] and not next(tickets),'Pending cleanup did not resume')
        return
    end
    if scenario == 'prepare-failure' then
        assert(rejectedSortie and #pastes == 4 and not next(tickets),'Preparation failure did not allow remaining sorties')
        assert(table.concat(log,'\n'):find('pasted=4 completed=4 failed=1',1,true),
            'A failed preparation must count as a failed sortie even without a paste')
        return
    end
    assert(#pastes == 5,'Fleet should paste all five despite slow ROM startup:\n'..table.concat(terminal,'\n'))
    if scenario ~= 'overlap-cleanup' then
        assert(pastes[5].paste < pastes[1].assignedAt and pastes[1].assignedAt-pastes[1].pasteDone == 15000,
            'All five paste commands must start before the first 15 s registration completes')
        assert(peakAirborne == 5,'Expected all five mock aircraft airborne together')
    end
    assert(failedDeletes >= 8 and deleted[pastes[1].id..'-2']-firstDeleteAt > 3000,
        'Expected first cleanup to fail across multiple retry rounds')
    local ids, lanes = {}, {}
    for _,p in ipairs(pastes) do
        assert(not ids[p.id] and not lanes[p.x]); ids[p.id],lanes[p.x]=true,true
        assert(deleted[p.id..'-2'] and not storage['ships.s'..p.ship..'.assignment'])
    end
    assert(not next(tickets),'Force-loaded chunks leaked')
    local report=table.concat(log,'\n')
    local console = table.concat(terminal,'\n')
    local results = scenario == 'failures' and 'completed=3 failed=2'
        or scenario == 'overlap-cleanup' and 'completed=4 failed=1' or 'completed=5 failed=0'
    assert(report:find(',sortie_results,,"pasted=5 '..results..'"',1,true),
        'Failed and timed-out sorties must not count as completed:\n'..console)
    assert(report:find('batch_bearing=0.00',1,true),'Batch bearing must be logged separately')
    for _,p in ipairs(pastes) do
        local pasteLog = report:match(',paste,'..p.id..',"([^"]+)"')
        assert(pasteLog and tonumber(pasteLog:match('yaw=(%S+)'))==p.yaw,'Missing calibrated paste yaw in log')
    end
    local maxDrift = report:match(',max_cross_track,'..pastes[1].id..',"([%d.]+)"')
    if scenario ~= 'overlap-cleanup' then
        assert(maxDrift and tonumber(maxDrift) >= 20,'Off-axis motion should remain visible in diagnostics')
    end
    assert(not report:find(',launch_stop,',1,true),'Off-axis motion must not stop the fleet')
    local _,waits = report:gsub(',cleanup_wait,','')
    assert(waits==1 and report:find(',cleanup_wait,'..pastes[1].id..',',1,true),
        'Expected one cleanup_wait for the blocked request')
    if not spotter and not scenario then
        local starts,completionGaps = {},{}
        for i,p in ipairs(pastes) do
            starts[i] = p.paste-pastes[1].paste
            if i > 1 then completionGaps[i-1] = p.paste-pastes[i-1].pasteDone end
        end
        print(('Paste starts: %s ms; completion-to-next-start: %s ms; first ROM: +%d ms from paste completion; peak airborne: %d.')
            :format(table.concat(starts,', '),table.concat(completionGaps,', '),pastes[1].assignedAt-pastes[1].pasteDone,peakAirborne))
        print(('Coordinate fixture nominal entry: +%d ms from batch start, then 2000 ms per sortie.')
            :format(pastes[1].entryAt-100000))
    elseif scenario == 'overlap-cleanup' then
        print(('Cleanup overlap: first failed delete +%d ms, next paste +%d ms, first successful delete +%d ms (from first paste completion).')
            :format(firstDeleteAt-pastes[1].pasteDone,pastes[2].paste-pastes[1].pasteDone,
                deleted[pastes[1].id..'-2']-pastes[1].pasteDone))
    end
    for _,event in ipairs({'fleet_start','phase','paste','registered','flight_start','dive_entry','aircraft_finished',
        'min_separation','entry_spread'}) do
        assert(report:find(','..event..',',1,true),event..' not logged')
        assert(console:find(','..event..',',1,true),event..' not printed')
    end
end
exercise(false)
exercise(true)
exercise(false,'failures')
exercise(false,'overlap-cleanup')
exercise(false,'prepare-failure')
exercise(false,'cleanup-error')
exercise(false,'interrupt')
exercise(false,'no-start')
exercise(false,'interrupt-assignment')
print('Five-plane live dispatch fixture: common target, concurrent paste and cleanup, sortie failures, and legacy resume passed.')