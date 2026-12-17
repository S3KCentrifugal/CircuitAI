/*
 * ArtyEnemyIndex.h
 *
 * Owner 2026-12-16 (Starwatcher late game: "a more efficient way to run ArtySnipeStep when there are a lot of
 * spam units late game to loop through"). Every artillery helper in ArtilleryTask.cpp walked the AI's whole
 * enemy list (thousands of records late game, most of them spam) once or several times per launcher per
 * call: ArtyRealUnsafeAt up to 39 times per ArtyApproach99 call, DoubleHeavyShare once per heavy candidate.
 *
 * Two parts, per AI, read by every launcher of that AI:
 *
 * 1) Structures (rebuilt only when the structures change): the identified non-mobile records, the def
 *    subsets the snipe rules name, and the listed porc that ArtyRealUnsafeAt treats as hazards.
 *     - infoStatics, infoStaticArty, infoPorcFirst, staticHazards: this AI's enemy infos, in enemy-info
 *       order (ascending id, CCircuitAI::EnemyInfos is a std::map);
 *     - unitStatics, unitHeavies: the ally team's enemy units (CEnemyManager's map order).
 *    A loop over a list visits the same records in the same order as the full loop it replaces, minus the
 *    ones its own filter rejects (spam is mobile and never in them). Key: CEnemyManager::GetStructureRevision
 *    (a structure entered or left the ally team's enemy units, or a def changed to or from a structure def),
 *    CCircuitAI::GetStaticInfoEpoch (this AI created or deleted a structure's info) and the enemy-unit map's
 *    bucket count (a rehash reorders it). A record is freed
 *    only after it left those maps, which bumps the key, so a stored pointer is never read after its free.
 *    Late game spam comes and goes every frame; structures change seldom, so this is rebuilt seldom.
 *    Where a def list the rules name holds a mobile def (porc_first, threats, direct_threats from the
 *    config), the matching list is marked unusable and its caller keeps the old full loop.
 *
 * 2) Mobile hazards (positions change every frame): ArtyRealUnsafeAt's armed mobiles in a 512-elmo bucket
 *    grid with the largest range per bucket. Built only by the second hazard test of a frame (the first
 *    one scans the records directly, as before): a frame with one test costs what it did, a frame with many
 *    (Approach99's 13 spots x 3 targets) pays one build. Key: (frame, ally-team enemy revision, this AI's
 *    enemy-info epoch); the revision is bumped by every enemy event and position update of the ally team.
 *
 * Only membership and bucket come from a build; every live state (radar/LOS, hidden, dead, being built,
 * ghost gone, position for the final distance) is still read at the query, as before. Engine callback
 * thread only. Memory O(E) per AI, reused between builds.
 */

