-- Optional Minecraft Small Bomb telemetry. This module only reads the radar and writes a CSV.
local recorder = {}
local bombType = "entity.crusty_chunks.small_bomb_projectile"
local scanRadius = 400
local trackingMs = 10000
local maxBaselineAgeMs = 400
local columns = {
    "event","epoch_ms","scan_start_ms","scan_end_ms","release_epoch_ms","predicted_tick",
    "x","y","z","vx","vy","vz","forward_x","forward_y","forward_z","target_x","target_y","target_z",
    "entity_id","entity_type","status","detail",
}

local function utc()
    return os.epoch("utc")
end

local function checkedCall(fn,...)
    local ok, result, detail = pcall(fn,...)
    if not ok and tostring(result):find("Terminated",1,true) then error(result,0) end
    return ok,result,detail
end

local function escape(value)
    if value == nil then return "" end
    if type(value) == "number" then return ("%.15g"):format(value) end
    local s = tostring(value):gsub("[\r\n]"," ")
    if s:find('[,"]') then return '"' .. s:gsub('"','""') .. '"' end
    return s
end

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function vector(value)
    if type(value) ~= "table" then return {} end
    local x,y,z = value.x or value[1],value.y or value[2],value.z or value[3]
    if finite(x) and finite(y) and finite(z) then return {x=x,y=y,z=z} end
    return {}
end

local function identity(entity)
    local uuid = entity.uuid
    if type(uuid) == "string" and uuid ~= "" then return "uuid:" .. uuid end
    local id = entity.id or entity.entity_id
    if finite(id) or type(id) == "string" and id ~= "" then return "id:" .. tostring(id) end
end

local function scanCandidates(radar)
    local ok, result, detail = checkedCall(radar.scanForEntities,scanRadius)
    if not ok or type(result) ~= "table" or result.error then
        return nil,tostring(ok and (detail or type(result) == "table" and result.error or result) or result)
    end
    local candidates, hasUnknownType = {},false
    for _,entity in pairs(result) do
        if type(entity) ~= "table" or type(entity.entity_type) ~= "string" then
            hasUnknownType = true
        elseif entity.entity_type == bombType then
            candidates[#candidates+1] = {
                identity=identity(entity), position=vector(entity.pos),
                velocity=vector(entity.velocity or entity.vel),
            }
        end
    end
    return candidates,hasUnknownType
end

