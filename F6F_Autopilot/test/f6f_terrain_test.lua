-- Run from F6F_Autopilot with desktop Lua 5.1 to verify terrain caching without Minecraft.
local source = assert(io.open("autoPilotF6F.lua", "r")):read("*a")
source = assert(source:gsub("main%(%.%.%.%)%s*$", "return {cache=surveyCache, corridor=corridorTop, column=columnTop, initial=initialSurvey, route=routeFor, flight=runFlight, heading=heading, angle=signedAngle, coordinatedBank=coordinatedBank}", 1))
local files, serialized, serial, reads, force, failed = {}, {}, 0, 0, false, false
local env = setmetatable({}, {__index=_G})
env.os = {epoch=function() return 1000 end}
env.sleep = function() end
env.fs = {
    combine=function(a,b) return a .. "/" .. b end,
    makeDir=function() end,
    exists=function(p) return files[p] ~= nil end,
    delete=function(p) files[p]=nil end,
    move=function(a,b) assert(files[a]); files[b],files[a]=files[a],nil end,
    open=function(path,mode)
        if mode == "r" then return {readAll=function() return files[path] end,close=function() end} end
        return {write=function(s) files[path]=s end,close=function() end}
    end,
}
env.textutils = {
    serialize=function(t) serial=serial+1; local k=tostring(serial); serialized[k]=t; return k end,
    unserialize=function(s) return serialized[s] end,
}
local loaded = true
local air, stone, leaf = {name="minecraft:air"},{name="minecraft:stone"},{name="minecraft:oak_leaves"}
env.commands = {
    exec=function(cmd)
        if cmd:find("forceload add",1,true) then assert(not force); force=true; return true end
        if cmd:find("forceload remove",1,true) then assert(force); force=false; return true end
        return loaded or force
    end,
    getBlockInfos=function(x0,y0,z0,x1,y1,z1)
        reads=reads+1
        if failed then error("read failed") end
        local b={}
        for y=y0,y1 do for z=z0,z1 do for x=x0,x1 do
            b[#b+1] = (x==3 and z==3 and y==75) and leaf or (y<=63 and stone or air)
        end end end
        return b
    end,
}
local api = assert(setfenv(assert(loadstring(source)),env))()
-- A fast drop through 10 degrees should still bank. Predicted rollout is for final alignment.
for _, side in ipairs({-1,1}) do
    local turn, level = {}, {roll=0,rollRate=0}
    assert(api.coordinatedBank(turn,20*side,true,0.05,level,65)==32*side)
    assert(api.coordinatedBank(turn,10*side,true,0.05,level,65)==32*side)
    assert(api.coordinatedBank(turn,3*side,true,0.05,level,65)==0)
    assert(api.coordinatedBank(turn,0.5*side,true,0.05,level,65)==0)
end
local c = dofile("autoPilotF6F.config.lua")
c.targetX,c.targetZ,c.minY,c.maxY,c.fineRadius=0,0,60,100,8
local survey=api.cache(c)
local cell=survey.scan(0,0)
assert(cell.top==76 and api.column(survey.map,3,3)==76, "Canopy or exact column missed")
assert(api.corridor(survey.map,{x=4,z=4},{x=20,z=4},0)==nil, "Unknown area treated as scanned")
local oldReads=reads
survey=api.cache(c)
assert(survey.get(0,0).top==76 and reads==oldReads, "Cached cell was not reused")
assert(survey.stats.cached==1)
local other=api.cache(setmetatable({maxY=101},{__index=c}))
assert(other.get(0,0)==nil, "Survey bounds should invalidate cache")
loaded=false; failed=true
local ok,why=pcall(survey.scan,4,4)
assert(not ok and tostring(why):find("Unreadable") and not force, "Failed scan must release chunk")
assert(survey.get(4,4)==nil, "Incomplete cell was cached")
failed=false
assert(survey.scan(4,4) and not force, "Retry failed or left a force-load")
-- A missing forward cell must initiate recovery; no release output is permitted.
local c2=dofile("autoPilotF6F.config.lua")
c2.flatTerrainMode=false
local phaseEvents={}
local tick=0
local outputs={}
env.print=function(message) phaseEvents[#phaseEvents+1]=message end
env.redstone={setAnalogOutput=function(side,v) outputs[side]=v end,setOutput=function(side,v) assert(not v,"Unexpected release") end}
env.ship={
 getWorldspacePosition=function() return {x=4,y=150,z=4} end,
 getVelocity=function() return {x=0,y=0,z=40} end,
 getOmega=function() return {x=0,y=0,z=0} end,
 getTransformationMatrix=function() return {{1,0,0},{0,1,0},{0,0,1}} end,
}
c2.forward="+z"; c2.rotationSpeed=25
local mockClock=1000
env.os={epoch=function() return mockClock end,startTimer=function() tick=tick+1; return tick end,
 pullEventRaw=function() mockClock=mockClock+50; if tick>2 then return "terminate" end; return "timer",tick end}
local route={target={x=0,z=300},approach={x=0,z=1},gate={x=0,z=100},startTrack=0,align={x=0,z=200},entry={x=0,z=250},recovery={x=0,z=400}}
-- TAKEOFF needs nearby cells for the first tick, then forward movement needs more.
local cells={}
for x=-3,3 do for z=-3,6 do cells[x..":"..z]={top=64} end end
local scanState={stats={}}
local flightResult=api.flight(c2,route,cells,nil,140,scanState)
assert(flightResult=="Manual control requested")
assert(scanState.stats.maxControlGap ~= nil,"Flight controller did not run")
assert(not table.concat(phaseEvents,"\n"):find("TAKEOFF"),"Air start entered takeoff")
tick=0; phaseEvents={}; scanState={stats={}}
api.flight(c2,route,{},nil,140,scanState)
assert(table.concat(phaseEvents,"\n"):find("outside surveyed terrain"),"Unknown terrain did not trigger recovery")
-- Ground start holds full throttle, rotates only at the configured speed, and then climbs.
tick=0; phaseEvents={}; outputs={}; scanState={stats={}}
env.ship.getVelocity=function() return {x=0,y=0,z=tick < 2 and 10 or 30} end
api.flight(c2,route,cells,nil,200,scanState,true)
assert(outputs.front==15,"Ground start failed to apply full throttle")
assert(table.concat(phaseEvents,"\n"):find("CLIMB"),"Ground start failed to rotate at speed")
tick=0; phaseEvents={}; scanState={stats={}}
env.ship.getVelocity=function() return {x=0,y=0,z=0} end
env.os.pullEventRaw=function() return "char","a" end
assert(api.flight(c2,route,cells,nil,200,scanState,true):find("Takeoff aborted"),"Ground abort failed")
-- Directly verify that the dive footprint cannot certify a hole.
assert(api.corridor(cells,route.entry,route.recovery,c2.aircraftRadius)==nil,"Dive accepted incomplete terrain")
-- Flat mode enters a dive, pulls out above the assumed Y 67 underside floor,
-- and returns control after recovery without surveyed cells or release.
c2.flatTerrainMode=true; c2.targetY=17; c2.flatMinimumAboveTarget=50
c2.approachHeading=0; c2.stableTicks=1; c2.diveEntryDistance=160
c2.waypointRadius=24; c2.approachWidth=20
local frames={{y=157,z=0,vy=0},{y=157,z=1,vy=0},{y=115,z=10,vy=-10},{y=157,z=20,vy=1}}
local frame=0; tick=0; phaseEvents={}; scanState={stats={}}
env.ship.getWorldspacePosition=function() local f=frames[math.max(frame,1)]; return {x=4,y=f.y,z=f.z} end
env.ship.getVelocity=function() local f=frames[math.max(frame,1)]; return {x=0,y=f.vy,z=60} end
env.os.pullEventRaw=function()
    frame=frame+1; mockClock=mockClock+50
    if frame>#frames then return "terminate" end
    return "timer",tick
end
local flatRoute={target={x=4,z=100},approach={x=0,z=1},gate={x=4,z=0},startTrack=0,
    align={x=4,z=0},entry={x=4,z=0},recovery={x=4,z=250}}
local result=api.flight(c2,flatRoute,{},nil,157,scanState,false)
local phases=table.concat(phaseEvents,"\n")
assert(phases:find("DIVE") and phases:find("pullout clearance limit"),phases)
assert(result=="Recovery complete. Manual control.",result)
-- Direct bearings follow the C-47 coordinate convention and wrap correctly.
assert(api.heading(0,1)==0 and api.heading(-1,0)==90 and
    math.abs(api.heading(0,-1))==180 and api.heading(1,0)==-90, "Cardinal bearings incorrect")
assert(api.angle(-179-179)==2 and api.angle(179-(-179))==-2, "Heading wrap incorrect")
-- A target to either side must command the corresponding bank at cruise speed.
local function bankFor(targetX)
    frame=0; tick=0; phaseEvents={}; outputs={}; scanState={stats={}}
    local testRoute={target={x=targetX,z=1000},approach={x=0,z=1},startTrack=0,
        align={x=0,z=0},entry={x=0,z=0},recovery={x=0,z=0}}
    env.ship.getWorldspacePosition=function() return {x=0,y=157,z=0} end
    env.ship.getVelocity=function() return {x=0,y=0,z=60} end
    env.os.pullEventRaw=function()
        frame=frame+1; mockClock=mockClock+50
        if frame>2 then return "terminate" end
        return "timer",tick
    end
    api.flight(c2,testRoute,{},nil,157,scanState,false)
    return outputs.left,outputs.right
end
local left,right=bankFor(-1000)
assert(right>0 and left==0,"Target west should command right bank")
left,right=bankFor(1000)
assert(left>0 and right==0,"Target east should command left bank")
-- Simulate approach from cruise to dive, then pullout and recovery.
c2.stableTicks=2
local directFrames={{z=0,y=157,vy=0},{z=10,y=157,vy=0},{z=20,y=157,vy=0},
    {z=350,y=157,vy=0},{z=355,y=115,vy=-10},{z=360,y=157,vy=1}}
frame=0; tick=0; phaseEvents={}; scanState={stats={}}
env.ship.getWorldspacePosition=function() local f=directFrames[math.max(frame,1)]; return {x=0,y=f.y,z=f.z} end
env.ship.getVelocity=function() local f=directFrames[math.max(frame,1)]; return {x=0,y=f.vy,z=40} end
env.os.pullEventRaw=function()
    frame=frame+1; mockClock=mockClock+50
    if frame>#directFrames then return "terminate" end
    return "timer",tick
end
local directRoute={target={x=0,z=500},approach={x=0,z=1},startTrack=0,
    align={x=0,z=0},entry={x=0,z=0},recovery={x=0,z=0}}
local phaseThrottle={}
result=api.flight(c2,directRoute,{},nil,157,scanState,false,nil,false,function(_,phase,decision,data)
    if data and not decision then phaseThrottle[phase]=data.throttle end
    if data and decision=="pullout clearance limit" then assert(data.throttle==15) end
end)
phases=table.concat(phaseEvents,"\n")
assert(phases:find("TURN") and phases:find("CRUISE") and phases:find("DIVE") and
    phases:find("pullout clearance limit"), phases)
for _, phase in ipairs({"TURN","CRUISE","DIVE"}) do
    assert(phaseThrottle[phase]==0, "Expected throttle cutoff at 40 in " .. phase)
end
assert(result=="Recovery complete. Manual control.",result)
-- The moving Small Bomb test should pulse only on a predicted hit during a valid dive.
local releaseEvents={}
env.redstone.setOutput=function(side,value)
    assert(side=="back")
    releaseEvents[#releaseEvents+1]=value
end
local pitch=math.rad(24)
local levelMatrix=env.ship.getTransformationMatrix
c2.smallBombLevelDrop=false
env.ship.getTransformationMatrix=function()
    if frame~=5 then return levelMatrix() end
    return {{1,0,0},{0,math.cos(pitch),-math.sin(pitch)},{0,math.sin(pitch),math.cos(pitch)}}
end
for _, test in ipairs({{z=424.5,y=136,drop=true},{z=425.5,y=136,drop=false},{z=415,y=115,drop=false}}) do
    directFrames[5]={z=test.z,y=test.y,vy=-22}
    directFrames[6]={z=test.z+3,y=157,vy=1}
    directFrames[7]={z=test.z+6,y=157,vy=1}
    frame=0; tick=0; phaseEvents={}; releaseEvents={}; scanState={stats={}}
    local sample
    api.flight(c2,directRoute,{},nil,157,scanState,false,nil,true,function(tick,phase,decision,data)
        if tick==5 and data then sample={phase=phase,decision=decision,data=data} end
    end)
    assert(sample and sample.phase=="DIVE" and sample.data.floor>117)
    if test.drop then
        assert(#releaseEvents==2 and releaseEvents[1] and not releaseEvents[2],"Expected one complete release pulse")
        assert(sample.decision=="release pulse sent" and sample.data.miss>19 and sample.data.miss<20)
    else
        assert(#releaseEvents==0,"Miss or low clearance should not release")
        assert(sample.decision==(test.y==115 and "pullout clearance limit" or "outside impact tolerance"))
        if test.y==136 then assert(sample.data.miss>20 and sample.data.miss<21) end
    end
end
env.ship.getTransformationMatrix=levelMatrix
c2.smallBombLevelDrop=true
for _, descent in ipairs({0,-8}) do
    directFrames[5]={z=374,y=157,vy=descent}
    directFrames[6]={z=376,y=157,vy=0}
    directFrames[7]={z=378,y=157,vy=0}
    directFrames[8]={z=380,y=157,vy=0}
    frame=0; tick=0; phaseEvents={}; releaseEvents={}; scanState={stats={}}
    local sample
    local levelResult=api.flight(c2,directRoute,{},nil,157,scanState,false,nil,true,function(tick,phase,decision,data)
        assert(phase~="DIVE" and phase~="RECOVER")
        if tick==5 and data then sample={decision=decision,data=data} end
    end)
    assert(sample and sample.data.miss<20)
    if descent==0 then
        assert(sample.decision=="release pulse sent" and sample.data.pitch==0 and sample.data.throttle==0)
        assert(levelResult=="Level release complete. Manual control.")
    else
        assert(sample.decision=="aircraft not level")
    end
    assert(#releaseEvents==2 and releaseEvents[1] and not releaseEvents[2])
end
env.redstone.setOutput=function(_,v) assert(not v,"Unexpected release") end
-- Reaching the entry range while pointing away must abort the pass.
frame=0; tick=0; phaseEvents={}; scanState={stats={}}
env.ship.getWorldspacePosition=function() return {x=0,y=157,z=0} end
env.ship.getVelocity=function() return {x=0,y=0,z=-60} end
env.os.pullEventRaw=function()
    frame=frame+1; mockClock=mockClock+50
    if frame>2 then return "terminate" end
    return "timer",tick
end
directRoute.target.z=100
api.flight(c2,directRoute,{},nil,157,scanState,false)
assert(table.concat(phaseEvents,"\n"):find("approach not stable at entry"),"Missed approach did not recover")
-- Run the mission entry point with all block-reading functions forbidden.
local mission=assert(loadfile("autoPilotF6F.lua"))
local missionEnv=setmetatable({}, {__index=env})
missionEnv.fs={combine=function() return "autoPilotF6F.config.lua" end,getDir=function() return "" end}
missionEnv.shell={getRunningProgram=function() return "autoPilotF6F.lua" end}
missionEnv.loadfile=function() return function() return c2 end end
missionEnv.commands=setmetatable({}, {__index=function() error("Flat mission attempted a terrain command") end})
local missionTick, modemOpen, packets, abortTick = 0, false, {}, 5
missionEnv.os={epoch=function() return 1000+missionTick*50 end,startTimer=function() return 1 end,
    pullEventRaw=function()
        missionTick=missionTick+1
        if missionTick == abortTick then return "terminate" end
        return "timer",1
    end}
missionEnv.rednet={
    isOpen=function(side) assert(side=="right"); return modemOpen end,
    open=function(side) assert(side=="right"); modemOpen=true end,
    close=function(side) assert(side=="right"); modemOpen=false end,
    send=function(id,packet,protocol)
        assert(id==27 and modemOpen and protocol=="f6f-remote-v1")
        assert(packet.sequence==#packets+1 and packet.sentAt==missionEnv.os.epoch())
        assert(outputs.front==0,"Mission powered local throttle during remote flight")
        packets[#packets+1]={packet=packet,left=outputs.left,right=outputs.right}
        return true
    end,
}
c2.targetX,c2.targetZ=0,500
local missionSpeed=39
missionEnv.ship=setmetatable({getWorldspacePosition=function() return {x=4,y=157,z=0} end,
    getVelocity=function() return {x=-missionSpeed,y=0,z=0} end},{__index=env.ship})
setfenv(mission,missionEnv)
local missionOK,missionErr=pcall(mission,"mission")
assert(missionOK,tostring(missionErr))
assert(#packets==3 and packets[1].packet.throttle==8 and packets[2].packet.throttle==8,
    "Expected fixed throttle 8 during a waypoint turn")
assert(packets[2].packet.rudder==4 and packets[2].left==15 and packets[2].right==0,
    "Expected left bank toward waypoint and right rudder toward the westward track")
assert(packets[3].packet.throttle==0 and packets[3].packet.rudder==0 and not modemOpen,
    "Mission abort did not neutralize the ROM and close the modem")
local logLines, closed, flushes = {}, false, 0
missionEnv.fs.open=function(name,mode)
    assert(name=="f6f_drop_1000.csv" and mode=="w")
    return {writeLine=function(line) logLines[#logLines+1]=line end,
        flush=function() flushes=flushes+1 end,close=function() closed=true end}
end
missionTick,packets,missionSpeed=0,{},80
mission("mission","drop")
assert(closed and flushes>=3 and logLines[1]:find("impact_x,impact_y,impact_z",1,true))
assert(logLines[#logLines]:find('END,"Manual control requested"',1,true))
local turnRow=assert(table.concat(logLines,"\n"):match('([^\n]+,TURN,"",[^\n]+)'))
local columns={}
for value in (turnRow .. ","):gmatch("([^,]*),") do columns[#columns+1]=value end
assert(tonumber(columns[27])==-65 and tonumber(columns[30])==15 and tonumber(columns[31])==0,
    "Log should record commanded left bank and the corresponding redstone levels")
assert(#packets==3 and packets[1].packet.throttle==0 and packets[2].packet.throttle==0 and packets[2].left==15,
    "Fast drop turn should cut throttle while keeping bank authority")

missionTick,packets,abortTick=0,{},100
logLines,closed={},false
local steep=math.rad(32)
missionEnv.ship.getWorldspacePosition=function() return {x=0,y=missionTick<3 and 130 or 157,z=0} end
missionEnv.ship.getVelocity=function() return {x=0,y=missionTick<3 and 0 or 20,z=46} end
missionEnv.ship.getTransformationMatrix=function()
    if missionTick<3 then return levelMatrix() end
    return {{1,0,0},{0,math.cos(steep),math.sin(steep)},{0,-math.sin(steep),math.cos(steep)}}
end
mission("mission","drop")
local climbRow=assert(table.concat(logLines,"\n"):match('([^\n]+,CLIMB,"",[^\n]+)'))
columns={}
for value in (climbRow .. ","):gmatch("([^,]*),") do columns[#columns+1]=value end
assert(tonumber(columns[28])==8,"Drop-mode climb should ease into altitude with an 8 degree cap")
assert(tonumber(columns[35])==0,"Overspeed climb should cut throttle")
assert(missionTick==18 and closed and not modemOpen)
assert(logLines[#logLines]:find("Full down elevator did not lower the nose",1,true))
assert(packets[#packets].packet.throttle==0 and packets[#packets].packet.rudder==0)
assert(outputs.top==0 and outputs.bottom==0 and outputs.back==0)
print("F6F terrain cache, flat mission, dive, and recovery tests passed")

