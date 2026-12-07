widget={}
WG={}
Spring={}
dofile(WIDGET_PATH)
widget:Initialize()
local decode=WG.barbseadebug.Decode
local prefix="barb|seadebug|0|0|1|1|300~"
local fleet="F|wave-0|native wave admission|300|metal floor|200|400|-1|10,11,|own_metal=100;required_metal=200~"
local candidate="C|wave-0|enemy admission|20|-1|2|270|counted in sector enemy metal|800|900|200|0|age_seconds=1|~"
local snapshot,err=decode(prefix..fleet..candidate,0)
assert(snapshot,err)
assert(snapshot.byKey["wave-0"].metrics.required_metal=="200")
assert(snapshot.byKey["wave-0"].candidates[1].owner==2)
assert(snapshot.byKey["wave-0"].candidates[1].frame==270)
assert(#snapshot.byKey["wave-0"].members==2)

local many=prefix..fleet
for i=1,1000 do
    many=many.."C|wave-0|unit|"..i.."|-1|-1|300|rejected|20|30|50|not_evaluated|scale=not_evaluated|~"
end
local all=assert(decode(many,0))
assert(#all.byKey["wave-0"].candidates==1000,"candidate evidence must not be truncated")
assert(all.byKey["wave-0"].candidates[1000].metrics.scale=="not_evaluated")
assert(all.byKey["wave-0"].candidates[1000].owner==-1)

for _,text in ipairs({
    prefix..fleet..fleet,
    prefix..candidate,
    prefix..fleet.."C|wave-0|unit|bad|-1|-1|300|rejected|20|30|50|0||~",
    prefix..fleet.."F|broken|source|300|reason|nan|400|-1||~",
    "barb|seadebug|0|0|2|1|300~",
}) do
    local value,message=decode(text,0)
    assert(value==nil and message,"malformed data must report an error")
end
assert(not decode(prefix..fleet,1),"must reject another team's envelope")
assert(not decode(nil,0),"cleared state must not become an empty success snapshot")
local exceptional=assert(decode(prefix..fleet..candidate:gsub("|200|0|","|nan|inf|",1),0))
assert(exceptional.byKey["wave-0"].candidates[1].metal==nil)
assert(exceptional.byKey["wave-0"].candidates[1].metalText=="nan")
assert(not decode(prefix:gsub("|1|300","|1.5|300",1)..fleet,0),"capture session must be integral")

local frame=300
local leases,releases,heightCalls,circles=0,0,0,0
local callback,options,ui
local actions={}
local displayed={}
Spring.GetGameFrame=function() return frame end
Spring.GetGroundHeight=function() heightCalls=heightCalls+1;return 0 end
Spring.Echo=function() end
Spring.CreateDir=function() end
Game={mapName="test map"}
gl={DepthTest=function() end,Color=function() end,
    DrawGroundCircle=function() circles=circles+1 end}
local function newHub()
    return {
        Teams=function() return {{id=0,hosted=true,role="SEA"},{id=1,hosted=true,role="SEA"}} end,
        IsPermitted=function() return true end,
        Lease=function(owner,id,topic,renew,simulationClock)
            assert(owner=="barbseadebug" and topic=="seadebug" and simulationClock==true)
            leases=leases+1;return true
        end,
        Release=function(owner,id,topic) assert(owner=="barbseadebug" and topic=="seadebug");releases=releases+1 end,
        OnMessage=function(owner,handler) callback=handler end,
        Unsubscribe=function() end,
        Colors={onSurface={},onSurfaceVariant={},warn={}},
        NewPanel=function(config)
            options=config
            ui={
                px=function(n) return n end,Fonts=function() return {} end,
                fitText=function(font,text) return text end,
                text=function(font,text) displayed[#displayed+1]=text end,
                iconButton=function(x,y,w,font,id,handler) actions[id]=handler end,
                chip=function(x,y,h,label,id,handler) actions[id]=handler;return x+55 end,
                labelButton=function(x,y,r,t,font,label,id,handler) actions[id]=handler end,
                register=function() end,
            }
            local opened=false
            local function setOpen(value)
                if opened~=value then opened=value;config.onOpen(value) end
            end
            return {
                SetOpen=setOpen,Toggle=function() setOpen(not opened) end,
                GetConfig=function() return {open=opened} end,
                SetConfig=function(value) setOpen(value.open) end,
                Remove=function() end,
                Draw=function() config.draw(ui,0,1040,650,0) end,
            }
        end,
    }
end
WG.barb=newHub()
widget:Update()
WG.barbseadebug.SetOpen(true)
assert(leases==1,"opening should request capture once")
callback(0,many,"seadebug")
widget:DrawWorld()
widget:DrawWorld()
assert(heightCalls==2 and circles==4,"duplicate hull candidates must share snapshot geometry: heights="..heightCalls..", circles="..circles)
widget:DrawScreen()
actions.Candidates()
widget:DrawScreen()
assert(table.concat(displayed,"\n"):find("1000 candidate/contributor records",1,true),"UI must retain all candidates")

local originalOpen=io.open
local files={}
io.open=function(path,mode)
    if mode=="r" then
        if not files[path] then return nil,"missing" end
        return {close=function() return true end}
    end
    return {
        write=function(self,text) files[path]=text;return self end,
        close=function() return true end,
    }
end
actions.export()
local exported
for _,text in pairs(files) do exported=text end
assert(exported and exported:find("C\twave-0\tunit\t1000\t",1,true),"export must include final candidate")
actions.export()
local exports=0
for _ in pairs(files) do exports=exports+1 end
assert(exports==2,"exports must not overwrite existing evidence")
io.open=function() return nil,"permission denied" end
actions.export()
widget:DrawScreen()
assert(table.concat(displayed,"\n"):find("Export failed: permission denied",1,true),"export failure must be visible")
io.open=originalOpen

actions.nextTeam()
assert(releases==1 and leases==2,"team switch must hand over diagnostic lease")
WG.barbseadebug.SetOpen(false)
assert(releases==2,"closing must release capture")
WG.barbseadebug.SetOpen(true)
assert(leases==3)
frame=331;WG.barb=nil;widget:Update()
assert(releases==3,"hub removal must release its owned lease")
frame=362;WG.barb=newHub();widget:Update()
assert(leases==4,"restored open panel must reacquire its capture lease")
widget:Shutdown()
assert(releases==4 and WG.barbseadebug==nil,"shutdown must clean up")

local hubFile=assert(io.open(HUB_PATH,"r"))
local hubSource=hubFile:read("*a");hubFile:close()
local begin=assert(hubSource:find("function svc.lease(",1,true))
local ending=assert(hubSource:find("-- ---------------------------------------------------------------- panel kit",begin,true))
local wall,simulation=0,0
local sent={}
local environment=setmetatable({
    svc={leases={}},mayCommand=function() return true end,spEcho=function() end,
    spSendSkirmishAIMessage=function(team,message) sent[#sent+1]=message end,
    Spring={
        GetTimer=function() return wall end,DiffTimers=function(a,b) return a-b end,
        GetGameFrame=function() return simulation end,
    },
},{__index=_G})
local leaseModule=assert(loadstring(hubSource:sub(begin,ending-1)))
setfenv(leaseModule,environment);leaseModule()
local service=environment.svc
assert(service.lease("first",0,"seadebug",15,true))
assert(service.lease("second",0,"seadebug",15,true))
assert(#sent==1,"a second holder must not repeat the first request")
simulation=450;wall=1;service.renewLeases()
assert(#sent==2,"accelerated simulation must renew before its simulation TTL")
assert(service.lease("legacy",0,"other",15))
wall=16;service.renewLeases()
assert(#sent==4,"paused simulation must not renew; legacy wall-clock leases still renew")
assert(not service.lease("wrong-clock",0,"seadebug",15),"mixed clocks for one topic must fail explicitly")
service.release("first",0,"seadebug")
assert(#sent==4,"one remaining holder retains the lease")
service.release("second",0,"seadebug")
assert(sent[#sent]=="barb|seadebug|0|off")

local watchSource=assert(io.open(WATCH_PATH,"r"))
local watchText=watchSource:read("*a");watchSource:close()
local observed,inspectMessage={}
local watchEnvironment=setmetatable({
    widget={},
    Spring={
        GetGameFrame=function() return 630 end,GetGameSpeed=function() return 20,20,false end,
        Echo=function(text) observed[#observed+1]=text end,
    },
    WG={
        barbseadebug={Decode=decode,SetOpen=function() end},
        barb={
            Teams=function() return {{id=0,hosted=true,role="SEA"}} end,
            IsPermitted=function() return true end,Seq=function() return 1 end,
            OnMessage=function(owner,handler) inspectMessage=handler end,Unsubscribe=function() end,
        },
    },
},{__index=_G})
local watchModule=assert(loadstring(watchText))
setfenv(watchModule,watchEnvironment);watchModule()
watchEnvironment.widget:Update()
local admissionFleet=fleet:gsub("required_metal=200","required_metal=200;enemy_metal=200",1)
local nativeFleet="F|native-1|native fighter|300|target accepted|200|400|20|10,|~"
local groupInput=candidate:gsub("wave%-0","native-1",1):gsub("enemy admission","group contribution",1)
local hull=candidate:gsub("wave%-0","native-1",1):gsub("enemy admission","hull target",1)
    :gsub("age_seconds=1","phase=hull outcome",1)
inspectMessage(0,prefix..admissionFleet..candidate..nativeFleet..groupInput..hull,nil)
watchEnvironment.widget:Shutdown()
assert(observed[#observed]=="[SeaDebugTest] PASS",
    "live messages have no key, and wall-clock polling at 20x can deliver older simulation frames")
for _,text in ipairs(observed) do assert(not text:find("ERROR",1,true),text) end
print("SEA debug parser: PASS (complete candidates, precise values, unknown owners, invalid records)")
print("SEA debug lifecycle/UI: PASS (leases, reload, geometry reuse, full export, visible errors)")
print("BARb lease clocks: PASS (accelerated/paused simulation, legacy clock, counted owners)")
print("SEA debug watcher: PASS (live message routing and accelerated transport age)")
