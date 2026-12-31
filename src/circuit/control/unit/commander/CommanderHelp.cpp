/*
 * CommanderHelp.cpp
 *
 * Owner 2026-12-30: "commanders not help out construction at the front from the
 * t1 con or the t2 con. They should also help repair nearby units that are
 * damaged, if there's nothing for them to build or help build."
 *
 * Two rungs of the FRONT work ladder, after the commander's own jobs and before
 * the walk forward: a frame one of our mobile constructors is building nearby
 * (help), then a damaged friendly nearby (repair_near). Also asked while the
 * commander walks to its front or stands on a hold (NearbyWork).
 *
 * The group assist (CommanderGroup.cpp) only joined jobs it tracks for its fixed
 * roster, left out the T2 constructor's special jobs, and stood waiting when a
 * job already had the build power it wants. Here the commander repairs the frame
 * instead of joining the job: the constructor keeps its job, its crew and its
 * build chain, and the job's build power limit does not refuse the commander.
 *
 * Everything above front work in Tick (safety, retreat, keep-out, cloak, D-gun,
 * fallback, combat) runs first and ends this work like any other front work.
 * Cost: one friendly query of help_radius per ask; asks come from the idle
 * builder's offer, or at most once per front_help_seconds. At most four targets
 * get the threat, reach and clearance checks. No army scan, no orders here.
 */

#include "control/unit/commander/CommanderController.h"
#include "control/kernel/CommanderHelp.h"
#include "module/BuilderManager.h"
#include "module/EconomyManager.h"
#include "map/ThreatMap.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/TerrainManager.h"
#include "task/builder/RepairTask.h"
#include "unit/CircuitUnit.h"
#include "unit/ally/AllyUnit.h"
#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"
#include <algorithm>
#include <cstdlib>

