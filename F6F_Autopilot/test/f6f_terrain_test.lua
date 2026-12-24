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
    -- Ship 17 rollout at 68.05 s, mirrored for the opposite turn.
    local banked = {roll=33.3*side,rollRate=-10.8*side}
    local function rollout(errorRate,stationary)
        local state = {usingTrack=true,previousError=(5.38-errorRate*0.05)*side,
            errorRate=errorRate*side}
        return api.coordinatedBank(state,5.38*side,true,0.05,banked,65,stationary)
    end
    assert(rollout(-10,true)==0,"Stationary approach held bank too long")
    assert(rollout(-10,false)*side>0,"Moving approach rolled out prematurely")
    assert(rollout(-2,true)*side>0,"Slow closure still needs bank")
    assert(rollout(10,true)*side>0,"Diverging track needs a correction")
    local drifting = {}
    local stuckBank = {roll=-12*side,rollRate=0}
    assert(api.coordinatedBank(drifting,0.5*side,true,0.08,stuckBank,65)==0)
    assert(api.coordinatedBank(drifting,6*side,true,0.08,stuckBank,65)==0)
    assert(api.coordinatedBank(drifting,6.3*side,true,0.08,stuckBank,65)==0)
    assert(api.coordinatedBank(drifting,6.6*side,true,0.08,stuckBank,65)*side>20)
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
local dualReleaseOutputs = c2.outputs
c2.outputs = {rollLeft="left",rollRight="right",pitchUp="top",pitchDown="bottom",throttle="front",release="back"}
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
c2.releaseEnabled=true -- The direct runFlight fixture exercises the physical latch.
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
-- A closing prediction may wait only while the dive still has pullout margin.
local savedEntry=directFrames[4]
c2.smallBombMinimumDiveSeconds=2.5
env.ship.getTransformationMatrix=function()
    if frame<4 or frame>6 then return levelMatrix() end
    return {{1,0,0},{0,math.cos(pitch),-math.sin(pitch)},{0,math.sin(pitch),math.cos(pitch)}}
