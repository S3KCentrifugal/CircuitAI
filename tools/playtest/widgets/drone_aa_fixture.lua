-- Drone AA fixture (owner 2026-11-04, test only).
-- The host plays its own ally team; its commander self-destructs and it gets a
-- finished Legion Hive (leghive) plus one gun porc by cheat give, with an
-- energy plant far away so the Hive can restock drones. The AI (team 0) gets a
-- lab, a solar, a mex and a T1 constructor at a known spot about 850 from the
-- Hive, so the drones strike them. Logs: the AI's light AA towers (created,
-- finished, position, distance to the porc, who builds them), AI builders that
-- walk into the porc's reach, drone and Hive deaths with killers, and a RESULT
-- line at the end.
function widget:GetInfo()
    return {name="Drone AA fixture",desc="Placed Hive vs the AI's structures",layer=123,enabled=true}
end
local cfg=VFS.Include("LuaUI/Config/drone_aa.lua")
local A=0
local queue={}
local myTeam
local frameNow=0
local finished=false
local aa={}          -- unitID -> {def,x,z,created,done,builder}
local aaDefs={armrl=true,corrl=true,legrl=true,armcir=true,corerad=true,leglupara=true,armferret=true,cormadsam=true,legrhapsis=true,armflak=true,corflak=true,legflak=true}
local droneDefs={legdrone=true,legheavydronesmall=true,legheavydrone=true}
local myr={}          -- owner 2026-12-30: host Myrmidons
local lost={n=0,metal=0,byDrone=0,byDroneMetal=0,droneDamage=0}  -- AI losses after the carriers came
local deaths={}
local hostUnits={}   -- unitID -> def (hive, porc, drones)
local inReach={}     -- builder unitID -> true while inside the porc's reach
local firstHit
local drones={born=0,dead=0}
local tanked={}
local cmdr          -- owner 2026-12-02 follow mode: the AI commander's id and position when the carriers came

