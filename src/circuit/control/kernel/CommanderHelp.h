#pragma once
// Owner 2026-12-30: which nearby work a FRONT commander with nothing of its own
// to build takes next (CommanderHelp.cpp). Engine free.
// Tests: tests/commander_help_test.cpp.
#include <algorithm>
#include <cmath>
#include <vector>

namespace circuit::commander::help {

struct Offer {
	int id = -1;
	float distance = 0;  // commander to the frame or the damaged unit
	float tech = 0;      // damaged units: the higher tech first
	bool walk = false;   // outside build reach: the commander has to walk to it
};

// Work the commander reaches from where it stands comes before any walk; then
// the higher tech (repairs only, 0 for frames), the nearest, the lowest id.
inline bool Before(const Offer& a, const Offer& b)
{
	if (a.walk != b.walk) return !a.walk;
	if (a.tech != b.tech) return a.tech > b.tech;
	if (a.distance != b.distance) return a.distance < b.distance;
	return a.id < b.id;
}

// The best few only: each one tried costs reach, threat and clearance checks.
inline void Shortlist(std::vector<Offer>& offers, size_t most)
{
	const size_t n = std::min(most, offers.size());
	std::partial_sort(offers.begin(), offers.begin() + n, offers.end(), Before);
	offers.resize(n);
}

struct Spot { float x = 0, z = 0; };

// Where the commander works from: here when the site is within reach, else the
// first point of the straight walk from which it is.
inline Spot StandPoint(Spot from, Spot site, float reach)
{
	const float dx = site.x - from.x, dz = site.z - from.z;
	const float gap = std::sqrt(dx * dx + dz * dz);
	if (gap <= reach || gap <= 0) return from;
	const float t = (gap - reach) / gap;
	return {from.x + dx * t, from.z + dz * t};
}

// A walk is worth it when at least as long is left to help as it takes, and never
// less than `seconds`.
// work: build time left; power: build speed of those already on it; walk in elmos.
inline bool WorthWalk(float work, float power, float walk, float speed, float seconds)
{
	if (walk <= 0) return true;
	if (speed <= 0) return false;
	return power <= 0 || work / power >= walk / speed + std::max(seconds, walk / speed);
}

// The way there goes round something: the commander would walk off first and give
// up on the way. route < 0: no way.
inline bool Direct(float route, float straight)
{
	return route >= 0 && route <= straight * 1.3f + 64.f;
}

// A walk to help never leaves the lane window nor goes back past `behind`.
inline bool WalkAllowed(float laneDistance, float laneWidth, float margin, float siteProgress, float ownProgress, float behind)
{
	return laneDistance <= laneWidth + margin && siteProgress >= ownProgress - behind;
}

} // namespace circuit::commander::help
