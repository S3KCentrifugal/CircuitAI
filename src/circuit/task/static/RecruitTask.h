/*
 * RecruitTask.h
 *
 *  Created on: Sep 11, 2014
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_RECRUITTASK_H_
#define SRC_CIRCUIT_TASK_RECRUITTASK_H_

#include "task/builder/BuilderTask.h"

namespace circuit {

class CCircuitDef;

class CRecruitTask final: public IBuilderTask {
public:
	enum class RecruitType: char {BUILDPOWER = 0, FIREPOWER};

public:
	CRecruitTask(ITaskModule* mgr, Priority priority,
				 CCircuitDef* buildDef, const springai::AIFloat3& position,
				 RecruitType type, float radius);
	virtual ~CRecruitTask();

	virtual bool CanAssignTo(CCircuitUnit* unit) const override;
	virtual void AssignTo(CCircuitUnit* unit) override;
	virtual void RemoveAssignee(CCircuitUnit* unit) override;

	virtual void Start(CCircuitUnit* unit) override;
	virtual void Update() override;
protected:
	virtual void Finish() override;
	virtual void Cancel() override;

	virtual bool Execute(CCircuitUnit* unit) override;
	bool ExecuteLagRepeat(CCircuitUnit* unit, int frame);
	void ExecuteAhead(CCircuitUnit* unit, int frame);
	void CheckAhead();

public:
	virtual void OnUnitIdle(CCircuitUnit* unit) override;
	virtual void OnUnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;
	virtual void OnUnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker) override;

	virtual void SetTarget(CCircuitUnit* unit) override;
    void Dead() override;

	RecruitType GetRecruitType() const { return recruitType; }
	void SetRepeat(bool value) { repeat = value; }
	bool IsRepeat() const { return repeat; }
    void SetPreservePriority(bool value) { preservePriority = value; }
	void SetAhead(int count, CCircuitDef* def);
	int GetAhead() const { return ahead; }
	void SetCompletionRefill(bool value) { completionRefill = value; }

private:
	RecruitType recruitType;
	float sqradius;
	bool repeat = false;
    bool preservePriority = false; // explicit script admission, task lifetime only
	bool completionRefill = false;
	int lastBuildCommandFrame = -1;
	int ahead = 0;  // copies of aheadDef wanted behind this unit in the factory's queue
	CCircuitDef* aheadDef = nullptr;
	int aheadCheckFrame = 0;
	std::vector<int> aheadSeen;  // a queue that differed from the plan at the last check
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_RECRUITTASK_H_
