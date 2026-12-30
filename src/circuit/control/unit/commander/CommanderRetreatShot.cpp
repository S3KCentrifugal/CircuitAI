#include "control/unit/commander/CommanderController.h"
#include "module/EconomyManager.h"
#include "spring/SpringUnit.h"
#include "unit/CircuitDef.h"
#include "unit/CircuitUnit.h"
#include "task/UnitTask.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Sim/Units/CommandAI/Command.h"
#include "AISCommands.h"
#include "Log.h"
#include <cstring>

// Owner 2026-12-30 ("a retreating commander should dgun units according to what is in
// range", "rapid for units in range, but no commander should give chase or resume trying
// to dgun when the unit has left range"; "I only meant retreats"):
//  - A retreat shot needs its target in range now and when the shot will leave, and is
//    ordered at the enemy itself (kernel/CommanderRetreatShot.h). Worth: ScoreLine as before.
//  - A pending one is taken out of the queue the tick its target has left range; the
//    walk queued behind it goes on.
//  - No step towards a target that is out of range: no short leash, no approach of a T3
//    that stood in range during this retreat and left. It is shot again once back in range.
// Outside retreats nothing changes. doctrine_retreat_shot 0 = as before.
// Cost: per retreating commander with a ready D-gun one copy of its local contacts and
// one velocity read a tick; one queue read a tick while a shot is pending.
namespace circuit {
using springai::AIFloat3;
using commander::Point;
static Point P(const AIFloat3& p) { return {p.x,p.z}; }

bool CCommanderController::Leaving(CCircuitUnit* unit,const State& s,int frame) const {
    if(!unit || ActualDecoy(unit->GetCircuitDef())) return false;
    if(s.leaving==frame) return true;
    const auto* task=unit->GetTask();
    return (s.doctrine.active && std::strcmp(s.doctrine.reason,"t3_approach")!=0)
        || s.keep.active || s.retreat.energy || s.retreat.health || RetreatPlanLive(s,frame)
        || (task && task->GetType()==IUnitTask::Type::RETREAT);
}

CCommanderController::ShotView CCommanderController::ViewShot(CCircuitUnit* unit,const State& s,int frame) {
    const AIFloat3 pos=unit->GetPos(frame);
    const bool walkingBack=s.fallback.active && s.fallback.goal.SqDistance2D(pos)>64.f*64.f;
    if(cfg->doctrine.retreatShot<=0 || !(walkingBack || Leaving(unit,s,frame))) return {false,P(pos),&contacts};
    float raw[3]={0,0,0};
    ai->GetUnitAPI()->GetVelocity(unit->GetId(),raw); // elmos per frame
    const Point velocity{raw[0]*FRAMES_PER_SEC,raw[2]*FRAMES_PER_SEC};
    commander::retreatshot::Advance(contacts,shotDelay.FireSeconds(),shotContacts);
    return {true,P(pos)+velocity*shotDelay.WalkSeconds(),&shotContacts};
}

bool CCommanderController::LeftReach(CCircuitUnit* unit,const State& s,const commander::Contact& c,int frame) const {
    return cfg->doctrine.retreatShot>0 && s.leaving==frame
        && std::find(s.reached.begin(),s.reached.end(),c.id)!=s.reached.end()
        && !commander::retreatshot::InReach(c,P(unit->GetPos(frame)),unit->GetDGunRange()-12);
}

void CCommanderController::WatchShot(CCircuitUnit* unit,State& s,int frame) {
    if(s.pending<0) return;
    if(!s.shotArrived && ai->GetUnitAPI()->HasQueuedCommand(unit->GetId(),CMD_MANUALFIRE)) {
        s.shotArrived=true; shotDelay.Arrived(frame-s.pending);
    }
    if(!s.shotRetreat || cfg->doctrine.retreatShot<=0 || unit->GetDGunReloadFrame()>frame) return;
    const float range=unit->GetDGunRange()-12;
    const Point here=P(unit->GetPos(frame));
    for(const auto& c:contacts)
        if(c.id==s.target && !c.friendly && commander::retreatshot::InReach(c,here,range)) return;
    ai->LOG("[CommanderRetreat] unit=%i action=dgun_dropped target=%i after=%i arrived=%i delay=%.0f/%.0f frame=%i",
        unit->GetId(),s.target,frame-s.pending,int(s.shotArrived),shotDelay.arrive,shotDelay.fire,frame);
    TRY_UNIT(ai,unit,unit->CmdRemove({float(CMD_MANUALFIRE)},UNIT_COMMAND_OPTION_ALT_KEY);)
    ai->GetAllyTeam()->GetCommanderShots().Release(ai->GetTeamId(),unit->GetId());
    s.pending=-1; s.leaseUntil=0; s.immediatePending=false; s.shotRetreat=false;
    s.doctrine.shot=-1; s.priorityShot=-1;
}
}