#ifndef SRC_CIRCUIT_TASK_FIGHTER_ARTYENEMYINDEX_H_
#define SRC_CIRCUIT_TASK_FIGHTER_ARTYENEMYINDEX_H_

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace circuit {

class CEnemyInfo;
class CEnemyUnit;

class CArtyEnemyIndex final {
public:
	static constexpr float CELL = 512.f;

	struct Hazard { const CEnemyInfo* e; float x, z, r; };

	// ---- 1) structures ----
	// buckets: the ally team's enemy-unit map's bucket count. Only a rehash reorders an unordered_map's elements (an
	// insert or erase splices one node and keeps the others' relative order), so unitStatics / unitHeavies keep the
	// map's order while the count holds: ties go to the same record as in the old full loop.
	bool StructuresStale(unsigned structureRevision, unsigned staticEpoch, size_t buckets) const {
		return !structuresBuilt || (structureRevision != builtStructureRevision) || (staticEpoch != builtStaticEpoch)
			|| (buckets != builtBuckets);
	}
	void ResetStructures(unsigned structureRevision, unsigned staticEpoch, size_t buckets) {
		structuresBuilt = true;
		builtStructureRevision = structureRevision;
		builtStaticEpoch = staticEpoch;
		builtBuckets = buckets;
		++structureBuilds;
		infoStatics.clear();
		infoStaticArty.clear();
		infoPorcFirst.clear();
		staticHazards.clear();
		unitStatics.clear();
		unitHeavies.clear();
		staticsHash = 0;
		porcFirstUsable = heaviesUsable = true;
	}

	std::vector<CEnemyInfo*> infoStatics;     // identified non-mobile, enemy-info (id) order
	std::vector<CEnemyInfo*> infoStaticArty;  // of those, the six static artillery (IsStaticArtyDef)
	std::vector<CEnemyInfo*> infoPorcFirst;   // of those, def in porc_first (Pulsar, Bulwark, Bastion)
	std::vector<Hazard> staticHazards;        // of those, ArtyRealUnsafeAt's hazards: armed vs ground, listed porc, range > 0
	std::vector<CEnemyUnit*> unitStatics;     // ally-team enemy units, identified non-mobile, map order
	std::vector<CEnemyUnit*> unitHeavies;     // of those, def in threats or direct_threats
	bool porcFirstUsable = true;              // false: porc_first names a mobile def, infoPorcFirst is not used
	bool heaviesUsable = true;                // false: threats / direct_threats name a mobile def, unitHeavies is not used
	uint64_t staticsHash = 0;                 // order-free hash of infoStatics' ids (ArtyApproach99 memory)

	// ---- 2) mobile hazards ----
	bool MobileStale(int frame, unsigned revision, unsigned epoch) const {
		return (frame != builtFrame) || (revision != builtRevision) || (epoch != builtEpoch);
	}
	// A hazard test of this frame: true when the grid should be used (built or to build now). The first test
	// of a frame scans directly; from the second on the grid pays for itself.
	bool WantMobileGrid(int frame, unsigned revision, unsigned epoch) {
		if (!MobileStale(frame, revision, epoch)) return true;
		if ((frame != askFrame) || (revision != askRevision) || (epoch != askEpoch)) {
			askFrame = frame; askRevision = revision; askEpoch = epoch;
			return false;
		}
		return true;
	}
	void ResetMobile(int frame, unsigned revision, unsigned epoch, float mapWidth, float mapHeight) {
		builtFrame = frame; builtRevision = revision; builtEpoch = epoch;
		++mobileBuilds;
		const int c = std::max(1, int(std::ceil(mapWidth / CELL)));
		const int r = std::max(1, int(std::ceil(mapHeight / CELL)));
		if ((c != cols) || (r != rows)) {
			cols = c; rows = r;
			hazardCells.assign(size_t(cols) * rows, {});
			hazardCellMax.assign(size_t(cols) * rows, 0.f);
			hazardTouched.clear();
		} else {
			for (int b : hazardTouched) { hazardCells[b].clear(); hazardCellMax[b] = 0.f; }
			hazardTouched.clear();
		}
		hazards.clear();
		maxHazardRange = 0.f;
	}
	void AddMobileHazard(const CEnemyInfo* e, float x, float z, float r) {
		const int b = Bucket(x, z);
		if (hazardCells[b].empty()) hazardTouched.push_back(b);
		hazardCells[b].push_back(int(hazards.size()));
		hazardCellMax[b] = std::max(hazardCellMax[b], r);
		hazards.push_back({e, x, z, r});
		maxHazardRange = std::max(maxHazardRange, r);
	}
	// True when `test` accepts a mobile hazard whose stored disc (r + margin, margin >= 0) holds (x, z); the
	// stored position is the record's position for this key. A bucket is skipped when its nearest point is
	// beyond its largest range + margin. Order does not matter: the answer is "any".
	template <class F>
	bool AnyMobileHazard(float x, float z, float margin, F&& test) const {
		if ((cols <= 0) || (rows <= 0) || hazards.empty()) return false;
		const float reach = maxHazardRange + margin;
		const int x0 = Cell(x - reach, cols), x1 = Cell(x + reach, cols);
		const int z0 = Cell(z - reach, rows), z1 = Cell(z + reach, rows);
		for (int cz = z0; cz <= z1; ++cz) {
			for (int cx = x0; cx <= x1; ++cx) {
				const int b = cz * cols + cx;
				if (hazardCells[b].empty()) continue;
				const float bx = std::clamp(x, cx * CELL, (cx + 1) * CELL), bz = std::clamp(z, cz * CELL, (cz + 1) * CELL);
				const float edge = hazardCellMax[b] + margin;
				// the map's edge buckets also hold clamped positions beyond the map: never skipped
				const bool border = (cx == 0) || (cz == 0) || (cx == cols - 1) || (cz == rows - 1);
				if (!border && ((x - bx) * (x - bx) + (z - bz) * (z - bz) >= edge * edge)) continue;
				for (int i : hazardCells[b]) {
					const Hazard& h = hazards[i];
					const float rr = h.r + margin;
					if ((x - h.x) * (x - h.x) + (z - h.z) * (z - h.z) >= rr * rr) continue;
					if (test(h)) return true;
				}
			}
		}
		return false;
	}

	// Largest true reach of a launcher def over the map's height span (ArtilleryTask.cpp ArtyReachBound):
	// def id -> (bound, height span it was computed for).
	std::unordered_map<int, std::pair<float, float>> reachBound;

	// CIRCUIT_ARTY_VERIFY: the old full-scan code run beside the new one on the same inputs.
	struct VerifyStat { uint64_t calls = 0, differ = 0; double newMs = 0.0, oldMs = 0.0; };
	std::unordered_map<std::string, VerifyStat> verify;
	int verifyFlushFrame = -1;
	int verifyStructureBuilds = 0, verifyMobileBuilds = 0;  // builds counted at the last flush

	int StructureBuilds() const { return structureBuilds; }
	int MobileBuilds() const { return mobileBuilds; }
	size_t MobileHazardCount() const { return hazards.size(); }

private:
	static int Cell(float c, int n) {
		if (!(c >= 0.f)) return 0;  // negative or NaN
		const float k = c / CELL;
		if (k >= float(n - 1)) return n - 1;
		return int(k);
	}
	int Bucket(float x, float z) const { return Cell(z, rows) * cols + Cell(x, cols); }

	bool structuresBuilt = false;
	unsigned builtStructureRevision = 0, builtStaticEpoch = 0;
	size_t builtBuckets = 0;
	int structureBuilds = 0;

	int cols = 0, rows = 0;
	std::vector<std::vector<int>> hazardCells;
	std::vector<float> hazardCellMax;
	std::vector<int> hazardTouched;
	std::vector<Hazard> hazards;
	float maxHazardRange = 0.f;
	int builtFrame = -1;
	unsigned builtRevision = 0, builtEpoch = 0;
	int askFrame = -1;
	unsigned askRevision = 0, askEpoch = 0;
	int mobileBuilds = 0;
};

}  // namespace circuit

#endif  // SRC_CIRCUIT_TASK_FIGHTER_ARTYENEMYINDEX_H_
