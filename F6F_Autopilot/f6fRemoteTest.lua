-- Run on the main computer. Use throttle 0 for the first rudder checks.
local romID, throttle, rudder, mode = ...
romID, throttle, rudder = tonumber(romID), tonumber(throttle), tonumber(rudder)
assert(romID and romID >= 0 and romID < 65533 and romID % 1 == 0 and
    throttle and throttle >= 0 and throttle <= 15 and throttle % 1 == 0 and
    rudder and rudder >= -30 and rudder <= 30 and (mode == nil or mode == "timeout"),
    "Usage: f6fRemoteTest <rom-id> <throttle 0-15> <rudder -30..30> [timeout]")

local modemSide, protocol = "right", "f6f-remote-v1"
local opened = not rednet.isOpen(modemSide)
if opened then rednet.open(modemSide) end

local sequence = 0
local function send(power, angle)
    sequence = sequence + 1
    assert(rednet.send(romID, {
        throttle = power, rudder = angle, sentAt = os.epoch("utc"), sequence = sequence,
    }, protocol), "Right modem could not send")
end

local sendTimer
local ok, err = pcall(function()
    local deadline = os.epoch("utc") + 5000
    print(("Sending throttle %d, rudder %+.1f to computer %d for up to 5 seconds."):format(throttle, rudder, romID))
    while os.epoch("utc") < deadline do
        send(throttle, rudder)
        sendTimer = os.startTimer(0.1)
        while true do
            local event, id = os.pullEventRaw()
            if event == "terminate" then return end
            if event == "timer" and id == sendTimer then
                sendTimer = nil
                break
            end
        end
    end
end)

local stopped, stopError = true, nil
if mode ~= "timeout" or not ok then stopped, stopError = pcall(send, 0, 0) end
if sendTimer then os.cancelTimer(sendTimer) end
if opened and rednet.isOpen(modemSide) then rednet.close(modemSide) end
if not ok then error(err, 0) end
if not stopped then error(stopError, 0) end
print(mode == "timeout" and "Updates stopped. The receiver watchdog should now neutralize." or "Neutral command sent.")
