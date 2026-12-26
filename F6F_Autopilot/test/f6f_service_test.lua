local service = dofile("f6fService.lua")

local origin = {x=-3.25,y=18.62,z=2.5}
local point = assert(service.raycast(origin,{x=0,y=-1,z=0},16,function(x,y,z)
    assert(x == -4 and z == 2)
    if y == 12 then return "hit" end
end))
assert(point.x == origin.x and point.z == origin.z and math.floor(point.y) == 12)
assert(not service.raycast(origin,{x=0,y=-1,z=0},16,function(_,y)
    if y == 14 then return "unloaded" end
    if y == 12 then return "hit" end
end))
assert(not service.raycast(origin,{x=1,y=0,z=0},4,function() end))

local assignment = {"1","f6f_2289","60000","-3.25","12.9999","2.5","45","prepare","existing"}
local decoded = assert(service.assignment(assignment,2000))
assert(decoded.existing and decoded.coordinate.y == 12.9999 and decoded.coordinate.x == -3.25)
assert(not service.assignment(assignment,60001))
assignment[1] = "2"
assert(not service.assignment(assignment,2000))

local function decodePasted(mode, ...)
    return service.assignment({"1","f6f_2289","60000","-3.25","12.9999","2.5","45","launch",mode,...},2000)
end
local live = assert(decodePasted("pasted","6.5","64000"),"Live pasted formation must decode")
assert(not live.existing and not live.dryRun and not live.testDeparture)
assert(live.formation.halfWidth == 6.5 and live.formation.entryAt == 64000)
local dry = assert(decodePasted("pasted-dry","6.5","64000"))
assert(dry.dryRun and dry.testDeparture and dry.formation.halfWidth == 6.5 and dry.formation.entryAt == 64000)
local oldLive, oldDry, oldTest = assert(decodePasted("pasted")), assert(decodePasted("pasted-dry")),
    assert(decodePasted("test"))
assert(not oldLive.dryRun and not oldLive.testDeparture and not oldLive.formation)
assert(oldDry.dryRun and oldDry.testDeparture and not oldDry.formation)
assert(oldTest.dryRun and not oldTest.testDeparture and not oldTest.formation)
assert(not decodePasted("test","6.5","64000") and not decodePasted("existing","6.5","64000"))
assert(not decodePasted("pasted","6.5") and not decodePasted("pasted","0","64000")
    and not decodePasted("pasted","6.5","64000.5"))

