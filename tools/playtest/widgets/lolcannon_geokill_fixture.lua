-- Lolcannon crater check on kills that leave no debris (owner 2026-12-31), headless fixture.
-- Team 1 (SMRTBARb) is given advanced construction aircraft beside seven real vents of Carrot
-- Mountains and builds there: one advanced geothermal of each faction, two Ramparts, two
-- Cerberuses. Team 0 gets a finished Ragnarok, cameras show the seven sites for 13 s, then
-- are destroyed, and only then has the gun energy: every kill is out of its sight.
-- MODE after: the gun stands while the cameras do; before: it is given once they are gone.
-- A living energy storage of team 1 stands apart, scouted with the sites; in the dark six
-- small blasts, 10 s apart, dent its ring one point at a time: no death, so no mark (a
-- storage in the owner's test games of 2026-12-31 was marked by such dents, there from
-- ground levelled for new neighbours).
-- The observer is a spectator with full view, so deaths, debris and the ground
-- round each site are the engine's truth. run_lolcannon_geokill.py stages and analyses.
function widget:GetInfo()
    return {name="Lolcannon geo-kill fixture", desc="Crater check without debris", author="CircuitAI", layer=10, enabled=true}
end
local MODE = "after"
-- tag, def, constructor; given west of its vent it builds the advanced geothermal, east the other plant (the AI script reads the side)
local PLANTS = {{"ageo-arm","armageo","armaca"},{"ageo-cor","corageo","coraca"},{"ageo-leg","legageo","legaca"},
    {"rampart-1","legrampart","legaca"},{"cerberus-1","corbhmth","coraca"},{"rampart-2","legrampart","legaca"},{"cerberus-2","corbhmth","coraca"}}
