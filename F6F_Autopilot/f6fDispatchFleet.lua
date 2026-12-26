-- Ground Command Computer entry point for the five-plane fleet.
local mode,x,y,z,heading,extra = ...
mode = mode or "spotter"
assert(commands,"Run on the ground Command Computer")
assert(not extra and ((mode == "coordinate" and tonumber(x) and tonumber(y) and tonumber(z) and tonumber(heading))
    or (mode == "spotter" and (not x or tonumber(x)) and not y)
    or (mode == "resume" and not x)),
    "Usage: f6fDispatchFleet [spotter [heading] | coordinate <center-x> <impact-y> <center-z> <heading> | resume]")
local root = fs.getDir(shell.getRunningProgram())
local dispatch = assert(loadfile(fs.combine(root,"f6fDispatch.lua")))
repeat
    dispatch({fleet=true, root=root, resume=mode=="resume", spotter=mode=="spotter",
        center=mode=="coordinate" and {x=tonumber(x), y=tonumber(y), z=tonumber(z)} or nil,
        heading=tonumber(mode=="spotter" and x or heading)})
until mode ~= "spotter"
