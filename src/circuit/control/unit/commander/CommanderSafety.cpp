#include "control/unit/commander/CommanderController.h"
#include "control/kernel/CommanderRetreatCloak.h"
#include "module/BuilderManager.h"
#include "module/EconomyManager.h"
#include "module/FactoryManager.h"
#include "module/MilitaryManager.h"
#include "task/fighter/RangedWorld.h"
#include "unit/ally/AllyUnit.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/CircuitDef.h"
#include "spring/SpringCallback.h"
#include "AISCommands.h"
#include "Sim/Units/CommandAI/Command.h"
#include "Weapon.h"
#include <cstring>
#include "control/core/LeaseTask.h"
#include "task/RetreatTask.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/TerrainManager.h"
#include "setup/SetupManager.h"
#include "spring/SpringMap.h"
#include "spring/SpringUnit.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitWDef.h"
#include "CircuitAI.h"
#include "util/math/Geometry.h"
#include "util/Utils.h"
#include "Log.h"

namespace circuit {
using springai::AIFloat3;
using commander::Point;
static Point P(const AIFloat3& p) { return {p.x,p.z}; }

bool CCommanderController::HealthRetreat(CCircuitUnit* unit) const {
    if(!Handles(unit)) return false;
    const State* found=states.Find(unit->GetId());
    Bind bound(this,found?found->preset:0);
    const float threshold=commander::RetreatHealth(ActualDecoy(unit->GetCircuitDef()),
        cfg->safety.healthRetreat,cfg->safety.decoyHealthRetreat);
    return commander::HealthWithdrawal(unit->GetHealthPercent(),threshold,found && found->retreat.health);
}

bool CCommanderController::T3Exempt(CCircuitUnit* unit,const State& s,int frame) const {
    // Owner 2026-11-06: under the doctrine a T3 is shot in reach (Doctrine, before
    // every withdrawal) or approached by its 2-second rule; nothing else is exempt.
    if(DoctrineOn(unit)) return false;
    if(s.t3.target>=0) return true; // an engaged T3 plan: approach, angle, shot
    if(unit->GetUnit()->GetPos().y<0.f) return false; // no submerged D-gun
    const float reach=unit->GetDGunRange()+cfg->combat.maxApproach;
    const Point here=P(unit->GetPos(frame));
    for(const auto& c:contacts)
        if(c.t3 && !c.friendly && c.targetable && commander::Length(c.pos-here)<=reach+c.radius)
            return unit->IsDGunReady(frame,ai->GetEconomyManager()->GetEnergyCur()-std::max(0.f,reserve));
    return false;
}

bool CCommanderController::HealthControl(CCircuitUnit* unit,State& s,int frame) {
    const bool decoy=ActualDecoy(unit->GetCircuitDef());
    const float threshold=commander::RetreatHealth(decoy,cfg->safety.healthRetreat,cfg->safety.decoyHealthRetreat);
    // Owner 2026-11-01: retreat under health_retreat (30%) until health_recover (70%).
    const float recover=decoy?cfg->safety.decoyHealthRecover
        :cfg->safety.healthRecover>0?cfg->safety.healthRecover:cfg->combat.recover;
    if(commander::HealthRecovered(unit->GetHealthPercent(),threshold,recover)) {
        if(s.retreat.health) ai->LOG("[CommanderSafety] unit=%i action=health_recovered hp=%.3f",unit->GetId(),unit->GetHealthPercent());
        s.retreat.health=false;s.retreat.healthGoal={-1,0,-1};s.retreat.healthShotUntil=-1;return false;
    }
    if(!HealthRetreat(unit)) return false;
    // Priority 1 is a D-gun on a nearby T3 (the T3 plan and its immediate shot
    // run after this); priority 2 is this retreat, over every other owner.
    if(!decoy && T3Exempt(unit,s,frame)) {
        if(frame>=s.lastLog+60) { s.lastLog=frame; ai->LOG("[CommanderSafety] unit=%i action=low_health_t3_dgun hp=%.3f target=%i",
            unit->GetId(),unit->GetHealthPercent(),s.t3.target); }
        return false;
    }
    const auto pos=unit->GetPos(frame);
    auto* def=unit->GetCircuitDef();
    const float window=decoy?0.f:cfg->safety.healthShotSeconds;
    const bool recentDamage=s.lastDamage>=0 && frame-s.lastDamage<FRAMES_PER_SEC;
    // An actual cloak and a clear in-range T3 shot are required. Never hand a
    // low-health exception to the general jammer controller (which can chase
    // heavy T2s). One finite aiming window per retreat; no lease renewal loop.
    if(!s.retreat.health && window>0 && !recentDamage && unit->GetUnit()->IsCloaked()
        && RetreatCloakFunded(unit) && CloakSafe(unit,P(pos),P(pos),window)
        && Exposure(P(pos),P(pos),window,pos.y,true,0.f)<unit->GetUnit()->GetHealth()*.1f
        && (s.retreat.healthShotUntil<0 || frame<s.retreat.healthShotUntil)) {
        const float range=unit->GetDGunRange()-12.f;
        const float speed=std::max(1.f,def->GetDGunDef()->GetDef()->GetProjectileSpeed()*30.f);
        const float width=std::min(24.f,std::max(4.f,def->GetDGunDef()->GetAoe()*.25f));
        for(const auto& c:contacts) {
            if(!c.t3 || c.friendly || c.blocker || !c.targetable || (c.reserved && c.id!=s.target)) continue;
            const auto lead=c.pos+c.velocity*(commander::Length(c.pos-P(pos))/speed);
            auto line=commander::ScoreLine(contacts,P(pos),lead-P(pos),range,speed,width,
                cfg->combat.killReward,cfg->combat.friendlyMargin,c.id);
            if(!line.requiredHit || line.blocked || unit->GetDGunReloadFrame()>frame+int(window*FRAMES_PER_SEC)) continue;
            auto* task=dynamic_cast<CLeaseTask*>(unit->GetTask());
            if(!task) {
                task=ai->GetBuilderManager()->EnqueueLease(this,nullptr);
                ai->GetBuilderManager()->AssignTask(unit,task);
                if(unit->GetTask()!=task) {ai->GetBuilderManager()->AbortTask(task);break;}
            }
            if(s.retreat.healthShotUntil<0) {
                s.retreat.healthShotUntil=frame+int(window*FRAMES_PER_SEC);
                TRY_UNIT(ai,unit,unit->CmdStop();)
                s.route.clear();s.deployed=false;
                ai->LOG("[CommanderSafety] unit=%i action=cloaked_t3_wait target=%i",unit->GetId(),c.id);
            }
            Conceal(unit,s,true);
            s.budget=def->GetDGunDef()->GetCostE();
            // Keep the current shot lease until it fires; every next tick still
            // checks cloak, damage and the finite deadline above.
            if(s.pending>=0 && unit->GetDGunReloadFrame()<=frame) return true;
            if(unit->IsDGunReady(frame,ai->GetEconomyManager()->GetEnergyCur()-std::max(0.f,reserve))) {
                line.target=c.id;
                if(!Fire(unit,s,line,frame)) break; // shared blast/friendly-fire admission
            }
            return true;
        }
    }
    if(!s.retreat.health) ai->LOG("[CommanderSafety] unit=%i action=health_retreat hp=%.3f frame=%i",
        unit->GetId(),unit->GetHealthPercent(),frame);
    s.retreat.health=true;s.budget=0;s.fundingBudget=0;s.pending=-1;s.leaseUntil=0;
    s.deployed=false;s.work.task=nullptr;s.work.reach=0;
    if(!RetreatDrives(s,frame)) s.route.clear();
    ai->GetAllyTeam()->GetCommanderShots().Release(ai->GetTeamId(),unit->GetId());
    EndT3(unit,s,frame,"low_health");
    auto* battle=ai->GetBattle();
    const bool threatened=recentDamage || Exposure(P(pos),P(pos),cfg->combat.escapeSeconds,pos.y)>0;
    // At most eight endpoint/path assessments per second while escaping.
    // Prefer visible rearward lane space; never query hidden enemy positions.
    // Keep a safe reached station rather than continuously walking to base.
    // Owner 2026-11-01 (Mescaline, team 14): a calm commander no longer parks at
    // a local station at 5-38% health; with nothing shooting or in reach it walks
    // to the closest haven (factory nanos and base repairers) until recovered.
    // Owner 2026-12-29: a started shared retreat is walked to its end before the
    // calm walk to a haven takes over (goal swaps between the two, Nov 13).
    AIFloat3 shared;
    const bool walking=RetreatPlanLive(s,frame) && pos.SqDistance2D(s.plan.goal)>SQUARE(64.f);
    if((threatened || walking) && SharedRetreat(unit,s,"health",frame,shared)) {
        s.retreat.healthGoal=shared; s.retreat.healthPlan=frame;
    } else if(!threatened && frame>=s.retreat.healthPlan+FRAMES_PER_SEC) {
        s.retreat.healthPlan=frame;
        AIFloat3 haven=ai->GetFactoryManager()->GetClosestHaven(unit);
        if(!geom::is_valid(haven)) haven=ai->GetSetupManager()->GetBasePos();
        if(s.retreat.healthGoal.SqDistance2D(haven)>SQUARE(200.f)) {
            haven.y=ai->GetMap()->GetElevationAt(haven.x,haven.z);
            s.retreat.healthGoal=haven;
            ai->LOG("[CommanderSafety] unit=%i retreat_haven=%.0f,%.0f hp=%.3f",unit->GetId(),haven.x,haven.z,unit->GetHealthPercent());
        }
    } else if(frame>=s.retreat.healthPlan+FRAMES_PER_SEC && (s.retreat.healthGoal.x<0
        || threatened
        || !battle->InLos(s.retreat.healthGoal)
        || Exposure(P(s.retreat.healthGoal),P(s.retreat.healthGoal),cfg->combat.escapeSeconds,s.retreat.healthGoal.y)>0)) {
        s.retreat.healthPlan=frame;
        const bool lane=battle->GetFrontLaneLength()>0;
        const float own=lane?battle->GetFrontLaneProgress(pos):0;
        const auto rear=lane?battle->GetFrontLanePoint(std::max(0.f,own-cfg->safety.cloakRetreatDistance))
            :ai->GetSetupManager()->GetBasePos();
        Point away=commander::Normal(P(rear)-P(pos));
        if(commander::Length(away)<.1f) away={0,-1};
        float best=1e30f;
        for(int i=0;i<8;++i) {
            const float angle=i*.785398163f;
            const Point direction{away.x*std::cos(angle)-away.z*std::sin(angle),
                away.x*std::sin(angle)+away.z*std::cos(angle)};
            const float step=std::min(cfg->safety.cloakRetreatDistance,std::max(128.f,def->GetLosRadius()*.65f));
            const Point end=P(pos)+direction*step;
            AIFloat3 at(end.x,0,end.z);
            if(!OnMap(at)) continue;
            at.y=ai->GetMap()->GetElevationAt(at.x,at.z);
            if(!ai->GetTerrainManager()->CanReachAt(unit,at,64.f)) continue;
            const float risk=Exposure(P(pos),P(at),cfg->combat.escapeSeconds,pos.y)
                +4.f*Exposure(P(at),P(at),cfg->combat.escapeSeconds,at.y);
            int fog=0;
            for(int sample=0;sample<8;++sample) {
                const float a=sample*.785398163f;
                AIFloat3 probe(at.x+std::cos(a)*step,at.y,at.z+std::sin(a)*step);
                if(OnMap(probe) && !battle->InLos(probe)) ++fog;
            }
            // Visibility dominates equal-exposure choices; progress and lane
            // distance break ties so withdrawing does not become lane hopping.
            const float score=risk*10000.f+(battle->InLos(at)?0.f:100000.f)+fog*1000.f
                +(KeepOutAt(end)?50000.f:0.f) // never retreat into laser tower range
                +(lane?std::max(0.f,battle->GetFrontLaneProgress(at)-own)*100.f
                    +battle->GetFrontLaneDistance(at):0.f)+commander::Length(P(at)-P(rear));
            if(score<best) {best=score;s.retreat.healthGoal=at;}
        }
        if(s.retreat.healthGoal.x>=0) ai->LOG("[CommanderSafety] unit=%i retreat_goal=%.0f,%.0f visible=%i",
            unit->GetId(),s.retreat.healthGoal.x,s.retreat.healthGoal.z,int(battle->InLos(s.retreat.healthGoal)));
    }
    if(unit->GetTask()->GetType()!=IUnitTask::Type::RETREAT)
        ai->GetBuilderManager()->AssignTask(unit,ai->GetBuilderManager()->EnqueueRetreat());
    if(RetreatDrives(s,frame) && pos.SqDistance2D(s.plan.goal)>SQUARE(32.f)) Move(unit,s,RetreatLeg(s,s.plan.goal),frame,true);
    return true;
}

// ---------------------------------------------------------------------------
// Owner 2026-11-06 retreat doctrine. Runs right after Observe, ahead of the
// energy latch, the priority D-gun, the health retreat, the keep-out
// withdrawal, the jammer engagement and the T3 plan:
//  1. Cloak: a retreat cloaks while the bank keeps a moving cloak running for
//     doctrine_cloak_runway (5) seconds at present income; an active doctrine
//     cloak stays on down to doctrine_cloak_keep (1) s. Fire is held while
//     cloaked, so lasers never decloak it (air, spam).
//  2. Fire it cannot answer (a shooter out of LOS, a visible one beyond laser
//     reach + doctrine_ranged_margin, or aircraft): retreat cloaked, held
//     doctrine_hit_hold (3) s after the last such hit.
//  3. A visible mobile enemy of tier >= doctrine_outrange_tier (2) outranging
//     the laser, the commander inside its reach (+ doctrine_t3_margin) and the
//     enemy beyond D-gun reach + doctrine_t3_close seconds of walking: retreat.
//  4. T3: approached only when D-gun reach is at most doctrine_t3_close (2) s
//     away (its own closing speed counts; never one walking away). After a T3
//     shot the commander retreats until its cloak is back (bounded by
//     doctrine_recloak_seconds), then may take the next one. A T3 whose reach
//     covers the commander is retreated from, unless the commander stands
//     cloaked and undetected, unhit, and every such T3 is walking toward it
//     (it waits for the 2-second window instead).
//  5. Spam: from doctrine_spam_minutes (10), doctrine_spam_count (5) or more
//     spam units (anti-spam names, or T1 armed ground units costing at most
//     doctrine_spam_cost) within doctrine_spam_range (2) x laser reach: retreat
//     to the nearest active friendly jammer and stand still cloaked, fire held.
//  A retreat that cannot fund its cloak D-guns any enemy that walks into D-gun
//  reach (the shared Fire/ScoreLine aim) and keeps walking after the shot
//  (queued move). One that can (owner 2026-12-29, doctrine_retreat_hold_fire)
//  shoots only a T3, or enemies in reach that would kill it within
//  doctrine_lethal_seconds (5): every shot blocks the cloak for 128 frames.
//  doctrine_hold_drop_aim (1): clear the target a held weapon keeps firing at.
// Cost: one pass over the local contacts (already observed) per tick, cached
// matchup/laser-range lookups; goal search (8 reachability probes, or one pass
// over friendly units for jammers in spam mode) at most once a second.
// ---------------------------------------------------------------------------
namespace {
constexpr const char* SPAM_NAMES[]={"corak","armpw","leggob","armflash","corgator","leghades","armflea","corfav","armfav"};
}

bool CCommanderController::DoctrineOn(CCircuitUnit* unit) const {
    return cfg->doctrine.doctrine>0 && unit && !ActualDecoy(unit->GetCircuitDef());
}

float CCommanderController::LaserRange(CCircuitDef* def) {
    auto found=laserRanges.find(def->GetId());
    if(found!=laserRanges.end()) return found->second;
    float range=0;
    const auto& cap=ai->GetMilitaryManager()->GetRangedWorld()->CapabilitiesFor(def);
    for(const auto& w:cap.weapons) if(w.def!=def->GetDGunDef() && !w.damage.empty()) range=std::max(range,w.range);
    if(range<=0) range=def->GetMaxRange(CCircuitDef::RangeType::LAND);
    return laserRanges.emplace(def->GetId(),range).first->second;
}

bool CCommanderController::IsSpam(CCircuitDef* def,const commander::Contact& c) {
    if(!spamResolved) {
        spamResolved=true;
        for(const char* name:SPAM_NAMES) if(auto* d=ai->GetCircuitDef(name)) spamDefs.insert(d->GetId());
    }
    if(c.friendly || c.blocker || !def->IsMobile() || def->IsAbleToFly() || def->IsRoleComm()) return false;
    if(spamDefs.count(def->GetId())) return true;
    return c.combatTier==1 && def->GetCostM()<=cfg->doctrine.spamCost;
}

float CCommanderController::CloakRunway(CCircuitUnit* unit,bool moving) const {
    const auto& cap=ai->GetMilitaryManager()->GetRangedWorld()->CapabilitiesFor(unit->GetCircuitDef());
    if(!cap.cloak) return 0.f;
    auto* economy=ai->GetEconomyManager();
    // A running cloak is already in the team's pull: counted again, it halved the
    // runway the moment the cloak came on. Its present upkeep is given back.
    float running=0.f;
    if(unit->GetUnit()->IsCloaked()) {
        float raw[3]={0,0,0};
        ai->GetUnitAPI()->GetVelocity(unit->GetId(),raw);
        running=std::sqrt(raw[0]*raw[0]+raw[2]*raw[2])*FRAMES_PER_SEC>10.f?cap.cloakMoving:cap.cloakCost;
    }
    return commander::retreatcloak::Runway(economy->GetEnergyCur(),economy->GetAvgEnergyIncome(),
        economy->GetEnergyPull(),moving?cap.cloakMoving:cap.cloakCost,running);
}

bool CCommanderController::CloakAllowed(CCircuitUnit* unit,const State& s,bool moving) const {
    if(!unit->GetCircuitDef()->IsAbleToCloak()) return false;
    // A cloak another owner (posture, engagement) already runs is kept, not re-earned.
    const bool on=s.doctrine.cloak || (cfg->doctrine.retreatRule>0 && unit->GetUnit()->IsCloaked());
    return commander::retreatcloak::Allowed(CloakRunway(unit,moving),on,cfg->doctrine.cloakRunway,cfg->doctrine.cloakKeep);
}

bool CCommanderController::CarryCloak(CCircuitUnit* unit,const State& s) const {
    return RetreatRule(unit) && s.doctrine.cloak && !s.doctrine.active && !s.keep.active
        && (s.retreat.energy || s.retreat.health || s.fallback.active);
}

float CCommanderController::ReachDps(CCircuitUnit* unit,const commander::Contact& c,Point here) {
    if(c.friendly) return 0.f;
    auto* enemy=ai->GetEnemyInfo(c.id);
    auto* ed=enemy?enemy->GetCircuitDef():nullptr;
    if(!ed) return 0.f;
    auto* def=unit->GetCircuitDef();
    const auto& m=MatchupFor(ed,def);
    return m.range>0 && commander::Length(c.pos-here)<=m.range+def->GetRadius()?m.dps:0.f;
}

bool CCommanderController::LethalInReach(CCircuitUnit* unit,Point here,float range) {
    // Hidden, only what stands in D-gun reach counts: a shot gives the cloak away.
    // Visible, everything that can hit it does (Nuclear Winter 17:18: one enemy in
    // D-gun reach and four more shooting; the shot stayed held until it died).
    const bool seen=!unit->GetUnit()->IsCloaked();
    float dps=0.f;
    for(const auto& c:contacts)
        if(!c.friendly && !c.blocker && (seen || commander::Length(c.pos-here)<=range+c.radius*.5f)) dps+=ReachDps(unit,c,here);
    return commander::retreatcloak::Lethal(unit->GetUnit()->GetHealth(),dps,cfg->doctrine.lethalSeconds);
}

// Hold fire stops new targets only: the engine's weapon keeps shooting the target
// it already has while that stays in range, and each shot blocks the cloak for
// 128 frames (Nuclear Winter 17:18: 9 laser shots in the 4 s after the order, the
// commander died visible with 4,400 E). Only STOP clears a weapon's target, so a
// hiding retreat gets STOP and the walk it already had, in one tick. That still
// costs about 12 elmos of walking (177 holds in four test games), so only with an
// enemy in weapon range when the hold starts, or once the main weapon fired on.
void CCommanderController::DropHeldAim(CCircuitUnit* unit,State& s,int frame) {
    auto& d=s.doctrine;
    if(unit->GetRequestedFireState()!=CCircuitDef::FireType::HOLD || !d.cloak) { d.aimDropped=false; return; }
    if(cfg->doctrine.holdDropAim<=0 || !RetreatRule(unit)) return;
    const auto* current=unit->GetTask();
    if(!(d.active || s.keep.active || s.fallback.active || s.retreat.energy || s.retreat.health
        || (current && current->GetType()==IUnitTask::Type::RETREAT))) return;
    // Never cancel a D-gun shot on its way.
    if(unit->IsMicroBlocked() || s.pending>=0 || unit->GetDGunAct() || s.retreat.healthShotUntil>=0 || frame<d.shot+45) return;
    if(d.aimDropped) {
        auto* gun=unit->GetMainWeapon();
        if(frame<d.aimDrop+45 || !gun || gun->GetReloadFrame()<=frame) return;
    } else {
        // Nothing in weapon range: no target to clear, and hold fire takes no new one.
        const auto* def=unit->GetCircuitDef();
        const float reach=std::max(def->GetMaxRange(CCircuitDef::RangeType::LAND),def->GetMaxRange(CCircuitDef::RangeType::AIR))+64.f;
        if(ai->GetCallback()->GetEnemyUnitIdsIn(unit->GetPos(frame),reach,false).empty()) { d.aimDropped=true; d.aimDrop=frame; return; }
    }
    // The walk to give back: this controller's own newest order (perhaps still on
    // its way), else the one the engine runs. None: standing or working, leave it.
    std::vector<routecommand::Command> walk;
    if(!s.route.empty() && (frame<s.anyMoveSent+45 || ai->GetUnitAPI()->HasRouteIntent(unit->GetId(),s.route,frame))) walk=s.route;
    else {
        float x,z;
        if(!ai->GetUnitAPI()->HeadMove(unit->GetId(),x,z)) return;
        walk={{CMD_MOVE,0,frame+20*FRAMES_PER_SEC,x,ai->GetMap()->GetElevationAt(x,z),z}};
    }
    for(const auto& c:walk) if(c.id!=CMD_MOVE) return;
    TRY_UNIT(ai,unit,
        unit->CmdStop();
        for(size_t i=0;i<walk.size();++i)
            unit->CmdMoveTo(AIFloat3(walk[i].x,walk[i].y,walk[i].z),i?UNIT_COMMAND_OPTION_SHIFT_KEY:0,walk[i].timeout);
    )
    if(d.aimDropped) ai->LOG("[CommanderDoctrine] unit=%i action=aim_dropped_again frame=%i",unit->GetId(),frame);
    d.aimDropped=true; d.aimDrop=frame;
}

bool CCommanderController::DoctrineCloak(CCircuitUnit* unit,State& s,bool moving) {
    auto& d=s.doctrine;
    const float runway=unit->GetCircuitDef()->IsAbleToCloak()?CloakRunway(unit,moving):0.f;
    const bool want=CloakAllowed(unit,s,moving);
    if(want!=d.cloak)
        ai->LOG("[CommanderDoctrine] unit=%i cloak=%i runway=%.1fs moving=%i bank=%.0f",
            unit->GetId(),int(want),std::min(runway,999.f),int(moving),ai->GetEconomyManager()->GetEnergyCur());
    d.cloak=want;
    // Owner 2026-11-23 (Smolders, unit 14540 vs a Titan): compare with BAR's own
    // request flag, not s.conceal.requested. The posture had just cleared
    // wantcloak ("T3: plan owns the cloak") when the approach task was created
    // with requested=IsCloaked() (still true for a few frames), so CloakFrom
    // never re-sent the cloak: the commander walked into the Titan and fled with
    // wantcloak=0 and 48k energy banked. One rules-param read per doctrine tick.
    writer.Cloak(unit,want,want?"doctrine":"doctrine_unfunded");
    s.conceal.requested=want;
    return want;
}

bool CCommanderController::DoctrineShot(CCircuitUnit* unit,State& s,int frame,bool t3Only,const AIFloat3* after,bool held) {
    const AIFloat3 pos=unit->GetPos(frame);
    if(pos.y<0.f) return false; // BAR D-guns do not fire submerged
    auto* def=unit->GetCircuitDef();
    const float bank=ai->GetEconomyManager()->GetEnergyCur();
    const float range=unit->GetDGunRange()-12;
    // Owner 2026-12-04 (Ascendancy, legcom 12670 beside Titan 14214): a T3 in
    // D-gun reach that is not shot says why, at most once a second, so the
    // next miss is visible in the infolog. O(local contacts), only on a miss.
    const auto t3Miss=[&](const char* why) {
        if(frame<s.doctrine.logNext) return;
        for(const auto& c:contacts) {
            if(c.friendly || c.blocker || !c.t3) continue;
            const float distance=commander::Length(c.pos-P(pos));
            if(distance>range+c.radius*.5f) continue;
            s.doctrine.logNext=frame+FRAMES_PER_SEC;
            ai->LOG("[CommanderDoctrine] unit=%i action=t3_no_shot target=%i why=%s distance=%.0f range=%.0f energy=%.0f reload=%i targetable=%i reserved=%i frame=%i",
                unit->GetId(),c.id,why,distance,range,bank,std::max(0,unit->GetDGunReloadFrame()-frame),int(c.targetable),int(c.reserved),frame);
            return;
        }
    };
    if(!unit->IsDGunReady(frame,bank)) { t3Miss("not_ready"); return false; } // actual bank: the shot outranks reserves
    const float speed=std::max(1.f,def->GetDGunDef()->GetDef()->GetProjectileSpeed()*30.f);
    const float width=std::min(24.f,std::max(4.f,def->GetDGunDef()->GetAoe()*.25f));
    commander::Line best; const commander::Contact* target=nullptr;
    float bestScore=-1e30f; const char* t3Why="not_scored";
    // Owner 2026-12-29: a retreat that can hide keeps hidden. Of 123 D-gun shots
    // while retreating (20 live games) 6 were at a T3 and 70 at units under 100
    // metal, and the 4.3 s without a cloak after them cost most of the health
    // lost on retreats. Exception: what stands in reach would kill it first.
    const bool lethal=held && LethalInReach(unit,P(pos),range);
    const auto view=ViewShot(unit,s,frame);
    for(const auto& c:contacts) {
        if(c.friendly || c.blocker || !c.targetable || c.reserved) continue;
        if(t3Only && !c.t3 && !(lethal && ReachDps(unit,c,P(pos))>0)) {
            if(held && frame>=s.doctrine.heldLog && commander::Length(c.pos-P(pos))<=range) {
                s.doctrine.heldLog=frame+FRAMES_PER_SEC;
                ai->LOG("[CommanderDoctrine] unit=%i action=dgun_held target=%i cost=%.0f hp=%.2f cloaked=%i frame=%i",
                    unit->GetId(),c.id,c.cost,unit->GetHealthPercent(),int(unit->GetUnit()->IsCloaked()),frame);
            }
            continue;
        }
        auto* enemy=ai->GetEnemyInfo(c.id);
        auto* ed=enemy?enemy->GetCircuitDef():nullptr;
        if(!ed || !ed->IsMobile()) continue; // pursuers, not structures
        const float distance=commander::Length(c.pos-P(pos));
        if(distance>range+c.radius*.5f || std::abs(c.height-std::max(0.f,pos.y))>range*.5f) continue;
        // Owner 2026-12-30, on a retreat: in range now and still when the shot leaves;
        // both sides where they will be then (else view = now). Same worth, same vetoes.
        const auto& at=(*view.contacts)[&c-contacts.data()];
        if(view.retreat && !commander::retreatshot::InReach(at,view.origin,range)) { if(c.t3) t3Why="leaving_reach"; continue; }
        const Point lead=at.pos+at.velocity*(commander::Length(at.pos-view.origin)/speed);
        if(commander::Length(lead-view.origin)<.5f) continue;
        auto line=commander::ScoreLine(*view.contacts,view.origin,lead-view.origin,range,speed,width,
            cfg->combat.killReward,cfg->combat.friendlyMargin,c.id);
        // A T3 is worth friendly losses in the lane (the priority D-gun rule);
        // anything else is not. Owner 2026-12-04: ScoreLine returns at the
        // first friendly in the lane without scoring any enemy, so a blocked
        // line never had requiredHit and this exemption was dead since
        // 2026-11-06: a commander held or retreating beside a Titan with its
        // own escorts or army in the lane never fired (Ascendancy, legcom
        // 12670 and Titan 14214). The T3 lane is the PriorityDGun lane: aimed
        // through the target's lead, friendly losses accepted, only a friendly
        // commander in it vetoes (checked below).
        if(c.t3 && line.blocked) {
            line=commander::Line{};
            line.direction=commander::Normal(lead-view.origin);
            line.value=c.cost; line.target=c.id; line.requiredHit=true;
        }
        if(!line.requiredHit || (line.blocked && !c.t3)) { if(c.t3) t3Why="no_hit"; continue; }
        if(view.retreat) line.aim=commander::retreatshot::Aim(view.origin,lead,range);
        bool commanderInLane=false;
        for(const auto& f:*view.contacts) {
            if(!f.friendly || !f.blocker) continue;
            const float along=commander::Dot(f.pos-view.origin,line.direction);
            const Point dd=f.pos+f.velocity*(std::max(0.f,along)/speed)-view.origin;
            if(commander::Dot(dd,line.direction)>=0 && commander::Intersects(dd,line.direction,range,f.radius+width+cfg->combat.friendlyMargin)) {
                commanderInLane=true; break;
            }
        }
        if(commanderInLane) { if(c.t3) t3Why="commander_in_lane"; continue; }
        // T3 first, then the most metal the lane kills, then the nearest.
        const float score=(c.t3?1e6f:0.f)+line.value+c.cost*.1f-distance*.01f;
        if(score>bestScore) { bestScore=score; best=line; best.target=c.id; best.requiredHit=true; target=&c; }
    }
    if(!target) { t3Miss(t3Why); return false; }
    auto* task=dynamic_cast<CLeaseTask*>(unit->GetTask());
    if(!task) {
        task=ai->GetBuilderManager()->EnqueueLease(this,unit->GetTask());
        ai->GetBuilderManager()->AssignTask(unit,task);
        if(unit->GetTask()!=task) { ai->GetBuilderManager()->AbortTask(task); t3Miss("task_refused"); return false; }
        s.started=frame; s.conceal.requested=unit->GetUnit()->IsCloaked(); s.failed=0; ++operation;
        writer.MoveState(unit,CCircuitDef::MoveType::HOLD_POS,"doctrine");
    }
    if(task->GetAssignees().size()!=1 || !task->GetAssignees().count(unit) || unit->GetDGunAct()) { t3Miss("task_busy"); return false; }
    const bool t3=target->t3; const int id=target->id; const float cost=target->cost;
    if(!Fire(unit,s,best,frame,false,false,true)) { t3Miss("fire_refused"); return false; }
    auto& d=s.doctrine;
    d.shot=frame; d.shotTarget=id;
    if(t3) d.recloakUntil=frame+int(cfg->doctrine.recloakSeconds*FRAMES_PER_SEC);
    d.shotCloakUntil=frame+int(cfg->doctrine.t3CloakWait*FRAMES_PER_SEC);
    // Keep walking once the shot is away: the move waits behind the D-gun order.
    if(after && OnMap(*after) && after->SqDistance2D(pos)>SQUARE(32.f)) {
        TRY_UNIT(ai,unit,unit->CmdMoveTo(*after,UNIT_COMMAND_OPTION_SHIFT_KEY,frame+20*FRAMES_PER_SEC);)
    }
    ai->LOG("[CommanderDoctrine] unit=%i action=dgun target=%i t3=%i cost=%.0f retreating=%i reason=%s t3_only=%i lethal=%i cloaked=%i frame=%i",
        unit->GetId(),id,int(t3),cost,int(after!=nullptr),d.active?d.reason:"none",int(t3Only),int(lethal),int(unit->GetUnit()->IsCloaked()),frame);
    return true;
}

AIFloat3 CCommanderController::DoctrineGoal(CCircuitUnit* unit,State& s,const AIFloat3& pos,Point threat,bool spam,int frame) {
    const Point here=P(pos);
    const AIFloat3 home=ai->GetSetupManager()->GetBasePos();
    auto* battle=ai->GetBattle();
    const bool lane=battle->GetFrontLaneLength()>0;
    const AIFloat3 rear=lane?battle->GetFrontLanePoint(std::max(0.f,battle->GetFrontLaneProgress(pos)-cfg->doctrine.step)):home;
    Point away=threat.x>=0?commander::Normal(here-threat):Point{};
    if(commander::Length(away)<.1f) away=commander::Normal(P(rear)-here);
    if(commander::Length(away)<.1f) away=commander::Normal(P(home)-here);
    if(commander::Length(away)<.1f) away={0,-1};
    if(spam && cfg->doctrine.jammerSearch>0) {
        // The nearest live friendly jammer, not one on the spam's side of us.
        InitJammerRadii();
        float bestScore=1e30f; AIFloat3 best{-1,0,-1};
        for(const auto& [id,ally]:ai->GetFriendlyUnits()) {
            auto* fd=ally?ally->GetCircuitDef():nullptr;
            if(!fd || size_t(fd->GetId())>=jammerRadii.size() || jammerRadii[fd->GetId()]<=0) continue;
            if(ally->GetUnit()->IsBeingBuilt() || !ai->GetUnitAPI()->IsActiveSensor(id)) continue;
            const AIFloat3 at=ally->GetPos(frame);
            if(!OnMap(at)) continue;
            const float distance=commander::Length(P(at)-here);
            if(distance>cfg->doctrine.jammerSearch) continue;
            const float toward=threat.x>=0?commander::Dot(P(at)-here,commander::Normal(threat-here)):0.f;
            const float score=distance+2.f*std::max(0.f,toward);
            if(score<bestScore) {
                // Stand inside the disc, on the home side of the jammer.
                Point inside=P(at)+commander::Normal(P(home)-P(at))*std::min(100.f,jammerRadii[fd->GetId()]*.3f);
                AIFloat3 goal(inside.x,0,inside.z);
                CTerrainManager::CorrectPosition(goal);
                goal.y=ai->GetMap()->GetElevationAt(goal.x,goal.z);
                if(!ai->GetTerrainManager()->CanReachAt(unit,goal,64.f)) continue;
                bestScore=score; best=goal;
            }
        }
        if(best.x>=0) return best;
    }
    const Point toRear=commander::Normal(P(rear)-here);
    AIFloat3 best=home; float bestScore=1e30f;
    for(int i=0;i<8;++i) {
        const float angle=float((i+1)/2)*.785398163f*(i%2?1.f:-1.f);
        const Point direction{away.x*std::cos(angle)-away.z*std::sin(angle),away.x*std::sin(angle)+away.z*std::cos(angle)};
        const Point end=here+direction*cfg->doctrine.step;
        AIFloat3 at(end.x,0,end.z);
        if(!OnMap(at)) continue;
        at.y=ai->GetMap()->GetElevationAt(at.x,at.z);
        if(!ai->GetTerrainManager()->CanReachAt(unit,at,64.f)) continue;
        // Away from the threat first, then toward the rear; never into a keep-out disc.
        const float score=(KeepOutAt(end)?10000.f:0.f)+float(i)*100.f-commander::Dot(direction,toRear)*80.f
            +Exposure(end,end,cfg->combat.escapeSeconds,at.y);
        if(score<bestScore) { bestScore=score; best=at; }
    }
    (void)s;
    return best;
}

bool CCommanderController::Doctrine(CCircuitUnit* unit,State& s,int frame) {
    auto& d=s.doctrine;
    auto* current=unit->GetTask();
    auto* task=dynamic_cast<CLeaseTask*>(current);
    const auto release=[&](const char* why,bool resume) {
        if(!d.active) return false;
        ai->LOG("[CommanderDoctrine] unit=%i action=end reason=%s was=%s frame=%i",unit->GetId(),why,d.reason,frame);
        d.active=false; d.holding=false; d.goal={-1,0,-1}; d.reason="";
        if(!resume || !task) return false;
        if(!CarryCloak(unit,s)) { d.cloak=false; Conceal(unit,s,false); }
        Transition(unit,s,Mode::SUPPORT,frame); task->Resume(unit);
        return true;
    };
    if(!DoctrineOn(unit) || current==nullptr) return release("off",false);
    // Another owner's pending D-gun (priority, T3, ordinary): never cancel it.
    if(s.pending>=0 && d.shot<0) return false;
    // Our pending shot: WeaponFired clears pending on dispatch.
    if(d.shot>=0) {
        if(s.pending<0 || unit->GetDGunReloadFrame()>frame) {
            if(s.pending>=0) { s.fired=frame; s.pending=-1; }
            d.shot=-1;
        } else if(frame-s.pending>s.shotWindow) {
            ai->LOG("[CommanderDoctrine] unit=%i action=dgun_timeout target=%i frame=%i",unit->GetId(),d.shotTarget,frame);
            s.pending=-1; s.leaseUntil=0; d.shot=-1;
            ai->GetAllyTeam()->GetCommanderShots().Release(ai->GetTeamId(),unit->GetId());
        } else return true;
    }
    auto* def=unit->GetCircuitDef();
    const auto& cap=ai->GetMilitaryManager()->GetRangedWorld()->CapabilitiesFor(def);
    const AIFloat3 pos=unit->GetPos(frame);
    const Point here=P(pos);
    const bool dry=pos.y>=0.f;
    const float range=unit->GetDGunRange()-12;
    const float speed=std::max(1.f,cap.speed);
    const float laser=LaserRange(def);
    const int hold=int(cfg->doctrine.hitHold*FRAMES_PER_SEC);
    const bool unseen=frame-d.unseenHit<hold;
    const bool ranged=frame-d.rangedHit<hold;
    // Owner 2026-12-02: drone fire does not pull a commander off a drone AA tower
    // (round 5 fixture: the doctrine's air_fire retreat took it away the frame the
    // tower was ordered, and the tower never started). Other aircraft still do.
    const bool air=frame-d.airHit<hold
        && !(d.airDrone && ai->GetMilitaryManager()->IsDroneAATask(unit->GetTask()));
    const bool spamOn=frame>=int(cfg->doctrine.spamMinutes*60.f*FRAMES_PER_SEC);
    // Hysteresis: an active retreat ends this much farther out than it starts.
    const float exitSlack=d.active?300.f:0.f;
    const float spamReach=cfg->doctrine.spamRange*laser;
    Point threatSum{}; float threatWeight=0;
    const auto addThreat=[&](Point p,float w) { threatSum=threatSum+p*w; threatWeight+=w; };
    int spam=0; bool spamClose=false; bool outranged=false;
    bool t3Danger=false,t3Receding=false;
    float gunsHere=0; // enemy guns that reach here within retreat_plan_pressure_slack
    const bool planOn=RetreatPlanOn(unit,frame) && cfg->retreat.pressure>0;
    const bool outgunnedNow=d.active && std::strcmp(d.reason,"outgunned")==0;
    const commander::Contact* approach=nullptr; float approachTime=1e9f;
    // Owner 2026-11-06 (regression t3-behemoth): a T3 walking into our base is
    // closed on cloaked from doctrine_base_approach; the 2 s rule governs elsewhere.
    const AIFloat3 basePos=ai->GetSetupManager()->GetBasePos();
    const commander::Contact* baseT3=nullptr; float baseDistance=1e9f;
    for(const auto& c:contacts) {
        if(c.friendly) {
            if(planOn && (c.cost>0 || c.blocker) && commander::Length(c.pos-here)<cfg->retreat.pressureAllies) gunsHere-=1.f;
            continue;
        }
        auto* enemy=ai->GetEnemyInfo(c.id);
        auto* ed=enemy?enemy->GetCircuitDef():nullptr;
        if(!ed) continue;
        const float distance=commander::Length(c.pos-here);
        if(planOn && !ed->IsAbleToFly()) {
            const float reach=MatchupFor(ed,def).range;
            if(reach>0 && distance<reach+def->GetRadius()+cfg->retreat.pressureSlack+(outgunnedNow?100.f:0.f)) gunsHere+=1.f;
        }
        if(spamOn && distance<=spamReach && IsSpam(ed,c)) {
            ++spam; addThreat(c.pos,1.f);
            if(distance<=range+c.radius+100.f) spamClose=true;
        }
        if(!ed->IsMobile() || ed->IsAbleToFly() || c.blocker) continue;
        const auto& m=MatchupFor(ed,def);
        if(c.t3) {
            const Point toward=commander::Normal(here-c.pos);
            const float closing=commander::Dot(c.velocity,toward);
            const float gap=distance-(range+c.radius*.5f);
            if(gap>0 && c.targetable && dry && closing>=-5.f) {
                const float t=gap/(speed+std::max(0.f,closing));
                if(t<=cfg->doctrine.t3Close && t<approachTime) { approach=&c; approachTime=t; }
            }
            const Point toBase=P(basePos)-c.pos;
            if(gap>0 && c.targetable && dry && cfg->doctrine.baseApproach>0 && distance<=cfg->doctrine.baseApproach
                && (commander::Length(toBase)<=cfg->doctrine.baseRadius || pos.SqDistance2D(basePos)<=SQUARE(cfg->doctrine.baseRadius))
                && commander::Dot(c.velocity,commander::Normal(toBase))>=-5.f && distance<baseDistance) {
                baseT3=&c; baseDistance=distance;
            }
            if(m.range>0 && distance<=m.range+def->GetRadius()+cfg->doctrine.t3Margin+exitSlack) {
                t3Danger=true; addThreat(c.pos,4.f);
                if(closing<5.f) t3Receding=true; // stopped or walking away: no ambush to wait for
            }
        } else if(c.combatTier>=int(cfg->doctrine.outrangeTier) && m.range>laser+cfg->doctrine.rangedMargin
            && distance<=m.range+def->GetRadius()+cfg->doctrine.t3Margin+exitSlack
            && distance>range+c.radius*.5f+speed*cfg->doctrine.t3Close) {
            outranged=true; addThreat(c.pos,2.f);
        }
    }
    if(spam>=int(cfg->doctrine.spamCount)) d.spamUntil=frame+int(cfg->doctrine.spamHold*FRAMES_PER_SEC);
    const bool spamActive=spamOn && frame<d.spamUntil;
    if((unseen || ranged || air) && d.hitFrom.x>=0) addThreat(P(d.hitFrom),2.f);
    const bool cloaked=unit->GetUnit()->IsCloaked();
    const bool afterT3Shot=frame<d.recloakUntil && !cloaked;
    const bool health=HealthRetreat(unit);
    // Owner 2026-12-29: leave before the first hit when the local odds are gone
    // (8 of the 12 Scylla deaths were readable this way before any damage).
    // Not at home, not hidden, not while a T3 shot is owed.
    bool outgunned=false;
    if(planOn) {
        const bool pressed=gunsHere>=cfg->retreat.pressure-(outgunnedNow?1.f:0.f)
            && pos.SqDistance2D(basePos)>SQUARE(700.f);
        if(!pressed) s.plan.pressedSince=-1;
        else if(s.plan.pressedSince<0) s.plan.pressedSince=frame;
        outgunned=pressed && (outgunnedNow || (!cloaked && !health && !T3Exempt(unit,s,frame)
            && frame-s.plan.pressedSince>=int(cfg->retreat.pressureSeconds*FRAMES_PER_SEC)));
    }
    const char* reason=spamActive?"spam":unseen?"unseen_fire":ranged?"ranged_fire":air?"air_fire"
        :outranged?"outranged":afterT3Shot?"t3_recloak":t3Danger?"t3_reach":outgunned?"outgunned":nullptr;
    const AIFloat3* after=d.goal.x>=0?&d.goal:health && s.retreat.healthGoal.x>=0?&s.retreat.healthGoal:nullptr;
    // Owner 2026-11-23 (Smolders, unit 14540 vs a Titan): every D-gun shot
    // decloaks the commander and BAR's unit_cloak.lua then blocks the recloak
    // for 128 frames, so three shots at 30-metal units kept it visible all the
    // way into the Titan and through its health retreat. With a T3 approached,
    // closing or in reach and the bank funding the cloak, the doctrine D-gun
    // takes T3s only. Cost: CloakRunway (three economy reads) only when a T3 is near.
    const bool approachLatched=d.active && std::strcmp(d.reason,"t3_approach")==0 && frame<d.approachUntil;
    const bool t3Near=approachLatched || approach!=nullptr || baseT3!=nullptr || t3Danger;
    const bool cloakFunded=t3Near && CloakAllowed(unit,s,true);
    const bool retreating=reason || health;
    const bool held=cfg->doctrine.retreatHoldFire>0 && retreating && (cloakFunded || CloakAllowed(unit,s,true));
    // Owner 2026-12-30: every retreat D-guns what is in range, an energy, tower or porc
    // retreat as well, not only the ones this doctrine started.
    const bool leaving=retreating || Leaving(unit,s,frame);
    if(leaving) s.leaving=frame;
    const bool t3OnlyShot=!(retreating || (leaving && cfg->doctrine.retreatShot>0)) || held
        || (cfg->doctrine.t3OnlyShots>0 && cloakFunded);
    const AIFloat3* walk=reason?after:health?after:nullptr; AIFloat3 leg;
    if(!walk && leaving && cfg->doctrine.retreatShot>0 && RetreatPlanLive(s,frame)) { leg=RetreatLeg(s,s.plan.goal); walk=&leg; }
    // 1. A T3 in D-gun reach always; while retreating (or at low health) any
    //    enemy in reach when the cloak cannot be funded, else only a T3 or what
    //    is about to kill the commander. The walk resumes behind the shot.
    if(dry && DoctrineShot(unit,s,frame,t3OnlyShot,walk,held)) return true;
    // A low-health commander keeps its own retreat (HealthControl), now cloaked.
    if(health) return release("health_retreat",false);
    // 2. The T3 two-second rule: close only when reach is that near, never on
    //    unseen or air fire, spam, or before the cloak is back after a T3 shot.
    // Base defence walks in visible when the bank cannot fund the cloak (the
    // old priority approach did; 5931a5c9 waited for 5 s of cloak and lost).
    bool homeDefence=false;
    // Owner 2026-12-30: a T3 that stood in reach during this retreat and left is not gone after.
    if(!leaving) s.reached.clear();
    else for(const auto& c:contacts)
        if(c.t3 && !c.friendly && commander::retreatshot::InReach(c,here,range)
            && s.reached.size()<16 && std::find(s.reached.begin(),s.reached.end(),c.id)==s.reached.end()) s.reached.push_back(c.id);
    if(approach && LeftReach(unit,s,*approach,frame)) approach=nullptr;
    if(baseT3 && LeftReach(unit,s,*baseT3,frame)) baseT3=nullptr;
    if(!approach && baseT3) {
        approach=baseT3; approachTime=std::min(3.f,baseDistance/speed); homeDefence=true;
    }
    // A started approach is kept on its target until the shot, the target is
    // gone or 8 s pass; one tick's gate miss no longer releases it (5931a5c9).
    const bool latched=approachLatched;
    if(latched && (!approach || approach->id!=d.approachTarget)) {
        for(const auto& c:contacts) if(c.id==d.approachTarget && !c.friendly && c.targetable) {
            const float gap=commander::Length(c.pos-here)-(range+c.radius*.5f);
            if(gap>0 && !LeftReach(unit,s,c,frame)) { approach=&c; approachTime=std::min(3.f,gap/speed); homeDefence=true; }
            break;
        }
    }
    // Owner 2026-11-23: after any doctrine D-gun a funded commander waits for its
    // cloak (bounded by doctrine_t3_cloak_wait) before starting a new T3
    // approach away from home; inside the T3's reach the t3_reach retreat or
    // cloaked hold below runs meanwhile. A started approach keeps going.
    const bool afterShot=!cloaked && frame<d.shotCloakUntil && cloakFunded && !latched && !homeDefence;
    // At home the T3 is usually the unseen shooter itself: only spam, air and the recloak wait block it.
    if(approach && !spamActive && (homeDefence || !unseen) && !air && !afterT3Shot && !afterShot
        && (latched || unit->IsDGunReady(frame,ai->GetEconomyManager()->GetEnergyCur()))) {
        const Point lead=approach->pos+approach->velocity*approachTime;
        const Point station=lead+commander::Normal(here-lead)*std::max(0.f,range-40.f);
        AIFloat3 goal(station.x,0,station.z);
        goal.y=ai->GetMap()->GetElevationAt(goal.x,goal.z);
        if(goal.y<0 || !OnMap(goal) || !ai->GetTerrainManager()->CanReachAt(unit,goal,64)) {
            goal=AIFloat3(approach->pos.x,0,approach->pos.z); goal.y=ai->GetMap()->GetElevationAt(goal.x,goal.z);
        }
        if(goal.y>=0 && OnMap(goal) && ai->GetTerrainManager()->CanReachAt(unit,goal,64)) {
            if(!task) {
                task=ai->GetBuilderManager()->EnqueueLease(this,current);
                ai->GetBuilderManager()->AssignTask(unit,task);
                if(unit->GetTask()!=task) { ai->GetBuilderManager()->AbortTask(task); return false; }
                s.started=frame; s.conceal.requested=cloaked; s.failed=0; ++operation;
                writer.MoveState(unit,CCircuitDef::MoveType::HOLD_POS,"doctrine");
                TRY_UNIT(ai,unit,unit->CmdStop();)
            }
            if(!d.active || std::strcmp(d.reason,"t3_approach")!=0)
                ai->LOG("[CommanderDoctrine] unit=%i action=t3_approach target=%i seconds=%.1f distance=%.0f cloaked=%i funded=%i frame=%i",
                    unit->GetId(),approach->id,approachTime,commander::Length(approach->pos-here),int(cloaked),int(cloakFunded),frame);
            if(!latched || d.approachTarget!=approach->id) { d.approachTarget=approach->id; d.approachUntil=frame+8*FRAMES_PER_SEC; }
            d.active=true; d.reason="t3_approach"; d.holding=false; d.goal={-1,0,-1};
            EndT3(unit,s,frame,"doctrine");
            const bool cloak=DoctrineCloak(unit,s,true);
            writer.FireState(unit,CCircuitDef::FireType::HOLD,"doctrine_t3");
            (void)cloak;
            Transition(unit,s,Mode::APPROACH,frame);
            Move(unit,s,goal,frame);
            return true;
        }
    }
    // A retreat runs at least doctrine_hit_hold seconds once started (Glitters
    // 1d52d5cd: outranged then clear 3 frames later, 8 starts a minute).
    if(!reason && d.active && std::strcmp(d.reason,"t3_approach")!=0 && frame-d.since<hold) reason=d.reason;
    // Owner 2026-12-29: the rule ended, the pursuers did not: walk on to the goal.
    if(!reason && (d.active || frame-s.plan.used>=6) && !s.retreat.energy && !FallbackActive(s,frame)
        && RetreatUnfinished(unit,s,frame)) reason="finish";
    if(!reason) return release("clear",true);
    // 3. Retreat (or stand still cloaked).
    if(!task) {
        // Drop the work that held us here; the ladder offers new work later.
        const bool walking=RetreatWalking(unit,s,frame);
        task=ai->GetBuilderManager()->EnqueueLease(this,nullptr);
        ai->GetBuilderManager()->AssignTask(unit,task);
        if(unit->GetTask()!=task) { ai->GetBuilderManager()->AbortTask(task); return false; }
        s.started=frame; s.conceal.requested=cloaked; ++operation;
        if(!walking) { TRY_UNIT(ai,unit,unit->CmdStop();) s.route.clear(); }
    }
    if(!d.active || std::strcmp(d.reason,reason)!=0) {
        ai->LOG("[CommanderDoctrine] unit=%i action=retreat reason=%s spam=%i hp=%.2f x=%.0f z=%.0f frame=%i",
            unit->GetId(),reason,spam,unit->GetHealthPercent(),pos.x,pos.z,frame);
        if(!d.active) { d.goal={-1,0,-1}; d.since=frame; }
        d.goalPlan=-10000;
    }
    d.active=true; d.reason=reason;
    s.budget=0; s.fundingBudget=0; s.deployed=false;
    EndT3(unit,s,frame,"doctrine");
    const bool damaged=s.lastDamage>=0 && frame-s.lastDamage<FRAMES_PER_SEC;
    const Point threat=threatWeight>0?threatSum*(1.f/threatWeight):Point{-1,-1};
    // Stand still cloaked: spam inside jammer cover (until one closes to D-gun
    // reach), or an undetected cloaked ambush of a T3 walking in.
    bool still=false;
    if(spamActive && !spamClose && d.goal.x>=0 && pos.SqDistance2D(d.goal)<SQUARE(96.f)) still=true;
    if(std::strcmp(reason,"t3_reach")==0 && cloaked && !damaged && !t3Receding
        && CloakSafe(unit,here,here,1.f)) still=true;
    const bool cloak=DoctrineCloak(unit,s,!still);
    // Fire held while cloaked (no decloak), and always against spam and aircraft.
    writer.FireState(unit,cloak || spamActive || air?CCircuitDef::FireType::HOLD:CCircuitDef::FireType::RETURN,"doctrine");
    if(still) {
        Transition(unit,s,Mode::ASSESS,frame);
        if(!d.holding) {
            d.holding=true; s.route.clear();
            TRY_UNIT(ai,unit,unit->CmdStop();)
            ai->LOG("[CommanderDoctrine] unit=%i action=hold reason=%s cloak=%i frame=%i",unit->GetId(),reason,int(cloak),frame);
        }
        return true;
    }
    d.holding=false;
    Transition(unit,s,Mode::ESCAPE,frame);
    // Spam close to D-gun reach at the jammer: step away instead of waiting.
    // Owner 2026-12-29: nor turned back to a jammer 1,200 elmos away while the
    // planned walk is unfinished and pursued (Scylla test game, 20004).
    const bool toJammer=spamActive && !spamClose && !RetreatUnfinished(unit,s,frame);
    AIFloat3 shared;
    if(!toJammer && SharedRetreat(unit,s,reason,frame,shared)) { d.goal=shared; d.goalPlan=frame; }
    else if(frame>=d.goalPlan+FRAMES_PER_SEC && (d.goal.x<0 || (!toJammer && pos.SqDistance2D(d.goal)<SQUARE(64.f))
        || KeepOutAt(P(d.goal)) || (spamClose && pos.SqDistance2D(d.goal)<SQUARE(96.f)))) {
        d.goalPlan=frame;
        d.goal=DoctrineGoal(unit,s,pos,threat,toJammer,frame);
    }
    if(d.goal.SqDistance2D(pos)>SQUARE(32.f)) Move(unit,s,RetreatLeg(s,d.goal),frame,true);
    return true;
}
}
