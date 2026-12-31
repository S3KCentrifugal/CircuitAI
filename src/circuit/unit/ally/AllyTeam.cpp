/*
 * AllyTeam.cpp
 *
 *  Created on: Apr 7, 2015
 *      Author: rlcevg
 */

#include "unit/ally/AllyTeam.h"
#include "task/fighter/RangedObservation.h"
#include "task/static/SuperTask.h"
#include "unit/FactoryData.h"
#include "map/MapManager.h"
#include "map/ThreatMap.h"
#include "module/MilitaryManager.h"
#include "terrain/BattleAnalysis.h"
#include "resource/MetalManager.h"
#include "resource/EnergyManager.h"
#include "resource/EnergyGrid.h"
#include "scheduler/Scheduler.h"
#include "setup/DefenceData.h"
#include "setup/SetupManager.h"
#include "terrain/path/PathFinder.h"
#include "terrain/TerrainData.h"
#include "terrain/TerrainManager.h"  // Only for ApplyAuthority
#include "CircuitAI.h"
#include "util/math/RayBox.h"
#include "util/GameAttribute.h"
#include "util/Utils.h"

#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"
#include "unit/enemy/ArtyField.h"
#include "Log.h"

#include <algorithm>

#include "AIFloat3.h"
#include "Team.h"
#include "WrappUnit.h"
#include "Feature.h"
#include "FeatureDef.h"
#include "UnitDef.h"
#include "WeaponDef.h"

