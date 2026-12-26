-- Ground Command Computer entry point for the five-plane dry run.
local mode,x,y,z,heading,extra = ...
assert(commands,"Run on the ground Command Computer")
assert(not extra and ((mode == "dry-run" and tonumber(x) and tonumber(y) and tonumber(z) and tonumber(heading))
    or (mode == "resume" and not x)),
    "Usage: f6fDispatchFleet dry-run <center-x> <impact-y> <center-z> <heading> | resume")
local root = fs.getDir(shell.getRunningProgram())
assert(loadfile(fs.combine(root,"f6fDispatch.lua")))({fleet=true, resume=mode=="resume",
    x=tonumber(x), y=tonumber(y), z=tonumber(z), heading=tonumber(heading)})