namespace circuit {
using springai::AIFloat3;
using BT=IBuilderTask::BuildType;

namespace {
constexpr size_t HELP_TRIES=4;
// A walk to a frame has to leave at least this long to help there.
constexpr float HELP_WALK_SECONDS=3.f;
// Walls and other scraps are not worth the commander's time.
constexpr float REPAIR_MIN_COST=50.f;
// Elmos per frame: a damaged unit the commander has to walk to must be standing.
constexpr float REPAIR_STILL=.3f;
// One walk to the same frame or unit in this time: where the path goes round
// something the commander gives up on the way and must not start over.
constexpr int HELP_WALK_AGAIN=45*FRAMES_PER_SEC;

}

// The unfinished structure this constructor works on now, or null.
CAllyUnit* CCommanderController::FrameOf(CCircuitUnit* worker) const {
    if(!worker || !worker->IsFinished() || !worker->GetCircuitDef()->IsMobile() || !worker->GetCircuitDef()->IsBuilder()
        || worker->GetCircuitDef()->IsRoleComm()) return nullptr;
    auto* build=dynamic_cast<IBuilderTask*>(worker->GetTask());
    if(!build || build->IsDead() || build->IsExternalControlled() || build->IsEnemyReclaim()
        || build->GetBuildType()>BT::REPAIR) return nullptr;
    CAllyUnit* frame=build->GetTarget();
    if(!frame) if(auto* repair=dynamic_cast<IRepairTask*>(build)) frame=ai->GetFriendlyUnit(repair->GetTargetId());
    if(!frame || !frame->GetCircuitDef() || frame->GetCircuitDef()->IsMobile() || !frame->GetUnit()->IsBeingBuilt()
        || frame->GetUnit()->GetHealth()<=0) return nullptr;
    return frame;
}

// Safety is about where the commander stands, not about where the frame is. A
// constructor at the front often builds inside the reach of a scouted enemy
// tower or outside our jammer cover, where the commander must not go; from a
// place outside the one and inside the other it can still help. So the tests are
// made on the point the commander works from: where it is now when the target is
// in build reach, else where the straight walk comes into build reach.
bool CCommanderController::HelpSiteAllowed(CCircuitUnit* unit,const AIFloat3& site) const {
    const AIFloat3 pos=unit->GetPos(ai->GetLastFrame());
    const auto at=commander::help::StandPoint({pos.x,pos.z},{site.x,site.z},unit->GetCircuitDef()->GetBuildDistance()-32.f);
    AIFloat3 stand(at.x,0,at.z);
    if(!OnMap(site) || !OnMap(stand)) return false;
    stand.y=ai->GetMap()->GetElevationAt(stand.x,stand.z);
    if(KeepOutBlocks(unit,stand)) return false; // towers, porc, heavy groups, shelling, jammer cover, guns it fled
    ai->GetThreatMap()->SetThreatType(unit);
    if(ai->GetThreatMap()->GetThreatAt(unit,stand)>cfg->front.threat) return false;
    if(stand.SqDistance2D(pos)<1.f) return true;
    if(KeepOutWalkBlocks(unit,stand)) return false;
    const auto* battle=ai->GetBattle();
    if(battle->GetFrontLaneLength()<=0.f) return true;
    return commander::help::WalkAllowed(battle->GetFrontLaneDistance(stand),battle->GetFrontLaneWidth(),
        cfg->front.laneMargin>0?cfg->front.laneMargin:unit->GetCircuitDef()->GetBuildDistance(),
        battle->GetFrontLaneProgress(stand),battle->GetFrontLaneProgress(pos),cfg->front.workBehind);
}

// Help work was admitted on its stand point, so the jammer leash's site test
// (JamLeashBlocks on the task's own position) does not apply to it.
bool CCommanderController::IsHelpWork(CCircuitUnit* unit,const IUnitTask* task) const {
    const State* s=unit?states.Find(unit->GetId()):nullptr;
    return s && task && s->work.task==task && (s->work.kind==WORK_HELP || s->work.kind==WORK_REPAIR_NEAR);
}

// Not the walk it is on, nor one taken up again at once: the idle event of the
// order before can still end a repair that has just been given.
bool CCommanderController::WalkedLately(CCircuitUnit* unit,const State& s,int id,int frame) const {
    return s.work.helpWalkId==id && frame>s.work.helpWalkFrame+4*FRAMES_PER_SEC && frame<s.work.helpWalkFrame+HELP_WALK_AGAIN
        && ai->GetBuilderManager()->GetRepairTask(id)!=unit->GetTask();
}

void CCommanderController::NoteHelpWalk(State& s,int id,float gap,int frame) const {
    if(s.work.helpWalkId==id && frame<s.work.helpWalkFrame+HELP_WALK_AGAIN) return;
    s.work.helpWalkId=id; s.work.helpWalkFrame=frame; s.work.helpWalkGap=gap;
}

IUnitTask* CCommanderController::HelpWork(CCircuitUnit* unit,State& s,int frame) {
    if(cfg->front.help<=0 || !unit->GetCircuitDef()->IsAbleToAssist() || AssistClosed(unit) || FallbackActive(s,frame)) return nullptr;
    auto* builder=ai->GetBuilderManager();
    const AIFloat3 pos=unit->GetPos(frame);
    const float reach=unit->GetCircuitDef()->GetBuildDistance()-1.f;
    std::vector<commander::help::Offer> offers;
    struct Site { CAllyUnit* frame; float power; };
    std::vector<Site> sites;
    // The constructor stands within its own build range of the frame, so a frame
    // inside the radius can have its builder a little outside it.
    workIds=ai->GetCallback()->GetFriendlyUnitIdsIn(pos,cfg->front.helpRadius+128.f,false);
    for(int id:workIds) {
        auto* target=id==unit->GetId()?nullptr:FrameOf(ai->GetTeamUnit(id));
        if(!target || builder->IsReclaimUnit(target)) continue;
        const float power=ai->GetTeamUnit(id)->GetBuildSpeed();
        const auto known=std::find_if(sites.begin(),sites.end(),[target](const Site& site){return site.frame==target;});
        if(known!=sites.end()) { known->power+=power; continue; }
        const float gap=pos.distance2D(target->GetPos(frame));
        if(gap>cfg->front.helpRadius) continue;
        sites.push_back({target,power});
        offers.push_back({target->GetId(),gap,0.f,gap>reach});
    }
    commander::help::Shortlist(offers,HELP_TRIES);
    for(const auto& offer:offers) {
        const auto& site=*std::find_if(sites.begin(),sites.end(),[&offer](const Site& known){return known.frame->GetId()==offer.id;});
        CAllyUnit* target=site.frame;
        const auto at=target->GetPos(frame);
        if(offer.walk && !commander::help::WorthWalk((1.f-target->GetUnit()->GetBuildProgress())*target->GetCircuitDef()->GetBuildTime(),
            site.power,offer.distance-reach,unit->GetCircuitDef()->GetSpeed(),HELP_WALK_SECONDS)) continue;
        if(!HelpSiteAllowed(unit,at)) continue;
        if(offer.walk && (WalkedLately(unit,s,offer.id,frame) || !ai->GetTerrainManager()->CanReachAtSafe2(unit,at,reach))) continue;
        auto* repair=builder->EnqueueRepairFor(target,60*FRAMES_PER_SEC,unit);
        if(repair && (repair==unit->GetTask() || repair->CanAssignTo(unit))) {
            if(offer.walk) NoteHelpWalk(s,offer.id,offer.distance,frame);
            ai->LOG("[CommanderHelp] unit=%i frame=%i def=%s gap=%.0f walk=%i",unit->GetId(),offer.id,
                target->GetCircuitDef()->GetDef()->GetName(),offer.distance,int(offer.walk));
            return repair;
        }
        if(repair) builder->DiscardUnusedTask(repair);
    }
    return nullptr;
}

IUnitTask* CCommanderController::RepairNearWork(CCircuitUnit* unit,State& s,int frame) {
    if(cfg->front.repairNear<=0 || !unit->GetCircuitDef()->IsAbleToRepair() || FallbackActive(s,frame)) return nullptr;
    auto* builder=ai->GetBuilderManager();
    const AIFloat3 pos=unit->GetPos(frame);
    const float reach=unit->GetCircuitDef()->GetBuildDistance()-32.f; // as CBRepairTask::UpdateStationary
    std::vector<commander::help::Offer> offers;
    workIds=ai->GetCallback()->GetFriendlyUnitIdsIn(pos,cfg->front.helpRadius,false);
    for(int id:workIds) {
        if(id==unit->GetId()) continue;
        CAllyUnit* ally=ai->GetFriendlyUnit(id);
        CCircuitDef* def=ally?ally->GetCircuitDef():nullptr;
        if(!def || def->IsAbleToFly() || def->GetCostM()<REPAIR_MIN_COST || builder->IsReclaimUnit(ally)) continue;
        auto* u=ally->GetUnit();
        const float health=u->GetHealth(),maxHealth=u->GetMaxHealth();
        if(health<=0 || health>=maxHealth*cfg->work.repairHealth || u->IsBeingBuilt()) continue;
        const AIFloat3 at=ally->GetPos(frame);
        const bool walk=pos.SqDistance(at)>reach*reach;
        // A repair with a walk goes to a unit that stands, ours or an allied
        // team's; never after one that is on its way somewhere.
        if(walk && u->GetVel().SqLength2D()>REPAIR_STILL*REPAIR_STILL) continue;
        offers.push_back({id,pos.distance2D(at),DefinitionFor(def).tech,walk});
    }
    commander::help::Shortlist(offers,HELP_TRIES);
    for(const auto& offer:offers) {
        CAllyUnit* target=ai->GetFriendlyUnit(offer.id);
        if(!target) continue;
        const auto at=target->GetPos(frame);
        if(!HelpSiteAllowed(unit,at)) continue;
        if(offer.walk && ((cfg->work.clearance>0 && !ai->GetCallback()->GetEnemyUnitIdsIn(at,cfg->work.clearance,false).empty())
            || WalkedLately(unit,s,offer.id,frame) || !ai->GetTerrainManager()->CanReachAtSafe2(unit,at,reach))) continue;
        auto* task=builder->EnqueueRepairFor(target,60*FRAMES_PER_SEC,unit);
        // In reach: repaired from where the commander stands, allied units too.
        if(auto* repair=dynamic_cast<CBRepairTask*>(task)) {
            if(!offer.walk) repair->InviteStationaryCommander(unit->GetId());
            else if(!ai->GetTeamUnit(offer.id)) repair->InviteHelpCommander(unit->GetId());
        }
        if(task && (task==unit->GetTask() || task->CanAssignTo(unit))) {
            if(offer.walk) NoteHelpWalk(s,offer.id,offer.distance,frame);
            ai->LOG("[CommanderHelp] unit=%i repair=%i def=%s gap=%.0f walk=%i",unit->GetId(),offer.id,
                target->GetCircuitDef()->GetDef()->GetName(),offer.distance,int(offer.walk));
            return task;
        }
        if(task) builder->DiscardUnusedTask(task);
    }
    return nullptr;
}

// Asked by Deploy for a commander that holds or walks to its front.
IUnitTask* CCommanderController::NearbyWork(CCircuitUnit* unit,State& s,int frame) {
    if((cfg->front.help<=0 && cfg->front.repairNear<=0) || !role.work || frame<s.work.helpNext) return nullptr;
    s.work.helpNext=frame+int(cfg->front.helpSeconds*FRAMES_PER_SEC);
    auto* before=unit->GetTask();
    // An empty offer of FrontWork clears the recorded ladder task; the hold it
    // was asked from still stands.
    const auto kind=s.work.kind; auto* recorded=s.work.task;
    for(int rung:{int(WORK_HELP),int(WORK_REPAIR_NEAR)}) {
        auto* work=FrontWork(unit,rung,nullptr,0);
        if(work && work!=before) return work;
    }
    s.work.kind=kind; s.work.task=recorded;
    return nullptr;
}

// CIRCUIT_COMMANDER_HELP_TRACE: once a second, what a commander does while one of
// our constructors builds near it, and what the job's own admission says.
void CCommanderController::HelpTrace(CCircuitUnit* unit,const State& s,int frame) {
    static const bool on=std::getenv("CIRCUIT_COMMANDER_HELP_TRACE")!=nullptr;
    if(!on || !role.frontDuty || frame%FRAMES_PER_SEC>=3) return;
    auto* task=unit->GetTask();
    if(!task) return;
    const auto pos=unit->GetPos(frame);
    auto* own=dynamic_cast<IBuilderTask*>(task);
    auto* eco=ai->GetEconomyManager();
    const auto ids=ai->GetCallback()->GetFriendlyUnitIdsIn(pos,700.f,false);
    for(int id:ids) {
        auto* worker=ai->GetTeamUnit(id);
        auto* target=FrameOf(worker);
        if(!target) continue;
        auto* build=static_cast<IBuilderTask*>(worker->GetTask());
        auto* def=target->GetCircuitDef();
        const auto place=target->GetPos(frame);
        const auto* zone=KeepOutAt({place.x,place.z});
        const bool power=build->GetCostM()<build->GetBuildPowerM()*def->GetGoalBuildTime(eco->GetAvgMetalIncome());
        ai->LOG("[HelpTrace] unit=%i mode=%i type=%i build=%i def=%s kind=%i current=%i ready=%i health=%i energy=%i fallback=%i keep=%i closed=%i group=%i jobs=%i worker=%i/%s frame=%i/%s gap=%.0f same=%i can=%i keepout=%i(jam%i,fled%i,zone%s) stand=%i power=%i tracked=%i metal=%.0f/%.0f",
            unit->GetId(),int(s.mode),int(task->GetType()),own?int(own->GetBuildType()):-1,own && own->GetBuildDef()?own->GetBuildDef()->GetDef()->GetName():"-",
            s.work.task==task?s.work.kind:-1,int(s.work.task==task),int(role.frontReady),int(HealthRetreat(unit)),int(EnergyRetreat(unit)),
            int(FallbackActive(s,frame)),int(s.keep.active),int(AssistClosed(unit)),int(GroupActive(unit)),ExpansionJobCount(),
            id,worker->GetCircuitDef()->GetDef()->GetName(),target->GetId(),def->GetDef()->GetName(),pos.distance2D(target->GetPos(frame)),
            int(own && own->GetTarget()==target),int(build->CanAssignTo(unit)),int(KeepOutBlocks(unit,target->GetPos(frame))),
            int(JamLeashBlocks(unit,target->GetPos(frame))),int(RetreatSiteBlocked(unit,target->GetPos(frame))),
            !zone?"0":zone->heavy?"heavy":zone->porc?"porc":zone->tower?"tower":"shell",int(HelpSiteAllowed(unit,target->GetPos(frame))),int(power),
            int(IsExpansionJob(build)),eco->GetMetalCur(),eco->GetMetalStore());
    }
}

} // namespace circuit
