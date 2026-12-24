-- Stable startup entry point for the onboard main ROM.
local root = "https://raw.githubusercontent.com/MegiTicky/Erika-cc-code/"
local api = "https://api.github.com/repos/MegiTicky/Erika-cc-code/contents"
local channel = "codex/f6f-coordinate-service"
local directory = "/F6F_Autopilot/"

local function download(url)
    local response, reason = http.get(url)
    assert(response, "F6F setup download failed: "..tostring(reason))
    local source = response.readAll()
    response.close()
    return source
end

local response, reason = http.get(api..directory.."f6f-main-release.txt?ref="..channel.."&boot="..os.epoch("utc"))
assert(response, "F6F manifest lookup failed: "..tostring(reason))
local manifest = textutils.unserialiseJSON(response.readAll())
response.close()
assert(manifest and type(manifest.content) == "string", "F6F manifest response invalid")
local function decode64(value)
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local bits, output = "", {}
    for character in value:gmatch("[A-Za-z0-9+/=]") do
        if character ~= "=" then
            local n = assert(alphabet:find(character,1,true))-1
            for shift = 5,0,-1 do bits = bits..(math.floor(n/2^shift)%2 == 1 and "1" or "0") end
        end
    end
    for i=1,#bits-7,8 do
        output[#output+1] = string.char(tonumber(bits:sub(i,i+7),2))
    end
    return table.concat(output)
end
local revision = decode64(manifest.content):match("^%s*([0-9a-f]+)%s*$")
assert(revision and #revision == 40, "Invalid F6F main release manifest")
local source = download(root..revision..directory.."f6fBoot.lua")
local boot = assert(load(source, "@f6fBoot.lua", "t", _ENV))
print("F6F main build "..revision:sub(1, 12))
boot("main", "f6f-v0.1.7", revision)
