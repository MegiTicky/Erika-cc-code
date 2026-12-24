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
local directory = fs.combine("/f6f",version.."/"..shipId.."/"..role)
if revision then directory = fs.combine(directory,revision) end
if not fs.exists(directory) then fs.makeDir(directory) end
local files = {"f6fService.lua","f6fRom.lua"}
if role == "main" then
    files[#files+1] = "autoPilotF6F.lua"
    files[#files+1] = "autoPilotF6F.config.lua"
    files[#files+1] = "f6fAttitude.lua"
end
local programUpdate
for _,name in ipairs(files) do
    local path = fs.combine(directory,name)
    local response,reason = http.get(base..name)
    assert(response,"F6F download failed for "..name..": "..tostring(reason))
    local source = response.readAll()
    response.close()
    assert(load(source,"@"..path,"t"))
    local file,writeError = fs.open(path,"w")
    assert(file,"Cannot write "..path..": "..tostring(writeError))
    file.write(source)
    file.close()
    if name == "autoPilotF6F.lua" then
        programUpdate = source:match('local programUpdate = "([^"\r\n]+)"')
    end
end
if role == "main" then print(programUpdate or "F6F program update time unavailable") end
assert(shell.run(fs.combine(directory,"f6fRom.lua"),role,version),"F6F ROM stopped")
