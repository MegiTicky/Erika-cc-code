-- ROM startup command: f6fRemoteReceiver 25
local mainID = tonumber((...))
assert(mainID and mainID >= 0 and mainID < 65533 and mainID % 1 == 0,
    "Usage: f6fRemoteReceiver <main-id>")

local protocol = "f6f-remote-v1"
local modemSide, throttleSide, flapSide = "right", "front", "back"
local timeoutMs, pollSeconds = 1000, 0.05
local flapReady, deadline, readyAt = false, nil, nil
local lastSent, lastSequence = -1, -1

local function setFlapAngle(angle)
    local ok, result = pcall(function()
        assert(peripheral.getType(flapSide) == "compact_flap", "No compact_flap on back")
        return peripheral.call(flapSide, "setAngle", angle)
    end)
    return ok and result ~= false
end

local function neutralize()
    redstone.setAnalogOutput(throttleSide, 0)
    deadline = nil
    flapReady = setFlapAngle(0)
    readyAt = flapReady and os.epoch("utc") or nil
end

local function inRange(value, min, max)
    return type(value) == "number" and value >= min and value <= max
end

local function apply(sender, message, receivedProtocol, now)
    if sender ~= mainID or receivedProtocol ~= protocol or not flapReady or type(message) ~= "table" or
        peripheral.getType(modemSide) ~= "modem" or not rednet.isOpen(modemSide) then return end
    local throttle, rudder = message.throttle, message.rudder
    local sentAt, sequence = message.sentAt, message.sequence
    if not inRange(throttle, 0, 15) or throttle % 1 ~= 0 or not inRange(rudder, -30, 30) or
        not inRange(sentAt, now-timeoutMs+1, now) or sentAt % 1 ~= 0 or sentAt < readyAt or
        not inRange(sequence, 0, 1000000) or sequence % 1 ~= 0 then return end
    if sentAt < lastSent or (sentAt == lastSent and sequence <= lastSequence) then return end

    lastSent, lastSequence = sentAt, sequence
    if not setFlapAngle(rudder) then
        neutralize()
        print("Rudder command failed. Throttle cut.")
        return
    end
    redstone.setAnalogOutput(throttleSide, throttle)
    deadline = now + timeoutMs
end

local opened, pollTimer
local ok, err = pcall(function()
    neutralize()
    if not rednet.isOpen(modemSide) then
        rednet.open(modemSide)
        opened = true
    end
    print(("Listening for computer %d. Timeout: 1 second."):format(mainID))
    pollTimer = os.startTimer(pollSeconds)
    while true do
        local event, a, b, c = os.pullEventRaw()
        if event == "terminate" then return end

        local now = os.epoch("utc")
        if deadline and now >= deadline then
            neutralize()
            print("Update timeout. Throttle off, rudder neutral if connected.")
        end

        if event == "peripheral_detach" and (a == flapSide or a == modemSide) then
            neutralize()
        elseif event == "rednet_message" then
            apply(a, b, c, now)
        elseif event == "timer" and a == pollTimer then
            if not flapReady or peripheral.getType(flapSide) ~= "compact_flap" then neutralize() end
            if peripheral.getType(modemSide) == "modem" and not rednet.isOpen(modemSide) then
                rednet.open(modemSide)
                opened = true
            end
            pollTimer = os.startTimer(pollSeconds)
        end
    end
end)

neutralize()
if pollTimer then os.cancelTimer(pollTimer) end
if opened and rednet.isOpen(modemSide) then rednet.close(modemSide) end
if not ok then error(err, 0) end