end
for _, scenario in ipairs({
    {height=124.5,decision="release pulse sent before pullout",released=true},
    {height=124.5,cap=100,decision="above maximum release height"},
    {height=123.5,decision="pullout clearance limit"},
}) do
    local height=scenario.height
    c2.smallBombMaximumReleaseHeight=scenario.cap
    directFrames[4]={z=375,y=150,vy=-22}
    directFrames[5]={z=380,y=138,vy=-22}
    directFrames[6]={z=400,y=height,vy=-22}
    directFrames[7]={z=403,y=157,vy=1}
    directFrames[8]={z=405,y=157,vy=1}
    frame=0; tick=0; phaseEvents={}; releaseEvents={}; scanState={stats={}}
    local decisionAtBoundary
    api.flight(c2,directRoute,{},nil,157,scanState,false,nil,true,function(index,_,decision,data)
        if index==6 and data then decisionAtBoundary=decision end
    end)
    assert(decisionAtBoundary==scenario.decision,tostring(decisionAtBoundary))
    if scenario.released then
        assert(#releaseEvents==2 and releaseEvents[1] and not releaseEvents[2])
    else
        assert(#releaseEvents==0)
    end
end
c2.smallBombMinimumDiveSeconds=nil
c2.smallBombMaximumReleaseHeight=nil
directFrames[4]=savedEntry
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
directFrames[3]={z=340,y=157,vy=0}
directFrames[4]={z=350,y=157,vy=0}
directFrames[5]={z=360,y=157,vy=0}
directFrames[6]={z=372,y=157,vy=0}
directFrames[7]={z=375,y=157,vy=0}
directFrames[8]={z=379,y=157,vy=0}
frame=0; tick=0; phaseEvents={}; releaseEvents={}; scanState={stats={}}
local decisions={}
result=api.flight(c2,directRoute,{},nil,157,scanState,false,nil,true,function(index,_,decision,data)
    if data then decisions[index]=decision end
end)
assert(decisions[5]=="waiting for closer prediction" and decisions[6]=="release pulse sent")
assert(#releaseEvents==2 and releaseEvents[1] and not releaseEvents[2])
env.redstone.setOutput=function(_,v) assert(not v,"Unexpected release") end

-- Replay the small track error that caused the final right bank before dive entry.
local offsetAtTwoDegrees=math.sin(math.rad(2.05))
local runIn={{range=500,offset=0},{range=250,offset=250*offsetAtTwoDegrees},
    {range=187,offset=187*offsetAtTwoDegrees,bank=2},{range=180,offset=9},
    {range=175,offset=10.5},{range=165,offset=25},{range=220,offset=150}}
env.ship.getWorldspacePosition=function()
    local f=runIn[math.max(frame,1)]
    return {x=f.offset,y=157,z=500-math.sqrt(f.range^2-f.offset^2)}
end
env.ship.getVelocity=function() return {x=0,y=0,z=40} end
env.ship.getTransformationMatrix=function()
    local roll=math.rad(runIn[math.max(frame,1)].bank or 0)
    return {{math.cos(roll),-math.sin(roll),0},{math.sin(roll),math.cos(roll),0},{0,0,1}}
end
env.os.pullEventRaw=function()
    frame=frame+1; mockClock=mockClock+50
    if frame>#runIn then return "terminate" end
    return "timer",tick
end
local rudderLink={update=function(_,_,_,rudder) return rudder end}
for _, level in ipairs({false,true}) do
    c2.smallBombLevelDrop=level
    frame=0; tick=0; phaseEvents={}; scanState={stats={}}
    local samples={}
    api.flight(c2,directRoute,{},nil,157,scanState,false,rudderLink,true,function(index,phase,_,data)
        if data then samples[index]={phase=phase,data=data} end
    end)
    assert(math.abs(samples[2].data.bank-2.05*0.75)<0.001)
    assert(math.abs(samples[2].data.rudder-2.05*0.25)<0.001)
    assert(samples[3].data.bank==0 and samples[3].data.rudder==0 and samples[3].data.left>0)
    assert(samples[4].data.bank==0 and samples[4].data.rudder==0)
    assert(samples[5].data.bank>0 and samples[5].data.rudder>0)
    assert(samples[6].phase=="TURN" and samples[6].data.bank==6 and samples[6].data.rudder==2)
    assert(samples[7].phase=="TURN" and samples[7].data.bank>6,
        "Large course deviation stayed trapped in fine steering")
end

-- Wings-level commands leave the dive gate dependent on measured bank.
c2.smallBombLevelDrop=false
c2.stableTicks=12
for _, measuredBank in ipairs({0,8.26}) do
    runIn={{range=300,offset=0}}
    for i=1,12 do runIn[#runIn+1]={range=180-i,offset=0} end
    runIn[#runIn+1]={range=158,offset=0,bank=measuredBank}
    frame=0; tick=0; phaseEvents={}; scanState={stats={}}
    api.flight(c2,directRoute,{},nil,157,scanState,false,rudderLink,true)
    local phases=table.concat(phaseEvents,"\n")
    if measuredBank==0 then
        assert(phases:find("DIVE",1,true),phases)
    else
        assert(phases:find("approach not stable at entry",1,true),phases)
    end
end
env.ship.getTransformationMatrix=levelMatrix
c2.smallBombLevelDrop=true
c2.stableTicks=2

-- A steep pass can wait through an early eligible prediction and recover at the standard altitude.
c2.smallBombLevelDrop=false
c2.smallBombMinimumDiveSeconds=2.5
c2.smallBombMaximumReleaseHeight=100
c2.smallBombRecoveryHeight=140
c2.diveEntryDistance,c2.divePitch,c2.recoveryLoss=195,35,30
local steepPitch=math.rad(35)
local singleReleaseOutputs = c2.outputs
c2.outputs = dualReleaseOutputs
env.redstone.setOutput=function(side,value)
    releaseEvents[#releaseEvents+1]={side=side,on=value,at=mockClock}
end
local remoteThrottle = {update=function() return 0,0,mockClock end}
env.ship.getWorldspacePosition=function()
    if #releaseEvents>0 then return {x=0,y=150,z=420} end
    local diveTicks=math.max(0,frame-4)
    return {x=0,y=159-diveTicks*0.85,z=frame<4 and 270+10*frame or 306+2*diveTicks}
end
env.ship.getVelocity=function()
    return {x=0,y=#releaseEvents>0 and 1 or (frame>4 and -20 or 0),z=40}
end
env.ship.getTransformationMatrix=function()
    if frame<=4 then return levelMatrix() end
    return {{1,0,0},{0,math.cos(steepPitch),-math.sin(steepPitch)},{0,math.sin(steepPitch),math.cos(steepPitch)}}
end
env.os.pullEventRaw=function()
    frame=frame+1; mockClock=mockClock+50
    if frame>90 then return "terminate" end
    return "timer",tick
end
frame=0; tick=0; phaseEvents={}; releaseEvents={}; scanState={stats={}}
local diveEntry, releaseTick, waitedForHeight
result=api.flight(c2,directRoute,{},nil,159,scanState,false,remoteThrottle,true,function(index,phase,decision,data)
    if phase=="DIVE" and decision=="phase entered" then diveEntry=index end
    if decision=="above maximum release height" then waitedForHeight=true end
    if decision=="release pulse sent" or decision=="release pulse sent before pullout" then
        releaseTick=index
        assert(data.s.pitch < -34 and data.miss<=c2.releaseTolerance and data.s.pos.y<=118)
        assert(data.s.pos.y>data.floor)
    end
end)
assert(waitedForHeight and releaseTick and releaseTick-diveEntry>=50)
assert(result=="Recovery complete. Manual control." and #releaseEvents==4)
local primaryOn, primaryOff, secondaryOn, secondaryOff = unpack(releaseEvents)
assert(primaryOn.side=="back" and primaryOn.on and primaryOff.side=="back" and not primaryOff.on)
assert(secondaryOn.side=="front" and secondaryOn.on and secondaryOff.side=="front" and not secondaryOff.on)
assert(secondaryOn.at-primaryOn.at==500)
assert(secondaryOff.at-secondaryOn.at==c2.pulseTicks*50)
c2.dryRun=true
frame,tick,releaseEvents=0,0,{}
local virtualRelease
api.flight(c2,directRoute,{},nil,159,{stats={}},false,remoteThrottle,true,function(_,_,decision,data)
    if decision=="dry-run release" or decision=="dry-run release before pullout" then
        virtualRelease=data.miss
    end
end)
assert(virtualRelease and virtualRelease<=c2.releaseTolerance)
assert(#releaseEvents==0,"Fixed dry run energized a release output")
c2.outputs = singleReleaseOutputs
c2.dryRun=nil
env.ship.getTransformationMatrix=levelMatrix
env.redstone.setOutput=function(_,v) assert(not v,"Unexpected release") end
c2.smallBombMinimumDiveSeconds,c2.smallBombRecoveryHeight=nil,nil
c2.smallBombMaximumReleaseHeight=nil
c2.diveEntryDistance,c2.divePitch,c2.recoveryLoss=160,24,45
c2.smallBombLevelDrop=true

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
c2.releaseEnabled=false
local mission=assert(loadfile("autoPilotF6F.lua"))
local missionEnv=setmetatable({}, {__index=env})
missionEnv.fs={combine=function() return "autoPilotF6F.config.lua" end,getDir=function() return "" end}
missionEnv.shell={getRunningProgram=function() return "autoPilotF6F.lua" end}
missionEnv.loadfile=function()
    return function()
        local config={}
        for key,value in pairs(c2) do config[key]=value end
        return config
    end
end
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
local expectedLog = "f6f_drop_1000.csv"
missionEnv.fs.open=function(name,mode)
    assert(name==expectedLog and mode=="w")
    return {writeLine=function(line) logLines[#logLines+1]=line end,
        flush=function() flushes=flushes+1 end,close=function() closed=true end}
end
missionTick,packets,missionSpeed=0,{},80
mission("mission","drop")
assert(closed and flushes>=3 and logLines[1]:find("impact_x,impact_y,impact_z",1,true))
assert(logLines[2]:find("Level drop",1,true))
assert(logLines[#logLines]:find('END,"Manual control requested"',1,true))
local turnRow=assert(table.concat(logLines,"\n"):match('([^\n]+,TURN,"",[^\n]+)'))
local columns={}
for value in (turnRow .. ","):gmatch("([^,]*),") do columns[#columns+1]=value end
assert(tonumber(columns[27])==-65 and tonumber(columns[30])==15 and tonumber(columns[31])==0,
    "Log should record commanded left bank and the corresponding redstone levels")
assert(#packets==3 and packets[1].packet.throttle==0 and packets[2].packet.throttle==0 and packets[2].left==15,
    "Fast drop turn should cut throttle while keeping bank authority")

missionTick,packets,abortTick=0,{},24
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
assert(missionTick==24 and closed and not modemOpen)
assert(logLines[#logLines]:find("Manual control requested",1,true))
assert(packets[#packets].packet.throttle==0 and packets[#packets].packet.rudder==0)
assert(outputs.top==0 and outputs.bottom==0 and outputs.back==0)
missionTick,packets,abortTick=0,{},5
logLines,closed={},false
mission("mission","drop","dive")
assert(logLines[2]:find("Dive drop",1,true) and closed)
for _,arguments in ipairs({{"mission","drop","dive","steep"},{}}) do
    missionTick,packets,abortTick=0,{},5
    logLines,closed={},false
    mission(unpack(arguments))
    assert(logLines[2]:find("Steep dive drop",1,true) and closed)
    assert(logLines[3]:find("Approach height 142, dive entry 195, pitch -35, minimum dive 2.5s, recovery height 140, max release height above surface 100, pullout allowance 30",1,true))
end
expectedLog = "f6f_dry_run_1000.csv"
missionTick,packets,abortTick=0,{},5
logLines,closed={},false
mission("dry-run")
assert(closed and logLines[1]:find("control_epoch_ms,pitch_rate",1,true))
assert(logLines[2]:find("Fixed-coordinate dry run. Release output disabled.",1,true))
assert(logLines[3]:find("Steep dive drop, target X 0.5 Z 500.5",1,true))
assert(logLines[4]:find("dive entry 195, pitch -35",1,true))
assert(not table.concat(logLines,"\n"):find(",RADAR,",1,true))
expectedLog = "f6f_drop_1000.csv"

-- Exercise the ship-ID command with the radar worker advanced every four control ticks.
local radarWorker
missionEnv.sleep=function(seconds)
    assert(seconds==0.2)
    coroutine.yield()
end
missionEnv.parallel={waitForAny=function(fly,scan)
    radarWorker=coroutine.create(scan)
    assert(coroutine.resume(radarWorker))
    fly()
    radarWorker=nil
end}
missionEnv.os.pullEventRaw=function()
    missionTick=missionTick+1
    if missionTick>=abortTick then return "terminate" end
    if missionTick%4==0 then assert(coroutine.resume(radarWorker)) end
    return "timer",1
end
missionEnv.ship.getId=function() return 27 end
missionEnv.peripheral={find=function(kind)
    assert(kind=="sp_radar")
    return {scanForShips=function(radius)
        assert(radius==2500)
        local contacts={{id=13,pos={x=500,y=100,z=500}}}
        if missionTick<12 or missionTick==16 then
            contacts[2]={id=42,pos={x=missionTick<4 and 0 or 20,y=missionTick<8 and 18 or 22,z=500}}
        elseif missionTick==20 then
            error("Radar disconnected")
        end
        return contacts
    end}
end}
missionEnv.ship.getWorldspacePosition=function()
    if missionTick==1 then return {x=0,y=90,z=270} end
    if missionTick<7 then return {x=missionTick<5 and 0 or 20,y=159,z=270} end
    if missionTick<=8 then return {x=20,y=140,z=317} end
    if missionTick==9 then return {x=9,y=155,z=310} end
    if missionTick>=10 then return {x=-65,y=missionTick>=16 and 113 or 155,z=310} end
    return {x=20,y=155,z=310}
end
missionEnv.ship.getVelocity=function() return {x=0,y=missionTick>=9 and -20 or 0,z=40} end
local radarDivePitch=math.rad(45)
missionEnv.ship.getTransformationMatrix=function()
    if missionTick<=8 then return levelMatrix() end
    return {{1,0,0},{0,math.cos(radarDivePitch),-math.sin(radarDivePitch)},{0,math.sin(radarDivePitch),math.cos(radarDivePitch)}}
end

missionTick,packets,abortTick=0,{},30
logLines,closed={},false
for _,invalid in ipairs({{"27","own ship ID"},{"99","ship not found"}}) do
    local ok,reason=pcall(mission,invalid[1])
    assert(not ok and tostring(reason):find(invalid[2],1,true) and #packets==0 and #logLines==0)
end
mission("42")
local radarLog=table.concat(logLines,"\n")
assert(closed and not modemOpen and radarLog:find("Ship 42 acquired X 0.000 Y 18.000 Z 500.000",1,true))
assert(radarLog:find("Ship 42 sample X 20.000 Y 22.000 Z 500.000",1,true))
assert(radarLog:find("Ship 42 lost: ship not found",1,true))
assert(radarLog:find("Ship 42 reacquired",1,true) and radarLog:find("Ship 42 lost: radar scan failed",1,true))
assert(radarLog:find(',28,RECOVER,"radar fix expired"',1,true))
assert(not radarLog:find("release pulse sent",1,true))
local function radarFlightSample(tick, phase)
    local row=assert(radarLog:match("[^\n]+," .. tick .. "," .. phase .. ',"[^"]*",%-?%d[^\n]*'))
    local fields={}
    for value in (row .. ","):gmatch("([^,]*),") do fields[#fields+1]=value end
    return fields
end
assert(tonumber(radarFlightSample(1,"CLIMB")[28])==45)
assert(tonumber(radarFlightSample(3,"CRUISE")[27])==0 and tonumber(radarFlightSample(4,"CRUISE")[27])<0)
assert(tonumber(radarFlightSample(4,"CRUISE")[24])==2,"A course within track tolerance should stay aligned")
local beforeHeightChange,afterHeightChange=radarFlightSample(7,"DIVE"),radarFlightSample(8,"DIVE")
assert(tonumber(beforeHeightChange[20])==18 and tonumber(afterHeightChange[20])==22)
assert(tonumber(beforeHeightChange[23])~=tonumber(afterHeightChange[23]))
assert(beforeHeightChange[18]==afterHeightChange[18])
assert(math.abs(tonumber(afterHeightChange[28])-(math.deg(math.atan2(22-140,183))+8))<0.001)
assert(tonumber(beforeHeightChange[28]) < tonumber(afterHeightChange[28]))
assert(tonumber(afterHeightChange[27])==0 and tonumber(afterHeightChange[34])==0,"Neutral inside the dive deadband")
local correction=radarFlightSample(9,"DIVE")
assert(tonumber(correction[52])<0 and tonumber(correction[27])<0)
assert(tonumber(correction[34])==0)
local limitedCorrection=radarFlightSample(11,"DIVE")
assert(tonumber(limitedCorrection[27])==-12)
assert(tonumber(limitedCorrection[34])==0)
assert(limitedCorrection[36]=="1" and limitedCorrection[37]=="DIVE")
assert(tonumber(limitedCorrection[38])<0)
local lostContact=radarFlightSample(12,"DIVE")
assert(lostContact[4]=='"radar target unavailable"' and tonumber(lostContact[27])==0 and tonumber(lostContact[28])==0)
assert(lostContact[52]=="")

-- Pitch correction in level flight is limited by approach speed on the climb side.
missionEnv.ship.getWorldspacePosition=function() return {x=0,y=missionTick<2 and 90 or 230,z=0} end
missionEnv.ship.getVelocity=function() return {x=0,y=0,z=missionTick<2 and 25 or 40} end
missionEnv.ship.getTransformationMatrix=levelMatrix
missionTick,packets,abortTick=0,{},4
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
assert(tonumber(radarFlightSample(1,"CLIMB")[28])==c2.rotationPitch)
assert(tonumber(radarFlightSample(3,"CRUISE")[28])==-45)

-- Give the recorded stationary pass enough aligned samples before crossing the range gate.
local stationaryTarget={x=4843.879,y=20.593,z=6385.631}
missionEnv.peripheral.find=function()
    return {scanForShips=function() return {{id=42,pos=stationaryTarget}} end}
end
missionEnv.ship.getWorldspacePosition=function()
    if missionTick<4 then return {x=4889.639,y=160.498,z=6577.474} end
    if missionTick==4 then return {x=4889.169,y=160.505,z=6574.841} end
    return {x=stationaryTarget.x,y=160.5,z=stationaryTarget.z-1} -- Target passed without a release.
end
missionEnv.ship.getVelocity=function()
    if missionTick<4 then return {x=-7.062,y=0.117,z=-39.576} end
    if missionTick==4 then return {x=-7.053,y=0.090,z=-39.405} end
    return {x=-7.053,y=0.1,z=-39.405}
end
missionEnv.ship.getTransformationMatrix=levelMatrix
missionTick,packets,abortTick=0,{},6
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
assert(radarLog:find(',4,ENTRY,"Range 194.55, LOS pitch ',1,true),radarLog)
assert(radarLog:find(',4,DIVE,"phase entered"',1,true))
assert(radarLog:find(',5,RECOVER,"approach missed"',1,true))
assert(not radarLog:find("release pulse sent",1,true))

-- A near-target airborne start continues climbing before rejecting a slow entry.
missionEnv.peripheral.find=function()
    return {scanForShips=function() return {{id=42,pos={x=0,y=18,z=500}}} end}
end
missionEnv.ship.getWorldspacePosition=function()
    return {x=0,y=missionTick<3 and 145 or 159,z=350}
end
missionEnv.ship.getVelocity=function() return {x=0,y=0,z=34} end
missionTick,packets,abortTick=0,{},5
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
assert(tonumber(radarFlightSample(2,"CLIMB")[28])>0)
assert(radarLog:find(',3,RECOVER,"approach not stable at entry"',1,true))
assert(not radarLog:find(',DIVE,"phase entered"',1,true))

local radarReleasePulses=0
missionEnv.redstone=setmetatable({setOutput=function(side,value)
    if value then
        assert(side==c2.outputs.release)
        radarReleasePulses=radarReleasePulses+1
    end
end},{__index=env.redstone})
missionEnv.peripheral.find=function()
    return {scanForShips=function() return {{id=42,pos={x=0,y=18,z=500}}} end}
end
missionEnv.ship.getWorldspacePosition=function()
    if table.concat(logLines,"\n"):find("Small Bomb dry-run release",1,true) then return {x=0,y=150,z=420} end
    local diveTicks=math.max(0,missionTick-4)
    return {x=0,y=159-diveTicks*0.85,z=missionTick<4 and 270+10*missionTick or 315+2*diveTicks}
end
missionEnv.ship.getVelocity=function()
    local recovered = table.concat(logLines,"\n"):find("Small Bomb dry-run release",1,true)
    return {x=0,y=recovered and 1 or (missionTick>4 and -20 or 0),z=40}
end
missionEnv.ship.getTransformationMatrix=function()
    if missionTick<=4 then return levelMatrix() end
    return {{1,0,0},{0,math.cos(radarDivePitch),-math.sin(radarDivePitch)},{0,math.sin(radarDivePitch),math.cos(radarDivePitch)}}
end
missionTick,packets,abortTick=0,{},68
logLines,closed={},false
mission("42")
assert(radarReleasePulses==0 and closed and not modemOpen)
assert(logLines[#logLines]:find("Recovery complete",1,true))

-- An established dive still corrects at low speed.
missionEnv.ship.getVelocity=function() return {x=0,y=0,z=missionTick<=4 and 40 or 34} end
missionEnv.ship.getTransformationMatrix=levelMatrix
local diveRanges={230,210,200,190,10,1500}
missionEnv.ship.getWorldspacePosition=function()
    return {x=0,y=159,z=500-diveRanges[math.max(1,missionTick)]}
end
missionTick,packets,abortTick=0,{},7
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
assert(radarLog:find(',4,DIVE,"phase entered"',1,true))
assert(math.abs(tonumber(radarFlightSample(4,"DIVE")[28])-(math.deg(math.atan2(18-159,190))+8))<0.001)
local steepCommand=tonumber(radarFlightSample(5,"DIVE")[28])
assert(steepCommand < -45 and math.abs(steepCommand-(math.deg(math.atan2(18-159,10))+8))<0.001)
assert(tonumber(radarFlightSample(6,"DIVE")[28])==0)

-- Replay both logged underspeed abort samples after a valid entry, then force recovery.
for _,sample in ipairs({
    {pos={x=4880.517,y=140.137,z=6505.497},vel={x=-11.944,y=-25.017,z=-32.826},
        target={x=4843.881,y=20.593,z=6385.620},recovery="dive speed limit"},
    {pos={x=4812.375,y=143.390,z=6264.297},vel={x=6.537,y=-25.457,z=34.320},
        target={x=4843.880,y=20.593,z=6385.624},recovery="pullout clearance limit"},
}) do
    missionEnv.peripheral.find=function()
        return {scanForShips=function() return {{id=42,pos=sample.target}} end}
    end
    missionEnv.ship.getWorldspacePosition=function()
        if missionTick<=4 then
            local dx,dz=sample.pos.x-sample.target.x,sample.pos.z-sample.target.z
            local range=missionTick<4 and 210 or 190
            local scale=range/math.sqrt(dx*dx+dz*dz)
            return {x=sample.target.x+scale*dx,y=159,z=sample.target.z+scale*dz}
        end
        if missionTick>=6 and sample.recovery=="pullout clearance limit" then
            return {x=sample.pos.x,y=104,z=sample.pos.z}
        end
        return sample.pos
    end
    missionEnv.ship.getVelocity=function()
        local scale = missionTick<=4 and 1.1 or 1
        if missionTick>=6 and sample.recovery=="dive speed limit" then scale=3 end
        return {x=sample.vel.x*scale,y=sample.vel.y,z=sample.vel.z*scale}
    end
    missionTick,packets,abortTick=0,{},7
    logLines,closed={},false
    mission("42")
    radarLog=table.concat(logLines,"\n")
    assert(radarLog:find(',4,DIVE,"phase entered"',1,true))
    assert(tonumber(radarFlightSample(5,"DIVE")[11])<35)
    assert(not radarLog:find(',5,RECOVER,',1,true))
    assert(radarLog:find(',6,RECOVER,"'..sample.recovery..'"',1,true))
end

-- A missed scan still blocks dive entry.
missionEnv.ship.getVelocity=function() return {x=0,y=0,z=40} end
missionEnv.peripheral.find=function()
    return {scanForShips=function()
        return missionTick==0 and {{id=42,pos={x=0,y=18,z=500}}} or {}
    end}
end
missionEnv.ship.getWorldspacePosition=function() return {x=0,y=145,z=missionTick<4 and 300 or 350} end
missionTick,packets,abortTick=0,{},26
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
assert(radarLog:find('"waiting for radar fix"',1,true) and radarLog:find(',24,RECOVER,"radar fix expired"',1,true))
assert(not radarLog:find(',DIVE,"phase entered"',1,true))

-- A successful scan can arrive after the 600 ms freshness cutoff without aborting the approach.
local normalRadarTimer = missionEnv.os.pullEventRaw
missionEnv.os.pullEventRaw=function()
    missionTick=missionTick+1
    if missionTick>=abortTick then return "terminate" end
    if missionTick==16 then assert(coroutine.resume(radarWorker)) end
    return "timer",1
end
missionEnv.peripheral.find=function()
    return {scanForShips=function() return {{id=42,pos={x=0,y=18,z=500}}} end}
end
missionEnv.ship.getWorldspacePosition=function()
    return {x=missionTick<13 and 30 or 10,y=159,z=missionTick<13 and 270 or 315}
end
missionTick,packets,abortTick=0,{},19
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
local waiting=radarFlightSample(13,"TURN")
assert(waiting[4]=='"waiting for radar fix"' and tonumber(waiting[27])==0)
assert(radarLog:find(',17,DIVE,"phase entered"',1,true))
assert(not radarLog:find('radar fix expired',1,true))
missionEnv.os.pullEventRaw=normalRadarTimer

-- Replay the stationary run up to the old pullout, then check a lower release sample.
local approachYaw=math.rad(-81.6)
local target={x=4844.424,y=20.643,z=6387.224}
local terminal={
    {4747.180,121.733,6366.786,39.576,-31.738,5.770,-81.666,-38.586,64},
    {4749.831,119.602,6367.174,39.961,-32.159,5.845,-81.640,-38.668,71},
    {4752.509,117.445,6367.566,40.353,-32.564,5.921,-81.614,-38.747,70},
    {4755.891,114.711,6368.063,40.762,-33.004,6.005,-81.583,-38.850,77},
    {4759.292,111.952,6368.565,40.864,-33.197,6.041,-81.571,-38.931,86},
    {4763.378,108.600,6369.169,40.864,-33.197,6.041,-81.571,-38.931,100},
}
local replayTime=1000
missionEnv.os.epoch=function() return replayTime end
local replayControl=missionEnv.os.pullEventRaw
missionEnv.os.pullEventRaw=function()
    local nextSample=terminal[missionTick-51]
    replayTime=replayTime+(nextSample and nextSample[9] or 50)
    return replayControl()
end
missionEnv.peripheral.find=function()
    return {scanForShips=function() return {{id=42,pos=target}} end}
end
local trackX,trackZ=-math.sin(approachYaw),math.cos(approachYaw)
missionEnv.ship.getWorldspacePosition=function()
    if radarReleasePulses>0 then return {x=target.x,y=150,z=target.z} end
    local sample=terminal[missionTick-52]
    if sample then return {x=sample[1],y=sample[2],z=sample[3]} end
    local range=missionTick<4 and 230 or 185
    return {x=target.x-range*trackX,y=159,z=target.z-range*trackZ}
end
missionEnv.ship.getVelocity=function()
    local sample=terminal[missionTick-52]
    if sample then return {x=sample[4],y=sample[5],z=sample[6]} end
    return {x=40*trackX,y=radarReleasePulses>0 and 1 or 0,z=40*trackZ}
end
missionEnv.ship.getTransformationMatrix=function()
    local sample=terminal[missionTick-52]
    local yaw=sample and math.rad(sample[7]) or approachYaw
    local pitch=sample and math.rad(sample[8]) or 0
    return {{math.cos(yaw),math.sin(yaw)*math.sin(pitch),-math.sin(yaw)*math.cos(pitch)},
        {0,math.cos(pitch),math.sin(pitch)},
        {math.sin(yaw),-math.cos(yaw)*math.sin(pitch),math.cos(yaw)*math.cos(pitch)}}
end
radarReleasePulses=0
missionTick,packets,abortTick=0,{},65
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
assert(radarFlightSample(55,"DIVE")[4]=='"waiting for closer prediction"')
assert(math.abs(tonumber(radarFlightSample(56,"DIVE")[23])-17.679)<0.02)
local oldPullout=radarFlightSample(57,"DIVE")
assert(oldPullout[4]=='"waiting for closer prediction"' and tonumber(oldPullout[18])==106.959)
local releaseSample=radarFlightSample(58,"DIVE")
assert(releaseSample[4]=='"dry-run release before pullout"' and tonumber(releaseSample[23])<17.679)
assert(radarReleasePulses==0 and closed and not modemOpen)

-- Sub-centimetre radar-height jitter must preserve an improving miss trend.
do
    local savedFind=missionEnv.peripheral.find
    missionEnv.peripheral.find=function()
        return {scanForShips=function()
            return {{id=42,pos={x=target.x,y=target.y+(missionTick%5)*0.000002,z=target.z}}}
        end}
    end
    radarReleasePulses,replayTime=0,1000
    missionTick,packets,abortTick=0,{},65
    logLines,closed={},false
    mission("42")
    radarLog=table.concat(logLines,"\n")
    assert(radarFlightSample(55,"DIVE")[4]=='"waiting for closer prediction"')
    assert(radarFlightSample(57,"DIVE")[4]=='"waiting for closer prediction"')
    assert(radarFlightSample(58,"DIVE")[4]=='"dry-run release before pullout"')
    assert(radarReleasePulses==0 and closed and not modemOpen)
    missionEnv.peripheral.find=savedFind
end

-- Exercise the optional entity recorder in parallel with the existing ship scan.
do
    local savedLoad,savedOpen,savedFind=missionEnv.loadfile,missionEnv.fs.open,missionEnv.peripheral.find
    local savedSleep,savedParallel,savedPull=missionEnv.sleep,missionEnv.parallel,missionEnv.os.pullEventRaw
    local trace,traceClosed,worker={},false,nil
    missionEnv.fs.exists=function() return false end
    missionEnv.fs.combine=function(_,name) return name end
    missionEnv.loadfile=function(name)
        if name=="f6fBombTelemetry.lua" then return setfenv(assert(loadfile(name)),missionEnv) end
        return savedLoad(name)
    end
    missionEnv.fs.open=function(name,mode)
        if name~=expectedLog then
            assert(name=="f6f_bomb_1000.csv" and mode=="w")
            return {writeLine=function(line) trace[#trace+1]=line end,
                flush=function() end,close=function() traceClosed=true end}
        end
        return savedOpen(name,mode)
    end
    missionEnv.peripheral.find=function()
        local radar=savedFind()
        radar.scanForEntities=function()
            if missionTick<59 or missionTick>60 then return {} end
            return {{entity_type="entity.crusty_chunks.small_bomb_projectile",pos={4765,106,6370}}}
        end
        return radar
    end
    missionEnv.sleep=function(seconds)
        if coroutine.running() then return coroutine.yield() end
        replayTime=replayTime+seconds*1000
        missionTick=missionTick+1
    end
    missionEnv.parallel={waitForAny=function(fly,scan,bombs)
        worker=coroutine.create(bombs)
        assert(coroutine.resume(worker))
        savedParallel.waitForAny(fly,scan)
    end}
    missionEnv.os.pullEventRaw=function()
        assert(coroutine.resume(worker))
        return savedPull()
    end
    missionTick,packets,abortTick,radarReleasePulses,replayTime=0,{},65,0,1000
    logLines,closed={},false
    mission("42")
    local result=table.concat(trace,"\n")
    assert(result:find("prediction_hit,",1,true) and result:find("anonymous_candidate",1,true),result)
    assert(traceClosed and closed and not modemOpen and radarReleasePulses==0)
    assert(table.concat(logLines,"\n"):find("dry-run release before pullout",1,true))
    missionEnv.loadfile,missionEnv.fs.open,missionEnv.peripheral.find=savedLoad,savedOpen,savedFind
    missionEnv.sleep,missionEnv.parallel,missionEnv.os.pullEventRaw=savedSleep,savedParallel,savedPull
end

-- Replay the 7.274-block prediction rejected by the old Y=118 ceiling.
target={x=4843.887,y=20.593,z=6385.586}
approachYaw=math.rad(100.760)
trackX,trackZ=-math.sin(approachYaw),math.cos(approachYaw)
terminal={{4935.756,135.391,6409.252,-39.662,-18.210,-7.345,100.760,-24.694,50}}
radarReleasePulses,replayTime=0,1000
missionTick,packets,abortTick=0,{},65
logLines,closed={},false
mission("42")
radarLog=table.concat(logLines,"\n")
local highRelease=radarFlightSample(53,"DIVE")
assert(radarLog:find("max release height above surface none",1,true))
assert(highRelease[4]=='"dry-run release"' and tonumber(highRelease[6])>118)
assert(math.abs(tonumber(highRelease[23])-7.274)<0.02 and radarReleasePulses==0)

-- The same closing trajectory can have more than six degrees of bearing
-- error close to the ship. Check both sides and an out-of-window miss.
do
    local original = target
    for _,offset in ipairs({-13,20,35}) do
        target={x=original.x,y=original.y,z=original.z+offset}
        radarReleasePulses,replayTime=0,1000
        missionTick,packets,abortTick=0,{},54
        logLines,closed={},false
        mission("42")
        radarLog=table.concat(logLines,"\n")
        local row=radarFlightSample(53,"DIVE")
        local miss=tonumber(row[23])
        if offset==35 then
            assert(miss>20 and row[4]=='"outside impact tolerance"' and radarReleasePulses==0)
        else
            assert(math.abs(tonumber(row[17]))>6 and miss<=20,table.concat(row,","))
            assert(row[4]=='"dry-run release"' and radarReleasePulses==0)
        end
    end
    target=original
end

-- The same flight and predictor run with the physical release suppressed.
expectedLog = "f6f_dry_run_1000.csv"
radarReleasePulses,replayTime=0,1000
missionTick,packets,abortTick=0,{},65
logLines,closed={},false
mission("42","dry-run")
radarLog=table.concat(logLines,"\n")
assert(logLines[1]:find("control_epoch_ms,pitch_rate,radar_epoch_ms",1,true))
assert(logLines[1]:find("attempt,command_phase,steering_error,footprint_mode",1,true))
assert(radarLog:find("Radar dry run. Release output disabled.",1,true))
local dryRelease=radarFlightSample(53,"DIVE")
assert(dryRelease[4]=='"dry-run release"' and dryRelease[23]==highRelease[23])
assert(tonumber(dryRelease[36])==1000+53*50)
assert(tonumber(dryRelease[37]) and tonumber(dryRelease[38])<=tonumber(dryRelease[36]))
assert(tonumber(dryRelease[39])==1 and tonumber(dryRelease[41])==target.y)
assert(dryRelease[45]=="1" and dryRelease[46]=="RECOVER" and dryRelease[48]=="point")
assert(tonumber(dryRelease[44])<=tonumber(dryRelease[36]))
assert(radarReleasePulses==0 and closed and not modemOpen)
assert(packets[#packets].packet.throttle==0 and packets[#packets].packet.rudder==0)

missionTick,packets,replayTime=0,{},1000
-- Recovery must relinquish the controls after the aircraft remains stationary.
local savedPosition,savedVelocity=missionEnv.ship.getWorldspacePosition,missionEnv.ship.getVelocity
missionEnv.ship.getWorldspacePosition=function()
    if missionTick>=54 then return {x=target.x,y=105,z=target.z} end
    return savedPosition()
end
missionEnv.ship.getVelocity=function()
    if missionTick>=54 then return {x=0,y=0,z=0} end
    return savedVelocity()
end
missionTick,packets,abortTick=0,{},85
logLines,closed={},false
mission("42","dry-run")
assert(table.concat(logLines,"\n"):find("Aircraft stopped moving during recovery. Manual control.",1,true))
assert(closed and not modemOpen and packets[#packets].packet.throttle==0)
missionEnv.ship.getWorldspacePosition,missionEnv.ship.getVelocity=savedPosition,savedVelocity
missionTick,packets,replayTime=0,{},1000
missionEnv.fs.open=function() return nil,"Out of space" end
local dryOk, dryError=pcall(mission,"42","dry-run")
assert(not dryOk and tostring(dryError):find("requires a writable flight log",1,true) and #packets==0)
-- CraftOS loadfile gives the onboard controller no shell API.
local romEnv = setmetatable({shell=false}, {__index=missionEnv})
romEnv.fs = setmetatable({combine=function(dir,name) return dir.."/"..name end},{__index=missionEnv.fs})
local configRequested
romEnv.loadfile = function(path)
    configRequested = path
    return missionEnv.loadfile(path)
end
local romMission = setfenv(assert(loadfile("autoPilotF6F.lua")),romEnv)
romEnv.ship = setmetatable({
    getWorldspacePosition=function() return {x=0,y=49,z=0} end,
    getVelocity=function() return {x=0,y=-4,z=0} end,
},{__index=missionEnv.ship})
local romOk, romError = pcall(romMission,{coordinate={x=3,y=18,z=50},heading=90,programDir="/f6f/bundle",
    dryRun=true,onAirborne=function() error("ROM guidance reached") end})
assert(not romOk and tostring(romError):find("ROM guidance reached",1,true),tostring(romError))
assert(configRequested == "/f6f/bundle/autoPilotF6F.config.lua")
print("F6F terrain cache, flat mission, dive, radar tracking, and recovery tests passed")