function recorder.open(path,radar)
    if not radar or type(radar.scanForEntities) ~= "function" then
        return nil,"sp_radar scanForEntities is unavailable"
    end
    if fs.exists(path) then return nil,"Bomb telemetry file already exists" end
    local ok, file, detail = checkedCall(fs.open,path,"w")
    if not ok or not file then return nil,tostring(ok and detail or file) end
    local queue = {}
    local releaseTime, baseline, tracked, stopped
    local observed, competing, emptyScans, closed = false,false,0,false

    local function add(event,epoch,fields)
        local row = fields or {}
        row.event, row.epoch_ms, row.release_epoch_ms = event,epoch,releaseTime
        queue[#queue+1] = row
    end

    local function flush()
        for _,row in ipairs(queue) do
            local values = {}
            for i,name in ipairs(columns) do values[i] = escape(row[name]) end
            file.writeLine(table.concat(values,","))
        end
        queue = {}
        file.flush()
    end

    local function close(reason)
        if closed then return true end
        closed = true
        add("end",utc(),{status=reason or stopped or "closed"})
        local flushed, message = checkedCall(flush)
        local closedFile, closeMessage = checkedCall(file.close)
        if not flushed then return nil,tostring(message) end
        if not closedFile then return nil,tostring(closeMessage) end
        return true
    end

    local function safeFlush()
        local written, message = checkedCall(flush)
        if written then return true end
        queue = {}
        closed = true
        checkedCall(file.close)
        return nil,tostring(message)
    end

    local headerWritten, headerError = checkedCall(function()
        file.writeLine(table.concat(columns,","))
        file.flush()
    end)
    if not headerWritten then
        checkedCall(file.close)
        return nil,tostring(headerError)
    end

    local function release(s,target,predict,now)
        if closed or releaseTime then return nil,"Recorder closed or release already recorded" end
        releaseTime = now or utc()
        local p,v,f = s.pos,s.vel,s.forward
        local hasBaseline = baseline and baseline.finished <= releaseTime and
            releaseTime-baseline.finished <= maxBaselineAgeMs
        if not hasBaseline then baseline = nil end
        add("release",releaseTime,{
            x=p.x,y=p.y,z=p.z,vx=v.x,vy=v.y,vz=v.z,forward_x=f.x,forward_y=f.y,forward_z=f.z,
            target_x=target.x,target_y=target.y,target_z=target.z,
            status=baseline and "baseline_available" or "baseline_unavailable",
            detail=baseline and tostring(releaseTime-baseline.finished) .. " ms since baseline scan ended",
        })
        local predicted, hit, tick = checkedCall(predict,s,target.y,function(t,x,y,z)
            add("prediction",releaseTime,{predicted_tick=t,x=x,y=y,z=z})
        end)
        if predicted and hit then
            add("prediction_hit",releaseTime,{predicted_tick=tick,x=hit.x,y=hit.y,z=hit.z})
        else
            add("prediction_error",releaseTime,{status=predicted and "no predicted impact" or tostring(hit)})
        end
        return true
    end

    local function scan()
        if closed or stopped then return false end
        local started = utc()
        local releaseAtStart = releaseTime
        if releaseTime and started-releaseTime >= trackingMs then
            stopped = observed and "tracking_timeout" or "no_candidate_before_timeout"
            return safeFlush()
        end
        local candidates, detail = scanCandidates(radar)
        if closed then return false end
        local finished = utc()
        local beforeRelease = not releaseTime
        local fields = {scan_start_ms=started,scan_end_ms=finished}
        if releaseTime and finished-releaseTime >= trackingMs then
            stopped = observed and "tracking_timeout" or "no_candidate_before_timeout"
            fields.status = stopped
            add("scan",finished,fields)
            return safeFlush()
        elseif candidates and beforeRelease then
            local existing, anonymous = {},false
            for _,candidate in ipairs(candidates) do
                if candidate.identity then existing[candidate.identity] = true else anonymous = true end
            end
            baseline = not detail and {finished=finished,existing=existing,anonymous=anonymous} or nil
        elseif beforeRelease then
            baseline = nil
        end
        if not candidates then
            fields.status,fields.detail = "scan_error",detail
            add("scan",finished,fields)
            return safeFlush()
        end
        if beforeRelease then return true end
        if not releaseAtStart then
            fields.status = "scan_overlaps_release"
            add("scan",finished,fields)
            return safeFlush()
        end

        local new = {}
        for _,candidate in ipairs(candidates) do
            if not (baseline and candidate.identity and baseline.existing[candidate.identity]) then
                new[#new+1] = candidate
            end
        end
        if not tracked and (#new > 1 or detail) then competing = true end
        if not tracked and baseline and not baseline.anonymous and not competing and #new == 1 then
            tracked = new[1].identity
        end
        local seen = false
        for _,candidate in ipairs(candidates) do
            local id,p,v = candidate.identity,candidate.position,candidate.velocity
            local status
            if tracked and tracked == id then
                status,seen = "tracked",true
            elseif baseline and id and baseline.existing[id] then
                status = "preexisting"
            elseif tracked then
                status = "other_candidate"
            elseif competing or baseline and baseline.anonymous then
                status,seen = "ambiguous",true
            elseif not baseline or id then
                status,seen = "identity_unavailable",true
            else
                status,seen = "anonymous_candidate",true
            end
            add("observation",finished,{
                scan_start_ms=started,scan_end_ms=finished,x=p.x,y=p.y,z=p.z,vx=v.x,vy=v.y,vz=v.z,
                entity_id=id,entity_type=bombType,status=status,
            })
        end
        fields.status = detail and "entity_type_unavailable" or (seen and "visible" or "empty")
        fields.detail = tostring(#candidates)
        add("scan",finished,fields)
        if seen then observed,emptyScans = true,0
        elseif observed and not detail then
            emptyScans = emptyScans+1
            if emptyScans >= 3 then stopped = "no_candidate_in_three_scans" end
        end
        return safeFlush()
    end

    return {
        release=release,
        scan=scan,
        close=close,
        pending=function() return not closed and not stopped and releaseTime ~= nil end,
    }
end

return recorder
