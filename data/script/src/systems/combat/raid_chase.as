// Raid Chase (owner 2026-12-29, Coastlines Dry: 15 Grunts ran through a FRONT's base while its Air Emergency squad
// and its Brush Guard were fed in separately; 7 units built for the chase got 1 kill). One battlegroup per raid.
//   * RaidWatch: at least RaidMinCount of the six fastest T1 raiders (Global::DefensiveGroups::Raiders) together on
//     our side open a "raid-<team>-<n>" operation at once, with no kills and no sustain time needed.
//   * Its squad (template raid_chase) launches on opening: no rally, no unit count gate. It takes this AI's Air
//     Emergency members there and the standing units that arrive soonest, and every later recruit goes to it.
//   * RaidMeasure re-reads the raid's size and place every tick; the group is refilled only while it is short.
//   * After RaidRegroupLosses deaths, a group weaker than the raid gathers behind our own light towers and
//     construction turrets, then goes again.
//   * An AI with no T2 lab builds the fastest raider its T1 lab has against it.
// Every AI watches and answers for itself (the nearest FRONT seats, Responders), so no team messages are needed.
// Cost: RaidWatch O(ground contacts) every 3 s; an open raid O(ground contacts + members) a second and, while
// short, O(army log army) every RaidPullSeconds. Nothing beyond the watch runs without a raid.
namespace DefensiveGroups {
    int raidSerial = 0;
    array<int> raiderIds;   // Raiders as def ids, filled on first use (-1: not in this game)

