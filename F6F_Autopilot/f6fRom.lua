local role, release = ...
assert(role == "main" or role == "tail", "Usage: f6fRom <main|tail> <release>")
assert(type(release) == "string" and release:match("^[%w_.%-]+$"), "Missing bundle version")
local root = fs.getDir(shell.getRunningProgram())
local service = assert(loadfile(fs.combine(root,"f6fService.lua")))()
local id = assert(ship and service.id(ship.getId()), "CC:VS ship ID unavailable")
local modem = assert(peripheral.wrap("right"), "Right modem unavailable")
local session = service.token()
local channel = service.channel
local lastStatus
local function status(text)
    if text ~= lastStatus then
        print(text)
        lastStatus = text
    end
end
local function send(kind, fields)
    fields.kind, fields.ship, fields.release = kind, id, release
    modem.transmit(channel, channel, fields)
end

local function message(side, destination, reply, m)
    if side == "right" and destination == channel and reply == channel and type(m) == "table"
        and m.ship == id and m.release == release then return m end
end

local function runTail()
    local throttleSide, flapSide = "front", "back"
    local owner, lastSequence, lastControl, appliedRudder
    local function flap(angle)
        if angle == appliedRudder then return true end
        local ok, result = pcall(peripheral.call,flapSide,"setAngle",angle)
        if ok and result ~= false then
            appliedRudder = angle
            return true
        end
        appliedRudder = nil
        return false
    end
    local function neutral()
        redstone.setAnalogOutput(throttleSide,0)
        lastControl = nil
        return flap(0)
    end
    local ok, problem = pcall(function()
        local flapReady = neutral()
        modem.open(channel)
        print(("F6F tail started (%s), ship %s."):format(release,id))
        status(flapReady and "Waiting for onboard main..." or "Waiting for rudder peripheral...")
        local timer = os.startTimer(0.1)
        while true do
            local event,a,b,c,d = os.pullEventRaw()
            local now = service.now()
            if event == "terminate" then return end
            if lastControl and now-lastControl >= 1000 then
                neutral()
                owner = nil
                status("Main link lost. Waiting to pair...")
            end
            if event == "peripheral_detach" and (a == flapSide or a == "right") then
                if a == flapSide then appliedRudder = nil end
                neutral()
                owner = nil
                if a == "right" then error("Tail modem detached") end
                status("Waiting for rudder peripheral...")
            elseif event == "timer" and a == timer then
                timer = os.startTimer(0.1)
            elseif event == "modem_message" then
                local m = message(a,b,c,d)
                if m and type(m.main) == "string" and #m.main <= 64 then
                    if m.kind == "hello" and (m.main == owner or (not owner and flap(0))) then
                        if not owner then status("Waiting for onboard main...") end
                        send("offer",{main=m.main,tail=session})
                    elseif m.kind == "control" and m.tail == session and (not owner or owner == m.main)
                        and service.number(m.throttle,0,15) and m.throttle%1 == 0
                        and service.number(m.rudder,-30,30) and service.number(m.time,now-999,now)
                        and service.number(m.sequence,1,1000000)
                        and (m.main ~= owner or m.sequence > (lastSequence or 0))
                        and (owner or (m.throttle == 0 and m.rudder == 0)) then
                        if not flap(m.rudder) then
                            neutral()
                            owner = nil
                            status("Rudder command failed. Waiting to pair...")
                        else
                            owner, lastSequence, lastControl = m.main,m.sequence,now
                            redstone.setAnalogOutput(throttleSide,m.throttle)
                            send("ack",{main=owner,tail=session,sequence=lastSequence})
                            status("Paired with onboard main.")
                        end
                    end
                end
            end
        end
    end)
    neutral()
    pcall(modem.close,channel)
    if not ok then error(problem,0) end
end

