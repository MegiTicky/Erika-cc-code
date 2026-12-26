-- Stable startup entry point for the onboard main ROM.
local root = "https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/"
local channel = "codex/f6f-coordinate-service"
local directory = "/F6F_Autopilot/"

local function download(url)
    local response, reason = http.get(url)
    assert(response, "F6F setup download failed: "..tostring(reason))
    local source = response.readAll()
    response.close()
    return source
end

-- Raw content avoids a GitHub REST quota request for every aircraft boot.
local manifest = download(root..channel..directory.."f6f-main-release.txt")
local revision = manifest:match("^%s*([0-9a-f]+)%s*$")
assert(revision and #revision == 40, "Invalid F6F main release manifest")
local source = download(root..revision..directory.."f6fBoot.lua")
local boot = assert(load(source, "@f6fBoot.lua", "t", _ENV))
print("F6F main build "..revision:sub(1, 12))
boot("main", "f6f-v0.1.7", revision)
