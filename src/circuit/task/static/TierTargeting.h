#pragma once

// Engine-free tiered target choice for a super weapon whose script hands it a
// roster of target defs in tiers (lolcannons, owner 2026-10-26). CSuperTask
// feeds every enemy of the roster in range through Better(); the policy - which
// defs, which tier - stays in script (systems/construction/lolcannon.as).

#include <algorithm>
#include <cmath>
#include <numeric>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace circuit::tier {

struct Candidate {
	int id;        // enemy unit id
	int tier;      // 1 fires first
	float cost;    // metal
	float sqDist;  // squared 2D distance from the weapon
	float x = 0.f, z = 0.f;  // map position (areas)
};

// Does `c` beat `best`? The lower tier wins. Inside a tier the target already
// under fire (currentId) is kept while it is a candidate, so a rapid-fire gun
// does not swing between two equal targets; else the dearer, then the nearer.
inline bool Better(const Candidate& c, const Candidate* best, int currentId)
{
	if (best == nullptr) return true;
	if (c.tier != best->tier) return c.tier < best->tier;
	if (best->id == currentId) return false;
	if (c.id == currentId) return true;
	if (c.cost != best->cost) return c.cost > best->cost;
	return c.sqDist < best->sqDist;
}

// The rank before any grouping: lower tier, dearer, nearer, lower id.
inline bool Ranks(const Candidate& a, const Candidate& b)
{
	if (a.tier != b.tier) return a.tier < b.tier;
	if (a.cost != b.cost) return a.cost > b.cost;
	if (a.sqDist != b.sqDist) return a.sqDist < b.sqDist;
	return a.id < b.id;
}

/*
 * Areas (owner 2026-10-27): the gun works through target areas, not single
 * targets. The best target left seeds an area; every candidate left within
 * `radius` of it joins. An area ranks by its best tier, then by the metal of
 * its roster targets; it is aimed at its best target (Better, so the one under
 * fire is kept inside its tier). O(candidates x areas), and it stops once
 * maxAreas are formed and no later seed can rank among them.
 */
struct Area {
	int seedId;    // the area's best target: it names the area
	int tier;      // the best tier in it
	float metal;   // the metal of all roster targets in it
	float x, z;    // the seed's position
	int aim;       // index into the candidates: the target to fire at
};

inline bool AreaRanks(const Area& a, const Area& b)
{
	if (a.tier != b.tier) return a.tier < b.tier;
	return a.metal > b.metal;
}

inline std::vector<Area> BuildAreas(const std::vector<Candidate>& cs, float radius, int currentId, size_t maxAreas)
{
	std::vector<size_t> order(cs.size());
	std::iota(order.begin(), order.end(), size_t(0));
	std::sort(order.begin(), order.end(), [&cs](size_t a, size_t b) { return Ranks(cs[a], cs[b]); });
	std::vector<bool> taken(cs.size(), false);
	std::vector<Area> areas;
	const float sqRadius = radius * radius;
	for (size_t o = 0; o < order.size(); ++o) {
		const Candidate& seed = cs[order[o]];
		if (taken[order[o]]) continue;
		if ((areas.size() >= maxAreas) && (seed.tier > areas.back().tier)) break;
		Area a{seed.id, seed.tier, 0.f, seed.x, seed.z, int(order[o])};
		for (size_t k = o; k < order.size(); ++k) {
			const size_t j = order[k];
			if (taken[j]) continue;
			const float dx = cs[j].x - seed.x, dz = cs[j].z - seed.z;
			if (dx * dx + dz * dz > sqRadius) continue;
			taken[j] = true;
			a.metal += cs[j].cost;
			if (Better(cs[j], &cs[a.aim], currentId)) a.aim = int(j);
		}
		areas.push_back(a);
	}
	std::stable_sort(areas.begin(), areas.end(), AreaRanks);
	if (areas.size() > maxAreas) areas.resize(maxAreas);
	return areas;
}

