// Owner 2026-12-30: D-gun shots of a retreating commander.
#include "control/kernel/CommanderRetreatShot.h"

#include <cassert>
#include <cmath>
#include <iostream>

using namespace circuit::commander;
using namespace circuit::commander::retreatshot;

int main() {
	constexpr float RANGE = 238.f; // BAR commander: 250 less the controller's 12
	auto enemy = [](float x, float vx) {
		Contact c; c.id = 1; c.pos = {x, 0}; c.velocity = {vx, 0}; c.radius = 16; c.cost = 50; c.health = 100; c.damage = 1000; return c;
	};
	std::vector<Contact> then;
	// Raider 200 away, following at the commander's own 37 elmos/s, 27 frames of delay (x10 test).
	Delay late; for (int i = 0; i < 60; ++i) { late.Arrived(27); late.Fired(30); }
	assert(std::abs(late.arrive - 27.f) < .1f && std::abs(late.fire - 30.f) < .1f);
	{
		const std::vector<Contact> now{enemy(200, -37)};
		const Point origin = Point{-37, 0} * late.WalkSeconds();
		Advance(now, late.FireSeconds(), then);
		assert(InReach(now[0], {}, RANGE) && InReach(then[0], origin, RANGE));
		// The old spot, 234 ahead of where it stood, is out of range on arrival; the new one is not.
		assert(Length(Point{234, 0} - origin) > 250.f);
		const Point aim = Aim(origin, then[0].pos, RANGE);
		assert(Length(aim - origin) <= RANGE);
		// The lane from anywhere near that origin still meets the enemy.
		for (float off : {-12.f, 0.f, 12.f}) {
			const Point from = origin + Point{0, off};
			const auto line = ScoreLine(then, from, aim - from, RANGE, 300, 12, 40, 12, 1);
			assert(line.requiredHit && line.kills == 1);
		}
	}
	// In reach now, walking away from it: gone when the shot would leave. No order.
	{
		const std::vector<Contact> now{enemy(230, 20)};
		Advance(now, late.FireSeconds(), then);
		assert(InReach(now[0], {}, RANGE) && !InReach(then[0], Point{-37, 0} * late.WalkSeconds(), RANGE));
	}
	// A live game's short delay keeps the same shot at 215 that x10 loses.
	{
		Delay live; for (int i = 0; i < 60; ++i) { live.Arrived(3); live.Fired(12); }
		const std::vector<Contact> now{enemy(215, 0)};
		Advance(now, live.FireSeconds(), then);
		assert(InReach(then[0], Point{-37, 0} * live.WalkSeconds(), RANGE));
		assert(!InReach(then[0], Point{-37, 0} * late.WalkSeconds(), RANGE - 10.f));
	}
	// A body half inside the range: the aim point itself stays inside it.
	assert(std::abs(Length(Aim({}, {244, 0}, RANGE)) - 230.f) < .01f);
	// On top of the commander: far enough out to have a direction.
	assert(std::abs(Length(Aim({}, {5, 0}, RANGE)) - 48.f) < .01f);
	// Friends move too: one that will have walked into the lane blocks it.
	{
		std::vector<Contact> now{enemy(200, 0), enemy(100, 0)};
		now[1].id = 2; now[1].friendly = true; now[1].pos = {100, 60}; now[1].velocity = {0, -60};
		assert(!ScoreLine(now, {}, {1, 0}, RANGE, 3000, 12, 40, 12, 1).blocked);
		Advance(now, 1.f, then);
		assert(ScoreLine(then, {}, {1, 0}, RANGE, 3000, 12, 40, 12, 1).blocked);
	}
	// Outliers are bounded.
	Delay d; d.Arrived(5000); d.Fired(-3);
	assert(d.arrive <= 6.f + 24.f * SMOOTH + .01f && d.FireSeconds() >= d.WalkSeconds());
	std::cout << "commander_retreat_shot_test ok\n";
}
