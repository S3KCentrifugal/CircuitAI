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

local function commanderOf(team)
    for _, u in ipairs(Spring.GetTeamUnits(team) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(u)]
        if d and d.customParams and d.customParams.iscommander then return u, d.name end
    end
end

function widget:GameFrame(f)
    if f == CAGE_FRAME - 30 then Spring.SendCommands("cheat 1") end
    if f == CAGE_FRAME and not caged then
        local id, name = commanderOf(0)
        if not id then Spring.Echo("[TrappedCommanderTest] ERROR no team 0 commander"); return end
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
        cmdId, cagePos, caged = id, {x, z}, true
        Spring.Echo(string.format("[TrappedCommanderTest] cage %s %d at (%d, %d) with 8 %s frame=%d", name, id, x, z, conv, f))
    end
    if caged and cmdId and f >= lastReport + 300 then
        lastReport = f
        local x, y, z = Spring.GetUnitPosition(cmdId)
        if not x then Spring.Echo("[TrappedCommanderTest] commander gone frame=" .. f); cmdId = nil; return end
        local d = math.sqrt((x - cagePos[1])^2 + (z - cagePos[2])^2)
        local gy = Spring.GetGroundHeight(x, z)
        Spring.Echo(string.format("[TrappedCommanderTest] commander at (%d, %d) %d from the cage%s frame=%d",
            x, z, d, (y > gy + 32) and " airborne" or "", f))
        if d > 160 and y <= gy + 32 then Spring.Echo("[TrappedCommanderTest] PASS commander out of the cage frame=" .. f) end
    end
end