/*
 * Likely killed (owner 2026-11-12): a lolcannon keeps firing at the last-seen
 * image of a structure in the fog after its shell killed it. A big death blast
 * (fusion, advanced fusion, advanced geothermal) digs a crater the AI can read
 * in the synced heightmap, so the ground round a big-blast roster structure is
 * watched: its height at BLAST_RING_POINTS points on a ring just outside the
 * footprint, kept while the structure is known alive (in radar or LOS). Out of
 * sight, a ring where at least `minPoints` points sank by `drop` elmos or more
 * in one go and on opposite sides (BurstOf) is a blast. The engine leaves the ground under a standing building alone, so
 * only the ring counts. The cannon shells themselves dig little (crater
 * strength ~ (radius x 0.1)^0.6, about a tenth of an advanced fusion's) and
 * only inside their own small bowl, so one shell cannot sink a whole ring.
 * Engine crater (BasicMapDamage): a bowl to about 0.55 of the blast radius,
 * a raised lip beyond it, so the ring sits at 0.3 of the radius, at least
 * `footprint + margin`, at most 0.45 of the radius; a blast too small to put
 * the ring outside the footprint is not watched.
 */
constexpr int BLAST_RING_POINTS = 8;

// The ring radius for a death blast of `blastRadius` round a footprint of half
// diagonal `footHalfDiag`; 0 when the bowl would not reach past the footprint.
inline float BlastRingRadius(float blastRadius, float footHalfDiag, float margin = 24.f)
{
	const float lo = footHalfDiag + margin, hi = blastRadius * 0.45f;
	if ((blastRadius <= 0.f) || (lo > hi)) return 0.f;
	return std::min(hi, std::max(lo, blastRadius * 0.3f));
}

/*
 * How deep the ring should sink (owner 2026-11-12: use what the ground restore
 * measured). The engine's own crater (BasicMapDamage::Explosion): depth =
 * 3 x strength^0.6 x profile(distance / radius) / hardness, strength =
 * min(radius x 10, damage) x craterMult (CGameHelper::Explosion; 1 for unit
 * death blasts). Checked against the restore runs (BAR\afus-restore-runs, Forge
 * v2.3, 9ef618b2: an advanced fusion digs 22-38 elmos at its centre, a 6-16
 * elmo bowl) and this kit's Proving Grounds runs (ring 192 sank 2.5-3.2): a
 * fixed Forge depth predicted 17 there, so depth is read through the map's
 * hardness (Map_getHardness; per-terrain-type modifiers ignored, 1 on most
 * maps). `scale` is a calibration lever, 1 = the engine's formula.
 */
inline float CraterProfile(float rel)
{
	if ((rel < 0.f) || (rel >= 1.f)) return 0.f;
	constexpr float PI = 3.14159265f;
	const float c1 = std::cos((rel - 0.1f) * (PI + 0.3f));
	const float c2 = std::cos(std::max(0.0f, rel * 3.0f - 2.0f) * PI);
	return c1 * (1.0f - rel) * (0.5f + 0.5f * c2);
}

inline float CraterStrength(float blastRadius, float damage)
{
	return std::max(0.f, std::min(blastRadius * 10.f, damage));
}

inline float ExpectedRingDepth(float blastRadius, float damage, float ringRadius, float hardness, float scale = 1.f)
{
	const float s = CraterStrength(blastRadius, damage);
	if ((s <= 0.f) || (blastRadius <= 0.f) || (hardness <= 0.f) || (scale <= 0.f)) return 0.f;
	return scale * 3.f * std::pow(s, 0.6f) * CraterProfile(ringRadius / blastRadius) / hardness;
}

/*
 * The ally team's blast ledger (owner 2026-11-12: a mark holds for every
 * lolcannon of ours, and of any allied BARb): CAllyTeam owns one and keeps the
 * rings and marks itself from the start of the game (WatchBlasts, owner
 * 2026-12-31: a ring read only while a cannon stood never marked a site scouted
 * before it); every lolcannon's CSuperTask reads them. Keyed by enemy unit id;
 * the def id and position are kept because the engine recycles unit ids, so a
 * mark binds only to the same def at the same spot (a rebuild there is a new
 * id). All BARb instances of a process run on one thread.
 */
