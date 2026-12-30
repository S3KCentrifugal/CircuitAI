#include "control/unit/commander/CommanderController.h"
#include "module/BuilderManager.h"
#include "module/MilitaryManager.h"
#include "task/fighter/RangedWorld.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/CircuitDef.h"
#include "spring/SpringCallback.h"
#include "AISCommands.h"
#include "task/UnitTask.h"
#include "terrain/TerrainManager.h"
#include "setup/SetupManager.h"
#include "spring/SpringMap.h"
#include "spring/SpringUnit.h"
#include "unit/CircuitUnit.h"
#include "CircuitAI.h"
#include "util/math/Geometry.h"
#include "util/Utils.h"
#include "Log.h"
#include <cstring>
#include <unordered_set>

// Owner 2026-12-29 (Scylla, 12 early middle-lane commander deaths): one shared,
// terrain-aware retreat goal for the five retreat owners (doctrine, energy,
// health, keep-out, fallback). Each of them used to pick one of eight straight
// headings on its own: the engine's real walk round a cliff led back past the
// enemy, the goal lay farther from home in 23% of retreats, and owners replaced
// each other's goals every second (15 swaps in 18 s, Nov 13).
//  - One goal: held until reached (and hit there) or covered by an enemy gun.
//  - The walk is priced on the terrain sectors with every known gun moved along
//    its velocity, so crossing in front of an advancing column is expensive.
//  - WHERE only. When to cloak (DoctrineCloak, Conceal, RetreatConceal) and what
//    to D-gun on the way (DoctrineShot, Fallback's ScoreLine) are unchanged and
//    stay with their owners.
//  - Work inside the reach of the guns it fled is refused for
//    retreat_plan_resume seconds, so the old order does not walk it back.
//  - Hit and not moving for a second (3 s when not hit): the move is sent again.
//  - A change of owner does not stop the walk, energy and health retreats are
//    walked along the plan too, and a pursued commander walks on to its goal.
// Kernel and its cost: CommanderRetreatPlan.h, commander_retreat_plan_test.
// Here: one local enemy and one local friendly query plus <=57x57 sector reads,
// at most once a second per retreating commander (16 AIs: 16/s worst case, zero
// while nobody retreats).
namespace circuit {
using springai::AIFloat3;
using commander::Point;
static Point P(const AIFloat3& p) { return {p.x,p.z}; }
namespace {
constexpr float ARRIVED=64.f;            // elmos from the goal
constexpr float CORNER=112.f;            // the next corner is ordered this far before one
constexpr float HOME_RADIUS=700.f;       // as the keep-out rules: the base is the cover
constexpr int LIVE_FRAMES=45;            // an owner asked for the goal this recently
constexpr int STALE_FRAMES=5*FRAMES_PER_SEC;
constexpr float TURRET_WEIGHT=1.6f;
constexpr float PURSUIT_SLACK=400.f;     // a moving gun this close to reaching us is after us
constexpr float CLOSING_SECONDS=3.f;
constexpr float UNKNOWN_RANGE=450.f;     // as Observe: a radar dot of unknown type
}

bool CCommanderController::RetreatPlanOn(CCircuitUnit* unit,int frame) const {
    const auto& r=cfg->retreat;
    return r.plan>0 && unit && !ActualDecoy(unit->GetCircuitDef())
        && (r.minutes<=0 || frame<int(r.minutes*60.f*FRAMES_PER_SEC));
}

bool CCommanderController::RetreatPlanLive(const State& s,int frame) const {
    return s.plan.goal.x>=0 && frame-s.plan.used<=LIVE_FRAMES;
}

// An energy or health retreat whose goal is the shared one: the controller
// walks it. CRetreatTask's own threat path took its first step towards the
// raiders and stood there (Dec 29 test game r3, 14658: 5 s, 1,500 hp).
bool CCommanderController::RetreatDrives(const State& s,int frame) const {
    return RetreatPlanLive(s,frame) && ((s.retreat.energy && s.retreat.energyGoal==s.plan.goal)
        || (s.retreat.health && s.retreat.healthGoal==s.plan.goal));
}
bool CCommanderController::RetreatDriven(CCircuitUnit* unit) const {
    const State* s=unit?states.Find(unit->GetId()):nullptr;
    return s && RetreatDrives(*s,ai->GetLastFrame());
}
// The live order is already the walk to the shared goal: a new owner need not stop it.
bool CCommanderController::RetreatWalking(CCircuitUnit* unit,const State& s,int frame) const {
    return RetreatPlanLive(s,frame) && !s.route.empty() && s.goal==RetreatLeg(s,s.plan.goal)
        && ai->GetUnitAPI()->HasRouteIntent(unit->GetId(),s.route,frame);
}
// The rule that started the retreat has ended with pursuers still on the
// commander: it stopped, went back to work and was caught (r3, 11762 and
// 14443). It walks on, at most retreat_plan_finish seconds past the last rule.
bool CCommanderController::RetreatUnfinished(CCircuitUnit* unit,const State& s,int frame) const {
    const auto& p=s.plan;
    if(cfg->retreat.finish<=0 || !RetreatPlanOn(unit,frame) || !RetreatPlanLive(s,frame)
        || frame-p.trigger>int(cfg->retreat.finish*FRAMES_PER_SEC)) return false;
    const AIFloat3 pos=unit->GetPos(frame);
    if(pos.SqDistance2D(ai->GetSetupManager()->GetBasePos())<SQUARE(HOME_RADIUS)) return false;
    const commander::retreat::Weights w;
    return pos.SqDistance2D(p.goal)<SQUARE(ARRIVED)
        ?commander::retreat::Closing(p.guns,P(pos),CLOSING_SECONDS,w)
        :commander::retreat::Pursued(p.guns,P(pos),PURSUIT_SLACK,CLOSING_SECONDS,w);
}

// Enemy guns and armed allies the planner may know: LOS contacts as they are, a
// radar contact with its last known type or a cautious default, and keep-out
// discs (scouted towers and porc no longer in sight).
void CCommanderController::ObserveRetreat(CCircuitUnit* unit,State& s,const AIFloat3& pos,int frame) {
    auto* def=unit->GetCircuitDef();
    auto* api=ai->GetUnitAPI();
    const float radius=def->GetRadius();
    const float reach=cfg->retreat.search+400.f;
    auto& guns=s.plan.guns; guns.clear(); retreatAllies.clear();
    std::unordered_set<int> seen;
    const auto& enemies=ai->GetCallback()->GetEnemyUnitIdsIn(pos,reach,false);
    for(int id:enemies) {
        auto* enemy=ai->GetEnemyInfo(id);
        if(!enemy) continue;
        const auto data=enemy->GetData()->GetData();
        if(data.losStatus & (SEnemyData::HIDDEN|SEnemyData::NEUTRAL|SEnemyData::DEAD|SEnemyData::DYING)) continue;
        auto* ed=enemy->GetCircuitDef();
        if(ed && ed->IsAbleToFly()) continue; // aircraft cannot be outwalked
        const bool los=enemy->IsInLOS();
        float range=UNKNOWN_RANGE;
        if(ed) {
            range=MatchupFor(ed,def).range;
            // Super-long statics cover the whole map: no spot would qualify.
            if(range<=0 || (!ed->IsMobile() && range>cfg->safety.porcMaxRange)) continue;
        } else if(los) continue;
        if(los && enemy->GetUnit()->IsBeingBuilt()) continue;
        AIFloat3 at=enemy->GetPos(); Point velocity{};
        if(los) {
            float raw[3]={NAN,NAN,NAN}; api->GetPosition(id,raw); at=AIFloat3(raw[0],raw[1],raw[2]);
            if(!OnMap(at)) continue;
            api->GetVelocity(id,raw); velocity={raw[0]*FRAMES_PER_SEC,raw[2]*FRAMES_PER_SEC};
        } else if(!OnMap(at)) continue;
        seen.insert(id);
        guns.push_back({P(at),velocity,range+radius,1.f});
    }
    const bool home=pos.SqDistance2D(ai->GetSetupManager()->GetBasePos())<SQUARE(HOME_RADIUS);
    for(const auto& z:keepOut) {
        if((!z.tower && z.until<frame) || (z.heavy && home) || (z.id>=0 && seen.count(z.id))) continue;
        guns.push_back({z.center,{},z.radius,1.f});
    }
    const auto& friends=ai->GetCallback()->GetFriendlyUnitIdsIn(pos,cfg->retreat.search+450.f,false);
    for(int id:friends) {
        if(id==unit->GetId()) continue;
        auto* fd=ai->GetCircuitDefSafe(ai->GetCallback()->Unit_GetDefId(id));
        if(!fd || !fd->IsAttacker() || fd->IsAbleToFly() || api->GetCombatHealth(id)<=0) continue;
        float raw[3]={NAN,NAN,NAN}; api->GetPosition(id,raw);
        if(!OnMap(AIFloat3(raw[0],raw[1],raw[2]))) continue;
        retreatAllies.push_back({{raw[0],raw[2]},fd->IsMobile()?1.f:TURRET_WEIGHT});
    }
}

bool CCommanderController::RetreatCovered(const State& s,Point at,bool home) const {
    commander::retreat::Weights now; now.skirt=0;
    return commander::retreat::Cover(s.plan.guns,at,0,now)>0 || KeepOutAt(at,0,!home)!=nullptr;
}

bool CCommanderController::SharedRetreat(CCircuitUnit* unit,State& s,const char* owner,int frame,AIFloat3& goal) {
    if(!RetreatPlanOn(unit,frame)) return false;
    auto& p=s.plan;
    const AIFloat3 pos=unit->GetPos(frame);
    const bool home=pos.SqDistance2D(ai->GetSetupManager()->GetBasePos())<SQUARE(HOME_RADIUS);
    if(frame-p.used>STALE_FRAMES) p.goal={-1,0,-1};
    p.used=frame;
    if(std::strcmp(owner,"finish")!=0) p.trigger=frame;
    // The guns are looked at again once a second; between looks the goal stands.
    if(frame<p.planned+FRAMES_PER_SEC) { goal=p.goal; return p.goal.x>=0; }
    p.planned=frame;
    ObserveRetreat(unit,s,pos,frame);
    const bool hit=s.lastDamage>=0 && frame-s.lastDamage<FRAMES_PER_SEC;
    const char* why="start";
    if(p.goal.x>=0) {
        const bool arrived=pos.SqDistance2D(p.goal)<SQUARE(ARRIVED);
        if(RetreatCovered(s,P(p.goal),home)) why="covered";
        else if(arrived && hit) why="hit_there";
        // Leave before the pursuers arrive, not once they shoot.
        else if(arrived && !home && commander::retreat::Closing(s.plan.guns,P(pos),CLOSING_SECONDS,{})) why="closing";
        else { goal=p.goal; return true; }
    }
    // The terrain window round the commander, from its own movement area.
    auto* area=unit->GetArea();
    if(!area || !area->mobileType) { p.goal={-1,0,-1}; return false; }
    auto* terrain=ai->GetTerrainManager();
    commander::retreat::Grid grid;
    grid.cell=float(terrain->GetConvertStoP());
    const int span=int(std::ceil(cfg->retreat.search/grid.cell));
    const int cx=int(pos.x/grid.cell),cz=int(pos.z/grid.cell);
    const int xs=terrain->GetSectorXSize(),zs=terrain->GetSectorZSize();
    grid.x0=std::max(0,cx-span); grid.z0=std::max(0,cz-span);
    grid.w=std::min(xs,cx+span+1)-grid.x0; grid.h=std::min(zs,cz+span+1)-grid.z0;
    if(grid.w<=0 || grid.h<=0) { p.goal={-1,0,-1}; return false; }
    grid.cost.assign(size_t(grid.w)*grid.h,0.f);
    const auto& sectors=area->mobileType->sector;
    const float steep=std::max(.01f,area->mobileType->maxSlope);
    for(int z=0;z<grid.h;++z) for(int x=0;x<grid.w;++x) {
        const auto& sector=sectors[size_t(grid.z0+z)*xs+grid.x0+x];
        if(sector.area!=area) continue;
        // A commander slows uphill; the steepest walkable sector costs half as much again.
        grid.cost[size_t(z)*grid.w+x]=1.f+.5f*(sector.S?std::clamp(sector.S->maxSlope/steep,0.f,1.f):0.f);
    }
    commander::retreat::Weights w;
    w.home=cfg->retreat.home; w.homeMax=cfg->retreat.homeMax; w.ally=cfg->retreat.ally; w.danger=cfg->retreat.danger;
    w.search=cfg->retreat.search; w.lead=cfg->retreat.lead; w.skirt=cfg->retreat.skirt;
    const float speed=ai->GetMilitaryManager()->GetRangedWorld()->CapabilitiesFor(unit->GetCircuitDef()).speed;
    const auto plan=commander::retreat::Choose(grid,P(pos),P(ai->GetSetupManager()->GetBasePos()),p.guns,retreatAllies,speed,w);
    if(!plan.found) {
        // Every spot in reach is covered: the owner's own eight headings decide.
        p.goal={-1,0,-1}; p.route.clear();
        if(frame>=p.logNext) {
            p.logNext=frame+5*FRAMES_PER_SEC;
            ai->LOG("[CommanderRetreat] unit=%i owner=%s action=no_goal guns=%i x=%.0f z=%.0f frame=%i",
                unit->GetId(),owner,int(p.guns.size()),pos.x,pos.z,frame);
        }
        return false;
    }
    p.goal=AIFloat3(plan.goal.x,0,plan.goal.z);
    p.goal.y=ai->GetMap()->GetElevationAt(p.goal.x,p.goal.z);
    p.route=plan.route; p.leg=0; p.moved=frame; p.movedPos=pos;
    const Point base=P(ai->GetSetupManager()->GetBasePos());
    ai->LOG("[CommanderRetreat] unit=%i owner=%s action=goal why=%s from=%.0f,%.0f goal=%.0f,%.0f walk=%.0f line=%.0f danger=%.0f gap=%.0f allies=%.1f home=%.0f guns=%i corners=%i hp=%.2f cloaked=%i frame=%i",
        unit->GetId(),owner,why,pos.x,pos.z,p.goal.x,p.goal.z,plan.walk,pos.distance2D(p.goal),plan.danger,
        std::min(plan.gap,9999.f),plan.allies,commander::Length(P(pos)-base)-commander::Length(plan.goal-base),
        int(p.guns.size()),int(p.route.size()),unit->GetHealthPercent(),int(unit->GetUnit()->IsCloaked()),frame);
    goal=p.goal;
    return true;
}

// The corner to walk to now. Without it the engine takes the shortest way to the
// goal, which on a cliff map can be the one past the enemy.
AIFloat3 CCommanderController::RetreatLeg(const State& s,const AIFloat3& goal) const {
    const auto& p=s.plan;
    if(p.goal.x<0 || p.route.empty() || p.goal.SqDistance2D(goal)>1.f || p.leg+1>=p.route.size()) return goal;
    AIFloat3 at(p.route[p.leg].x,0,p.route[p.leg].z);
    at.y=ai->GetMap()->GetElevationAt(at.x,at.z);
    return at;
}

// Every tick (3 frames), O(corners): next corner, and the stand-still rule.
void CCommanderController::AdvanceRetreat(CCircuitUnit* unit,State& s,const AIFloat3& pos,int frame) {
    auto& p=s.plan;
    if(p.goal.x<0) return;
    // Also while its owner has not asked for a moment and still walks to it (a
    // spam retreat stood 20 s on a corner it had reached, Dec 29 test game).
    while(p.leg+1<p.route.size() && commander::Length(p.route[p.leg]-P(pos))<CORNER) ++p.leg;
    if(!RetreatPlanLive(s,frame)) return;
    if(pos.SqDistance2D(p.movedPos)>SQUARE(12.f)) { p.movedPos=pos; p.moved=frame; return; }
    const bool hit=s.lastDamage>=0 && frame-s.lastDamage<FRAMES_PER_SEC;
    if(frame-p.moved<(hit?FRAMES_PER_SEC+6:3*FRAMES_PER_SEC) || s.pending>=0 || s.doctrine.holding
        || pos.SqDistance2D(p.goal)<SQUARE(ARRIVED)) return;
    p.moved=frame;
    // The order was lost, or a finished route holds the retreat task (Dec 26,
    // AI 13: 12 s under fire without a move). Forget it; the owner sends again.
    s.route.clear(); s.moveSent=-10000; s.moveResends=0;
    auto* task=unit->GetTask();
    const bool native=task && task->GetType()==IUnitTask::Type::RETREAT && !RetreatDrives(s,frame);
    ai->LOG("[CommanderRetreat] unit=%i action=resend native=%i x=%.0f z=%.0f goal=%.0f,%.0f hp=%.2f frame=%i",
        unit->GetId(),int(native),pos.x,pos.z,p.goal.x,p.goal.z,unit->GetHealthPercent(),frame);
    if(native) {
        const AIFloat3 leg=RetreatLeg(s,p.goal);
        s.anyMoveSent=frame;
        TRY_UNIT(ai,unit,unit->CmdMoveTo(leg,0,frame+10*FRAMES_PER_SEC);)
    }
}

// Rule 5: the site is in reach of the guns the last retreat ran from.
bool CCommanderController::RetreatSiteBlocked(CCircuitUnit* unit,const AIFloat3& site) const {
    if(!unit || !geom::is_valid(site)) return false;
    const State* s=states.Find(unit->GetId());
    const int frame=ai->GetLastFrame();
    if(!s || s->plan.guns.empty() || cfg->retreat.resume<=0 || !RetreatPlanOn(unit,frame)
        || frame-s->plan.used>int(cfg->retreat.resume*FRAMES_PER_SEC)) return false;
    if(site.SqDistance2D(ai->GetSetupManager()->GetBasePos())<SQUARE(HOME_RADIUS)) return false; // the base is defended
    commander::retreat::Weights now; now.skirt=0;
    return commander::retreat::Cover(s->plan.guns,P(site),0,now)>0;
}
}
