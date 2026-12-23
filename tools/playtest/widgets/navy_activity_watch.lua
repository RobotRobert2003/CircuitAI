function widget:GetInfo() return {name="Navy activity watch",layer=131,enabled=true} end
-- Read-only (owner 2026-12-14 sea aggression test). Every second, every finished combat
-- ship and submarine of every team is put in one state:
--   naval  - a weapon is reloading (it fired) and its current target is an enemy ship/sub
--   other  - a weapon is reloading at any other target (shore, ground)
-- (BAR's widget handler passes no attacker to widget:UnitDamaged, so fire is read from
-- weapon state only.)
--   moving - none of the above, speed > 0.3 elmo/frame
--   idle   - none of the above (sitting still)
-- Every 60 s of game time, one [NavyWatch] line per team that owns ships: live count,
-- metal, and the share of unit-seconds per state for that minute and for the game so far.
local SAMPLE, WINDOW = 30, 1800
local naval = {}      -- unitDefID -> metal (combat ships and subs)
local navalDef = {}   -- unitDefID -> true for any ship/sub (target classification)
for id, d in pairs(UnitDefs) do
  local water = (d.minWaterDepth or 0) > 0 and not d.canFly and (d.speed or 0) > 0
  if water then
    navalDef[id] = true
    if #(d.weapons or {}) > 0 and not d.isBuilder then naval[id] = d.metalCost or 0 end
  end
end
-- Capital-ship counts (owner 2026-12-14: how many flagships get built). Names checked
-- against BAR language/en/units.json: armcrus Paladin, corcrus Buccaneer, leganavycruiser
-- Thalassa; armbats Dreadnought, corbats Despot, leganavybattleship Scylla; armepoch Epoch,
-- corblackhy Black Hydra, leganavyflagship Neptune, leganavyartyship Corinth; armmship
-- Longbow, cormship Messenger, leganavymissileship Ultor.
local HULL = {armcrus="cruiser", corcrus="cruiser", leganavycruiser="cruiser",
  armbats="battleship", corbats="battleship", leganavybattleship="battleship",
  armepoch="flagship", corblackhy="flagship", leganavyflagship="flagship", leganavyartyship="flagship",
  armmship="missile", cormship="missile", leganavymissileship="missile"}
local hullOf = {}
for id, d in pairs(UnitDefs) do if HULL[d.name] then hullOf[id] = HULL[d.name] end end
local built = {}   -- team -> kind -> count finished
function widget:UnitFinished(u, def, team)
  local k = hullOf[def]; if not k then return end
  built[team] = built[team] or {}; built[team][k] = (built[team][k] or 0) + 1
  if k == "flagship" then Spring.Echo(string.format("[NavyHulls] flagship_finished frame=%d team=%d def=%s", Spring.GetGameFrame(), team, UnitDefs[def].name)) end
end
local win, tot = {}, {}               -- team -> {naval,other,moving,idle}
local function bucket(t, team)
  local b = t[team]; if not b then b = {naval=0, other=0, moving=0, idle=0}; t[team] = b end
  return b
end
local GetUnitTeam, GetUnitDefID = Spring.GetUnitTeam, Spring.GetUnitDefID
local function weaponState(u, def, team, f)
  local d, fired = UnitDefs[def], false
  for w = 1, #(d.weapons or {}) do
    local reload = Spring.GetUnitWeaponState(u, w, "reloadState")
    if reload and reload > f then
      fired = true
      local ok, kind, _, target = pcall(Spring.GetUnitWeaponTarget, u, w)
      if ok and kind == 1 and target then
        local td, tt = GetUnitDefID(target), GetUnitTeam(target)
        if td and navalDef[td] and tt and not Spring.AreTeamsAllied(team, tt) then return "naval" end
      end
    end
  end
  return fired and "other" or nil
end
local function pct(b, k)
  local n = b.naval + b.other + b.moving + b.idle
  return n > 0 and string.format("%.1f", 100 * b[k] / n) or "0.0"
end
local function report(f)
  local live, hulls = {}, {}
  for _, u in ipairs(Spring.GetAllUnits()) do
    local def = GetUnitDefID(u)
    if def and hullOf[def] and not select(1, Spring.GetUnitIsBeingBuilt(u)) then
      local team = GetUnitTeam(u); hulls[team] = hulls[team] or {}
      hulls[team][hullOf[def]] = (hulls[team][hullOf[def]] or 0) + 1
    end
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
  for team in pairs(teams) do
    local h, b = hulls[team] or {}, built[team] or {}
    Spring.Echo(string.format("[NavyHulls] frame=%d min=%d team=%d live cruiser=%d battleship=%d flagship=%d missile=%d | built cruiser=%d battleship=%d flagship=%d missile=%d",
      f, math.floor(f / 1800), team, h.cruiser or 0, h.battleship or 0, h.flagship or 0, h.missile or 0,
      b.cruiser or 0, b.battleship or 0, b.flagship or 0, b.missile or 0))
  end
  win = {}
end
function widget:GameFrame(f)
  if f % SAMPLE ~= 0 then return end
  for _, u in ipairs(Spring.GetAllUnits()) do
    local def = GetUnitDefID(u)
    if def and naval[def] and not select(1, Spring.GetUnitIsBeingBuilt(u)) then
      local team = GetUnitTeam(u)
      local state = weaponState(u, def, team, f)
      if not state then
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