struct GroundRing {
	float x = 0.f, z = 0.f, radius = 0.f;
	float drop = 2.f;  // the sink a point must show for its def
	int defId = -1;
	int frame = -1;    // when h was read
	int sunk = 0;      // points sunk at the last check out of sight (logged on change)
	float h[BLAST_RING_POINTS] = {};
	// the last two readings, newest first: h itself while the structure is in sight
	float last[2][BLAST_RING_POINTS] = {};
	bool strays = false;  // enough points sank, but not by its own blast (logged once)
};
struct LikelyKilled {
	int frame = -1;    // marked
	int defId = -1;
	float x = 0.f, z = 0.f;
};
/*
 * Reactor debris (owner 2026-12-30): the wreck or heap of ANY fusion, advanced
 * fusion or advanced geothermal proves its site was destroyed. Features are not
 * limited to our LOS in BAR (featureVisibility 3), so CAllyTeam::ScanReactorDebris
 * lists them from the start of the game and keeps when each was first there.
 * Every roster structure within the site's radius that was last seen before that
 * frame is off the lolcannons' roster until radar or LOS shows it again: its
 * last-seen frame is then newer than the debris. A site stays on the list after
 * its debris is reclaimed or shot away: only scouting reopens it.
 */
struct DebrisSite {
	float x = 0.f, z = 0.f, radius = 0.f;
	int frame = -1;        // the debris was first there
	int defId = -1;        // the reactor that died
	int featureId = -1;    // the debris, while it lies there
	bool heap = false;
	bool present = false;  // at the last scan
	bool struckOff = false;  // a lolcannon struck targets off for it: scouts were asked for
};

// The unit a debris feature is of ("armfus_dead", "armfus_heap" -> "armfus"), "" for any other feature.
inline std::string DebrisOf(const std::string& feature, bool& heap)
{
	if (feature.size() <= 5) return "";
	const std::string tail = feature.substr(feature.size() - 5);
	heap = (tail == "_heap");
	return (heap || (tail == "_dead")) ? feature.substr(0, feature.size() - 5) : "";
}

// Fusions, advanced fusions and advanced geothermals, land and sea, of the three factions.
inline bool IsReactorName(const std::string& unit)
{
	static const std::unordered_set<std::string> names = {
		"armfus", "armckfus", "armuwfus", "corfus", "coruwfus", "legfus", "leganavalfusion",
		"armafus", "corafus", "legafus",
		"armageo", "armuwageo", "corageo", "coruwageo", "legageo",
	};
	return names.find(unit) != names.end();
}

// New debris: a new site, unless it is an older wreck shot down to its heap (same
// reactor, its wreck gone since the last scan, within `slack`): that is no new
// death, the site keeps its frame. True when a site was added.
inline bool AddDebris(std::vector<DebrisSite>& sites, const DebrisSite& d, float slack = 96.f)
{
	if (d.heap) {
		for (DebrisSite& s : sites) {
			if (s.present || s.heap || (s.featureId < 0) || (s.defId != d.defId)) continue;
			if ((s.x - d.x) * (s.x - d.x) + (s.z - d.z) * (s.z - d.z) > slack * slack) continue;
			s.featureId = d.featureId;
			s.heap = s.present = true;
			return false;
		}
	}
	sites.push_back(d);
	sites.back().present = true;
	return true;
}

// The debris that proves a structure at (x, z) dead: the newest site over it whose debris
// appeared after the structure was last seen; -1 none. minRadius: the least a site covers.
inline int DebrisOver(const std::vector<DebrisSite>& sites, float x, float z, int lastSeen, float minRadius)
{
	int best = -1;
	for (int i = 0; i < int(sites.size()); ++i) {
		const DebrisSite& s = sites[i];
		if ((s.frame <= lastSeen) || ((best >= 0) && (s.frame <= sites[best].frame))) continue;
		const float r = std::max(minRadius, s.radius);
		if ((s.x - x) * (s.x - x) + (s.z - z) * (s.z - z) <= r * r) best = i;
	}
	return best;
}

