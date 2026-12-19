-- Run with desktop Lua 5.1 from F6F_Autopilot.
local protocol = "f6f-remote-v1"
local now, timer, power, angle = 10000, 0, 9, 9
local connected, modemOpen, reject = true, false, false
local function packet(throttle, rudder, sentAt, sequence)
    return {throttle=throttle, rudder=rudder, sentAt=sentAt, sequence=sequence or 1}
end

local function expect(expectedPower, expectedAngle)
    assert(power == expectedPower and angle == expectedAngle,
        ("Expected power %s and angle %s, got %s and %s"):format(expectedPower, expectedAngle, power, angle))
end

local events = {
    function() expect(0, 0); return "rednet_message", 25, packet(4, -5, now), protocol end,
    function() expect(4, -5); now=10500; return "rednet_message", 26, packet(15, 30, now), protocol end,
    function() expect(4, -5); return "rednet_message", 25, packet(1, 1, now), "unrelated" end,
    function() expect(4, -5); return "rednet_message", 25, packet(16, 0, now), protocol end,
    function() expect(4, -5); return "rednet_message", 25, packet(3, 31, now), protocol end,
    function() expect(4, -5); return "rednet_message", 25, packet(7, 5, 9500), protocol end,
    function() expect(4, -5); return "rednet_message", 25, packet(7, 5, 10000), protocol end,
    function() expect(4, -5); now=10999; return "timer", timer end,
    function() expect(4, -5); now=11000; return "timer", timer end,
    function() expect(0, 0); now=11050; return "rednet_message", 25, packet(2, 5, now), protocol end,
    function() expect(2, 5); connected=false; return "peripheral_detach", "back" end,
    function() expect(0, 5); return "rednet_message", 25, packet(12, -12, now+1), protocol end,
    function() expect(0, 5); connected=true; now=11100; return "timer", timer end,
    function() expect(0, 0); return "rednet_message", 25, packet(12, -12, now-1), protocol end,
    function() expect(0, 0); return "rednet_message", 25, packet(2, -5, now), protocol end,
    function() expect(2, -5); now=11150; reject=true; return "rednet_message", 25, packet(12, 12, now), protocol end,
    function() expect(0, -5); reject=false; now=11200; return "timer", timer end,
    function() expect(0, 0); return "rednet_message", 25, packet(2, 5, now), protocol end,
    function() expect(2, 5); return "rednet_message", 25, packet(0, 0, now, 2), protocol end,
    function() expect(0, 0); return "terminate" end,
}

local rednetMock = {
    isOpen=function(side) assert(side == "right"); return modemOpen end,
    open=function(side) assert(side == "right"); modemOpen=true end,
    close=function(side) assert(side == "right"); modemOpen=false end,
}
local eventIndex = 0
local receiverEnv = setmetatable({
    print=function() end,
    redstone={setAnalogOutput=function(side, value) assert(side == "front"); power=value end},
    peripheral={
        getType=function(side)
            if side == "right" then return "modem" end
            assert(side == "back")
            return connected and "compact_flap" or nil
        end,
        call=function(side, method, value)
            assert(side == "back" and method == "setAngle" and connected and not reject)
            angle=value
        end,
    },
    rednet=rednetMock,
    os={
        epoch=function() return now end,
        startTimer=function() timer=timer+1; return timer end,
        cancelTimer=function() end,
        pullEventRaw=function() eventIndex=eventIndex+1; return events[eventIndex]() end,
    },
}, {__index=_G})
setfenv(assert(loadfile("f6fRemoteReceiver.lua")), receiverEnv)("25")
expect(0, 0)
assert(not modemOpen and eventIndex == #events)

local function runSender(mode, abort)
    now, timer = 10000, 0
    local packets = {}
    rednetMock.send = function(id, message, name)
        assert(id == 49 and name == protocol and message.sentAt == now)
        packets[#packets+1] = message
        assert(message.sequence == #packets)
        return true
    end
    local senderEnv = setmetatable({
        print=function() end,
        rednet=rednetMock,
        os={
            epoch=function() return now end,
            startTimer=function(delay) assert(delay == 0.1); timer=timer+1; return timer end,
            cancelTimer=function() end,
            pullEventRaw=function()
                if abort then return "terminate" end
                now=now+100
                return "timer", timer
            end,
        },
    }, {__index=_G})
    setfenv(assert(loadfile("f6fRemoteTest.lua")), senderEnv)("49", "6", "-5", mode)
    assert(not modemOpen)
    assert(#packets == (abort and 1 or 50) + (mode == "timeout" and 0 or 1))
    for index = 1, (abort and 1 or 50) do
        assert(packets[index].throttle == 6 and packets[index].rudder == -5)
    end
    if mode ~= "timeout" then assert(packets[#packets].throttle == 0 and packets[#packets].rudder == 0) end
end

runSender(nil, false)
runSender(nil, true)
runSender("timeout", false)
print("F6F remote sender and watchdog tests passed")
