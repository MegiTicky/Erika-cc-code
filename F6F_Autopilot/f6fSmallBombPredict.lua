-- Read-only prediction for a manual Small Bomb drop from a stationary Minecraft ship.
local surfaceArg, axisArg, extra = ...
local surfaceBlockY = tonumber(surfaceArg)
local axes = {["+x"]={1,0}, ["-x"]={-1,0}, ["+z"]={0,1}, ["-z"]={0,-1}}
local launchAxis = axisArg or "+x"
local axis = axes[launchAxis]
assert(not extra and axis and surfaceBlockY and math.abs(surfaceBlockY) < math.huge and surfaceBlockY % 1 == 0,
    "Usage: f6fSmallBombPredict <top-block-y> [+x|-x|+z|-z]")
assert(ship, "Run on the onboard ComputerCraft computer with CC:VS")

local velocity, omega = ship.getVelocity(), ship.getOmega()
local speed = math.sqrt(velocity.x^2+velocity.y^2+velocity.z^2)
local spin = math.sqrt(omega.x^2+omega.y^2+omega.z^2)
assert(speed <= 0.05 and spin <= 0.001, "Ship is moving or rotating. Freeze it before taking a prediction.")

local surface = surfaceBlockY+1
local origin = ship.getWorldspacePosition()
local x, y, z = origin.x, origin.y, origin.z
assert(y > surface, "The ship center must be above the test surface")

-- Warium gives the Small Bomb a kick along its facing, even on a frozen ship.
local matrix = ship.getTransformationMatrix()
local fx = matrix[1][1]*axis[1] + matrix[1][3]*axis[2]
local fy = matrix[2][1]*axis[1] + matrix[2][3]*axis[2]
local fz = matrix[3][1]*axis[1] + matrix[3][3]*axis[2]
local length = math.sqrt(fx*fx+fy*fy+fz*fz)
assert(length > 0 and length < math.huge, "Invalid ship transform")
local vx, vy, vz = 0.2*fx/length, 0.2*fy/length, 0.2*fz/length
for tick = 1, 240 do
    if y+vy <= surface then
        local fraction = (surface-y)/vy
        local hitX, hitZ = x+vx*fraction, z+vz*fraction
        print(("Ship center X %.2f Y %.2f Z %.2f"):format(origin.x,origin.y,origin.z))
        print("Assumed launch axis: " .. launchAxis .. " (ship local)")
        print(("Predicted impact X %.2f Y %.2f Z %.2f"):format(hitX,surface,hitZ))
        print(("Impact column X %d Z %d after about %.2fs"):format(math.floor(hitX),math.floor(hitZ),(tick-1+fraction)/20))
        return
    end
    x, y, z = x+vx, y+vy, z+vz
    vx, vy, vz = vx*0.99, vy*0.99-0.05, vz*0.99
end
error("No intersection with the test surface within 12 seconds")
