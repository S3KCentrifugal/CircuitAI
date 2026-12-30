#pragma once
#include "control/kernel/CommanderCombat.h"

// Owner 2026-12-30: a retreating commander D-guns what is in range, quickly, and
// lets the shot go once the target has left range: no chase, no second try while
// it stays out. What a shot is worth is still ScoreLine's answer.
//
// The order used to aim at the far end of the lane, range - 4 from where the
// commander stood. It arrives some frames later, the commander has walked on,
// that spot is out of range, and the engine turns the commander round to walk
// back to it: 104 of 150 retreat shots in seven test games (Dec 30) never fired
// although most enemies were still in reach. Now both sides are put where they
// will be and the order aims at the enemy itself; the projectile flies its full
// range either way. Pure arithmetic, no engine calls
// (tests/commander_retreat_shot_test.cpp).
namespace circuit { namespace commander { namespace retreatshot {

constexpr float AIM_MARGIN = 8.f;  // elmos the aim point stays inside the range
constexpr float AIM_MIN = 48.f;    // nearer than this the direction is unsteady
constexpr float SMOOTH = .2f;

// How late orders act, in frames, learned from this AI's own shots: a live game,
// a lagging host and a test at x10 speed differ by a factor of ten.
struct Delay {
	float arrive = 6.f;  // the order is in the engine's queue: the walk stops
	float fire = 14.f;   // the shot leaves the gun
	void Arrived(int frames) { arrive += (std::clamp(float(frames), 1.f, 30.f) - arrive) * SMOOTH; }
	void Fired(int frames) { fire += (std::clamp(float(frames), 1.f, 40.f) - fire) * SMOOTH; }
	float WalkSeconds() const { return arrive / 30.f; }
	float FireSeconds() const { return std::max(arrive, fire) / 30.f; }
};

inline bool InReach(const Contact& c, Point from, float range) {
	return Length(c.pos - from) <= range + c.radius * .5f;
}

// The ground spot to order: the enemy where the shot meets it, inside the range.
inline Point Aim(Point origin, Point lead, float range) {
	const Point way = lead - origin;
	return origin + Normal(way) * std::clamp(Length(way), AIM_MIN, std::max(AIM_MIN, range - AIM_MARGIN));
}

// Every contact, friends too, moved along its velocity to the moment of the shot.
inline void Advance(const std::vector<Contact>& now, float seconds, std::vector<Contact>& then) {
	then = now;
	for (auto& c : then) c.pos = c.pos + c.velocity * seconds;
}

}}} // namespace circuit::commander::retreatshot
