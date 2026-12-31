/*
 * ConvertTask.cpp
 *
 *  Created on: Jun 21, 2021
 *      Author: rlcevg
 */

#include "task/builder/ConvertTask.h"
#include "module/TaskModule.h"
#include "module/EconomyManager.h"
#include "unit/CircuitUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"

namespace circuit {

using namespace springai;

CBConvertTask::CBConvertTask(ITaskModule* mgr, Priority priority,
							 CCircuitDef* buildDef, const AIFloat3& position,
							 SResource cost, float shake, int timeout)
		: IBuilderTask(mgr, priority, buildDef, position, Type::BUILDER, BuildType::CONVERT, cost, shake, timeout)
{
}

CBConvertTask::CBConvertTask(ITaskModule* mgr)
		: IBuilderTask(mgr, Type::BUILDER, BuildType::CONVERT)
{
}

CBConvertTask::~CBConvertTask()
{
}

void CBConvertTask::Update()
{
	IBuilderTask::Update();
	if (isDead || (target != nullptr)) {
		return;
	}

	CEconomyManager* economyMgr = manager->GetCircuit()->GetEconomyManager();
	if (economyMgr->GetEnergyCur() < economyMgr->GetEnergyStore() * 0.55f) {
		// 2026-12-30 (headless Coastlines Dry, TECH): the cancelled order's build command stayed with the
		// builder, which laid the frame a moment later and was then sent elsewhere: up to 14 advanced
		// converter frames a game stood with nobody on them and decayed. The command goes with the order.
		CCircuitAI* circuit = manager->GetCircuit();
		for (CCircuitUnit* unit : units) {
			TRY_UNIT(circuit, unit,
				unit->CmdStop();
			)
		}
		manager->AbortTask(this);
	}
}

} // namespace circuit
