local role, version = ...
assert(role == "main" or role == "tail", "Usage: f6fBoot <main|tail> [release tag]")
version = version or "f6f-v0.1.5"
assert(version:match("^f6f%-v%d+%.%d+%.%d+$"), "Expected an F6F release tag")
local base = "https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/"..version.."/F6F_Autopilot/"
local directory = "/f6f/"..version
if not fs.exists(directory) then fs.makeDir(directory) end
local files = {"f6fService.lua","f6fRom.lua"}
if role == "main" then
    files[#files+1] = "autoPilotF6F.lua"
    files[#files+1] = "autoPilotF6F.config.lua"
end
for _,name in ipairs(files) do
    local path = fs.combine(directory,name)
    if fs.exists(path) then fs.delete(path) end
    assert(shell.run("wget",base..name,path) and fs.exists(path),"F6F download failed: "..name)
    assert(loadfile(path))
end
assert(shell.run(fs.combine(directory,"f6fRom.lua"),role,version),"F6F ROM stopped")