namespace circuit {

using namespace springai;
using namespace terrain;

CAllyTeam::CAllyTeam(const TeamIds& tids, const geom::CRegion* sb)
		: circuit(nullptr)
		, teamIds(tids)
		, startBox(sb)
		, initCount(0)
		, resignSize(0)
		, lastUpdate(-1)
		, isResetStart(true)
		, uEnemyMark(0)
{
}

CArtyField& CAllyTeam::GetArtyField()
{
	if (artyField == nullptr) artyField = std::make_shared<CArtyField>();
	return *artyField;
}

CAllyTeam::~CAllyTeam()
{
	if (initCount > 0) {
		initCount = 1;
		Release();
	}
}

const CAllyTeam::Id CAllyTeam::GetLeaderId() const
{
	return circuit->GetTeamId();
}

void CAllyTeam::Init(CCircuitAI* circuit, float decloakRadius)
{
	if (initCount++ > 0) {
		mapManager->GetThreatMap()->CopyDefs(circuit);
		return;
	}

	this->circuit = circuit;

	quadField.Init(int2(circuit->GetMap()->GetWidth(), circuit->GetMap()->GetHeight()), CQuadField::BASE_QUAD_SIZE);

	int boxId = circuit->GetTeam()->GetRulesParamFloat("start_box_id", -1);
	if (boxId >= 0) {
		startBox = circuit->GetGameAttribute()->GetSetupData().GetStartBox(boxId);
	}

	mapManager = std::make_shared<CMapManager>(circuit, decloakRadius);
	mapManager->InitMaps();
	enemyManager = std::make_shared<CEnemyManager>(circuit);
	enemyManager->ReadConfig();

	uEnemyMark = circuit->GetSkirmishAIId() % THREAT_UPDATE_RATE;

	metalManager = std::make_shared<CMetalManager>(circuit, &circuit->GetGameAttribute()->GetMetalData());
	if (metalManager->HasMetalSpots() && !metalManager->HasMetalClusters() && !metalManager->IsClusterizing()) {
		metalManager->ClusterizeMetal(circuit->GetSetupManager()->GetCommChoice());
	}

	energyManager = std::make_shared<CEnergyManager>(circuit, &circuit->GetGameAttribute()->GetEnergyData());
	energyGrid = std::make_shared<CEnergyGrid>(circuit);
	energyGrid->ReadConfig();
	defence = std::make_shared<CDefenceData>(circuit);
	defence->ReadConfig(circuit);
	pathfinder = std::make_shared<CPathFinder>(&circuit->GetGameAttribute()->GetTerrainData(), circuit->GetScheduler()->GetMaxWorkThreads());
	factoryData = std::make_shared<CFactoryData>();

	releaseTask = CScheduler::GameJob(&CAllyTeam::DelegateAuthority, this);
	circuit->GetScheduler()->RunOnRelease(releaseTask);
}

void CAllyTeam::NonDefaultThreats(std::set<CCircuitDef::RoleT>&& modRoles, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	mapManager->GetThreatMap()->Init(circuit->GetGameAttribute()->GetRoleMasker().GetMasks().size(), std::move(modRoles));
}

void CAllyTeam::InitThreatRanges(CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	mapManager->GetThreatMap()->InitRanges();
}

void CAllyTeam::Release()
{
	resignSize++;
	if (rangedObservation) rangedObservation->Invalidate();  // D-462: reader and definitions may be gone
	if (--initCount > 0) {
		return;
	}

	for (auto& kv : friendlyUnits) {
		delete kv.second;
	}
	friendlyUnits.clear();
	friendlyIds.clear();
	friendlyDefsOwner = nullptr;
	friendlyStructures.clear();
	friendlyStructuresReady=false;

	mapManager = nullptr;
	metalManager = nullptr;
	energyManager = nullptr;
	energyGrid = nullptr;
	defence = nullptr;
	pathfinder = nullptr;
	factoryData = nullptr;

	quadField.Kill();
}

void CAllyTeam::UnmarkReclaim(ICoreUnit::Id unitId)
{
	auto it = reclaimMarks.find(unitId);
	if ((it != reclaimMarks.end()) && (--it->second <= 0)) {
		reclaimMarks.erase(it);
	}
}

void CAllyTeam::ForceUpdateFriendlyUnits()
{
	--lastUpdate;
	UpdateFriendlyUnits();
}

int CAllyTeam::FinishedCount(int defId)
{
	if (finishedCountsFrame != lastUpdate) {
		finishedCounts.clear();
		for (const auto& kv : friendlyUnits) {
			const CAllyUnit* unit = kv.second;
			if ((unit == nullptr) || (unit->GetCircuitDef() == nullptr) || unit->GetUnit()->IsBeingBuilt()) continue;
			++finishedCounts[unit->GetCircuitDef()->GetId()];
		}
		finishedCountsFrame = lastUpdate;
	}
	const auto it = finishedCounts.find(defId);
	return (it == finishedCounts.end()) ? 0 : it->second;
}

void CAllyTeam::UpdateFriendlyUnits()
{
	// FIXME: Works bad because of circuit->GetCircuitDef(unitDefId) inside allyTeam:
	//   If resigned ai updated the list then all teammates will have broken links to CCircuitDef*.
	// Options:
	//   1) save CCircuitDef::Id instead of pointer. But u->GetCircuitDef() is too spread out to fix it now.
	//   2) Move friendlyUnits from CAllyTeam level to CCircuitAI (and eat more memory and cpu on updates for each ai instance).
	if (lastUpdate >= circuit->GetLastFrame()) {
		return;
	}

	// Perf 2026-12-30: this ran as delete-all + new-all for every allied unit on nearly every frame (~5% of all AI
	// CPU time in an 8v8, growing with the unit count). A unit that is still there keeps its object: only births and
	// deaths touch the map, and a frame with neither costs one id list and one comparison.
	if (friendlyDefsOwner != circuit) {
		// the definitions belong to the authority: a new one starts from an empty list
		for (auto& kv : friendlyUnits) {
			delete kv.second;
		}
		friendlyUnits.clear();
		friendlyIds.clear();
		friendlyStructures.clear();
		friendlyStructuresReady = false;
		friendlyDefsOwner = circuit;
	}
	COOAICallback* clb = circuit->GetCallback();
	const auto add = [&](int unitId) {
		return new CAllyUnit(unitId, WrappUnit::GetInstance(circuit->GetSkirmishAIId(), unitId),
				circuit->GetCircuitDef(clb->Unit_GetDefId(unitId)));
	};
	const std::vector<int>& units = clb->GetFriendlyUnitIds();
	if (units != friendlyIds) {
		friendlyIds = units;
		friendlyIdsSorted = units;
		std::sort(friendlyIdsSorted.begin(), friendlyIdsSorted.end());
		auto have = friendlyUnits.begin();
		for (const int unitId : friendlyIdsSorted) {
			while ((have != friendlyUnits.end()) && (have->first < unitId)) {
				delete have->second;
				have = friendlyUnits.erase(have);
			}
			if ((have != friendlyUnits.end()) && (have->first == unitId)) {
				++have;
			} else {
				friendlyUnits.emplace_hint(have, unitId, add(unitId));
			}
		}
		while (have != friendlyUnits.end()) {
			delete have->second;
			have = friendlyUnits.erase(have);
		}
		friendlyStructures.clear();
		friendlyStructuresReady = false;
		// Drop marks on units that no longer exist: ids are reused by the engine.
		for (auto it = reclaimMarks.begin(); it != reclaimMarks.end();) {
			it = (friendlyUnits.find(it->first) == friendlyUnits.end()) ? reclaimMarks.erase(it) : std::next(it);
		}
	}
	// The engine reuses the ids of dead units, long after the death as a rule. Should one come back as another unit
	// between two refreshes, this finds it: every unit's definition is read again once in DEF_CHECKS refreshes.
	constexpr int DEF_CHECKS = 30;
	friendlyDefCheck = (friendlyDefCheck + 1) % DEF_CHECKS;
	for (size_t i = friendlyDefCheck; i < friendlyIds.size(); i += DEF_CHECKS) {
		const auto it = friendlyUnits.find(friendlyIds[i]);
		if (it == friendlyUnits.end()) continue;
		CCircuitDef* cdef = circuit->GetCircuitDef(clb->Unit_GetDefId(it->first));
		if (it->second->GetCircuitDef() == cdef) continue;
		delete it->second;
		it->second = add(it->first);
		friendlyStructures.clear();
		friendlyStructuresReady = false;
	}
	lastUpdate = circuit->GetLastFrame();
	const auto alive = [this](int id) { return friendlyUnits.find(id) != friendlyUnits.end(); };
	// Launched missiles still cover their area if the firing Juno dies. Pending
	// claims are released by RemoveAssignee, with the timeout as a safety net.
	pulseClaims.Prune(lastUpdate, [](int) { return true; });
	probeHistory.Prune(lastUpdate, [](int) { return true; });
	nuclearHistory.Prune(lastUpdate, alive);
}

const CAllyTeam::AllyStructures& CAllyTeam::GetFriendlyStructures()
{
    // One ordered filter per existing publication, shared by all allied layout
    // readers. No extra refresh, callback or per-structure tree allocation.
    if (!friendlyStructuresReady) {
        for (const auto& entry : friendlyUnits)
            if (!entry.second->GetCircuitDef()->IsMobile()) friendlyStructures.push_back(entry);
        friendlyStructuresReady=true;
    }
    return friendlyStructures;
}

CAllyUnit* CAllyTeam::GetFriendlyUnit(ICoreUnit::Id unitId) const
{
	decltype(friendlyUnits)::const_iterator it = friendlyUnits.find(unitId);
	return (it != friendlyUnits.end()) ? it->second : nullptr;
}

bool CAllyTeam::EnemyInLOS(CEnemyUnit* data, CCircuitAI* ai)
{
	if (circuit != ai) {
		return !data->IsIgnore();
	}

	++enemyRevision;
	return enemyManager->UnitInLOS(data);
}

std::pair<CEnemyUnit*, bool> CAllyTeam::RegisterEnemyUnit(ICoreUnit::Id unitId, bool isInLOS, CCircuitAI* ai)
{
	if (circuit != ai) {
		return std::make_pair(enemyManager->GetEnemyUnit(unitId), true);
	}

	++enemyRevision;
	return enemyManager->RegisterEnemyUnit(unitId, isInLOS);
}

CEnemyUnit* CAllyTeam::RegisterEnemyUnit(Unit* e, CCircuitAI* ai)
{
	if (circuit != ai) {
		const ICoreUnit::Id unitId = e->GetUnitId();
		delete e;
		return enemyManager->GetEnemyUnit(unitId);
	}

	++enemyRevision;
	return enemyManager->RegisterEnemyUnit(e);
}

void CAllyTeam::UnregisterEnemyUnit(CEnemyUnit* data, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	enemyManager->UnregisterEnemyUnit(data);
	++enemyRevision;
}

void CAllyTeam::RegisterEnemyFake(CCircuitDef::Id unitDefId, const AIFloat3& pos, int timeout)
{
	++enemyRevision;
	CEnemyFake* data = enemyManager->RegisterEnemyFake(unitDefId, pos, timeout);
	mapManager->AddFakeEnemy(data);
	quadField.MovedEnemyFake(data);
}

void CAllyTeam::UnregisterEnemyFake(CEnemyFake* data)
{
	quadField.RemoveEnemyFake(data);
	mapManager->DelFakeEnemy(data);
	enemyManager->UnregisterEnemyFake(data);
	++enemyRevision;
}

void CAllyTeam::EnemyEnterLOS(CEnemyUnit* enemy, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	if (mapManager->EnemyEnterLOS(enemy)) {
		enemyManager->AddEnemyCost(enemy);
	}
	++enemyRevision;
}

void CAllyTeam::EnemyLeaveLOS(CEnemyUnit* enemy, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	mapManager->EnemyLeaveLOS(enemy);
	++enemyRevision;
}

void CAllyTeam::EnemyEnterRadar(CEnemyUnit* enemy, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	mapManager->EnemyEnterRadar(enemy);
	++enemyRevision;
}

void CAllyTeam::EnemyLeaveRadar(CEnemyUnit* enemy, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	mapManager->EnemyLeaveRadar(enemy);
	++enemyRevision;
}

void CAllyTeam::EnemyDestroyed(CEnemyUnit* enemy, CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	if (mapManager->EnemyDestroyed(enemy)) {
		enemyManager->DelEnemyCost(enemy);
	}

	quadField.RemoveEnemyUnit(enemy);
	++enemyRevision;
}

const std::shared_ptr<CRangedObservation>& CAllyTeam::GetRangedObservation(CCircuitAI* reader)
{
	if (!rangedObservation) rangedObservation = std::make_shared<CRangedObservation>(this, reader);
	return rangedObservation;
}

void CAllyTeam::UpdateInLOS(CEnemyUnit* data, CCircuitDef::Id unitDefId)
{
	enemyManager->DelEnemyCost(data);
	enemyManager->UnitInLOS(data, unitDefId);
	mapManager->EnemyEnterLOS(data);
	enemyManager->AddEnemyCost(data);
	++enemyRevision;
}

void CAllyTeam::Update(CCircuitAI* ai)
{
	if (circuit != ai) {
		return;
	}

	if (combatSnapshot.Due(circuit->GetLastFrame())) {
		combatSnapshot.Rebuild(circuit, circuit->GetLastFrame());  // D-389
	}
	if (circuit->GetLastFrame() % (FRAMES_PER_SEC * 2) == (uEnemyMark + 7) % (FRAMES_PER_SEC * 2)) {
		UpdateMobileAntis();
		ScanReactorDebris();
		WatchBlasts();
	}
	if (circuit->GetLastFrame() % THREAT_UPDATE_RATE == uEnemyMark) {
		EnqueueUpdate();
	} else {
		enemyManager->UpdateEnemyDatas(quadField);
	}
	++enemyRevision;  // D-462: enemy records (and hidden flags) changed this frame
}

/*
 * Reactor debris (owner 2026-12-30; TierTargeting.h DebrisSite). Every 2 s, by
 * the authority AI, from the start of the game: the engine's feature list is
 * compared with the last one and only new ids have their def read, so a scan
 * is one list and one hash lookup per feature. Run from the start, not from the
 * first lolcannon, so debris older than a rebuilt reactor is known to be older.
 */
void CAllyTeam::ScanReactorDebris()
{
	std::vector<tier::DebrisSite>& sites = lolBlasts.debris;
	std::unordered_set<int>& known = lolBlasts.features;
	const int frame = circuit->GetLastFrame();
	auto features = circuit->GetCallback()->GetFeatures();
	std::unordered_set<int> now;
	now.reserve(features.size());
	std::vector<Feature*> fresh;
	for (Feature* f : features) {
		if (f == nullptr) continue;
		const int id = f->GetFeatureId();
		now.insert(id);
		if (known.find(id) == known.end()) fresh.push_back(f);
	}
	for (tier::DebrisSite& s : sites) {
		if (s.present) s.present = (now.find(s.featureId) != now.end());
	}
	for (Feature* f : fresh) {
		const std::unique_ptr<FeatureDef> fd(f->GetDef());
		if (fd == nullptr) continue;
		bool heap = false;
		const std::string unit = tier::DebrisOf(fd->GetName(), heap);
		if (unit.empty() || !tier::IsReactorName(unit)) continue;
		CCircuitDef* cdef = circuit->GetCircuitDef(unit.c_str());
		if (cdef == nullptr) continue;
		const AIFloat3 pos = f->GetPosition();
		const std::unique_ptr<WeaponDef> blast(cdef->GetDef()->GetDeathExplosion());
		tier::DebrisSite d;
		d.x = pos.x;
		d.z = pos.z;
		d.radius = (blast != nullptr) ? blast->GetAreaOfEffect() : 0.f;
		d.frame = frame;
		d.defId = cdef->GetId();
		d.featureId = f->GetFeatureId();
		d.heap = heap;
		if (tier::AddDebris(sites, d)) {
			circuit->LOG("DEBRIS: allyteam=%i frame=%i %s %s at (%.0f, %.0f): the site is destroyed, blast %.0f",
					circuit->GetAllyTeamId(), frame, unit.c_str(), heap ? "heap" : "wreck", pos.x, pos.z, d.radius);
		}
	}
	known.swap(now);
	utils::free_clear(features);
}

const CAllyTeam::SWatched& CAllyTeam::WatchedOf(const CCircuitDef* cdef)
{
	auto it = watchedDefs.find(cdef->GetId());
	if (it != watchedDefs.end()) return it->second;
	SWatched w;
	const CSuperTask::SDeathBlast b = CSuperTask::ReadDeathBlast(cdef);
	w.radius = b.radius;
	w.damage = b.damage;
	w.edge = b.edge;
	if (b.damage > 0.f) {
		UnitDef* ud = const_cast<CCircuitDef*>(cdef)->GetDef();
		const float hx = ud->GetXSize() * SQUARE_SIZE * 0.5f, hz = ud->GetZSize() * SQUARE_SIZE * 0.5f;
		w.ring = tier::BlastRingRadius(b.radius, std::sqrt(hx * hx + hz * hz));
	}
	return watchedDefs.emplace(cdef->GetId(), w).first->second;
}

void CAllyTeam::SampleRing(tier::GroundRing& r) const
{
	CMap* map = circuit->GetMap();
	constexpr float STEP = 2.f * 3.14159265f / float(tier::BLAST_RING_POINTS);
	for (int i = 0; i < tier::BLAST_RING_POINTS; ++i) {
		const float a = STEP * float(i);
		r.h[i] = map->GetElevationAt(r.x + std::cos(a) * r.radius, r.z + std::sin(a) * r.radius);
	}
	r.frame = circuit->GetLastFrame();
}

/*
 * Likely killed (owner 2026-11-12; TierTargeting.h). Every 2 s, by the authority
 * AI, from the start of the game (owner 2026-12-31: run from a lolcannon's scan
 * it missed every reactor scouted only before the cannon stood). An enemy
 * structure with a big death blast has the ring round it read while it is in
 * radar or LOS, and any mark is cleared; out of sight the ring is read again,
 * and a ring that sank in one go on opposite sides (tier::BurstOf: ground levelled
 * for new neighbours is no death, 2026-12-31) marks it, plus every structure out of
 * sight that its blast (AreaDamage) would kill. O(known enemies) hash lookups per scan, 8 height
 * reads per ring.
 */
void CAllyTeam::WatchBlasts()
{
	tier::BlastLedger& L = lolBlasts;
	const tier::BlastWatch& W = L.watch;
	if (W.minRadius <= 0.f) {
		L.rings.clear();
		L.marks.clear();
		L.fresh.clear();
		return;
	}
	const int frame = circuit->GetLastFrame();
	const float hardness = circuit->GetMap()->GetHardness();
	std::erase_if(L.fresh, [frame](const tier::BlastSite& b) { return frame - b.frame > tier::BLAST_SITE_FRAMES; });
	struct SBlast { AIFloat3 pos; const SWatched* w; int id; };
	std::vector<SBlast> blasts;
	auto name = [](const CCircuitDef* d) { return const_cast<CCircuitDef*>(d)->GetDef()->GetName(); };
	auto mark = [&L, frame](const SEnemyData& e) {
		L.marks[e.id] = tier::LikelyKilled{frame, e.cdef->GetId(), e.pos.x, e.pos.z};
	};
	auto meanDeepest = [](const tier::GroundRing& before, const tier::GroundRing& now, float& mean, float& deepest) {
		float sum = 0.f;
		deepest = 0.f;
		for (int i = 0; i < tier::BLAST_RING_POINTS; ++i) {
			const float d = before.h[i] - now.h[i];
			deepest = std::max(deepest, d);
			sum += d;
		}
		mean = sum / float(tier::BLAST_RING_POINTS);
	};
	// The ring's two readings before this one, for the next check.
	auto remember = [](tier::GroundRing& r, const tier::GroundRing& now) {
		std::copy(std::begin(r.last[0]), std::end(r.last[0]), r.last[1]);
		std::copy(std::begin(now.h), std::end(now.h), r.last[0]);
	};
	// A watched structure that left the records (its wreck seen, or the engine
	// told us) over a sunk ring died in its own blast: whatever that blast
	// killed out of sight stays an image unless it is marked (headless
	// 2026-11-12: the advanced fusion's image went, the fusion and LLT beside
	// it stayed). A ring that did not sink (reclaimed, say) marks nothing.
	for (auto it = L.rings.begin(); it != L.rings.end();) {
		if (circuit->GetEnemyInfo(it->first) != nullptr) {
			++it;
			continue;
		}
		const CCircuitDef* rdef = (it->second.defId >= 0) ? circuit->GetCircuitDefSafe(it->second.defId) : nullptr;
		tier::GroundRing now = it->second;
		SampleRing(now);
		const int sunk = tier::SunkPoints(it->second.h, now.h, tier::BLAST_RING_POINTS, it->second.drop);
		if ((rdef != nullptr) && (sunk >= W.points)
			&& tier::BurstOf(it->second.last, now.h, it->second.drop).IsBlast(W.points))
		{
			float mean, deepest;
			meanDeepest(it->second, now, mean, deepest);
			circuit->LOG("CRATER: allyteam=%i frame=%i %s(%i) at (%i,%i) gone from the records over its own crater (%i of %i ground points %.0f round it sank %.2f+ elmos; mean %.1f, deepest %.1f): its death blast marks what it killed out of sight",
					circuit->GetAllyTeamId(), frame, name(rdef), it->first, int(it->second.x), int(it->second.z),
					sunk, tier::BLAST_RING_POINTS, it->second.radius, it->second.drop, mean, deepest);
			blasts.push_back({AIFloat3(it->second.x, 0.f, it->second.z), &WatchedOf(rdef), it->first});
		}
		it = L.rings.erase(it);
	}
	for (auto it = L.marks.begin(); it != L.marks.end();) {
		if (circuit->GetEnemyInfo(it->first) == nullptr) it = L.marks.erase(it); else ++it;  // the image is gone (allies share LOS)
	}
	auto isMarked = [&L](const SEnemyData& e) {
		const auto it = L.marks.find(e.id);
		return (it != L.marks.end()) && tier::MarkMatches(it->second, e.cdef->GetId(), e.pos.x, e.pos.z);
	};
	auto isStructure = [](const SEnemyData& e) {
		return !(e.IsFake() || e.IsDead() || e.IsDying() || e.IsIgnore() || (e.cdef == nullptr) || e.cdef->IsMobile());
	};
	for (const auto* pool : {&enemyManager->GetHostileDatas(), &enemyManager->GetPeaceDatas()}) {
		for (const SEnemyData& e : *pool) {
			if (!isStructure(e)) {
				continue;
			}
			if (e.IsInRadarOrLOS()) {
				const auto mit = L.marks.find(e.id);
				if (mit != L.marks.end()) {
					if (isMarked(e)) {
						circuit->LOG("CRATER: allyteam=%i frame=%i %s(%i) at (%i,%i) seen again %i s after it was marked likely killed; back on its tier for every lolcannon",
								circuit->GetAllyTeamId(), frame, name(e.cdef), e.id, int(e.pos.x), int(e.pos.z), (frame - mit->second.frame) / FRAMES_PER_SEC);
					}
					L.marks.erase(mit);  // alive, or a recycled id: either way not that mark
				}
				const SWatched& w = WatchedOf(e.cdef);
				if ((w.ring <= 0.f) || (w.radius < W.minRadius)) {
					continue;
				}
				tier::GroundRing& r = L.rings[e.id];
				if ((r.frame < 0) || (r.defId != e.cdef->GetId())) {
					const float expected = tier::ExpectedRingDepth(w.radius, w.damage, w.ring, hardness, W.scale);
					r.drop = tier::BlastDropLine(expected, W.share, W.drop);
					circuit->LOG("CRATER: allyteam=%i frame=%i watching %s(%i) ground at (%i,%i): ring %.0f of blast %.0f, map hardness %.0f, expected sink %.1f elmos, drop line %.2f",
							circuit->GetAllyTeamId(), frame, name(e.cdef), e.id, int(e.pos.x), int(e.pos.z), w.ring, w.radius, hardness, expected, r.drop);
				}
				r.x = e.pos.x;
				r.z = e.pos.z;
				r.radius = w.ring;
				r.defId = e.cdef->GetId();
				r.sunk = 0;
				r.strays = false;
				SampleRing(r);
				remember(r, r);  // twice: what the ground did before this sighting is no news
				remember(r, r);
				continue;
			}
			if (isMarked(e)) {
				continue;
			}
			const auto rit = L.rings.find(e.id);
			if ((rit == L.rings.end()) || (rit->second.defId != e.cdef->GetId())) {
				continue;
			}
			tier::GroundRing now = rit->second;
			SampleRing(now);
			const int sunk = tier::SunkPoints(rit->second.h, now.h, tier::BLAST_RING_POINTS, rit->second.drop);
			const tier::RingBurst burst = tier::BurstOf(rit->second.last, now.h, rit->second.drop);
			remember(rit->second, now);
			if ((sunk >= W.points) && !burst.IsBlast(W.points)) {
				if (!rit->second.strays) {
					rit->second.strays = true;
					circuit->LOG("CRATER: allyteam=%i frame=%i %s(%i) at (%i,%i) out of sight: %i of %i ground points sank %.2f+ elmos, but not by its own death blast (%i in one go, on %i of 4 diameters; %i on %i needed): building work or a blast beside it; still a target",
							circuit->GetAllyTeamId(), frame, name(e.cdef), e.id, int(e.pos.x), int(e.pos.z),
							sunk, tier::BLAST_RING_POINTS, rit->second.drop, burst.points, burst.pairs, W.points, tier::BLAST_RING_PAIRS);
				}
				rit->second.sunk = sunk;
				continue;
			}
			if (sunk < W.points) {
				if (sunk != rit->second.sunk) {  // a partial sink, logged when it changes (shells, a far blast)
					rit->second.sunk = sunk;
					circuit->LOG("CRATER: allyteam=%i frame=%i %s(%i) at (%i,%i) out of sight: %i of %i ground points sank %.2f+ elmos (%i needed)",
							circuit->GetAllyTeamId(), frame, name(e.cdef), e.id, int(e.pos.x), int(e.pos.z),
							sunk, tier::BLAST_RING_POINTS, rit->second.drop, W.points);
				}
				continue;
			}
			float mean, deepest;
			meanDeepest(rit->second, now, mean, deepest);
			circuit->LOG("CRATER: allyteam=%i frame=%i %s(%i) at (%i,%i) likely killed: %i of %i ground points %.0f round it sank %.2f+ elmos (%i in one go; mean %.1f, deepest %.1f) out of sight; no lolcannon's target until radar or LOS shows it",
					circuit->GetAllyTeamId(), frame, name(e.cdef), e.id, int(e.pos.x), int(e.pos.z),
					sunk, tier::BLAST_RING_POINTS, rit->second.radius, rit->second.drop, burst.points, mean, deepest);
			mark(e);
			blasts.push_back({e.pos, &WatchedOf(e.cdef), e.id});
			L.rings.erase(rit);
		}
	}
	if (blasts.empty()) {
		return;
	}
	// what those blasts would have killed with them
	for (const auto* pool : {&enemyManager->GetHostileDatas(), &enemyManager->GetPeaceDatas()}) {
		for (const SEnemyData& e : *pool) {
			if (!isStructure(e) || e.IsInRadarOrLOS() || isMarked(e)
				|| (circuit->GetEnemyInfo(e.id) == nullptr))  // the blast's own entry, gone but not yet swept from the pool
			{
				continue;
			}
			const float health = e.cdef->GetHealth();
			for (const SBlast& s : blasts) {
				const float dist = std::sqrt(s.pos.SqDistance2D(e.pos));
				const float dmg = CSuperTask::AreaDamage(s.w->damage, s.w->radius, s.w->edge, dist);
				if ((health <= 0.f) || (dmg < health)) {
					continue;
				}
				circuit->LOG("CRATER: allyteam=%i frame=%i %s(%i) at (%i,%i) likely killed with it: %.0f from the blast of %i (%.0f away) >= %.0f health",
						circuit->GetAllyTeamId(), frame, name(e.cdef), e.id, int(e.pos.x), int(e.pos.z), dmg, s.id, dist, health);
				mark(e);
				L.rings.erase(e.id);
				break;
			}
		}
	}
	for (const SBlast& s : blasts) {
		L.fresh.push_back({s.pos.x, s.pos.z, frame});
	}
}

/*
 * Mobile antinuke memory (owner 2026-11-24). Every 2 s: each enemy mobile unit
 * with an interceptor weapon in radar or LOS marks (or refreshes) its spot;
 * spots seen by our LOS without the unit, of dead units, or older than
 * nuclear.mobile_antinuke_memory_seconds go. CSuperTask::KnownInterceptors
 * counts the spots of units out of radar and LOS as cover.
 */
void CAllyTeam::UpdateMobileAntis()
{
	CMilitaryManager* militaryMgr = circuit->GetMilitaryManager();
	CBattleAnalysis* battle = circuit->GetBattle();
	if ((militaryMgr == nullptr) || (battle == nullptr)) return;
	const auto& policy = militaryMgr->GetNuclearInfo();
	if (policy.mobileAntiMemoryFrames <= 0) return;
	const int frame = circuit->GetLastFrame();
	auto name = [](const CCircuitDef* d) { return (d != nullptr) ? d->GetDef()->GetName() : "?"; };
	std::unordered_map<int, const CCircuitDef*> alive;  // mobile interceptors still on record
	std::unordered_set<int> visible;
	for (const auto* pool : {&enemyManager->GetHostileDatas(), &enemyManager->GetPeaceDatas()}) for (const SEnemyData& e : *pool) {
		if (e.IsFake() || e.IsDead() || e.IsDying() || (e.cdef == nullptr) || !e.cdef->IsMobile()) continue;
		auto it = mobileAntiCoverage.find(e.cdef);
		if (it == mobileAntiCoverage.end()) {
			it = mobileAntiCoverage.emplace(e.cdef, battle->InterceptorCoverage(e.cdef)).first;
		}
		if (it->second <= 0.f) continue;
		alive.emplace(e.id, e.cdef);
		if (!e.IsInRadarOrLOS()) continue;
		visible.insert(e.id);
		const bool added = mobileAntis.Observe(e.id, {e.pos.x, e.pos.z}, it->second,
				it->second * policy.mobileAntiMerge, frame);
		if (added) {
			const int n = mobileAntis.Count(e.id);
			circuit->LOG("MOBILE ANTINUKE: %s(%i) spot %i at (%.0f, %.0f) coverage %.0f (%s, %s)",
					name(e.cdef), e.id, n, e.pos.x, e.pos.z, it->second, e.IsInLOS() ? "LOS" : "radar",
					(n > 1) ? "moving" : "first sighting");
		}
	}
	if (mobileAntis.Empty()) return;
	std::vector<int> gone;
	for (const auto& s : mobileAntis.Spots()) {
		if ((alive.find(s.id) == alive.end()) && (std::find(gone.begin(), gone.end(), s.id) == gone.end())) gone.push_back(s.id);
	}
	for (int id : gone) {
		int n = 0;
		mobileAntis.Forget(id, [&n](const strategic::MobileAntiMemory::Spot&) { ++n; });
		circuit->LOG("MOBILE ANTINUKE: unit %i gone (destroyed or no record): %i spots dropped", id, n);
	}
	mobileAntis.Expire(frame, policy.mobileAntiMemoryFrames, [&](const strategic::MobileAntiMemory::Spot& s) {
		circuit->LOG("MOBILE ANTINUKE: %s(%i) spot (%.0f, %.0f) expired %.0f s after its last sighting",
				name(alive[s.id]), s.id, s.pos.x, s.pos.z, float(frame - s.seen) / FRAMES_PER_SEC);
	});
	// scouted without it: the spot is in our LOS and this sample did not refresh it
	CMap* map = circuit->GetMap();
	mobileAntis.Clear([&](const strategic::MobileAntiMemory::Spot& s) {
		if (s.seen == frame) return false;
		const AIFloat3 p(s.pos.x, std::max(0.f, map->GetElevationAt(s.pos.x, s.pos.z)), s.pos.z);
		return mapManager->IsInLOS(p);
	}, [&](const strategic::MobileAntiMemory::Spot& s) {
		circuit->LOG("MOBILE ANTINUKE: %s(%i) spot (%.0f, %.0f) scouted empty %.0f s after its last sighting (%s)",
				name(alive[s.id]), s.id, s.pos.x, s.pos.z, float(frame - s.seen) / FRAMES_PER_SEC,
				(visible.count(s.id) > 0) ? "seen elsewhere" : "unit not in sight");
	});
}

void CAllyTeam::EnqueueUpdate()
{
	if (enemyManager->IsUpdating() || mapManager->IsUpdating()) {
		return;
	}

	mapManager->PrepareUpdate();
	enemyManager->PrepareUpdate();

	mapManager->EnqueueUpdate();
	enemyManager->EnqueueUpdate();
}

CEnemyUnit* CAllyTeam::GetEnemyOrFakeIn(const AIFloat3& startPos, const AIFloat3& dir, float length,
		const AIFloat3& enemyPos, float radius, const std::set<CCircuitDef::Id>& unitDefIds)
{
	QuadFieldQuery qfQuery(quadField);
	quadField.GetEnemyAndFakes(qfQuery, enemyPos, radius);  // TODO: predicate
	for (CEnemyUnit* e : *qfQuery.enemyUnits) {
		CCircuitDef* edef = e->GetCircuitDef();
		if ((edef != nullptr) && (unitDefIds.find(edef->GetId()) != unitDefIds.end())) {
			return e;
		}
	}
	for (CEnemyFake* e : *qfQuery.enemyFakes) {
		CCircuitDef* edef = e->GetCircuitDef();
		if (unitDefIds.find(edef->GetId()) != unitDefIds.end()) {
			return e;
		}
	}

	const CRay ray(startPos, dir);
	const AIFloat3 offset(SQUARE_SIZE * 8, SQUARE_SIZE * 8, SQUARE_SIZE * 8);
	// WARNING: Do not reuse QuadFieldQuery within same scope. Otherwise cached vector may stuck in limbo.
	//   In this particular case it looks safe because quadField.GetEnemyAndFakes reserves enemyUnits and enemyFakes,
	//   while quadField.GetQuadsOnRay reserves quads only.
	quadField.GetQuadsOnRay(qfQuery, startPos, dir, length - radius);
	for (const int quadIdx: *qfQuery.quads) {
		const CQuadField::Quad& quad = quadField.GetQuad(quadIdx);

		for (CEnemyUnit* e : quad.enemyUnits) {
			CCircuitDef* edef = e->GetCircuitDef();
			if ((edef != nullptr) && (unitDefIds.find(edef->GetId()) != unitDefIds.end())
				&& CAABBox(e->GetPos() - offset, e->GetPos() + offset).Intersection(ray))
			{
				return e;
			}
		}
		for (CEnemyFake* e : quad.enemyFakes) {
			CCircuitDef* edef = e->GetCircuitDef();
			if (unitDefIds.find(edef->GetId()) != unitDefIds.end()
				&& CAABBox(e->GetPos() - offset, e->GetPos() + offset).Intersection(ray))
			{
				return e;
			}
		}
	}

	return nullptr;
}

void CAllyTeam::OccupyCluster(int clusterId, int teamId)
{
	auto it = occupants.find(clusterId);
	if (it != occupants.end()) {
		it->second.count++;
	} else {
		occupants.insert(std::make_pair(clusterId, SClusterTeam(teamId, 1)));
	}
}

CAllyTeam::SClusterTeam CAllyTeam::GetClusterTeam(int clusterId)
{
	auto it = occupants.find(clusterId);
	if (it != occupants.end()) {
		return it->second;
	}
	return SClusterTeam(-1);
}

void CAllyTeam::OccupyArea(SArea* area, int teamId)
{
	auto it = habitants.find(area);
	if (it == habitants.end()) {
		habitants.insert(std::make_pair(area, SAreaTeam(teamId)));
	}
}

CAllyTeam::SAreaTeam CAllyTeam::GetAreaTeam(SArea* area)
{
	auto it = habitants.find(area);
	if (it != habitants.end()) {
		return it->second;
	}
	return SAreaTeam(-1);
}

void CAllyTeam::ResetStartOnce()
{
	if (isResetStart) {
		occupants.clear();
		habitants.clear();
	}
	isResetStart = false;
}

void CAllyTeam::SetAuthority(CCircuitAI* authority)
{
	// FIXME: Authority should be first one who gets message from the engine.
	//        Remove method, commented in SetupManager
	if (circuit == authority) {
		return;
	}
	circuit->GetScheduler()->RemoveReleaseJob(releaseTask);
	ApplyAuthority(authority);
}

void CAllyTeam::DelegateAuthority()
{
	std::map<Id, CCircuitAI*> teamAIs;
	for (CCircuitAI* newOwner : circuit->GetGameAttribute()->GetCircuits()) {
		if (newOwner->IsInitialized() && (newOwner != circuit) && (newOwner->GetAllyTeamId() == circuit->GetAllyTeamId())) {
			teamAIs[newOwner->GetSkirmishAIId()] = newOwner;
		}
	}
	if (!teamAIs.empty()) {
		ApplyAuthority(teamAIs.begin()->second);
	}
}

void CAllyTeam::ApplyAuthority(CCircuitAI* newOwner)
{
	this->circuit = newOwner;
	++enemyRevision;
	if (rangedObservation) rangedObservation->Invalidate();  // D-462: definitions belong to the authority
	mapManager->SetAuthority(newOwner);
	metalManager->SetAuthority(newOwner);
	energyManager->SetAuthority(newOwner);
	energyGrid->SetAuthority(newOwner);

	UpdateFriendlyUnits();
	enemyManager->ApplyAuthority(newOwner);
	for (CCircuitAI* ai : circuit->GetGameAttribute()->GetCircuits()) {
		// TODO: Is updating oldOwner desired?
		if (ai->GetAllyTeamId() == circuit->GetAllyTeamId()) {
			ai->GetTerrainManager()->ApplyAuthority();
		}
	}

	releaseTask = CScheduler::GameJob(&CAllyTeam::DelegateAuthority, this);
	newOwner->GetScheduler()->RunOnRelease(releaseTask);
}

} // namespace circuit
