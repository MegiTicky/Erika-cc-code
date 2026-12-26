local function invoke(...)
    local calls = {}
    local env = setmetatable({
        commands={}, shell={getRunningProgram=function() return "fleet/f6fDispatchFleet.lua" end},
        fs={getDir=function() return "fleet" end,combine=function(root,name) return root.."/"..name end},
        loadfile=function(path)
            assert(path == "fleet/f6fDispatch.lua",path)
            return function(options)
                calls[#calls+1] = options
                if #calls == 3 then error("Terminated",0) end
            end
        end,
    },{__index=_G})
    local ok,err = pcall(setfenv(assert(loadfile("f6fDispatchFleet.lua")),env),...)
    return calls,ok,err
end

for _, args in ipairs({{}, {"spotter"}, {"spotter","45"}}) do
    local calls,ok,err = invoke(unpack(args))
    assert(not ok and err == "Terminated" and #calls == 3,
        "Spotter must accept another mission after each return and propagate Ctrl+T")
    for i, options in ipairs(calls) do
        assert(options.fleet and options.spotter and not options.resume and options.root == "fleet")
        assert(options.center == nil and options.heading == tonumber(args[2]))
        if i > 1 then assert(options ~= calls[i-1],"Each mission must get fresh options") end
    end
end

local calls,ok = invoke("coordinate","5000","18","6100","0")
assert(ok and #calls == 1 and calls[1].center.x == 5000 and calls[1].heading == 0)
calls,ok = invoke("resume")
assert(ok and #calls == 1 and calls[1].resume and not calls[1].spotter)
calls,ok = invoke("spotter","45","unexpected")
assert(not ok and #calls == 0)
print("F6F default and repeating Spotter, interruption, and one-shot mode checks passed")