local function echo(s) Spring.Echo("[DroneAAFix] "..s) end
local function cmd(s) queue[#queue+1]=s end
local function give(name,team,x,z)
    cmd("give 1 "..name.." "..team.." @"..math.floor(x)..","..math.floor(Spring.GetGroundHeight(x,z))..","..math.floor(z))
end
local function dist(x1,z1,x2,z2) return math.sqrt((x1-x2)^2+(z1-z2)^2) end
local function defName(u) local d=UnitDefs[Spring.GetUnitDefID(u) or -1]; return d and d.name or "?" end

function widget:Initialize()
    local _,_,_,team=Spring.GetPlayerInfo(Spring.GetMyPlayerID(),false)
    myTeam=team
    echo(string.format("host team=%s side=%s hive=(%d,%d) porc=%s (%d,%d) range %d site=(%d,%d)",tostring(myTeam),cfg.side,cfg.hx,cfg.hz,cfg.porc,cfg.px,cfg.pz,cfg.porcRange,cfg.sx,cfg.sz))
end

function widget:UnitCreated(u,ud,team)
    if team~=myTeam then return end
    local d=UnitDefs[ud]
    if not d then return end
    hostUnits[u]=d.name
    if d.name=="legeallterrainmech" then myr[u]=true end
    if droneDefs[d.name] then drones.born=drones.born+1 return end
    local x,_,z=Spring.GetUnitPosition(u)
    echo(string.format("host unit id=%d def=%s pos=(%.0f,%.0f)",u,d.name,x or -1,z or -1))
end

function widget:UnitDamaged(u,ud,team,damage,para,wd,pid,attacker,attackerDef)
    if team~=A then return end
    local ad=attackerDef and UnitDefs[attackerDef]
    if ad and droneDefs[ad.name] then lost.droneDamage=lost.droneDamage+damage end
    if firstHit then return end
    if ad and droneDefs[ad.name] then
        firstHit=frameNow
        echo(string.format("first drone hit frame=%d on id=%d def=%s",frameNow,u,UnitDefs[ud] and UnitDefs[ud].name or "?"))
    end
end

function widget:UnitDestroyed(u,ud,team,attacker,attackerDef)
    local by=attackerDef and UnitDefs[attackerDef] and UnitDefs[attackerDef].name or "-"
    local name=UnitDefs[ud] and UnitDefs[ud].name or "?"
    if team==myTeam then
        myr[u]=nil
        if droneDefs[name] then drones.dead=drones.dead+1; drones[by]=(drones[by] or 0)+1 return end
        echo(string.format("host death frame=%d id=%d def=%s by=%s",frameNow,u,name,by))
    elseif team==A then
        if aa[u] then aa[u].dead=frameNow end
        if cmdr then
            local m=UnitDefs[ud] and UnitDefs[ud].metalCost or 0
            lost.n=lost.n+1; lost.metal=lost.metal+m
            if droneDefs[by] then lost.byDrone=lost.byDrone+1; lost.byDroneMetal=lost.byDroneMetal+m end
        end
        local x,_,z=Spring.GetUnitPosition(u)
        echo(string.format("ai death frame=%d id=%d def=%s pos=(%.0f,%.0f) by=%s",frameNow,u,name,x or -1,z or -1,by))
    end
end

local function scan(f)
    for _,u in ipairs(Spring.GetTeamUnits(A) or {}) do
        local d=UnitDefs[Spring.GetUnitDefID(u) or -1]
        if d then
            if aaDefs[d.name] then
                local t=aa[u]
                local _,_,_,_,bp=Spring.GetUnitHealth(u)
                if not t then
                    local x,_,z=Spring.GetUnitPosition(u)
                    t={def=d.name,x=x,z=z,created=f}
                    aa[u]=t
                    local cx,cz=-1,-1
                    if cmdr then local px,_,pz=Spring.GetUnitPosition(cmdr.id); cx,cz=px or -1,pz or -1 end
                    echo(string.format("AA created frame=%d id=%d def=%s pos=(%.0f,%.0f) to_porc=%.0f to_site=%.0f to_hive=%.0f to_cmdr=%.0f",f,u,d.name,x,z,
                        dist(x,z,cfg.px,cfg.pz),dist(x,z,cfg.sx,cfg.sz),dist(x,z,cfg.hx,cfg.hz),cx>=0 and dist(x,z,cx,cz) or -1))
                end
                if not t.done and bp and bp>=1 then
                    t.done=f
                    echo(string.format("AA finished frame=%d id=%d def=%s builder=%s",f,u,t.def,t.builder or "?"))
                end
            end
            if d.isBuilder and d.canMove then
                local b=Spring.GetUnitIsBuilding(u)
                if b and aa[b] and not aa[b].builder then
                    aa[b].builder=string.format("%s %d",d.name,u)
                    echo(string.format("AA builder frame=%d aa=%d by %s %d",f,b,d.name,u))
                end
                local x,_,z=Spring.GetUnitPosition(u)
                local inside=x and dist(x,z,cfg.px,cfg.pz)<cfg.porcRange+40
                if inside and not inReach[u] then echo(string.format("builder IN porc reach frame=%d %s %d at (%.0f,%.0f) dist=%.0f",f,d.name,u,x,z,dist(x,z,cfg.px,cfg.pz))) end
                inReach[u]=inside or nil
            end
        end
    end
end

local function result()
    local n,done,alive=0,0,0
    local rows={}
    for u,t in pairs(aa) do
        n=n+1
        if t.done then done=done+1 end
        if not t.dead then alive=alive+1 end
        rows[#rows+1]=string.format("%s@(%.0f,%.0f) porc=%.0f created=%d done=%s by=%s dead=%s",t.def,t.x,t.z,dist(t.x,t.z,cfg.px,cfg.pz),t.created,tostring(t.done),t.builder or "?",tostring(t.dead))
    end
    local kills={}
    for k,v in pairs(drones) do if k~="born" and k~="dead" then kills[#kills+1]=k.."="..v end end
    echo(string.format("RESULT firstHit=%s aa=%d finished=%d alive=%d drones born=%d dead=%d killers={%s}",tostring(firstHit),n,done,alive,drones.born,drones.dead,table.concat(kills,",")))
    echo(string.format("RESULT losses n=%d metal=%.0f byDrone=%d byDroneMetal=%.0f droneDamage=%.0f",lost.n,lost.metal,lost.byDrone,lost.byDroneMetal,lost.droneDamage))
    for _,r in ipairs(rows) do echo("RESULT aa "..r) end
end

local function findCommander()
    for _,u in ipairs(Spring.GetTeamUnits(A) or {}) do
        local d=UnitDefs[Spring.GetUnitDefID(u) or -1]
        if d and d.customParams and d.customParams.iscommander then return u,Spring.GetUnitPosition(u) end
    end
end

local lastCmd={}
local function gameFrame(f)
    frameNow=f
    if f==30 then cmd("cheat 1") end
    if f==50 then
        Spring.SelectUnitArray(Spring.GetTeamUnits(myTeam) or {})
        cmd("selfd")
        local _,_,_,_,_,ally=Spring.GetTeamInfo(myTeam,false)
        cmd("globallos "..ally)
    end
    if f==60 and cfg.aiLos then
        local _,_,_,_,_,aiAlly=Spring.GetTeamInfo(A,false)
        cmd("globallos "..aiAlly); echo("global LOS on for AI ally "..tostring(aiAlly))
    end
    if f==(cfg.aiAt or 240) then
        for _,e in ipairs(cfg.ai) do give(e[1],A,cfg.sx+e[2],cfg.sz+e[3]) end
        echo(string.format("AI structures at (%d,%d): %d",cfg.sx,cfg.sz,#cfg.ai))
    end
    if cfg.tank and f==cfg.tank.at then
        for i=1,cfg.tank.n do give(cfg.tank.def,myTeam,cfg.tank.x+40*i,cfg.tank.z) end
        echo(string.format("tanks %s x%d at (%d,%d), fight to (%d,%d)",cfg.tank.def,cfg.tank.n,cfg.tank.x,cfg.tank.z,cfg.sx,cfg.sz))
    end
    if cfg.tank and f>cfg.tank.at and f<cfg.tank.at+300 and f%30==0 then
        for _,u in ipairs(Spring.GetTeamUnits(myTeam) or {}) do
            if hostUnits[u]==cfg.tank.def and not tanked[u] then tanked[u]=true; Spring.GiveOrderToUnit(u,CMD.FIGHT,{cfg.sx,Spring.GetGroundHeight(cfg.sx,cfg.sz),cfg.sz},0) end
        end
    end
    if cfg.gift and f==(cfg.hiveAt or 450)-1800 then
        local u,x,_,z=findCommander()
        if u then for i=1,cfg.gift[2] do give(cfg.gift[1],A,x-120,z-60*i) end echo("gift "..cfg.gift[1].." x"..cfg.gift[2]) end
    end
    -- Owner 2026-12-30: Myrmidons follow the AI commander at cfg.dist and hold position there.
    if (cfg.myrmidons or 0)>0 and f>(cfg.hiveAt or 450) and f%150==0 then
        local u,x,_,z=findCommander()
        for id in pairs(myr) do
            local mx,_,mz=Spring.GetUnitPosition(id)
            if u and mx then
                local d=dist(mx,mz,x,z)
                if lastCmd[id]==nil then Spring.GiveOrderToUnit(id,CMD.MOVE_STATE,{0},0); lastCmd[id]=0 end
                if d>cfg.dist+15 or d<cfg.dist-150 then
                    local tx,tz=x+(mx-x)/d*cfg.dist,z+(mz-z)/d*cfg.dist
                    Spring.GiveOrderToUnit(id,CMD.MOVE,{tx,Spring.GetGroundHeight(tx,tz),tz},0)
                end
                if f%900==0 then
                    local s=Spring.GetUnitStates(id); local hp=Spring.GetUnitHealth(id)
                    echo(string.format("myrmidon frame=%d id=%d dist=%.0f hp=%.0f movestate=%s stock=%s",f,id,d,hp or -1,tostring(s and s.movestate),tostring(Spring.GetUnitStockpile(id))))
                end
            end
        end
        if u and f%300==0 then
            local near=0
            for id,name in pairs(hostUnits) do if droneDefs[name] then
                local dx,_,dz=Spring.GetUnitPosition(id)
                if dx and dist(dx,dz,x,z)<900 then near=near+1 end
            end end
            echo(string.format("heavy near commander frame=%d n=%d",f,near))
        end
    end
    if f==(cfg.hiveAt or 450) and cfg.follow then
        -- Carriers 850 from the AI commander toward the map centre, Mantis 250 to either side of the Hive.
        for _,u in ipairs(Spring.GetTeamUnits(A) or {}) do
            local d=UnitDefs[Spring.GetUnitDefID(u) or -1]
            if d and d.customParams and d.customParams.iscommander then
                local x,_,z=Spring.GetUnitPosition(u); cmdr={id=u,x=x,z=z}; break
            end
        end
        if cmdr then
            local mx,mz=Game.mapSizeX/2,Game.mapSizeZ/2
            local dx,dz=mx-cmdr.x,mz-cmdr.z
            local l=math.max(1,math.sqrt(dx*dx+dz*dz)); dx,dz=dx/l,dz/l
            cfg.hx,cfg.hz=cmdr.x+dx*850,cmdr.z+dz*850
            if #(cfg.hives or {})>0 then cfg.hives={{cfg.hx,cfg.hz}} end
            for i=1,(cfg.myrmidons or 0) do
                local off=(i-(cfg.myrmidons+1)/2)*160
                give("legeallterrainmech",myTeam,cmdr.x+dx*cfg.dist-dz*off,cmdr.z+dz*cfg.dist+dx*off)
            end
            cfg.px,cfg.pz=cfg.hx-dx*150,cfg.hz-dz*150
            for i=1,(cfg.mantis or 0) do
                local side=(i%2==1) and 1 or -1
                give("legvcarry",myTeam,cfg.hx-dz*250*side*math.ceil(i/2),cfg.hz+dx*250*side*math.ceil(i/2))
            end
            echo(string.format("follow: commander %d at (%.0f,%.0f), hive at (%.0f,%.0f), mantis %d",cmdr.id,cmdr.x,cmdr.z,cfg.hx,cfg.hz,cfg.mantis or 0))
        else
            echo("follow: no AI commander found")
        end
    end
    if f==(cfg.hiveAt or 450) then
        for _,h in ipairs(cfg.hives or {{cfg.hx,cfg.hz}}) do give("leghive",myTeam,h[1],h[2]) end
        if cfg.porc~="none" then give(cfg.porc,myTeam,cfg.px,cfg.pz) end
        for _,e in ipairs(cfg.power or {}) do give(e[1],myTeam,e[2],e[3]) end
        if (cfg.myrmidons or 0)>0 then  -- metal for the drones: 90 M and 1000 E each
            local hx,hz=(cfg.power or {{0,0,0}})[1][2],(cfg.power or {{0,0,0}})[1][3]
            for i=1,8 do give("armmoho",myTeam,hx-200-120*i,hz) end
            give("armmmkr",myTeam,hx,hz-300); give("armuwadvms",myTeam,hx-300,hz-300)
        end
        echo(string.format("hives %d, first at (%d,%d), %s at (%d,%d)",#(cfg.hives or {1}),cfg.hx,cfg.hz,cfg.porc,cfg.px,cfg.pz))
    end
    if #queue>0 then Spring.SendCommands(table.remove(queue,1)) end
    if f%15==0 and f>(cfg.aiAt or 240) then scan(f) end
    -- Mantis keep their default states: unit orders from a user widget are disallowed in these games.
    if cfg.follow and cmdr and f%300==0 and f>(cfg.hiveAt or 450) then
        local x,_,z=Spring.GetUnitPosition(cmdr.id)
        if x then echo(string.format("commander frame=%d at (%.0f,%.0f) to_hive=%.0f",f,x,z,dist(x,z,cfg.hx,cfg.hz))) end
    end
    if f%1800==0 then echo(string.format("minute=%d drones born=%d dead=%d aa=%d",f/1800,drones.born,drones.dead,(function() local c=0 for _ in pairs(aa) do c=c+1 end return c end)())) end
    if not finished and f>=cfg.timeoutMin*1800 then finished=true; result(); echo("DONE timeout") end
end

local errors=0
function widget:GameFrame(f)
    local ok,err=pcall(gameFrame,f)
    if not ok then
        errors=errors+1
        if errors<=20 then echo("ERROR frame="..f.." "..tostring(err)) end
    end
end
