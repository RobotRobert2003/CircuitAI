function widget:GetInfo() return {name="Navy activity watch",layer=131,enabled=true} end
-- Read-only (owner 2026-12-14 sea aggression test). Every second, every finished combat
-- ship and submarine of every team is put in one state:
--   naval  - fired at an enemy ship/sub in the last 3 s (damage dealt, or a reloading
--            weapon whose target is an enemy ship/sub)
--   other  - fired at any other enemy in the last 3 s
--   moving - none of the above, speed > 0.3 elmo/frame
--   idle   - none of the above (sitting still)
-- Every 60 s of game time, one [NavyWatch] line per team that owns ships: live count,
-- metal, and the share of unit-seconds per state for that minute and for the game so far.
local SAMPLE, WINDOW, RECENT = 30, 1800, 90
local naval = {}      -- unitDefID -> metal (combat ships and subs)
local navalDef = {}   -- unitDefID -> true for any ship/sub (target classification)
for id, d in pairs(UnitDefs) do
  local water = (d.minWaterDepth or 0) > 0 and not d.canFly and (d.speed or 0) > 0
  if water then
    navalDef[id] = true
    if #(d.weapons or {}) > 0 and not d.isBuilder then naval[id] = d.metalCost or 0 end
  end
end
local lastNaval, lastOther = {}, {}   -- unitID -> frame it last damaged an enemy ship / other
local win, tot = {}, {}               -- team -> {naval,other,moving,idle}
local function bucket(t, team)
  local b = t[team]; if not b then b = {naval=0, other=0, moving=0, idle=0}; t[team] = b end
  return b
end
local GetUnitTeam, GetUnitDefID = Spring.GetUnitTeam, Spring.GetUnitDefID
function widget:UnitDamaged(unitID, unitDefID, unitTeam, damage, paralyzer, weaponDefID, projectileID, attackerID, attackerDefID, attackerTeam)
  if not attackerID or not attackerTeam or damage <= 0 then return end
  if Spring.AreTeamsAllied(unitTeam, attackerTeam) then return end
  local f = Spring.GetGameFrame()
  if navalDef[unitDefID] then lastNaval[attackerID] = f else lastOther[attackerID] = f end
end
function widget:UnitDestroyed(unitID) lastNaval[unitID] = nil; lastOther[unitID] = nil end
local function weaponOnShip(u, def, team, f)
  local d = UnitDefs[def]
  for w = 1, #(d.weapons or {}) do
    local reload = Spring.GetUnitWeaponState(u, w, "reloadState")
    if reload and reload > f then
      local ok, kind, _, target = pcall(Spring.GetUnitWeaponTarget, u, w)
      if ok and kind == 1 and target then
        local td, tt = GetUnitDefID(target), GetUnitTeam(target)
        if td and navalDef[td] and tt and not Spring.AreTeamsAllied(team, tt) then return true end
      end
    end
  end
  return false
end
local function pct(b, k)
  local n = b.naval + b.other + b.moving + b.idle
  return n > 0 and string.format("%.1f", 100 * b[k] / n) or "0.0"
end
local function report(f)
  local live = {}
  for _, u in ipairs(Spring.GetAllUnits()) do
    local def = GetUnitDefID(u)
    if def and naval[def] and not select(1, Spring.GetUnitIsBeingBuilt(u)) then
      local team = GetUnitTeam(u)
      local l = live[team]; if not l then l = {count=0, metal=0}; live[team] = l end
      l.count = l.count + 1; l.metal = l.metal + naval[def]
    end
  end
  local teams = {}
  for team in pairs(live) do teams[team] = true end
  for team in pairs(win) do teams[team] = true end
  for team in pairs(teams) do
    local l, w, t = live[team] or {count=0, metal=0}, bucket(win, team), bucket(tot, team)
    local _, _, _, _, _, ally = Spring.GetTeamInfo(team, false)
    Spring.Echo(string.format(
      "[NavyWatch] frame=%d min=%d team=%d ally=%d ships=%d metal=%d | minute naval=%s other=%s moving=%s idle=%s | game naval=%s other=%s moving=%s idle=%s",
      f, math.floor(f / 1800), team, ally or -1, l.count, math.floor(l.metal),
      pct(w, "naval"), pct(w, "other"), pct(w, "moving"), pct(w, "idle"),
      pct(t, "naval"), pct(t, "other"), pct(t, "moving"), pct(t, "idle")))
  end
  win = {}
end
function widget:GameFrame(f)
  if f % SAMPLE ~= 0 then return end
  for _, u in ipairs(Spring.GetAllUnits()) do
    local def = GetUnitDefID(u)
    if def and naval[def] and not select(1, Spring.GetUnitIsBeingBuilt(u)) then
      local team = GetUnitTeam(u)
      local state
      if (lastNaval[u] and f - lastNaval[u] <= RECENT) or weaponOnShip(u, def, team, f) then state = "naval"
      elseif lastOther[u] and f - lastOther[u] <= RECENT then state = "other"
      else
        local vx, vy, vz = Spring.GetUnitVelocity(u)
        state = (vx and (vx * vx + vz * vz) > 0.09) and "moving" or "idle"
      end
      local w, t = bucket(win, team), bucket(tot, team)
      w[state] = w[state] + 1; t[state] = t[state] + 1
    end
  end
  if f > 0 and f % WINDOW == 0 then report(f) end
end
function widget:GameOver() report(Spring.GetGameFrame()) end