// What the crater watch asks of a structure and its ring. These hold from the start
// of the game; the first lolcannon's script writes its own over them
// (CSuperTask::SetTierBlastWatch, SetTierBlastDepth; settings/shared/lolcannon.as Blast*).
struct BlastWatch {
	float minRadius = 200.f;  // the smallest death blast watched; <= 0: off
	float drop = 0.5f;        // the drop line's floor
	float scale = 2.8f;       // ExpectedRingDepth
	float share = 0.35f;      // the drop line: this share of the expected ring depth
	int points = 4;           // ring points that must sink, in one go (BurstOf)
};

// A new blast: the first lolcannon it is in reach of has it scouted, once.
struct BlastSite {
	float x = 0.f, z = 0.f;
	int frame = -1;
};
constexpr int BLAST_SITE_FRAMES = 30 * 120;  // older news is not scouted

struct BlastLedger {
	BlastWatch watch;
	std::vector<BlastSite> fresh;
	std::vector<DebrisSite> debris;
	std::unordered_set<int> features;              // every feature id at the last debris scan
	std::unordered_map<int, GroundRing> rings;     // big-blast roster structure -> ground while last known alive
	std::unordered_map<int, LikelyKilled> marks;   // enemy id -> its mark
};

// Takes the newest blast within `reach` of (x, z) off the list, with every older one
// there; false when there is none.
inline bool ClaimBlast(std::vector<BlastSite>& fresh, float x, float z, float reach, BlastSite& out)
{
	bool found = false;
	for (size_t i = 0; i < fresh.size();) {
		const float dx = fresh[i].x - x, dz = fresh[i].z - z;
		if (dx * dx + dz * dz > reach * reach) { ++i; continue; }
		if (!found || (fresh[i].frame >= out.frame)) out = fresh[i];
		found = true;
		fresh.erase(fresh.begin() + i);
	}
	return found;
}

inline bool MarkMatches(const LikelyKilled& m, int defId, float x, float z, float slack = 24.f)
{
	return (m.defId == defId) && (std::abs(m.x - x) <= slack) && (std::abs(m.z - z) <= slack);
}

// The drop a ring point must show: `share` of the expected depth, at least `floor`.
inline float BlastDropLine(float expected, float share, float floor)
{
	return std::max(floor, expected * share);
}

// How many ring points sank by `drop` or more from `before` to `now`.
inline int SunkPoints(const float* before, const float* now, int n, float drop)
{
	int sunk = 0;
	for (int i = 0; i < n; ++i) {
		if (before[i] - now[i] >= drop) ++sunk;
	}
	return sunk;
}

// A blast at the ring: enough points sank.
inline bool RingBlasted(const float* before, const float* now, int n, float drop, int minPoints)
{
	return SunkPoints(before, now, n, drop) >= std::max(1, minPoints);
}

/*
 * Its own blast, not dents that add up (owner's test games 2026-12-31: a living
 * energy storage was marked dead because a turret, a converter and a Juno went up
 * beside it in five minutes: the engine levels the ground under every new
 * building, and that sank 1, 3, then 4 of its 8 ring points). A structure's own
 * death blast sinks the ring in one go and on every side (replays of both games:
 * 32 of the 38 deaths that sank any point sank 6 to 8 within two checks; the six
 * missed, five of them in one tight block of Olympuses, sank 3). One new neighbour lowers one side only: levelling ends
 * 24 elmos past its footprint (CBuilder::UpdateTerraform), and a watched
 * structure's own reaches 24 or more from its centre. A nuke beside a storage that
 * lived sank 5 points, side by side. So `minPoints` points must sink in one go, with both ends of at least
 * BLAST_RING_PAIRS of the ring's diameters among them (a standing neighbour
 * shields the points under it, so not all 8 are asked for). `last`: the two
 * readings before `now`; two, as a blast is dug over some 10 frames and can
 * straddle a reading.
 */
constexpr int BLAST_RING_PAIRS = 2;

