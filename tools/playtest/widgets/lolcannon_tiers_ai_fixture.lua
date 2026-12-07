-- Lolcannon fire tiers 7 and 8 (owner 2026-11-30). Team 0 (SMRTBARb TECH, builders
-- held) is given a finished cannon and the energy to fire it; the NullAI target team
-- gets five groups in range, shown to team 0 by global LOS:
--   G1 a T2 aircraft plant (armaap)                      tier 7
--   G2 a dense nano field: 12 armnanotc, 48 elmos apart   tier 7 (field of 9+)
--   G3 a thin nano spread: 6 armnanotc, 260 elmos apart   never (no field)
--   G4 T2 porc: 2 armpb + 1 armflak                       tier 8 (was 6)
--   G5 T1 eco: 4 armsolar                                 tier 8
-- All within the Starfall's 6100 (gun at x 1500, z 6144; groups 4800 out, z 3600-9000).
-- Expected: G1 and G2 die first (in either order), then G4/G5; G3 only by the
-- engine's own fire at will once no roster target is left in range.
-- The observer logs each real death with its frame ([TiersAI] died ...).
function widget:GetInfo()
    return {name="Lolcannon tiers AI fixture",desc="SMRTBARb lolcannon fire tiers 7/8",layer=124,enabled=true}
end
local cfg=VFS.Include("LuaUI/Config/loltiers_ai.lua")
local function log(s) Spring.Echo("[TiersAI] "..s) end
local function give(name,team,x,z) Spring.SendCommands(string.format("give 1 %s %d @%d,%d,%d",name,team,math.floor(x),math.floor(Spring.GetGroundHeight(x,z)),math.floor(z))) end
local done={}
local function once(k,at,f) if done[k] or f<at then return false end done[k]=true return true end
local GX=cfg.gunX+cfg.range
local watched={}
local group={}

local function spawnGroups()
    local T=cfg.target
    give("armaap",T,GX,3600)
    for i=0,11 do give("armnanotc",T,GX+(i%4)*48-72,5000+math.floor(i/4)*48-48) end
    for i=0,5 do give("armnanotc",T,GX+(i%3)*260-260,6400+math.floor(i/3)*260-130) end
    give("armpb",T,GX-60,7800) give("armpb",T,GX+60,7800) give("armflak",T,GX,7920)
    for i=0,3 do give("armsolar",T,GX+(i%2)*120-60,9000+math.floor(i/2)*120-60) end
end

local function groupOf(z)
    if z<4300 then return "G1" elseif z<5700 then return "G2" elseif z<7100 then return "G3" elseif z<8500 then return "G4" end
    return "G5"
end

function widget:Initialize() log("loaded gun="..cfg.gun.." range="..cfg.range.." target team="..cfg.target) end

local function scan()
    for _,id in ipairs(Spring.GetTeamUnits(cfg.target) or {}) do
        if not watched[id] then
            local d=UnitDefs[Spring.GetUnitDefID(id)]
            local x,_,z=Spring.GetUnitPosition(id)
            watched[id]={name=d.name,x=x,z=z,g=groupOf(z)}
            log(string.format("target unit=%d def=%s group=%s x=%.0f z=%.0f",id,d.name,groupOf(z),x,z))
        end
    end
end

function widget:UnitDestroyed(id)
    local w=watched[id]
    if w then
        w.dead=Spring.GetGameFrame()
        log(string.format("died unit=%d def=%s group=%s frame=%d",id,w.name,w.g,w.dead))
    end
end

function widget:GameFrame(f)
    if f==30 then Spring.SendCommands("cheat 1") Spring.SendCommands("specfullview 1") end
    if f==45 then Spring.SendCommands("globallos 0") log("global LOS on for ally 0") end
    if once("spawn",60,f) then spawnGroups() log("groups given") end
    if f>=90 and f<900 and f%30==0 then scan() end
    if once("gun",300,f) then
        give(cfg.gun,0,cfg.gunX,cfg.gunZ)
        for i=0,9 do give("armafus",0,300+(i%5)*150,300+math.floor(i/5)*150) end
        for i=0,9 do give("armuwadves",0,1200+(i%5)*110,300+math.floor(i/5)*110) end
        log("gun and power given")
    end
    if f%(60*30)==0 and f>0 then
        local alive={}
        for _,w in pairs(watched) do if not w.dead then alive[w.g]=(alive[w.g] or 0)+1 end end
        local s="" for _,g in ipairs({"G1","G2","G3","G4","G5"}) do s=s..g.."="..(alive[g] or 0).." " end
        log("minute "..(f/1800).." alive: "..s)
    end
end