local function runMain()
    assert(commands,"F6F main must be a ROM Command Computer")
    local config = assert(loadfile(fs.combine(root,"autoPilotF6F.config.lua")))()
    local function neutral()
        for _,side in pairs(config.outputs) do redstone.setAnalogOutput(side,0) end
    end
    local turret, multiple, lastAck, sequence, ackSequence = nil,false,nil,0,0
    local function control(throttle,rudder)
        sequence = sequence+1
        send("control",{main=session,tail=turret,sequence=sequence,time=service.now(),
            throttle=throttle,rudder=rudder})
    end
    local function radio()
        while true do
            local _,a,b,c,d = os.pullEvent("modem_message")
            local m = message(a,b,c,d)
            if m and m.main == session and type(m.tail) == "string" then
                if m.kind == "offer" then
                    if turret and turret ~= m.tail then multiple = true else turret = m.tail end
                elseif m.kind == "ack" and m.tail == turret and service.number(m.sequence,ackSequence+1,sequence) then
                    lastAck,ackSequence = service.now(),m.sequence
                end
            end
        end
    end
    local function healthy()
        return not multiple and lastAck and service.now()-lastAck < 1000
    end
    local function pair()
        turret,multiple,lastAck = nil,false,nil
        for _ = 1,4 do
            send("hello",{main=session})
            sleep(0.15)
        end
        if not turret or multiple then return end
        control(0,0)
        sleep(0.2)
        return healthy()
    end
    local lastSend, rudder, sentThrottle, flying
    local retryAt, discoveryAt
    local owned = "ships.s" .. id
    local link = {
        update=function(now,throttle,slip,approachRudder)
            assert(not multiple,"Multiple tails answered during flight")
            if not healthy() then
                if not discoveryAt or now >= discoveryAt then
                    -- Forget stale offers and ACKs; a rebooted tail may have a new token.
                    turret,lastAck,ackSequence = nil,nil,sequence
                    retryAt,discoveryAt = now,now+1000
                end
                if now >= retryAt then
                    retryAt = now+200
                    status("Tail link lost. Retrying pairing...")
                    send("hello",{main=session})
                    if turret and not multiple then control(0,0) end
                end
                return 0,nil,nil
            end
            if discoveryAt then
                retryAt,discoveryAt,lastSend,rudder = nil,nil,nil,0
                status("Tail link restored. Resuming flight control.")
            end
            if not lastSend or now-lastSend >= 100 then
                local correction = slip and math.min(math.max((math.abs(slip)-2)*0.5,0),5) or 0
                local demand = approachRudder or ((slip and slip < 0) and -correction or correction)
                rudder = (rudder or 0)+math.min(math.max(demand-(rudder or 0),-2),2)
                sentThrottle = math.floor(math.min(15,math.max(0,throttle))+0.5)
                control(sentThrottle,rudder)
                lastSend = now
            end
            return rudder,sentThrottle,lastSend
        end,
        close=function() if turret then pcall(control,0,0) end end,
    }
    local function serviceLoop()
        while true do
            if pair() then
                status("Tail paired. On standby for coordinate request.")
                local name = ship.getName()
                service.reportTestPaste(name,id)
                local request = service.assignment(service.get(owned..".assignment"),service.now())
                local previous = service.get(owned..".status")
                if request and request.dryRun and request.phase == "prepare" then
                    if not previous or previous[1] ~= request.id or previous[2] ~= "target_received" then
                        local target = request.coordinate
                        service.set(owned..".status",request.id,"target_received",
                            ("%.5f"):format(target.x),("%.5f"):format(target.y),("%.5f"):format(target.z))
                        print(("Test target received: %.2f %.2f %.2f"):format(target.x,target.y,target.z))
                    end
                elseif request and request.phase == "launch"
                    and (request.existing or service.pasteRequest(name) == request.id)
                    and (not previous or previous[1] ~= request.id) then
                    service.set(owned..".status",request.id,"preparing")
                    status("Preparing coordinate flight.")
                    local outcome
                    local flightStart, firstEntry, onDiveEntry
                    if request.formation then
                        onDiveEntry = function(at)
                            if flightStart and not firstEntry then
                                firstEntry = at
                                service.set(owned..".formation",request.id,flightStart, ("%.0f"):format(at))
                            end
                        end
                    end
                    local ok,result = pcall(function()
                        assert(loadfile(fs.combine(root,"autoPilotF6F.lua")))({
                            coordinate=request.coordinate, heading=request.heading, link=link,
                            existing=request.existing, programDir=root, dryRun=request.dryRun,
                            testDeparture=request.testDeparture, formation=request.formation,
                            onDiveEntry=onDiveEntry,
                            onTakeoff=function()
                                flying = true
                                service.set(owned..".status",request.id,"takeoff")
                            end,
                            onAirborne=function()
                                local at = request.formation and service.now()
                                flying = true
                                service.set(owned..".status",request.id,"airborne")
                                if at and not flightStart then
                                    flightStart = ("%.0f"):format(at)
                                    service.set(owned..".formation",request.id,flightStart,0)
                                end
                            end,
                            onComplete=function(value) outcome = value end,
                        })
                    end)
                    link.close()
                    flying,lastSend,rudder,sentThrottle = false,nil,nil,nil
                    retryAt,discoveryAt = nil,nil
                    neutral()
                    local pos = ship.getWorldspacePosition()
                    local detail = ok and ({
                        ["Departure complete."]="departed",
                        ["Departure timed out."]="departure_timeout",
                        ["Recovered without release."]="no_release",
                        ["Recovery complete. Manual control."]="recovered",
                    })[outcome]
                    local status = detail and "recovered" or "failed"
                    local function rounded(n) return ("%.2f"):format(n) end
                    service.set(owned..".status",request.id,status,rounded(pos.x),rounded(pos.y),rounded(pos.z),
                        detail or "failed")
                    print(tostring(outcome or result))
                end
            elseif multiple then
                status("Multiple tails answered. Waiting for one tail...")
            else
                status("Waiting for tail ROM to pair...")
            end
            sleep(0.25)
        end
    end
    local function keepReady()
        local lastPosition = 0
        while true do
            sleep(0.2)
            if turret and not multiple and not flying and lastAck then control(0,0) end
            local now = service.now()
            if now-lastPosition >= 500 then
                lastPosition = now
                local pos = ship.getWorldspacePosition()
                local ok,problem = pcall(service.set,owned..".position",now,
                    ("%.2f"):format(pos.x),("%.2f"):format(pos.y),("%.2f"):format(pos.z))
                if not ok then print(tostring(problem)) end
            end
        end
    end
    neutral()
    modem.open(channel)
    print(("F6F main started (%s), ship %s."):format(release,id))
    status("Waiting for tail ROM to pair...")
    local ok,problem = pcall(parallel.waitForAny,serviceLoop,radio,keepReady)
    link.close()
    neutral()
    pcall(modem.close,channel)
    if not ok then error(problem,0) end
end

if role == "tail" then runTail() else runMain() end