struct RingBurst {
	int points = 0;  // sunk in one go
	int pairs = 0;   // diameters with both ends sunk in one go
	bool IsBlast(int minPoints) const { return (points >= std::max(1, minPoints)) && (pairs >= BLAST_RING_PAIRS); }
};

inline RingBurst BurstOf(const float last[2][BLAST_RING_POINTS], const float* now, float drop)
{
	RingBurst best;
	for (int k = 0; k < 2; ++k) {
		RingBurst b;
		b.points = SunkPoints(last[k], now, BLAST_RING_POINTS, drop);
		for (int i = 0; i < BLAST_RING_POINTS / 2; ++i) {
			const int j = i + BLAST_RING_POINTS / 2;
			if ((last[k][i] - now[i] >= drop) && (last[k][j] - now[j] >= drop)) ++b.pairs;
		}
		if ((b.pairs > best.pairs) || ((b.pairs == best.pairs) && (b.points > best.points))) best = b;
	}
	return best;
}

// A likely-killed target, when it stays a target at all (SetTierBlastWatch's
// penalty >= 0), falls `penalty` tiers (below every live tier of the
// roster, 1-6) and adds no metal to its area, until it is seen again.
inline Candidate Downranked(Candidate c, int penalty)
{
	c.tier += std::max(0, penalty);
	c.cost = 0.f;
	return c;
}

/*
 * The rotation through the areas (owner 2026-10-27), like the nuke silo's
 * no-repeat: Ragnarok and Calamity dwell on an area for a time, Starfall for a
 * number of shots, then the next area down, and from the last back to the top.
 */
struct Rotation {
	int index = 0;    // the area under fire, 0 = the top
	int since = 0;    // the frame it took that area
	int shots = 0;    // shots fired at that area
	int topId = -1;   // the top area's seed at the last scan
};

// Fresh scouting changed the top area: its old seed is gone (dead, or out of
// sight for a mobile one), or the new seed is a target the last scan did not
// have. A reshuffle among targets already known is not fresh news.
inline bool TopChanged(int oldTop, int newTop, bool oldTopStill, bool newTopSeenBefore)
{
	return (newTop != oldTop) && ((oldTop < 0) || !oldTopStill || !newTopSeenBefore);
}

inline void Restart(Rotation& r, int frame)
{
	r.index = 0;
	r.since = frame;
	r.shots = 0;
}

// The next area once the dwell is up (dwellShots > 0 counts shots, else
// frames); areas is how many there are now. True when the area changed.
inline bool Advance(Rotation& r, int areas, int frame, int dwellFrames, int dwellShots)
{
	if (r.index >= areas) {
		const bool moved = (r.index != 0);
		Restart(r, frame);
		return moved;
	}
	const bool due = (dwellShots > 0) ? (r.shots >= dwellShots) : (frame - r.since >= dwellFrames);
	if (!due) return false;
	const int next = (r.index + 1) % areas;
	const bool moved = (next != r.index);
	r.index = next;
	r.since = frame;
	r.shots = 0;
	return moved;
}

/*
 * Shields (owner 2026-11-20). BAR's block shields (Keeper armgate, Overseer
 * corgate, Soteria legdeflector: radius 550, 6175 power, 130 regen; the
 * floating and T3 ones larger) stop every plasma shell that crosses into the
 * sphere while it is up (unit_shield_behaviour.lua: the shell's shield damage
 * goes to the sphere it hit, the shell is gone). The sphere is centred on the
 * shield weapon's emit point; for these buildings that is the unit's base
 * position (headless arena 2026-11-20: weapon vector dy 0, absorbed shells
 * ended on that sphere within 60 elmos). A shell coming from outside every
 * sphere must pass through each sphere its path enters before it lands, so a
 * target is protected by every live shield whose sphere the shot's arc enters:
 * the ones round the target (they contain it) and any the arc dips through on
 * the way down (a low Ragnarok or Calamity arc, about 17 degrees at 4800 elmos;
 * the Starfall's 72 degree high arc rarely). Death blasts are not projectiles
 * and are not stopped (the gadget negates only damage with an attacker).
 */