local SITES = {}      -- {tag, def, constructor, x, z}: this map moves its vents every game
local ECO1 = {11991, 11816}
local ECO0 = {9657, 700}
local RINGS = {192, 81}
local function log(s) Spring.Echo("[GeoKill] "..s) end
local STORE, DENTS = {}, 6    -- the storage: x, z, id; blasts round it
local done={}
local function once(key,at,f) if done[key] or f<at then return false end done[key]=true; return true end
local function give(name,n,team,x,z) Spring.SendCommands(string.format("give %d %s %d @%d,%d,%d",n,name,team,x,Spring.GetGroundHeight(x,z),z)) end
local wanted={armageo=1,corageo=1,legageo=1,legrampart=1,corbhmth=1}
local site={}     -- unit id -> site record
local cams={}
local T=nil       -- the frame every site was built
local gunX,gunZ
local function heights(x,z,r)
    local s={}
    for i=0,7 do local a=i*math.pi/4; s[#s+1]=Spring.GetGroundHeight(x+math.cos(a)*r,z+math.sin(a)*r) end
    return s
end
local function snapshot(s) local o={} for _,r in ipairs(RINGS) do o[r]=heights(s.x,s.z,r) end return o end
local function sink(s,a,b,when)
    for _,r in ipairs(RINGS) do
        local n,sum,deep=0,0,0
        for i=1,8 do local d=a[r][i]-b[r][i]; sum=sum+d; if d>deep then deep=d end; if d>=0.5 then n=n+1 end end
        log(string.format("SINK %s %s ring=%d points05=%d mean=%.2f deepest=%.2f",s.tag,when,r,n,sum/8,deep))
    end
end
local function layout()
    local vents={}
    for _,id in ipairs(Spring.GetAllFeatures()) do
        local fd=FeatureDefs[Spring.GetFeatureDefID(id)]
        if fd and fd.geoThermal then local x,_,z=Spring.GetFeaturePosition(id); vents[#vents+1]={x=math.floor(x),z=math.floor(z)} end
    end
    local function dist(a,x,z) return math.sqrt((a.x-x)^2+(a.z-z)^2) end
    -- the buildable gun spot, far from team 1's base, that reaches the most vents (1500-5300 off)
    local ud=UnitDefNames.armvulc.id
    local best,bn=nil,-1
    for x=600,Game.mapSizeX-600,240 do for z=600,Game.mapSizeZ-600,240 do
        if math.sqrt((x-ECO1[1])^2+(z-ECO1[2])^2)>7500 and Spring.TestBuildOrder(ud,x,Spring.GetGroundHeight(x,z),z,0)>=2 then
            local n,sum=0,0
            for _,v in ipairs(vents) do local d=dist(v,x,z); if d>=1500 and d<=5300 then n=n+1; sum=sum+d elseif d<1500 then n=n-1 end end
            local score=n+sum/1e6
            if score>bn then best,bn={x,z},score end
        end
    end end
    gunX,gunZ=best[1],best[2]
    local use={}
    for _,v in ipairs(vents) do
        local d=dist(v,gunX,gunZ)
        v.near=1e9
        for _,w in ipairs(vents) do if w~=v then v.near=math.min(v.near,dist(v,w.x,w.z)) end end
        log(string.format("vent (%d,%d) from gun %.0f, nearest vent %.0f",v.x,v.z,d,v.near))
        if d>=1500 and d<=5300 then use[#use+1]=v end
    end
    table.sort(use,function(a,b) return a.near>b.near end)   -- the loneliest vents take the 640-blast plants
    for i,p in ipairs(PLANTS) do if use[i] then SITES[#SITES+1]={p[1],p[2],p[3],use[i].x,use[i].z}; log(string.format("site %s %s (%d,%d)",p[1],p[2],use[i].x,use[i].z)) end end
    -- the storage: level ground in the gun's reach, away from every vent and from the gun
    local sd,flat=UnitDefNames.corestor.id,1e9
    for x=600,Game.mapSizeX-600,160 do for z=600,Game.mapSizeZ-600,160 do
        local d=dist({x=gunX,z=gunZ},x,z)
        if d>2000 and d<4800 and Spring.TestBuildOrder(sd,x,Spring.GetGroundHeight(x,z),z,0)>=2 then
            local ok=true
            for _,v in ipairs(vents) do if dist(v,x,z)<1100 then ok=false break end end
            if ok then
                local lo,hi=1e9,-1e9
                for _,h in ipairs(heights(x,z,69)) do lo=math.min(lo,h); hi=math.max(hi,h) end
                if hi-lo<flat then flat=hi-lo; STORE.x,STORE.z=x,z end
            end
        end
    end end
    log(string.format("storage spot (%d,%d), ring level within %.1f",STORE.x or -1,STORE.z or -1,flat))
    log(string.format("gun spot (%d,%d), %d vents, %d in reach, %d sites",gunX,gunZ,#vents,#use,#SITES))
end
local function cameras(tag)
    for _,s in ipairs(SITES) do give("armeyes",1,0,s[4]-200,s[5]) end
    if STORE.x then give("armeyes",1,0,STORE.x-200,STORE.z) end
    log("cameras up "..tag.." frame="..Spring.GetGameFrame())
end
local function dark(tag)
    for _,id in ipairs(cams) do Spring.SendLuaRulesMsg("$dev$:destroyunits "..id) end
    log("cameras down "..tag.." n="..#cams.." frame="..Spring.GetGameFrame()); cams={}
end
function widget:Initialize()
    Spring.SendCommands("cheat")
    Spring.SendCommands("specfullview 3")   -- not globallos: a spectator's ally team is 0, the gun's
    log("loaded mode="..MODE)
end
local rebuild=nil   -- the dead site a new plant is being given at
function widget:UnitCreated(id,def,team)
    local n=UnitDefs[def].name
    if team==0 and n=="armeyes" then cams[#cams+1]=id
    elseif team==1 and n=="corestor" and not STORE.id then
        STORE.id=id; log(string.format("STORE unit=%d x=%d z=%d frame=%d",id,STORE.x,STORE.z,Spring.GetGameFrame()))
        Spring.SendLuaRulesMsg("$dev$:maxhealth "..id..":20000")   -- it must outlive the dents
    elseif rebuild and team==1 and n==rebuild.def then
        site[id]={tag="rebuilt",def=n,x=rebuild.x,z=rebuild.z,base=snapshot(rebuild)}; site[id].last=site[id].base
        log(string.format("BUILT rebuilt unit=%d def=%s x=%.0f z=%.0f frame=%d",id,n,rebuild.x,rebuild.z,Spring.GetGameFrame())); rebuild=nil
    elseif team==0 and n=="armvulc" then log("gun unit="..id.." frame="..Spring.GetGameFrame()) end
end
local function adopt(f)
    for _,id in ipairs(Spring.GetTeamUnits(1) or {}) do
        local n=UnitDefs[Spring.GetUnitDefID(id) or -1]
        if n and wanted[n.name] and not site[id] then
            local _,_,_,_,p=Spring.GetUnitHealth(id)
            if p and p>=1 then
                local x,_,z=Spring.GetUnitPosition(id)
                for _,s in ipairs(SITES) do
                    if math.abs(s[4]-x)<150 and math.abs(s[5]-z)<150 then
                        site[id]={tag=s[1],def=n.name,x=x,z=z}
                        log(string.format("BUILT %s unit=%d def=%s x=%.0f z=%.0f frame=%d",s[1],id,n.name,x,z,f))
                    end
                end
            end
        end
    end
end
function widget:UnitDestroyed(id,def,team,attacker,adef)
    if id==STORE.id then log(string.format("STORE-DIED frame=%d by=%s",Spring.GetGameFrame(),adef and UnitDefs[adef].name or "none")); STORE.dead=true end
    local s=site[id]
    if not s or s.died then return end
    s.died=Spring.GetGameFrame()
    log(string.format("DIED %s unit=%d def=%s frame=%d by=%s",s.tag,id,s.def,s.died,adef and UnitDefs[adef].name or "none"))
end
function widget:FeatureCreated(id)
    local fd=FeatureDefs[Spring.GetFeatureDefID(id) or -1]
    if not fd then return end
    local x,_,z=Spring.GetFeaturePosition(id)
    for u,s in pairs(site) do
        if math.abs(s.x-x)<60 and math.abs(s.z-z)<60 then log(string.format("DEBRIS-REAL %s %s frame=%d",s.tag,fd.name,Spring.GetGameFrame())) end
    end
end
function widget:GameFrame(f)
    if once("start",60,f) then
        layout()
        give("armafus",6,1,ECO1[1]-500,ECO1[2]-500); give("armuwadves",2,1,ECO1[1]-900,ECO1[2]-300)
        give("armmmkr",14,1,ECO1[1]-500,ECO1[2]-1200); give("armuwadvms",3,1,ECO1[1]-1100,ECO1[2]-700)
        for _,s in ipairs(SITES) do give(s[3],5,1,s[4]+(s[2]:find("ageo") and -230 or 170),s[5]+60) end
        if STORE.x then give("corestor",1,1,STORE.x,STORE.z) end
        log("constructors given"); local a,b=Spring.GetSpectatingState(); log("observer spectator="..tostring(a).." fullview="..tostring(b))
    end
    if f<60 then return end
    if not T and f%600==0 then
        local m,ms,_,mi,me=Spring.GetTeamResources(1,"metal"); local e,es,_,ei=Spring.GetTeamResources(1,"energy")
        local _,full=Spring.GetSpectatingState()
        local o={}
        for _,id in ipairs(Spring.GetTeamUnits(1) or {}) do
            local n=UnitDefs[Spring.GetUnitDefID(id) or -1]
            if n and wanted[n.name] then local _,_,_,_,p=Spring.GetUnitHealth(id); o[#o+1]=string.format("%s=%.2f",n.name,p or -1) end
        end
        log(string.format("progress frame=%d fullview=%s metal=%.0f/%.0f +%.0f used %.0f energy=%.0f/%.0f +%.0f: %s",f,tostring(full),m or -1,ms or -1,mi or -1,me or -1,e or -1,es or -1,ei or -1,table.concat(o," ")))
    end
    if not T and f%15==0 then
        adopt(f)
        local n=0; for _ in pairs(site) do n=n+1 end
        if n>=#SITES or f>=12000 then T=f+150; log("ALL BUILT n="..n.." of "..#SITES.." T="..T) end
    end
    if not T then return end
    if MODE=="after" then
        if once("gun",T,f) then give("armvulc",1,0,gunX,gunZ) end
        if once("cams",T+60,f) then cameras("scout") end
        if once("dark",T+450,f) then dark("scout") end
    else
        if once("cams",T+60,f) then cameras("scout") end
        if once("dark",T+450,f) then dark("scout") end
        if once("gun",T+600,f) then give("armvulc",1,0,gunX,gunZ) end
    end
    if once("base",T+500,f) then for _,s in pairs(site) do s.base=snapshot(s); s.last=s.base end end
    if STORE.id then
        if once("ring",T+470,f) then STORE.h=heights(STORE.x,STORE.z,69) end
        for i=1,DENTS do
            if once("dent"..i,T+300+300*i,f) then
                local a=(i-1)*math.pi/4; local x,z=STORE.x+math.cos(a)*79,STORE.z+math.sin(a)*79
                Spring.SendLuaRulesMsg(string.format("$dev$:spawnunitexplosion armthor %d %d %d 0",x,Spring.GetGroundHeight(x,z),z))
            end
            if once("dented"..i,T+390+300*i,f) then
                local h,n,deep=heights(STORE.x,STORE.z,69),0,0
                for k=1,8 do local d=STORE.h[k]-h[k]; if d>=0.5 then n=n+1 end; deep=math.max(deep,d) end
                log(string.format("STORE-DENT %d frame=%d points05=%d deepest=%.2f health=%s",i,f,n,deep,tostring(Spring.GetUnitHealth(STORE.id))))
            end
        end
    end
    if once("power",T+700,f) then
        give("armafus",8,0,ECO0[1],ECO0[2]); give("armuwadves",3,0,ECO0[1]+700,ECO0[2])
        log("power given frame="..f)
    end
    if f>T+500 and f%15==0 then
        for _,s in pairs(site) do
            if s.base and not s.died then s.last=snapshot(s)
            elseif s.died and not s.reported and f>=s.died+45 then
                s.reported=true
                local now=snapshot(s)
                sink(s,s.base,s.last,"shells-before-death"); sink(s,s.base,now,"after-death")
            end
        end
    end
    -- a dead site built up again and scouted is a target again
    if once("rebuild",T+12000,f) then
        for _,s in pairs(site) do if s.tag=="ageo-leg" and s.died then rebuild={def=s.def,x=s.x,z=s.z} end end
        if rebuild then give(rebuild.def,1,1,rebuild.x,rebuild.z); log("rebuilding ageo-leg frame="..f) end
    end
    if once("scout2",T+12300,f) then give("armeyes",1,0,(SITES[3][4])-200,SITES[3][5]); log("camera at the rebuilt site frame="..f) end
    if once("dark3",T+12600,f) then dark("rebuilt") end
    if once("look",T+16200,f) then cameras("again") end
    if once("dark2",T+16800,f) then dark("again"); for id,s in pairs(site) do log(string.format("END %s %s",s.tag,s.died and "dead" or "alive")) end; log("finished") end
end
