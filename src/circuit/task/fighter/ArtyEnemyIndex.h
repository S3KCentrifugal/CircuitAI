/*
 * ArtyEnemyIndex.h
 *
 * Owner 2026-12-16 (Starwatcher late game: "a more efficient way to run ArtySnipeStep when there are a lot of
 * spam units late game to loop through"). Every artillery helper in ArtilleryTask.cpp walked the AI's whole
 * enemy list (thousands of records late game, most of them spam) once or several times per launcher per
 * call: ArtyRealUnsafeAt up to 39 times per ArtyApproach99 call, DoubleHeavyShare once per heavy candidate.
 *
 * One picture per AI, rebuilt lazily by the first reader of a frame, read by every launcher of that AI:
 *  - infoStatics, infoStaticArty, infoPorcFirst: identified structures (and the two def subsets the snipe
 *    rules name), in the AI's enemy-info order (ascending id, CCircuitAI::EnemyInfos is a std::map), so a
 *    loop over them visits the same records in the same order as the full loop it replaces, minus the ones
 *    its own filter rejects (spam is mobile and never in them);
 *  - unitStatics, unitHeavies: the same over the ally team's enemy units (CEnemyManager's map order), for
 *    the snipe stage 0 / stage 2 loops and DoubleHeavyShare;
 *  - a 512-elmo bucket grid of every enemy info (QueryInfos), for the slow-launcher live pick: callers
 *    keep the original per-record filters and break distance ties by the lower id (the old loop's order);
 *  - the hazards of ArtyRealUnsafeAt (identified, surface-to-land, range > 0, mobile or listed porc) in a
 *    second grid with the largest range per bucket (AnyHazard).
 * Only membership and bucket come from the build; every live state (radar/LOS, hidden, dead, being built,
 * ghost gone, speed) is still read at the query, as before.
 *
 * Validity: the key is (frame, ally-team enemy revision, this AI's enemy-info epoch). The revision is bumped
 * by every enemy event and position update of the ally team (CAllyTeam), the epoch by every CEnemyInfo this
 * AI creates or deletes (CCircuitAI::Register/UnregisterEnemyInfo), so a stored pointer is never used after
 * its record changed or was freed. Engine callback thread only.
 *
 * Cost: build O(E) once per frame in which a launcher of this AI runs (E = known enemies); QueryInfos and
 * AnyHazard O(buckets in the window + records in them). Memory O(E) per AI, reused between builds.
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

	struct Entry { CEnemyInfo* e; float x, z; int id; };
	struct Hazard { const CEnemyInfo* e; float x, z, r; };

	bool Stale(int frame, unsigned revision, unsigned epoch) const {
		return (frame != builtFrame) || (revision != builtRevision) || (epoch != builtEpoch);
	}
	void Reset(int frame, unsigned revision, unsigned epoch, float mapWidth, float mapHeight) {
		builtFrame = frame; builtRevision = revision; builtEpoch = epoch;
		++builds;
		const int c = std::max(1, int(std::ceil(mapWidth / CELL)));
		const int r = std::max(1, int(std::ceil(mapHeight / CELL)));
		if ((c != cols) || (r != rows)) {
			cols = c; rows = r;
			cells.assign(size_t(cols) * rows, {});
			hazardCells.assign(size_t(cols) * rows, {});
			hazardCellMax.assign(size_t(cols) * rows, 0.f);
			touched.clear();
			hazardTouched.clear();
		} else {
			for (int b : touched) cells[b].clear();
			for (int b : hazardTouched) { hazardCells[b].clear(); hazardCellMax[b] = 0.f; }
			touched.clear();
			hazardTouched.clear();
		}
		entries.clear();
		hazards.clear();
		maxHazardRange = 0.f;
		infoStatics.clear();
		infoStaticArty.clear();
		infoPorcFirst.clear();
		unitStatics.clear();
		unitHeavies.clear();
		staticsHash = 0;
	}
	void AddInfo(CEnemyInfo* e, float x, float z, int id) {
		const int b = Bucket(x, z);
		if (cells[b].empty()) touched.push_back(b);
		cells[b].push_back(int(entries.size()));
		entries.push_back({e, x, z, id});
	}
	void AddHazard(const CEnemyInfo* e, float x, float z, float r) {
		const int b = Bucket(x, z);
		if (hazardCells[b].empty()) hazardTouched.push_back(b);
		hazardCells[b].push_back(int(hazards.size()));
		hazardCellMax[b] = std::max(hazardCellMax[b], r);
		hazards.push_back({e, x, z, r});
		maxHazardRange = std::max(maxHazardRange, r);
	}

	// Every enemy info whose bucket overlaps the square of `radius` around (x, z), in bucket order:
	// a caller that keeps "nearest" breaks equal distances by the lower id.
	template <class F>
	void QueryInfos(float x, float z, float radius, F&& visit) const {
		if ((cols <= 0) || (rows <= 0) || entries.empty()) return;
		const int x0 = Cell(x - radius, cols), x1 = Cell(x + radius, cols);
		const int z0 = Cell(z - radius, rows), z1 = Cell(z + radius, rows);
		for (int cz = z0; cz <= z1; ++cz) {
			for (int cx = x0; cx <= x1; ++cx) {
				for (int i : cells[cz * cols + cx]) visit(entries[i]);
			}
		}
	}

	// True when `test` accepts a hazard whose stored disc (r + margin) holds (x, z); the stored
	// position is the record's position for this key. A bucket is skipped when its nearest point is
	// beyond its largest range + margin. Order does not matter: the answer is "any".
	template <class F>
	bool AnyHazard(float x, float z, float margin, F&& test) const {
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
				// the bucket's own edge cells (0 and last) also hold clamped positions beyond the map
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

	std::vector<CEnemyInfo*> infoStatics;     // identified non-mobile, enemy-info (id) order
	std::vector<CEnemyInfo*> infoStaticArty;  // of those, the six static artillery (IsStaticArtyDef)
	std::vector<CEnemyInfo*> infoPorcFirst;   // identified, def in porc_first (Pulsar, Bulwark, Bastion), id order
	std::vector<CEnemyUnit*> unitStatics;     // ally-team enemy units, identified non-mobile, map order
	std::vector<CEnemyUnit*> unitHeavies;     // ally-team enemy units, def in threats or direct_threats, map order
	uint64_t staticsHash = 0;                 // order-free hash of infoStatics' ids (ArtyApproach99 memory)

	// Largest true reach of a launcher def over the map's height span (ArtilleryTask.cpp ArtyReachBound):
	// def id -> (bound, height span it was computed for).
	std::unordered_map<int, std::pair<float, float>> reachBound;

	// CIRCUIT_ARTY_VERIFY: the old full-scan code run beside the new one on the same inputs.
	struct VerifyStat { uint64_t calls = 0, differ = 0; double newMs = 0.0, oldMs = 0.0; };
	std::unordered_map<std::string, VerifyStat> verify;
	int verifyFlushFrame = -1;

	int Builds() const { return builds; }
	size_t Size() const { return entries.size(); }
	size_t HazardCount() const { return hazards.size(); }

private:
	static int Cell(float c, int n) {
		if (!(c >= 0.f)) return 0;  // negative or NaN
		const float k = c / CELL;
		if (k >= float(n - 1)) return n - 1;
		return int(k);
	}
	int Bucket(float x, float z) const { return Cell(z, rows) * cols + Cell(x, cols); }

	int cols = 0, rows = 0;
	std::vector<std::vector<int>> cells, hazardCells;
	std::vector<float> hazardCellMax;
	std::vector<int> touched, hazardTouched;
	std::vector<Entry> entries;
	std::vector<Hazard> hazards;
	float maxHazardRange = 0.f;
	int builtFrame = -1;
	unsigned builtRevision = 0, builtEpoch = 0;
	int builds = 0;
};

}  // namespace circuit

#endif  // SRC_CIRCUIT_TASK_FIGHTER_ARTYENEMYINDEX_H_