struct Sphere {
	float x, y, z, r;
};

// Shields whose sphere holds the point (the target's middle).
inline int CoveringSpheres(float px, float py, float pz, const std::vector<Sphere>& s)
{
	int n = 0;
	for (const Sphere& c : s) {
		const float dx = px - c.x, dy = py - c.y, dz = pz - c.z;
		if (dx * dx + dy * dy + dz * dz < c.r * c.r) ++n;
	}
	return n;
}

/*
 * Shields a cannon shell's ballistic arc enters on its way from the muzzle
 * (m) to the target's middle (t): the engine's CCannon::GetWantedDir arc in
 * per-frame units, y(x) = y0 + x tanA - k x^2 with k = g (1 + tanA^2) / 2v^2,
 * the low root (Ragnarok, Calamity) or the high one (Starfall). Only spheres
 * within r of the line from muzzle to target in plan are sampled, every `step`
 * elmos: O(near spheres x dist / step), about 150 samples a sphere at 4800
 * elmos and step 32. -1 when the target is beyond the arc's reach.
 */
inline int ArcSpheres(float mx, float my, float mz, float tx, float ty, float tz,
	float speed, float gravity, bool high, float step, const std::vector<Sphere>& s)
{
	const float dx = tx - mx, dz = tz - mz;
	const float dist = std::sqrt(dx * dx + dz * dz);
	if ((speed <= 0.f) || (gravity <= 0.f)) return CoveringSpheres(tx, ty, tz, s);
	if (dist < 1.f) return CoveringSpheres(tx, ty, tz, s);
	const float dy = ty - my;
	const float v2 = speed * speed, g = gravity;
	const float disc = v2 * v2 - g * (g * dist * dist + 2.f * dy * v2);
	if (disc < 0.f) return -1;
	const float tanA = (high ? (v2 + std::sqrt(disc)) : (v2 - std::sqrt(disc))) / (g * dist);
	const float k = g * (1.f + tanA * tanA) / (2.f * v2);
	const float ux = dx / dist, uz = dz / dist;
	const float st = std::max(8.f, step);
	int n = 0;
	for (const Sphere& c : s) {
		// plan distance from the sphere's centre to the line of fire
		const float cx = c.x - mx, cz = c.z - mz;
		const float along = cx * ux + cz * uz;
		const float across = std::abs(-cx * uz + cz * ux);
		if ((across >= c.r) || (along < -c.r) || (along > dist + c.r)) continue;
		const float h = std::sqrt(std::max(0.f, c.r * c.r - across * across));   // the chord's half length in plan
		const float x0 = std::max(0.f, along - h), x1 = std::min(dist, along + h);
		bool in = false;
		for (float x = x0; (x <= x1) && !in; x += st) {
			const float px = mx + ux * x, pz = mz + uz * x;
			const float py = my + x * (tanA - k * x);
			const float ex = px - c.x, ey = py - c.y, ez = pz - c.z;
			in = (ex * ex + ey * ey + ez * ez < c.r * c.r);
		}
		if (!in) {   // the last sample: the target point itself
			const float ex = tx - c.x, ey = ty - c.y, ez = tz - c.z;
			in = (ex * ex + ey * ey + ez * ez < c.r * c.r);
		}
		if (in) ++n;
	}
	return n;
}

/*
 * The dwell on one area (owner 2026-11-20): `base` for an unshielded target
 * plus `perShield` for each shield its shot passes; frames for Ragnarok and
 * Calamity, shots (volleys) for the Starfall. Measured so that 90% of arena
 * trials kill the target in that time (tools/playtest/run_lolcannon_shield.py).
 */
struct Dwell {
	float base = 0.f, perShield = 0.f;
};

inline int DwellFor(const Dwell& d, int shields, int fallback)
{
	if ((d.base <= 0.f) && (d.perShield <= 0.f)) return fallback;
	return std::max(1, int(std::lround(d.base + d.perShield * float(std::max(0, shields)))));
}

} // namespace circuit::tier
