-- Trapped commander fixture (owner 2026-12-07): at CAGE_FRAME, walls team 0's
-- commander into a pocket of eight T2 energy converters (cheat give), so its
-- moves fail. Expects the FRONT trapped-commander airlift (data/script/src/
-- systems/team/trapped_commander.as) to lift it out with an AIR heavy transport.
-- Logs [TrappedCommanderTest] cage / position lines; never orders AI units.
function widget:GetInfo()
    return {name="Trapped commander fixture",desc="Cage team 0's commander in converters",author="CircuitAI",layer=124,enabled=true}
end

local CAGE_FRAME = 30 * 150      -- 2.5 game minutes: the FRONT has a factory and work
local CONVERTER = {armcom="armmmkr", corcom="cormmkr", legcom="legadveconv"}
local cmdId, cagePos, caged = nil, nil, false
local lastReport = 0
local passed = false

local function commanderOf(team)
    for _, u in ipairs(Spring.GetTeamUnits(team) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(u)]
        if d and d.customParams and d.customParams.iscommander then return u, d.name end
    end
end

local attempts, checkAt = 0, -1
local MAX_ATTEMPTS = 6

local function isWall(u)
    local d = UnitDefs[Spring.GetUnitDefID(u)]
    return d and (d.name == "armmmkr" or d.name == "cormmkr" or d.name == "legadveconv")
end

-- Gives land ~15 frames later, so cage a commander that stands still (building),
-- then check: 8 walls round it and the commander still inside; else cage again
-- where it now stands (a give onto an occupied square places nothing).
local function tryCage(f)
    local id, name = commanderOf(0)
    if not id then Spring.Echo("[TrappedCommanderTest] ERROR no team 0 commander"); caged = true; return end
    local vx, _, vz = Spring.GetUnitVelocity(id)
    if f < CAGE_FRAME + 30 * 60 and vx and (vx * vx + vz * vz) > 0.01 then return end   -- moving: wait up to 60 s
    local x, y, z = Spring.GetUnitPosition(id)
    x = math.floor(x / 16 + 0.5) * 16; z = math.floor(z / 16 + 0.5) * 16
    local conv = CONVERTER[name] or "armmmkr"
    for dx = -64, 64, 64 do
        for dz = -64, 64, 64 do
            if dx ~= 0 or dz ~= 0 then
                Spring.SendCommands(string.format("give 1 %s 0 @%d,%d,%d", conv, x + dx, y, z + dz))
            end
        end
    end
    attempts = attempts + 1
    cmdId, cagePos, caged, checkAt = id, {x, z}, true, f + 45
    Spring.Echo(string.format("[TrappedCommanderTest] cage %s %d at (%d, %d) with 8 %s, try %d frame=%d", name, id, x, z, conv, attempts, f))
end

function widget:GameFrame(f)
    if f == CAGE_FRAME - 30 then Spring.SendCommands("cheat 1") end
    if f >= CAGE_FRAME and not caged then tryCage(f) end
    if caged and cmdId and f == checkAt then
        checkAt = -1
        local walls = 0
        for _, u in ipairs(Spring.GetUnitsInCylinder(cagePos[1], cagePos[2], 100)) do
            if isWall(u) then walls = walls + 1 end
        end
        local x, _, z = Spring.GetUnitPosition(cmdId)
        local inside = x and ((x - cagePos[1])^2 + (z - cagePos[2])^2) < 40 * 40
        if walls >= 8 and inside then
            Spring.Echo(string.format("[TrappedCommanderTest] cage closed: %d of 8 walls frame=%d", walls, f))
        elseif attempts < MAX_ATTEMPTS then
            Spring.Echo(string.format("[TrappedCommanderTest] cage open: %d of 8 walls, commander %s; again frame=%d",
                walls, inside and "inside" or "outside", f))
            caged = false
        else
            Spring.Echo(string.format("[TrappedCommanderTest] cage OPEN (inconclusive) after %d tries frame=%d", attempts, f))
        end
    end
    if caged and cmdId and checkAt < 0 and f >= lastReport + 300 then
        lastReport = f
        local x, y, z = Spring.GetUnitPosition(cmdId)
        if not x then Spring.Echo("[TrappedCommanderTest] commander gone frame=" .. f); cmdId = nil; return end
        local d = math.sqrt((x - cagePos[1])^2 + (z - cagePos[2])^2)
        local gy = Spring.GetGroundHeight(x, z)
        Spring.Echo(string.format("[TrappedCommanderTest] commander at (%d, %d) %d from the cage%s frame=%d",
            x, z, d, (y > gy + 32) and " airborne" or "", f))
        if d > 160 and y <= gy + 32 and not passed then passed = true; Spring.Echo("[TrappedCommanderTest] PASS commander out of the cage frame=" .. f) end
    end
end
