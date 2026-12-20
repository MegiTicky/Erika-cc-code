local module = assert(loadfile("f6fBombTelemetry.lua"))()
local smallBomb = "entity.crusty_chunks.small_bomb_projectile"
local now, lines, fileClosed, existing, flushes, nextScan
os.epoch = function() return now end
fs = {
    exists=function() return existing end,
    open=function(_,mode)
        assert(mode == "w")
        return {
            writeLine=function(line) lines[#lines+1] = line end,
            flush=function() flushes = flushes+1 end,
            close=function() fileClosed = true end,
        }
    end,
}

local radar = {scanForEntities=function(radius)
    assert(radius == 400)
    now = now+50
    if type(nextScan) == "function" then return nextScan() end
    return nextScan or {}
end}

local function candidate(uuid)
    return {entity_type=smallBomb,uuid=uuid,pos={1,2,3},vel={x=4,y=5,z=6}}
end

local function open()
    now, lines, fileClosed, existing, flushes, nextScan = 1000,{},false,false,0,nil
    local recorder = assert(module.open("test.csv",radar))
    assert(not recorder.pending())
    assert(#lines == 1 and flushes == 1)
    return recorder
end

local function release(recorder)
    local state = {pos={x=10,y=100,z=20},vel={x=30,y=-1,z=5},forward={x=1,y=0,z=0}}
    local target = {x=10,y=17,z=30}
    local lineCount = #lines
    assert(recorder.release(state,target,function(s,y,observe)
        assert(s == state and y == target.y)
        observe(0,10,100,20)
        observe(1,11,99,20)
        return {x=20,y=17,z=25},1.5
    end,now))
    assert(#lines == lineCount and recorder.pending())
end

local function contains(value)
    for _,line in ipairs(lines) do if line:find(value,1,true) then return true end end
    return false
end

local recorder = open()
nextScan = {candidate("old")}
assert(recorder.scan())
release(recorder)
nextScan = {candidate("old"),candidate("new")}
assert(recorder.scan())
assert(contains(",uuid:old," .. smallBomb .. ",preexisting,"))
assert(contains(",uuid:new," .. smallBomb .. ",tracked,"))
assert(contains("prediction_hit,1050,,,1050,1.5,20,17,25,"))
assert(flushes == 2)
nextScan = {candidate("other")}
assert(recorder.scan())
assert(contains(",uuid:other," .. smallBomb .. ",other_candidate,"))
assert(recorder.scan())
assert(recorder.pending())
assert(recorder.scan())
assert(not recorder.pending())
assert(recorder.close())
assert(fileClosed and contains(",no_candidate_in_three_scans,"))
local count = #lines
assert(recorder.close())
assert(#lines == count)

recorder = open()
assert(recorder.scan())
release(recorder)
nextScan = {candidate()}
assert(recorder.scan())
assert(contains(",anonymous_candidate,"))
nextScan = {candidate(),candidate("new")}
assert(recorder.scan())
nextScan = {candidate("new")}
assert(recorder.scan())
assert(contains(",ambiguous,"))
assert(not contains(",tracked,"))
assert(recorder.close("manual cancellation"))
assert(fileClosed and contains(",manual cancellation,"))

recorder = open()
nextScan = {candidate()}
assert(recorder.scan())
release(recorder)
assert(recorder.scan())
assert(contains(",ambiguous,"))
assert(not contains(",anonymous_candidate,"))
assert(recorder.close())

recorder = open()
release(recorder)
nextScan = {candidate("new")}
assert(recorder.scan())
assert(contains(",identity_unavailable,"))
now = now+10000
assert(recorder.scan())
assert(not recorder.pending())
assert(recorder.close())
assert(contains(",tracking_timeout,"))

recorder = open()
nextScan = function()
    release(recorder)
    now = now+10
    return {candidate("new")}
end
assert(recorder.scan())
assert(contains(",scan_overlaps_release,"))
assert(not contains("observation,"))
assert(recorder.close())

recorder = open()
release(recorder)
nextScan = function() error("radar unavailable") end
assert(recorder.scan())
assert(contains(",scan_error,"))
assert(recorder.pending())
nextScan = function() error("Terminated",0) end
local ok, err = pcall(recorder.scan)
assert(not ok and err == "Terminated")
assert(recorder.close())

print("F6F bomb telemetry tests passed")
