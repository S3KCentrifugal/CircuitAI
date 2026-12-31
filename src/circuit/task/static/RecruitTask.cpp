/*
 * RecruitTask.cpp
 *
 *  Created on: Sep 11, 2014
 *      Author: rlcevg
 */

#include "task/static/RecruitTask.h"
#include "module/EconomyManager.h"
#include "module/FactoryManager.h"
#include "terrain/TerrainManager.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitDef.h"
#include "unit/action/DGunAction.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include "spring/SpringUnit.h"

#include "AISCommands.h"

#include <algorithm>

namespace circuit {

using namespace springai;

CRecruitTask::CRecruitTask(ITaskModule* mgr, Priority priority,
						   CCircuitDef* buildDef, const AIFloat3& position,
						   RecruitType type, float radius)
		: IBuilderTask(mgr, priority, buildDef, position, Type::FACTORY, BuildType::RECRUIT, {0.f, 0.f}, 0.f, -1)
		, recruitType(type)
		, sqradius(radius * radius)
{
}

CRecruitTask::~CRecruitTask()
{
}

bool CRecruitTask::CanAssignTo(CCircuitUnit* unit) const
{
	if (!unit->IsProductionEnabled()) return false;
	// D-216: completion temporarily clears target while engine repeat continues.
	// A nearby idle lab must not adopt that live pump's task in this window:
	// one target pointer and one script owner cannot represent two factories.
	// Ordinary recruitment retains its existing assignment semantics.
	if (repeat && !units.empty() && units.find(unit) == units.end()) return false;
	return (target == nullptr) && unit->GetCircuitDef()->CanBuild(buildDef) &&
		   (position.SqDistance2D(unit->GetPos(manager->GetCircuit()->GetLastFrame())) <= sqradius);
}

void CRecruitTask::AssignTo(CCircuitUnit* unit)
{
	IUnitTask::AssignTo(unit);

	CCircuitAI* circuit = manager->GetCircuit();
	ShowAssignee(unit);
	if (!geom::is_valid(position)) {
		position = unit->GetPos(circuit->GetLastFrame());
	}

	if (unit->HasDGun()) {
		unit->PushDGunAct(new CDGunAction(unit, unit->GetDGunRange()));
	}
}

void CRecruitTask::Start(CCircuitUnit* unit)
{
	Execute(unit);
}

void CRecruitTask::Update()
{
	if (units.empty()) {
		return;
	}

	CCircuitAI* circuit = manager->GetCircuit();
	CEconomyManager* economyMgr = circuit->GetEconomyManager();
	CheckAhead();
	if (IsDead() || units.empty()) return;

	const bool isEnergyEmpty = economyMgr->IsEnergyEmpty();
	for (CCircuitUnit* unit : units) {
		TRY_UNIT(circuit, unit,
			unit->CmdWait(isEnergyEmpty || unit->IsSpendingPaused());
		)
	}
	if (isEnergyEmpty) {
		return;
	}

	// A script-admitted urgent product keeps its declared resource priority.
    // Energy-empty safety above remains authoritative; ordinary recruits are unchanged.
    bool hasMetal = preservePriority || economyMgr->GetAvgMetalIncome() * 2.0f > economyMgr->GetMetalPull();
	if (State::DISENGAGE == state) {
		if (hasMetal) {
			state = State::ROAM;  // Not wait
			for (CCircuitUnit* unit : units) {
				TRY_UNIT(circuit, unit,
					unit->CmdPriority(ClampPriority());
					unit->CmdBARPriority(ClampPriority());
				)
			}
		}
	} else {
		if (!hasMetal) {
			state = State::DISENGAGE;  // Wait
			for (CCircuitUnit* unit : units) {
				TRY_UNIT(circuit, unit,
					unit->CmdPriority(0);
					unit->CmdBARPriority(0);
				)
			}
		}
	}
}

void CRecruitTask::Finish()
{
	CCircuitAI* circuit = manager->GetCircuit();
	const int buildDelay = circuit->GetEconomyManager()->GetBuildDelay();
	// The engine consumes a naturally completed single build itself. Removing
	// it here emits a second idle callback while the replacement is in flight,
	// and can cancel that replacement when it has the same negative UnitDef ID.
	// Retain only the verified single-product queue; repeats, cancellations,
	// unexpected queues and difficulty pauses keep their original cleanup.
	// A lag-repeat gantry (owner, 2026-10-26) keeps the engine's repeated copy too:
	// it is the fallback product until the AI's next order arrives.
	const bool lagRepeat = units.size() == 1 && (*units.begin())->IsLagRepeat();
	// Owner, 2026-12-30: so do the look-ahead copies; the next order decides about them.
	const bool queueAhead = units.size() == 1 && (*units.begin())->IsQueueAhead();
	bool naturalCompletion = (completionRefill || lagRepeat || queueAhead) && !repeat && buildDelay <= 0
		&& target != nullptr && target->IsFinished() && units.size() == 1;
	if (naturalCompletion && !queueAhead) {
		const int id = (*units.begin())->GetId();
		auto* api = circuit->GetUnitAPI();
		const int count = api->GetCMDQueueSize(id);
		naturalCompletion = count == 0 || (count == 1 && api->GetCMD(id) == -buildDef->GetId());
	}
	if (naturalCompletion) {
		SetTarget(nullptr);
		if (queueAhead) {
			std::vector<int>& plan = (*units.begin())->QueuePlan();
			if (!plan.empty() && (plan.front() == buildDef->GetId())) plan.erase(plan.begin());
		}
	} else Cancel();

	if (buildDelay > 0) {
		// NOTE: force-stop as there could be bug present that queues more than 1 unit
		IUnitTask* task = circuit->GetFactoryManager()->Enqueue(TaskS::Wait(true, buildDelay));
		decltype(units) tmpUnits = units;
		for (CCircuitUnit* unit : tmpUnits) {
			manager->AssignTask(unit, task);
		}
	}
}

void CRecruitTask::Cancel()
{
	if (target != nullptr) {
		SetTarget(nullptr);
	}

	CCircuitAI* circuit = manager->GetCircuit();
	CUnitAPI* unitAPI = circuit->GetUnitAPI();
	for (CCircuitUnit* unit : units) {
		// Clear build-queue
		if (repeat) {
			TRY_UNIT(circuit, unit, unit->GetUnit()->SetRepeat(false);)
		}
		if (unit->IsQueueAhead()) {
			static_cast<CFactoryManager*>(manager)->ClearQueueAhead(unit);
			continue;
		}
		int cmdSize = unitAPI->GetCMDQueueSize(unit->GetId());
		std::vector<float> params;
		params.reserve(cmdSize);
		for (int commandIdx = 0; commandIdx < cmdSize; ++commandIdx) {
			int cmdId = unitAPI->GetCMD(unit->GetId(), commandIdx);
			if (cmdId < 0) {
				params.push_back(cmdId);
			}
		}
		TRY_UNIT(circuit, unit,
			unit->CmdRemove(std::move(params), UNIT_COMMAND_OPTION_ALT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
		)
	}
}

bool CRecruitTask::Execute(CCircuitUnit* unit)
{
	if (!unit->IsProductionEnabled()) return false;
	executors.insert(unit);

	CCircuitAI* circuit = manager->GetCircuit();
	TRY_UNIT(circuit, unit,
		unit->CmdPriority(ClampPriority());
		unit->CmdBARPriority(ClampPriority());
	)
	const int frame = circuit->GetLastFrame();

	if (unit->GetCircuitDef()->IsHub()) {
		AIFloat3 pos = unit->GetPos(frame);
		const float size = DEFAULT_SLACK / 2;
		switch (unit->GetUnit()->GetBuildingFacing()) {
			default:
			case UNIT_FACING_SOUTH: {  // z++
				pos.z += size;
			} break;
			case UNIT_FACING_EAST: {  // x++
				pos.x += size;
			} break;
			case UNIT_FACING_NORTH: {  // z--
				pos.z -= size;
			} break;
			case UNIT_FACING_WEST: {  // x--
				pos.x -= size;
			} break;
		}
		buildPos = circuit->GetTerrainManager()->FindBuildSite(buildDef, pos, unit->GetCircuitDef()->GetBuildDistance(), UNIT_NO_FACING, true);
//		buildPos = circuit->GetTerrainManager()->FindSpringBuildSite(buildDef, pos, unit->GetCircuitDef()->GetBuildDistance(), UNIT_NO_FACING);
	} else {
		// factory
		buildPos = unit->GetPos(frame);
	}

	if (geom::is_valid(buildPos)) {
		if (!repeat && unit->IsLagRepeat() && ExecuteLagRepeat(unit, frame)) return true;
		if (!repeat && !unit->IsLagRepeat() && ((ahead > 0) || unit->IsQueueAhead())) {
			ExecuteAhead(unit, frame);
			return true;
		}
		TRY_UNIT(circuit, unit,
			if (repeat) unit->GetUnit()->SetRepeat(true);
			unit->CmdBuild(buildDef, buildPos, UNIT_NO_FACING, 0, repeat ? INT_MAX : frame + FRAMES_PER_SEC * 10);
			lastBuildCommandFrame = frame;
		)
	} else {
		manager->AbortTask(this);
		return false;
	}
	return true;
}

// Owner, 2026-10-26: T3 gantry lag fallback. The gantry's engine repeat flag
// keeps its last product cycling, so a delayed AI order never leaves it idle.
// Each new order still decides what is built: the repeated copy is adopted
// when it is this task's def, otherwise it is removed (the engine refunds its
// metal) unless it is already LagStrayKeep built, when it finishes once with
// repeat off. True when the factory's queue already serves this task (no
// CmdBuild); false hands over to the ordinary build order, and the factory's
// UnitCreated re-arms repeat once this task's product starts.
bool CRecruitTask::ExecuteLagRepeat(CCircuitUnit* unit, int frame)
{
	static constexpr float LagStrayKeep = 0.5f;
	CCircuitAI* circuit = manager->GetCircuit();
	auto* factoryMgr = static_cast<CFactoryManager*>(manager);
	CCircuitUnit* stray = factoryMgr->TakeLagStray(unit);
	if (stray != nullptr && stray->GetCircuitDef() == buildDef) {
		// D-477 (KI-762): a frame this task already owns stops being mapped to it.
		if ((target != nullptr) && (target != stray)) factoryMgr->ForgetUnfinished(target, this);
		SetTarget(stray);
		factoryMgr->AdoptUnfinished(stray, this);
		lastBuildCommandFrame = frame;
		TRY_UNIT(circuit, unit, unit->GetUnit()->SetRepeat(true);)
		return true;
	}
	const bool keepStray = (stray != nullptr) && (stray->GetUnit()->GetBuildProgress() >= LagStrayKeep);
	const float keepCmd = keepStray ? -float(stray->GetCircuitDef()->GetId()) : 0.f;
	// The queue normally holds only the repeated copy of the last product
	CUnitAPI* unitAPI = circuit->GetUnitAPI();
	const int cmdSize = unitAPI->GetCMDQueueSize(unit->GetId());
	std::vector<float> drop;
	bool queued = false;
	for (int i = 0; i < cmdSize; ++i) {
		const int cmdId = unitAPI->GetCMD(unit->GetId(), i);
		if (cmdId >= 0) continue;
		if (cmdId == -buildDef->GetId()) queued = true;
		else if (float(cmdId) != keepCmd && std::find(drop.begin(), drop.end(), float(cmdId)) == drop.end()) drop.push_back(float(cmdId));
	}
	TRY_UNIT(circuit, unit,
		if (!drop.empty()) unit->CmdRemove(std::move(drop), UNIT_COMMAND_OPTION_ALT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
		unit->GetUnit()->SetRepeat(queued && !keepStray);
	)
	if (queued) {
		lastBuildCommandFrame = frame;  // its start maps it to this task (UnitCreated)
		return true;
	}
	return false;
}

void CRecruitTask::SetAhead(int count, CCircuitDef* def)
{
	static constexpr int MaxAhead = 20;
	aheadDef = (def != nullptr) ? def : buildDef;
	ahead = (aheadDef != nullptr) ? std::max(0, std::min(count, MaxAhead)) : 0;
}

// Owner, 2026-12-30: a spectator who selects the factory sees the units that are coming.
// The factory's engine queue holds this recruit and `ahead` copies of aheadDef behind it.
// One recruit still owns one unit and the script is still asked after every unit, so
// nothing about the choice changes: the next recruit adopts the copy the engine started
// (or finds it first in the queue), and a recruit of another type goes in front, which
// cancels a copy that has just started (the engine refunds its metal).
// The orders are the difference between the plan (CCircuitUnit::QueuePlan, what has been
// ordered so far) and what this recruit wants. O(queue), once per unit built.
static std::vector<int> BuildQueue(CUnitAPI* api, int unitId)
{
	std::vector<int> builds;
	const int size = api->GetCMDQueueSize(unitId);
	for (int i = 0; i < size; ++i) {
		const int cmdId = api->GetCMD(unitId, i);
		if (cmdId < 0) builds.push_back(-cmdId);
	}
	return builds;
}

void CRecruitTask::ExecuteAhead(CCircuitUnit* unit, int frame)
{
	CCircuitAI* circuit = manager->GetCircuit();
	auto* factoryMgr = static_cast<CFactoryManager*>(manager);
	const AIFloat3 pos = unit->GetPos(frame);
	std::vector<int>& plan = unit->QueuePlan();
	const int own = buildDef->GetId();
	bool first = !plan.empty() && (plan.front() == own);
	CCircuitUnit* stray = factoryMgr->TakeLagStray(unit);
	// not in the plan: its removal is on the way
	if ((stray != nullptr) && first && (target == nullptr) && (stray->GetCircuitDef() == buildDef)) {
		SetTarget(stray);
		factoryMgr->AdoptUnfinished(stray, this);
	}
	std::vector<int> want(1, own);
	if (ahead > 0) want.insert(want.end(), ahead, aheadDef->GetId());
	bool sent = false, removed = false;
	TRY_UNIT(circuit, unit,
		if (!first) {
			unit->CmdBuild(buildDef, pos, UNIT_NO_FACING, plan.empty() ? 0 : UNIT_COMMAND_OPTION_ALT_KEY, INT_MAX);
			plan.insert(plan.begin(), own);
			sent = true;
		}
		// copies nobody wants any more, from the back as the engine takes them
		for (int i = int(plan.size()) - 1; i > 0; --i) {
			const int id = plan[i];
			if (std::count(plan.begin(), plan.end(), id) <= std::count(want.begin(), want.end(), id)) continue;
			unit->GetUnit()->Build(circuit->GetCircuitDef(id)->GetDef(), pos, UNIT_NO_FACING, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, INT_MAX);
			plan.erase(plan.begin() + i);
			sent = removed = true;
		}
		while (plan.size() < want.size()) {
			unit->CmdBuild(aheadDef, pos, UNIT_NO_FACING, 0, INT_MAX);
			plan.push_back(aheadDef->GetId());
			sent = true;
		}
		if (!sent && (target == nullptr)) {
			// The engine starts the next copy at the factory's slow update, up to 15 frames
			// away; any build order runs that at once. This one takes back a unit type that
			// is not queued, so it changes nothing.
			for (const CCircuitDef::Id id : unit->GetCircuitDef()->GetBuildOptions()) {
				if (std::find(plan.begin(), plan.end(), id) != plan.end()) continue;
				unit->GetUnit()->Build(circuit->GetCircuitDef(id)->GetDef(), pos, UNIT_NO_FACING, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY, INT_MAX);
				break;
			}
		}
	)
	unit->SetQueueAhead((plan.size() > 1) || removed);
	lastBuildCommandFrame = frame;
	aheadCheckFrame = frame + FRAMES_PER_SEC * 2;
	aheadSeen.clear();
}

// The factory's queue against the plan, every 2 s. Orders in flight make them differ for a
// moment, so only a difference that stays the same for two checks is put right.
void CRecruitTask::CheckAhead()
{
	if (repeat || (units.size() != 1) || !(*units.begin())->IsQueueAhead()) return;
	CCircuitAI* circuit = manager->GetCircuit();
	const int frame = circuit->GetLastFrame();
	if (frame < aheadCheckFrame) return;
	aheadCheckFrame = frame + FRAMES_PER_SEC * 2;
	CCircuitUnit* unit = *units.begin();
	if (unit->IsDead() || !unit->IsProductionEnabled() || ((target != nullptr) && target->IsFinished())) return;
	std::vector<int> queue = BuildQueue(circuit->GetUnitAPI(), unit->GetId());
	std::vector<int>& plan = unit->QueuePlan();
	if (queue == plan) {
		aheadSeen.clear();
		return;
	}
	const bool isStill = (queue == aheadSeen) || (queue.empty() && (aheadSeen.size() == 1) && (aheadSeen[0] == 0));
	aheadSeen = queue.empty() ? std::vector<int>(1, 0) : queue;
	if (!isStill) return;
	circuit->LOG("[QueueAhead] %s(%i) %s: queue %i, plan %i, corrected", unit->GetCircuitDef()->GetDef()->GetName(), unit->GetId(),
		buildDef->GetDef()->GetName(), int(queue.size()), int(plan.size()));
	plan = queue;
	ExecuteAhead(unit, frame);
}

void CRecruitTask::OnUnitIdle(CCircuitUnit* unit)
{
	if (completionRefill) {
		// Recoil can finish the old product and report its factory idle later in
		// the SAME frame, before our replacement command has crossed the network.
		// This is an in-flight dispatch, not a rate limit. After this frame an
		// empty/unstarted task recovers normally. A live target already proves
		// that the current owner is building; don't append duplicate recruits.
		if (unit->GetTask() != this || IsDead()) return;
		if (lastBuildCommandFrame == manager->GetCircuit()->GetLastFrame()
			|| (target != nullptr && !target->IsDead() && !target->IsFinished())) return;
	}
	if (repeat) {
		// Engine idle callbacks can race a repeat's next build. Repair an empty
		// queue only; never add another copy of the repeating build command.
		auto* api = manager->GetCircuit()->GetUnitAPI();
		const int size = api->GetCMDQueueSize(unit->GetId());
		for (int i = 0; i < size; ++i) if (api->GetCMD(unit->GetId(), i) < 0) return;
	}
	Start(unit);
}

void CRecruitTask::RemoveAssignee(CCircuitUnit* unit)
{
	if (repeat && !unit->IsDead()) {
		// Reassignment/player control can remove the worker without stopping the
		// old task first. Remove only this owner's repeated build, not a player's
		// unrelated queue. The normal Cancel path still owns whole-queue cleanup.
		TRY_UNIT(manager->GetCircuit(), unit,
			unit->GetUnit()->SetRepeat(false);
			unit->CmdRemove({-float(buildDef->GetId())}, UNIT_COMMAND_OPTION_ALT_KEY | UNIT_COMMAND_OPTION_CONTROL_KEY);
		)
	}
	IBuilderTask::RemoveAssignee(unit);
	if (repeat && units.empty()) manager->AbortTask(this);
}

void CRecruitTask::OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	if (unit->GetHealthPercent() < unit->GetCircuitDef()->GetSelfDHP()) {
		unit->CmdSelfD(true);
	}
}

void CRecruitTask::OnUnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker)
{
	RemoveAssignee(unit);
}

void CRecruitTask::SetTarget(CCircuitUnit* unit)
{
	for (CCircuitUnit* worker : units) {
		if (!worker->GetCircuitDef()->IsHub()) {  // do not replace or remove blocker
			buildPos = -RgtVector;
			break;
		}
	}
	IBuilderTask::SetTarget(unit);
    static_cast<CFactoryManager*>(manager)->RefreshPendingRecruit(this);
}

void CRecruitTask::Dead()
{
    IUnitTask::Dead();
    static_cast<CFactoryManager*>(manager)->RefreshPendingRecruit(this);
}

} // namespace circuit
