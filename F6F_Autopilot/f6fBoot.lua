local role, version, revision = ...
assert(role == "main" or role == "tail", "Usage: f6fBoot <main|tail> [release tag]")
version = version or "f6f-v0.1.7"
assert(version:match("^f6f%-v%d+%.%d+%.%d+$"), "Expected an F6F release tag")
assert(revision == nil or (type(revision) == "string" and #revision == 40 and revision:match("^[0-9a-f]+$")),
    "Expected a full Git commit")
local base = "https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/"..(revision or version).."/F6F_Autopilot/"
local shipId = ship and ship.getId()
shipId = type(shipId) == "number" and ("%.0f"):format(shipId) or shipId
assert(type(shipId) == "string" and shipId:match("^%d+$"),"CC:VS ship ID unavailable")
local cacheRoot = fs.combine("/f6f",version)
local directory = fs.combine(cacheRoot,shipId.."/"..role)
if revision then directory = fs.combine(directory,revision) end
local files = {"f6fService.lua","f6fRom.lua"}
if role == "main" then
    files[#files+1] = "autoPilotF6F.lua"
    files[#files+1] = "autoPilotF6F.config.lua"
    files[#files+1] = "f6fAttitude.lua"
end
local cacheFiles = { ["f6fService.lua"]=true, ["f6fRom.lua"]=true, ["autoPilotF6F.lua"]=true,
    ["autoPilotF6F.config.lua"]=true, ["f6fAttitude.lua"]=true }
local function parent(path) return path:match("^(.*)/[^/]+$") or "" end
local function ensureSpace(required)
    local free = fs.getFreeSpace("/")
    if free == "unlimited" or free >= required then return end
    local candidates = {}
    local function consider(path)
        if path == directory or not fs.isDir(path) then return end
        local modified = 0
        for _,name in ipairs(fs.list(path)) do
            local file = fs.combine(path,name)
            if not cacheFiles[name] or fs.isDir(file) then return end
            modified = math.max(modified,fs.attributes(file).modified or 0)
        end
        candidates[#candidates+1] = {path=path,modified=modified}
    end
    if fs.isDir(cacheRoot) then
        for _,id in ipairs(fs.list(cacheRoot)) do
            if id:match("^%d+$") then
                for _,kind in ipairs({"main","tail"}) do
                    local path = fs.combine(cacheRoot,id.."/"..kind)
                    if (id ~= shipId or kind == role) and fs.isDir(path) then
                        for _,rev in ipairs(fs.list(path)) do
                            if #rev == 40 and rev:match("^[0-9a-f]+$") then consider(fs.combine(path,rev)) end
                        end
                        -- Legacy unversioned bundles have code directly in the role directory.
                        if not (id == shipId and revision) then consider(path) end
                    end
                end
            end
        end
    end
    table.sort(candidates,function(a,b)
        if a.modified == b.modified then return a.path < b.path end
        return a.modified < b.modified
    end)
    for _,candidate in ipairs(candidates) do
        fs.delete(candidate.path)
        print("Removed old F6F cache: "..candidate.path)
        local path = parent(candidate.path)
        while path ~= cacheRoot and directory:sub(1,#path+1) ~= path.."/"
            and fs.isDir(path) and #fs.list(path) == 0 do
            fs.delete(path)
            path = parent(path)
        end
        if fs.getFreeSpace("/") >= required then return end
    end
    error("Not enough disk space for F6F bundle after pruning old caches",0)
end

local programUpdate, sources = nil,{}
-- CC:Tweaked charges 500 bytes per directory and at least 500 per file.
local needed, used, path = 0,0,directory
while path ~= "" and not fs.exists(path) do
    used = used+500
    path = parent(path)
end
needed = used
for _,name in ipairs(files) do
    local path = fs.combine(directory,name)
    local response,reason = http.get(base..name)
    assert(response,"F6F download failed for "..name..": "..tostring(reason))
    local source = response.readAll()
    response.close()
    assert(load(source,"@"..path,"t"))
    sources[name] = source
    local previous = fs.exists(path) and math.max(500,fs.getSize(path)) or 0
    used = used+math.max(500,#source)-previous
    needed = math.max(needed,used)
    if name == "autoPilotF6F.lua" then
        programUpdate = source:match('local programUpdate = "([^"\r\n]+)"')
    end
end
ensureSpace(needed)
if not fs.exists(directory) then fs.makeDir(directory) end
for _,name in ipairs(files) do
    local path = fs.combine(directory,name)
    local file,writeError = fs.open(path,"w")
    assert(file,"Cannot write "..path..": "..tostring(writeError))
    file.write(sources[name])
    file.close()
end
if role == "main" then print(programUpdate or "F6F program update time unavailable") end
assert(shell.run(fs.combine(directory,"f6fRom.lua"),role,version),"F6F ROM stopped")