local function runTail(shipId, events)
    local power, steering, now = nil,nil,1000
    local offer, ack
    local flapCalls = 0
    local env = setmetatable({}, {__index=_G})
    local side, channel = "right",service.channel
    env.ship = {getId=function() return shipId end}
    env.fs = {getDir=function() return "" end, combine=function(_,file) return file end}
    env.shell = {getRunningProgram=function() return "f6fRom.lua" end}
    env.loadfile = function(name) return setfenv(assert(loadfile(name)),env) end
    env.redstone = {setAnalogOutput=function(_,value) power = value end}
    env.peripheral = {
        wrap=function() return {open=function(ch) assert(ch == channel) end,close=function() end,
            transmit=function(ch,reply,msg)
                assert(ch == channel and reply == channel and msg.ship == tostring(shipId))
                if msg.kind == "offer" then offer = msg.tail end
                if msg.kind == "ack" then ack = msg.sequence end
            end} end,
        call=function(_,_,value) steering = value; flapCalls = flapCalls+1 end,
    }
    local function packet(kind,source,seq,throttle,rudder)
        return "modem_message",side,channel,channel,{kind=kind,ship=tostring(source),release="f6f-v0.1.0",
            main="test_session",tail=offer,sequence=seq,time=now,throttle=throttle,rudder=rudder}
    end
    local inspect = function(throttle,rudder) assert(power == throttle and steering == rudder) end
    local timeline = events(packet,inspect,function() return offer,ack,flapCalls end,function() now = now+1010 end)
    local index = 0
    env.os = {getComputerID=function() return 27 end, epoch=function() return now end,
        startTimer=function() return 1 end,pullEventRaw=function() index=index+1; return timeline[index]() end}
    local messages = {}
    env.print = function(message) messages[#messages+1] = message end
    setfenv(assert(loadfile("f6fRom.lua")),env)("tail","f6f-v0.1.0")
    inspect(0,0)
    return table.concat(messages,"\n")
end

local tailStatus = runTail(101,function(packet,inspect,link,advance)
    return {
        function() inspect(0,0); return packet("hello",102) end,
        function() assert(not link()); return packet("hello",101) end,
        function() assert(link()); return packet("control",101,1,0,0) end,
        function() local _,ack=link(); assert(ack==1); return packet("control",101,2,8,4) end,
        function() inspect(8,4); return packet("control",102,3,10,9) end,
        function() inspect(8,4); return packet("control",101,2,12,6) end,
        function() inspect(8,4); return packet("control",101,3,9,4) end,
        function()
            local _,ack,calls=link()
            assert(ack==3 and calls==2,"Repeated rudder command must acknowledge without writing the same angle")
            inspect(9,4)
            return packet("control",101,4,8,4)
        end,
        function() inspect(8,4); advance(); return "timer",1 end,
        function() inspect(0,0); return "terminate" end,
    }
end)
assert(tailStatus:find("F6F tail started",1,true))
assert(tailStatus:find("Paired with onboard main.",1,true))
assert(tailStatus:find("Main link lost.",1,true))
runTail(102,function(packet,inspect,link)
    return {
        function() return packet("hello",101) end,
        function() assert(not link()); inspect(0,0); return packet("hello",102) end,
        function() assert(link()); return "terminate" end,
    }
end)

print("F6F coordinate raycast, assignment and isolated tail watchdog tests passed")

-- Exercise both ROMs across the takeoff-to-climb power change. Deliver
-- modem messages synchronously so a lost ACK here cannot be network lag.
local function testClimbLink(liveFormation,reconnect)
    local now, power, lastAck = 1000, 0, 0
    local radio, tail, disconnected
    local function deliver(receiver, channel, reply, packet)
        local ok, message = coroutine.resume(receiver,"modem_message","right",channel,reply,packet)
        assert(ok,message)
    end
    local function environment(role)
        local env = setmetatable({}, {__index=_G})
        env.ship = {getId=function() return 13 end,getName=function() return "f6f_456-2" end}
        env.fs = {getDir=function() return "" end,combine=function(_,name) return name end}
        env.shell = {getRunningProgram=function() return "f6fRom.lua" end}
        env.os = {epoch=function() return now end,startTimer=function() return 1 end,
            pullEventRaw=coroutine.yield,pullEvent=function() return coroutine.yield() end}
        env.print = function() end
        env.redstone = {setAnalogOutput=function(_,value) if role=="tail" then power=value end end}
        env.peripheral = {call=function() end,wrap=function() return {
            open=function() end,close=function() end,
            transmit=function(channel,reply,packet)
                if disconnected then return end
                if packet.kind=="ack" then lastAck=packet.sequence end
                deliver(role=="main" and tail or radio,channel,reply,packet)
            end,
        } end}
        env.loadfile = function(name) return setfenv(assert(loadfile(name)),env) end
        env.pcall = function(fn,...) return true,fn(...) end
        return env
    end
    local main = environment("main")
    local receiver = environment("tail")
    tail = coroutine.create(function() receiver.loadfile("f6fRom.lua")("tail","test") end)
    assert(coroutine.resume(tail))
    main.parallel = {waitForAny=function(loop,listen)
        radio = coroutine.create(listen)
        assert(coroutine.resume(radio))
        loop()
    end}
    local registered, formationWrites = false, {}
    main.commands = {exec=function(command)
        if command == "data get storage f6f:coordinate_service testPastes.f6f_456.expiry" then
            return true,{'value: "60000"'}
        end
        if command:match("^execute if data storage") then
            assert(lastAck > 0,"Registration must follow tail acknowledgement")
            assert(command == "execute if data storage f6f:coordinate_service testPastes.f6f_456.expiry run data modify storage f6f:coordinate_service testPastes.f6f_456.roms.s13 set value 'f6f_456-2'")
            registered=true
        end
        if command:find(".assignment",1,true) then
            local wire = liveFormation and "f6f_456|60000|4700|18|5609|0|launch|pasted|6.5|64000"
                or "f6f_13|60000|4700|18|5609|0|launch|existing"
            return true,{'data "1|'..wire..'"'}
        end
        local formation = command:match("^data modify storage f6f:coordinate_service ships%.s13%.formation set value '(.+)'$")
        if formation then formationWrites[#formationWrites+1] = formation end
        return true,{}
    end}
    main.sleep = function(seconds)
        if seconds == 0.25 then return coroutine.yield() end -- End the fixture on an idle service poll.
        now=now+seconds*1000
    end
    local loadProgram = main.loadfile
    local config = loadProgram("autoPilotF6F.config.lua")()
    local checked = false
    main.loadfile = function(name)
        if name ~= "autoPilotF6F.lua" then return loadProgram(name) end
        return function(flight)
            if liveFormation then
                assert(not flight.existing and not flight.dryRun and not flight.testDeparture)
                assert(flight.formation.halfWidth == 6.5 and flight.formation.entryAt == 64000)
            else
                assert(flight.existing and not flight.formation and not flight.onDiveEntry)
            end
            flight.onTakeoff()
            flight.link.update(now,15,0)
            flight.onAirborne()
            local airborneAt = now
            local before = lastAck
            for i=1,12 do
                now = now+100
                local demand = config.cruiseThrottle+config.throttleGain*(config.cruiseSpeed-33.8)
                flight.link.update(now,demand,0)
            end
            assert(lastAck==before+12 and power==15,"Tail must acknowledge every climb command")
            now=now+100
            flight.link.update(now,-2,0)
            assert(lastAck==before+13 and power==0)
            if reconnect then
                now = now+100
                flight.link.update(now,12,0)
                assert(power==12,"Fixture must lose an active tail link")
                now = now+4404
                assert(coroutine.resume(tail,"timer",1))
                disconnected = true
                local previousAck = lastAck
                for _=1,60 do
                    now = now+100
                    flight.link.update(now,12,0)
                    assert(power==0 and lastAck==previousAck,"Tail must remain neutral during outage")
                end
                disconnected = false
                local reacquired = false
                for _=1,30 do
                    now = now+100
                    flight.link.update(now,12,0)
                    if power==12 then reacquired = true; break end
                end
                assert(reacquired and lastAck>previousAck,"Flight must resume tail control after prolonged silence")
            end
            if liveFormation then
                flight.onDiveEntry(now)
                flight.onDiveEntry(now+100)
                assert(#formationWrites == 2)
                assert(formationWrites[1] == ("f6f_456|%.0f|0"):format(airborneAt))
                assert(formationWrites[2] == ("f6f_456|%.0f|%.0f"):format(airborneAt,now))
            else
                assert(#formationWrites == 0)
            end
            checked=true
            coroutine.yield()
        end
    end
    local mission = coroutine.create(function() main.loadfile("f6fRom.lua")("main","test") end)
    local ok,err = coroutine.resume(mission)
    assert(ok,err)
    assert(registered and checked,"Paired ROM did not launch the assignment")
end
testClimbLink()
testClimbLink(true)
testClimbLink(false,true)

local function runDispatcher(mode,targetOnly,scenario)
    local testFlight = mode == "spawn-test"
    local env = setmetatable({}, {__index=_G})
    local time,placed,announced,removed = 1000,false,false,0
    local rayReads, chunkChecks = 0,0
    local storage,files,tickets = {},{},{}
    local scores = {f6f_spy=1}
    local selected = mode == "existing" and "101" or "102"
    local visibleAt,receiptAt,pasteName
    local islandIds = {"100","101","102"}
    local lost, pasteCount, deleteAttempts, remaining = false,0,{},{}
    local refusedTicket
    if scenario == "lost" then
        env.math = setmetatable({random=function() return 0 end},{__index=math})
        remaining.unrelated = true
    end
    env.print = function(message)
        if testFlight then
            local outcome = scenario == "duplicate" and "Multiple main ROMs registered"
                or scenario == "timeout" and "No paired main ROM registered"
                or targetOnly and "received target" or "Recovered. Manual control."
            if message:find(outcome,1,true) then announced=true end
        end
    end
    -- ComputerCraft allows yielding through pcall. The desktop Lua 5.1 VM does not.
    env.pcall = function(fn,...) return true,fn(...) end
    env.os = {epoch=function() return time end}
    env.sleep = function(seconds) coroutine.yield(seconds) end
    env.fs = {
        getDir=function() return "" end,combine=function(_,name) return name end,
        exists=function(path) return files[path] ~= nil end,
        move=function(from,to) files[to],files[from] = files[from],nil end,
        delete=function(path) files[path]=nil end,
        open=function(path,kind)
            if kind=="w" then return {write=function(data) files[path]=data end,close=function() end} end
            return {readAll=function() return files[path] end,close=function() end}
        end,
    }
    env.shell = {getRunningProgram=function() return "f6fDispatch.lua" end}
    env.peripheral = {find=function() end}
    env.loadfile = function(name)
        return setfenv(assert(loadfile(name)),env)
    end
    local function copy(value)
        if type(value) ~= "table" then return value end
        local result = {}
        for key,entry in pairs(value) do result[key] = copy(entry) end
        return result
    end
    env.textutils = {serialize=copy,unserialize=copy,
        serializeJSON=function(value) return value.text or value[1].text end}
    env.commands = {
        getBlockPosition=function() return 0,10,0 end,
        getBlockInfo=function(x,y,z)
            assert(testFlight and not targetOnly and x==0 and y==20 and z==0)
            return {name="minecraft:air"}
        end,
        getBlockInfos=function(_,y,_,_,top)
            assert(not testFlight,"Spawn test must not scan the launch volume")
            if top-y == 3 then
                rayReads = rayReads+1
                local blocks = {}
                for i=1,64 do
                    local blockY = y+math.floor((i-1)/16)
                    blocks[i] = {name=blockY == 8 and "minecraft:stone" or "minecraft:air"}
                end
                return blocks
            end
            assert(mode ~= "existing","Existing mode checked the VMod spawn volume")
            local blocks={}
            for i=1,2560 do blocks[i]={name="minecraft:air"} end
            return blocks
        end,
        exec=function(command)
            command=command:gsub("^execute in minecraft:overworld run ","")
            if command=="list" then return true,{"There are 1 of a max of 20 players online: Tester"} end
            local score=command:match("^scoreboard players get Tester (%w[%w_]+)$")
            if score then return true,{"Tester has "..(scores[score] or 0)} end
            score=command:match("^scoreboard players set Tester (%w[%w_]+) 0$")
            if score then scores[score]=0; return true end
            if command:find("data get entity Tester Pos",1,true) then return true,{"Tester: [0d, 16d, 0d]"} end
            if command:find("data get entity Tester Rotation",1,true) then return true,{"Tester: [0f, 90f]"} end
            if command:match("^execute if loaded") then chunkChecks=chunkChecks+1; return true end
            if command:match("^tellraw Tester F6F coordinate") then scores.f6f_go=1; return true end
            if command:match("^tellraw Tester F6F aircraft contact lost") then
                assert(time < 30000 and command:find("Cleanup pending",1,true))
                lost=true
                return true
            end
            if command:match("^tellraw Tester Recovered") or command:match("^tellraw Tester F6F recovered") then
                announced=true; return true
            end
            local action,position=command:match("^forceload (%w+) (.+)$")
            assert(not action or mode ~= "existing","Existing mode issued a chunk ticket command")
            assert(not action or not targetOnly,"Target-only test issued a chunk ticket command")
            if action=="query" then return tickets[position] == true,{"is not marked for force loading"} end
            if action=="add" then tickets[position]=true; return true end
            if action=="remove" then
                if scenario=="lost" and pasteCount==1 then
                    refusedTicket = refusedTicket or position
                    if refusedTicket == position then return false,{"Temporary ticket failure"} end
                end
                tickets[position]=nil; removed=removed+1; return true
            end
            local delete = command:match("^vs delete (.+)$")
            if delete then
                assert(not testFlight and mode ~= "existing" and delete:match("^f6f_%d+%-%d?$"))
                deleteAttempts[delete] = (deleteAttempts[delete] or 0)+1
                if scenario == "lost" and pasteCount == 1 and delete:match("%-1$") and deleteAttempts[delete] == 1 then
                    return false,{"Temporary deletion failure"}
                end
                local count = remaining[delete] and 1 or 0
                remaining[delete] = nil
                return count > 0,{("Deleted %d ships!"):format(count)},count
            end
            if command:match("^vmod schem") then
                assert(not targetOnly,"Target-only test called VMod")
                assert(mode ~= "existing","Existing mode called VMod")
                local x,y,z=command:match("^vmod schem place (%-?%d+) (%d+) (%-?%d+)")
                if x then
                    assert(tonumber(y)==(testFlight and 20 or 150))
                    assert(not placed or scenario=="lost" and lost and pasteCount==1,"Duplicate placement")
                    placed=true
                    pasteCount=pasteCount+1
                    visibleAt=time+(testFlight and 70000 or 0)
                    pasteName = assert(command:match("(f6f_%d+%-)$"))
                    if not testFlight then
                        for index=0,2 do remaining[pasteName..index] = true end
                    end
                    assert(storage["testPastes."..pasteName:sub(1,-2)..".expiry"])
                end
                return false -- VMod return value is not a placement acknowledgement.
            end
            assert(not command:match("^vs teleport") and not command:match("^vs set%-static"),
                "Dispatch must leave the aircraft free to fly under its own power")
            local field,value=command:match("^data modify storage f6f:coordinate_service ([%w_.]+) set value '(.+)'$")
            if field then
                storage[field]=value
                local request=value:match("^1|([^|]+)")
                if field:match("assignment$") then
                    if testFlight then
                        assert(not scenario and field=="ships.s"..selected..".assignment",
                            "Target was delivered to the wrong island or during a failed test")
                        local decoded = assert(service.assignment({value:match(
                            "^(.-)|(.-)|(.-)|(.-)|(.-)|(.-)|(.-)|(.-)|(.-)$")},time))
                        assert(decoded.dryRun and not decoded.existing)
                        assert(decoded.coordinate.x==4714.5 and decoded.coordinate.y==18
                            and decoded.coordinate.z==5925.5)
                    end
                    local status="ships.s"..selected..".status"
                    if value:find("|prepare|",1,true) then
                        assert(targetOnly,"Only the target receipt test should use prepare")
                        storage[status]=request.."|target_received|4714.5|18|5925.5"
                        receiptAt=time+60000
                    end
                    if value:find("|launch|",1,true) then
                        assert(not targetOnly,"Target-only test issued a launch assignment")
                        if pasteName then assert(time<visibleAt+1000,"Dispatch delayed after ROM registration") end
                        if scenario == "lost" then
                            local assignment = assert(service.assignment({value:match(
                                "^(.-)|(.-)|(.-)|(.-)|(.-)|(.-)|(.-)|(.-)|(.-)$")},time))
                            assert(assignment.dryRun and assignment.testDeparture)
                        end
                        if scenario=="lost" and pasteCount==1 then
                            storage[status]=request.."|airborne"
                            storage["ships.s"..selected..".position"]=time.."|800|150|0"
                        else
                            storage[status]=request.."|recovered|1|152|3"
                        end
                    end
                end
                return true
            end
            field=command:match("^data get storage f6f:coordinate_service ([%w_.]+)$")
            if field and field:match("^testPastes%.f6f_%d+%.roms$") then
                if not pasteName or time<visibleAt or scenario=="timeout" then return false end
                local report = ('s%s: "%s2"'):format(islandIds[3],pasteName)
                if scenario=="duplicate" then
                    report = report..(", s%s: '%s0'"):format(islandIds[1],pasteName)
                end
                return true,{"Storage f6f:coordinate_service has the following contents: {"..report.."}"}
            end
            if testFlight and field and field:match("status$") and receiptAt and time<receiptAt then return false end
            if field then return storage[field] ~= nil,{"value: '"..(storage[field] or "").."'"} end
            field=command:match("^data remove storage f6f:coordinate_service ([%w_.]+)$")
            if field then storage[field]=nil; return true end
            return true
        end,
    }
    env.parallel = {waitForAny=function(...)
        local threads={}
        for _,fn in ipairs({...}) do threads[#threads+1]={coroutine.create(fn),time} end
        for _=1,testFlight and 2500 or 400 do
            for _,thread in ipairs(threads) do
                if time>=thread[2] then
                    local ok,delay=coroutine.resume(thread[1])
                    assert(ok,tostring(delay))
                    thread[2]=time+delay*1000
                end
            end
            if announced or lost and pasteCount==1 and not env.restarted then return end
            time=time+100
        end
    end}
    local file = assert(io.open("f6fDispatch.lua","r"))
    local source = file:read("*a")
    file:close()
    source = source:gsub("area = {[^}]+}", "area = {minX=-1500,maxX=1500,minZ=-1500,maxZ=1500}",1)
        :gsub("pasteYawOffset = nil","pasteYawOffset = 0",1)
        :gsub("validatedSchematic = false","validatedSchematic = true",1)
    if scenario == "lost" then source = source:gsub("releaseEnabled = true","releaseEnabled = false",1) end
    local dispatcher = setfenv(assert(loadstring(source,"@f6fDispatch.lua")),env)
    if testFlight then
        env.parallel.waitForAny(function() dispatcher(mode,targetOnly and "target" or "flight",selected) end)
        assert(rayReads==0 and chunkChecks==0)
    else
        dispatcher(mode,selected)
        if scenario == "lost" then
            assert(lost and next(tickets) and files["/f6f-dispatch.state"].active == false)
            env.restarted = true
            scores.f6f_spy = 1
            dispatcher(mode,selected)
            assert(pasteCount == 2 and remaining.unrelated
                and not next(files["/f6f-dispatch.state"].cleanup),"Restart did not complete isolated cleanup")
            remaining.unrelated = nil
            assert(not next(remaining),"A dispatched island survived cleanup")
        else
            assert(rayReads == 3 and chunkChecks == 1,"Designation did not batch reads or reuse its chunk check")
        end
    end
    assert(announced and placed == (mode~="existing" and not targetOnly)
        and not next(tickets) and (mode=="existing" or targetOnly or removed>0),
        ("Dispatcher incomplete (%s): placed=%s, reported=%s, removed=%d"):format(
            tostring(mode),tostring(placed),tostring(announced),removed))
end

runDispatcher()
runDispatcher(nil,false,"lost")
runDispatcher("existing")
runDispatcher("spawn-test")
runDispatcher("spawn-test",true)
runDispatcher("spawn-test",false,"duplicate")
runDispatcher("spawn-test",false,"timeout")
print("F6F mocked dispatcher spawned, existing, and spawn-test target handoff workflows passed")