    bool RaidOn() { return Enabled() && Global::DefensiveGroups::RaidChase && Global::DefensiveGroups::RaidMinCount>0; }
    bool Raider(int defId) {
        if (raiderIds.length()==0) for (uint i=0; i<Global::DefensiveGroups::Raiders.length(); ++i) {
            CCircuitDef@ d=ai.GetCircuitDef(Global::DefensiveGroups::Raiders[i]);
            raiderIds.insertLast(d is null ? -1 : int(d.id));
        }
        return defId>=0 && raiderIds.find(defId)>=0;
    }
    // Our raid operation within RaidJoinRadius of `at`, null when none. O(operations).
    Operation@ RaidNear(const AIFloat3 &in at) {
        const float r=Global::DefensiveGroups::RaidJoinRadius;
        Operation@ best=null; float nearest=r*r;
        for (uint i=0; i<operations.length(); ++i) {
            if (!operations[i].raid) continue;
            const float d=operations[i].site.SqDistance2D(at);
            if (d<=nearest) { nearest=d; @best=operations[i]; }
        }
        return best;
    }
    // The armed mobile ground enemies within `r` of `at`: count, metal, the raiders among them and the raider nearest
    // their centre. A commander there makes it a Commander Intercept's work. O(ground contacts).
    void RaidCount(const AIFloat3 &in at,float r,int &out count,float &out metal,float &out raiderMetal,int &out raiders,AIFloat3 &out centre,bool &out commander) {
        count=0; metal=0.0f; raiderMetal=0.0f; raiders=0; commander=false; centre=at;
        const float r2=r*r;
        const int contacts=aiBattle.GetGroundContactCount();
        array<AIFloat3> spots; float sx=0.0f, sz=0.0f;
        for (int i=0; i<contacts; ++i) {
            const AIFloat3 p=aiBattle.GetGroundContactPos(i);
            if (MapHelpers::SqDist(at,p)>r2) continue;
            const int id=aiBattle.GetGroundContactDefId(i);
            CCircuitDef@ d=ai.GetCircuitDef(id);
            if (d is null || !d.IsMobile() || d.IsAbleToFly() || d.GetMaxRange()<=0.0f) continue;
            if (d.IsRoleAny(Unit::Role::COMM.mask)) { commander=true; continue; }
            ++count; metal+=d.costM;
            if (!Raider(id)) continue;
            ++raiders; raiderMetal+=d.costM; spots.insertLast(p); sx+=p.x; sz+=p.z;
        }
        if (raiders==0) return;
        const AIFloat3 mean(sx/float(raiders),0.0f,sz/float(raiders));
        float nearest=1e30f;
        for (uint i=0; i<spots.length(); ++i) {
            const float d=mean.SqDistance2D(spots[i]);
            if (d<nearest) { nearest=d; centre=spots[i]; }
        }
    }
    float Progress(const AIFloat3 &in p,const AIFloat3 &in home,const AIFloat3 &in enemy) {
        const float ex=enemy.x-home.x, ez=enemy.z-home.z, len2=ex*ex+ez*ez;
        return len2<1.0f ? 1.0f : ((p.x-home.x)*ex+(p.z-home.z)*ez)/len2;
    }
    // From Tick's detection step. Raiders behind RaidBoundary that no raid operation of ours covers, deepest first,
    // at most three clusters a step.
    void RaidWatch(const AIFloat3 &in home,const AIFloat3 &in enemy) {
        if (!RaidOn() || Global::AISettings::Role!=AiRole::FRONT) return;
        array<AIFloat3> spots; array<float> depth;
        const int contacts=aiBattle.GetGroundContactCount();
        for (int i=0; i<contacts; ++i) {
            if (!Raider(aiBattle.GetGroundContactDefId(i))) continue;
            const AIFloat3 p=aiBattle.GetGroundContactPos(i);
            const float progress=Progress(p,home,enemy);
            if (progress>Global::DefensiveGroups::RaidBoundary || RaidNear(p) !is null) continue;
            spots.insertLast(p); depth.insertLast(progress);
        }
        const float r=Global::DefensiveGroups::ContactRadius;
        for (int pass=0; pass<3 && int(spots.length())>=Global::DefensiveGroups::RaidMinCount; ++pass) {
            uint seed=0;
            for (uint i=1; i<depth.length(); ++i) if (depth[i]<depth[seed]) seed=i;
            const AIFloat3 from=spots[seed];
            for (int i=int(spots.length())-1; i>=0; --i)
                if (spots[uint(i)].SqDistance2D(from)<=r*r) { spots.removeAt(uint(i)); depth.removeAt(uint(i)); }
            int count=0, raiders=0; float metal=0.0f, raiderMetal=0.0f; AIFloat3 at; bool commander=false;
            RaidCount(from,r,count,metal,raiderMetal,raiders,at,commander);
            if (commander || raiders<Global::DefensiveGroups::RaidMinCount || metal>Global::DefensiveGroups::RaidMaxMetal
                || raiderMetal<Global::DefensiveGroups::RaidShare*metal) continue;
            RaidOpen(LandRoute::Whole(at),metal,count,home,enemy);
        }
    }
    void RaidOpen(const AIFloat3 &in site,float metal,int count,const AIFloat3 &in home,const AIFloat3 &in enemy) {
        // A defense group of ours already stands at this raid: a gathering Brush Guard goes in now.
        const float r=Global::DefensiveGroups::RaidJoinRadius;
        for (uint i=0; i<operations.length(); ++i) {
            Operation@ o=operations[i];
            if (o.assault || o.dive || o.site.SqDistance2D(site)>r*r || aiMilitaryMgr.BattleSquadSize(o.squad)<0) continue;
            if (o.kind==2 && !o.launched && Host(o.squad) is o && aiMilitaryMgr.BattleSquadSize(o.squad)>0) {
                Log(o.key+" faces a raid ("+count+" units, "+int(metal)+" metal): goes in now");
                Launch(o);
            }
            return;
        }
        const array<int> fronts=Responders(site,true);
        if (fronts.find(ai.teamId)<0 || !BattleSquads::Has(Global::DefensiveGroups::RaidTemplate)) return;
        Operation@ op=Operation();
        op.kind=2; op.raid=true; op.key="raid-"+ai.teamId+"-"+(++raidSerial); op.leader=ai.teamId;
        op.site=site; op.home=home; op.enemy=enemy; op.front=true; op.fronts=fronts;
        op.enemyMetal=metal; op.enemyCount=count; op.started=ai.frame; op.seen=ai.frame; op.peakAt=ai.frame;
        op.squad=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::RaidTemplate,"Raid Chase",SafeRally(site,Global::Map::StartPos,op.key));
        if (op.squad<0) return;
        aiMilitaryMgr.BattleSquadDefense(op.squad,2,-1,site);
        op.launched=true; op.launchAt=ai.frame;
        operations.insertLast(op);
        RaidPull(op);
        RaidGo(op);
        Log(op.key+" raid at ("+int(site.x)+","+int(site.z)+"), progress "+int(Progress(site,home,enemy)*100.0f+0.5f)+"%: "+count
            +" units, "+int(metal)+" metal; engages at once with "+op.members.length()+" units, "+int(RaidMetal(op))+" metal, squad="+op.squad+op.busy);
    }
    // The native squad sets out with its first member: a launched squad without members is dropped natively (tripled
    // raid test 2026-12-30: no unit was free, so the group and its factory orders ended every 3 s). A squad that died
    // out is replaced, so the recruits on order still join.
    void RaidGo(Operation@ op) {
        int size=aiMilitaryMgr.BattleSquadSize(op.squad);
        if (size<0) {
            const int squad=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::RaidTemplate,"Raid Chase",
                op.launched ? SafeRally(op.site,Global::Map::StartPos,op.key) : op.pinned);
            if (squad<0) return;
            op.squad=squad; size=0;
            aiMilitaryMgr.BattleSquadDefense(squad,2,-1,op.site);
        }
        if (op.launched && size>0) aiMilitaryMgr.BattleSquadLaunch(op.squad);
    }
    // Living metal of the raid group. O(members).
    float RaidMetal(Operation@ op) {
        float metal=0.0f;
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u !is null && aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) metal+=u.circuitDef.costM;
        }
        return metal;
    }
    float RaidPending(Operation@ op) {
        float metal=0.0f;
        for (uint i=0; i<tickets.length(); ++i) {
            if (tickets[i].key!=op.key || tickets[i].task is null || tickets[i].task.IsDead()) continue;
            CCircuitDef@ d=ai.GetCircuitDef(tickets[i].name);
            if (d !is null) metal+=d.costM;
        }
        return metal;
    }
    // The group, with what its factories have on order, is under RaidCoverRatio x the raid as last measured.
    bool RaidShort(Operation@ op) {
        return RaidMetal(op)+RaidPending(op)<Global::DefensiveGroups::RaidCoverRatio*op.enemyMetal;
    }
    bool RaidWants(Operation@ op) { return op.front && ai.frame-op.seen<=5*SECOND && RaidShort(op); }
    float RaidTravel(Operation@ op,CCircuitUnit@ u) {
        return sqrt(u.GetPos(ai.frame).SqDistance2D(op.site))/AiMax(1.0f,u.circuitDef.GetSpeed());
    }
    // A standing unit asking for work joins while the group is short and it can be there in time.
    bool RaidAdmits(Operation@ op,CCircuitUnit@ u) {
        return RaidWants(op) && Global::DefensiveGroups::InterceptSkip.find(u.circuitDef.GetName())<0
            && RaidTravel(op,u)<=Global::DefensiveGroups::RaidMaxTravelSeconds;
    }
    // Air Emergency members at the raid always come over (one group per raid); then the soonest standing fighters,
    // then whole lane battlegroups nearby, while the group is short.
    void RaidPull(Operation@ op) {
        op.lastPull=ai.frame;
        array<CCircuitUnit@> air, near; array<float> eta;
        const bool wants=RaidShort(op);
        int grouped=0, far=0, held=0, other=0;
        for (uint i=0; i<army.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(army[i]);
            if (u is null || u.circuitDef is null || aiMilitaryMgr.BattleSquadOf(u.id)==op.squad) continue;
            if (AirEmergencyDefense::Owns(u)) {
                AirEmergencyDefense::Squad@ s=AirEmergencyDefense::SquadOfMember(u,""+u.id);
                if (s !is null && RaidNear(s.site) is op || RaidNear(u.GetPos(ai.frame)) is op) air.insertLast(u);
                continue;
            }
            if (!wants) continue;
            if (!StandingType(u.circuitDef.GetName()) || Global::DefensiveGroups::InterceptSkip.find(u.circuitDef.GetName())>=0) { ++other; continue; }
            const float t=RaidTravel(op,u);
            if (t>Global::DefensiveGroups::RaidMaxTravelSeconds) { ++far; continue; }
            if (aiMilitaryMgr.BattleSquadOf(u.id)>=0) { ++grouped; continue; }
            if (!Eligible(u,false)) { ++held; continue; }
            uint at=0; while (at<eta.length() && eta[at]<=t) ++at;
            eta.insertAt(at,t); near.insertAt(at,u);
        }
        int fromAir=0, standing=0;
        for (uint i=0; i<air.length(); ++i) if (Add(op,air[i],false,true)) ++fromAir;
        int refused=0;
        for (uint i=0; i<near.length() && RaidShort(op); ++i) if (Add(op,near[i],false,true)) ++standing; else ++refused;
        if (RaidShort(op)) Absorb(op);
        op.busy=RaidShort(op) ? "; not taken: "+far+" too far, "+grouped+" in other groups, "+held+" on other jobs, "+refused+" cannot reach, "+other+" other types" : "";
        if (fromAir+standing>0) Log(op.key+" takes "+fromAir+" air emergency and "+standing+" standing unit(s): "+op.members.length()
            +" units, "+int(RaidMetal(op))+" metal vs "+op.enemyCount+" units, "+int(op.enemyMetal)+" metal");
    }
    // AirEmergencyDefense::AddMember: a unit for an emergency at a raid we chase joins the chase. Null: not a raid's.
    IUnitTask@ RaidTake(const AIFloat3 &in site,CCircuitUnit@ u) {
        Operation@ op=RaidNear(site);
        if (op is null || !op.front || !Add(op,u,false,true)) return null;
        return aiMilitaryMgr.BattleSquadTask(u);
    }
    // The raid as it is now: follows it within RaidJoinRadius (else re-finds it within RaidLostRadius) while it is on
    // our side of RaidTrackBoundary. A smaller reading replaces the last one after RaidHoldSeconds, so raiders out of
    // sight for a moment still count. False: nothing seen this tick.
    bool RaidMeasure(Operation@ op) {
        int count=0, raiders=0; float metal=0.0f, raiderMetal=0.0f; AIFloat3 at; bool commander=false;
        RaidCount(op.site,Global::DefensiveGroups::RaidJoinRadius,count,metal,raiderMetal,raiders,at,commander);
        if (raiders==0) RaidCount(op.site,Global::DefensiveGroups::RaidLostRadius,count,metal,raiderMetal,raiders,at,commander);
        if (raiders==0 || Progress(at,op.home,op.enemy)>Global::DefensiveGroups::RaidTrackBoundary) return false;
        op.seen=ai.frame; op.site=at;
        if (metal>=op.enemyMetal || ai.frame-op.peakAt>=Global::DefensiveGroups::RaidHoldSeconds*SECOND) {
            op.enemyMetal=metal; op.enemyCount=count; op.peakAt=ai.frame;
        }
        // Heavier company arrived: a Brush Guard may take the group over (Open).
        const bool heavy=metal>Global::DefensiveGroups::RaidMaxMetal || raiderMetal<0.5f*metal;
        if (heavy && !op.outgrown) Log(op.key+" outgrew a raid ("+count+" units, "+int(metal)+" metal, "+int(raiderMetal)+" in raiders): calls a Brush Guard");
        op.outgrown=heavy;
        return true;
    }
    // Moves every living member of `op` from its squad to `squad` and releases the old one. O(members).
    void RaidMove(Operation@ op,int squad) {
        const int old=op.squad;
        array<CCircuitUnit@> units;
        for (uint i=0; i<op.members.length(); ++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(op.members[i]);
            if (u !is null && aiMilitaryMgr.BattleSquadOf(u.id)==old) units.insertLast(u);
        }
        op.squad=squad;
        for (uint i=0; i<units.length(); ++i) {
            CCircuitUnit@ u=units[i];
            if (!aiMilitaryMgr.BattleSquadRemove(old,u) || !aiMilitaryMgr.BattleSquadAdd(squad,u)) continue;
            IUnitTask@ route=aiMilitaryMgr.BattleSquadTask(u);
            if (route !is null && u.task !is route) aiMilitaryMgr.TransferUnit(u,route);
        }
        if (aiMilitaryMgr.BattleSquadSize(old)>=0) aiMilitaryMgr.BattleSquadRelease(old);
    }
    // Open: the push outgrew the raid, so the new Brush Guard `op` takes the group over, launched, on its own template.
    bool RaidToBrush(Operation@ raid,Operation@ op) {
        const int squad=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::BrushTemplate,"Brush Guard",
            SafeRally(op.site,Global::Map::StartPos,op.key));
        if (squad<0) return false;
        aiMilitaryMgr.BattleSquadDefense(squad,2,-1,op.site);
        const int slot=operations.findByRef(raid); if (slot>=0) operations.removeAt(uint(slot));
        op.squad=raid.squad; op.members=raid.members; op.recruited=raid.recruited;
        for (uint i=0; i<tickets.length(); ++i) if (tickets[i].key==raid.key) tickets[i].key=op.key;
        operations.insertLast(op);
        RaidMove(op,squad);
        aiMilitaryMgr.BattleSquadLaunch(squad); op.launched=true; op.launchAt=ai.frame;
        if (op.leader!=ai.teamId) AiSendMessage(MSG+"|launched|"+op.key);
        Log(op.key+" takes over "+raid.key+": "+op.members.length()+" units, squad="+squad+", launched");
        return true;
    }
    // Behind our own light towers and construction turrets near the group: the one with the most of them round it,
    // RaidCoverBehind elmos on its far side from the raid. O(T^2), T capped at 48, once per regroup.
    AIFloat3 RaidCover(Operation@ op,string &out what) {
        what="no tower near";
        const AIFloat3 squadAt=aiMilitaryMgr.BattleSquadPosition(op.squad);
        const AIFloat3 from=squadAt.x>=0.0f ? squadAt : op.site;
        const float r=Global::DefensiveGroups::RaidCoverRadius;
        array<AIFloat3> spots;
        for (uint n=0; n<Global::DefensiveGroups::RaidCoverUnits.length(); ++n) {
            CCircuitDef@ d=ai.GetCircuitDef(Global::DefensiveGroups::RaidCoverUnits[n]); if (d is null) continue;
            array<Id> ids; ai.GetOwnedUnitIdsForDef(d,ids);
            for (uint k=0; k<ids.length() && spots.length()<48; ++k) {
                CCircuitUnit@ u=ai.GetTeamUnit(ids[k]);
                if (u is null || u.GetBuildProgress()<1.0f) continue;
                const AIFloat3 p=u.GetPos(ai.frame);
                if (p.SqDistance2D(from)<=r*r) spots.insertLast(p);
            }
        }
        if (spots.length()==0) return SafeRally(op.site,Global::Map::StartPos,op.key);
        uint best=0; float bestScore=-1e30f; int bestCount=0;
        for (uint i=0; i<spots.length(); ++i) {
            int count=0;
            for (uint k=0; k<spots.length(); ++k) if (spots[i].SqDistance2D(spots[k])<=400.0f*400.0f) ++count;
            // one more tower is worth a 250 elmo longer walk
            const float score=250.0f*float(count)-sqrt(spots[i].SqDistance2D(from));
            if (score>bestScore) { bestScore=score; best=i; bestCount=count; }
        }
        what=bestCount+" own tower(s) at ("+int(spots[best].x)+","+int(spots[best].z)+")";
        const float dx=spots[best].x-op.site.x, dz=spots[best].z-op.site.z, d=sqrt(dx*dx+dz*dz);
        AIFloat3 p=spots[best];
        if (d>1.0f) { p.x+=dx/d*Global::DefensiveGroups::RaidCoverBehind; p.z+=dz/d*Global::DefensiveGroups::RaidCoverBehind; }
        p.x=AiMax(64.0f,AiMin(float(AiTerrainWidth())-64.0f,p.x));
        p.z=AiMax(64.0f,AiMin(float(AiTerrainHeight())-64.0f,p.z));
        return p;
    }
    // Once a second for each raid operation. True: Tick has nothing more to do for it.
    bool RaidTick(uint index) {
        Operation@ op=operations[index];
        const bool seen=RaidMeasure(op);
        if (ai.frame-op.seen>Global::DefensiveGroups::RaidQuietSeconds*SECOND || op.seen<0) {
            Log(op.key+" over: no raiders for "+Global::DefensiveGroups::RaidQuietSeconds+" s; "+op.members.length()+" units left, "
                +op.raidLost+" lost, "+((ai.frame-op.started)/SECOND)+" s");
            Close(index); return true;
        }
        if (Host(op.squad) !is op) return true;   // a Commander Intercept took the group over and drives it
        if (seen) op.front=Responders(LandRoute::Whole(op.site),true).find(ai.teamId)>=0;
        if (op.outgrown && ai.frame-op.lastCall>=3*SECOND) {
            op.lastCall=ai.frame;
            Call(2,-1,op.site,op.enemyMetal,op.enemyCount);
            if (operations.findByRef(op)<0) return true;   // the Brush Guard took it over
        }
        if (seen && op.front && ai.frame-op.lastPull>=Global::DefensiveGroups::RaidPullSeconds*SECOND) RaidPull(op);
        RaidGo(op);
        const float metal=RaidMetal(op);
        if (op.launched && op.chaseLost>=Global::DefensiveGroups::RaidRegroupLosses && Global::DefensiveGroups::RaidRegroupLosses>0
            && metal<Global::DefensiveGroups::RaidGoRatio*op.enemyMetal && !Shared(op)) {
            string what; const AIFloat3 rally=RaidCover(op,what);
            const int squad=aiMilitaryMgr.BattleSquadCreate(Global::DefensiveGroups::RaidTemplate,"Raid Chase",rally);
            if (squad>=0) {
                aiMilitaryMgr.BattleSquadDefense(squad,2,-1,op.site);
                RaidMove(op,squad);
                op.launched=false; op.regroupAt=ai.frame; op.pinned=rally;
                Log(op.key+" lost "+op.chaseLost+" units, "+int(metal)+" metal left vs "+int(op.enemyMetal)+": gathers at ("
                    +int(rally.x)+","+int(rally.z)+") behind "+what);
            }
        }
        aiMilitaryMgr.BattleSquadDefense(op.squad,2,-1,op.site);
        if (!op.launched) {
            aiMilitaryMgr.BattleSquadRally(op.squad,op.pinned);
            int count=0, committed=0; float at=0.0f, all=0.0f;
            Strength(op.squad,op.pinned,count,at,committed,all);
            const int waited=(ai.frame-op.regroupAt)/SECOND;
            const bool strong=count>0 && at>=Global::DefensiveGroups::RaidGoRatio*op.enemyMetal;
            const bool late=committed>0 && waited>=Global::DefensiveGroups::RaidRegroupMaxSeconds;
            const bool here=committed>0 && seen && op.site.SqDistance2D(op.pinned)<=450.0f*450.0f;
            if (strong || late || here) {
                op.launched=true; op.chaseLost=0; RaidGo(op);
                Log(op.key+" goes again after "+waited+" s: "+count+" units, "+int(at)+" metal gathered of "+int(all)+" vs "+int(op.enemyMetal)
                    +(strong ? " (strong enough)" : (here ? " (the raid came to it)" : " (waited long enough)")));
            }
        }
        if (ai.frame-op.lastStatus>=10*SECOND) {
            op.lastStatus=ai.frame;
            Log(op.key+(seen ? "" : " (out of sight)")+" at ("+int(op.site.x)+","+int(op.site.z)+"): "+op.enemyCount+" units, "+int(op.enemyMetal)
                +" metal vs our "+op.members.length()+" units, "+int(metal)+" metal + "+int(RaidPending(op))+" on order, lost "+op.raidLost
                +(op.front ? "" : ", another FRONT is nearer now")+op.busy);
        }
        return true;
    }
    // FactoryTask: with no T2 lab standing, the fastest of the six raiders this T1 lab builds, whatever the mix share.
    // A T2 AI (its labs have faster and better chasers) keeps the Brush Guard production. O(raiders).
    IUnitTask@ RaidRecruit(Operation@ op,CCircuitUnit@ f) {
        const string n=f.circuitDef.GetName();
        if (!(UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT1VehicleLab(n)) || T2Stands(true) || T2Stands(false)) return null;
        string best=""; float speed=0.0f;
        for (uint i=0; i<Global::DefensiveGroups::Raiders.length(); ++i) {
            CCircuitDef@ d=ai.GetCircuitDef(Global::DefensiveGroups::Raiders[i]);
            if (d is null || !f.circuitDef.CanBuild(d) || d.GetSpeed()<=speed) continue;
            best=Global::DefensiveGroups::Raiders[i]; speed=d.GetSpeed();
        }
        return best=="" ? null : Recruit(op,f,best,true);
    }
}
