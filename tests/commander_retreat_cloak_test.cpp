// Owner 2026-12-29: the shared commander retreat cloak rule. The cases are
// moments of the 20 live games it was written for (BAR: 1,000 E/s moving cloak).
#include "control/kernel/CommanderRetreatCloak.h"

#include <cassert>
#include <iostream>

using namespace circuit::commander::retreatcloak;

int main() {
	constexpr float MOVING = 1000.f, START = 5.f, KEEP = 1.f;
	// Balanced economy: the bank alone pays.
	assert(Runway(5000.f, 1000.f, 1000.f, MOVING, 0.f) == 5.f);
	assert(Allowed(Runway(5000.f, 1000.f, 1000.f, MOVING, 0.f), false, START, KEEP));
	assert(!Allowed(Runway(4900.f, 1000.f, 1000.f, MOVING, 0.f), false, START, KEEP));
	// Nuclear Winter 26:44: storage full at 2,400 E with 1,700 E/s to spare. The
	// old 4,800 E limit could never pass; income pays this cloak for good.
	assert(Runway(2400.f, 2000.f, 300.f, MOVING, 0.f) == ENDLESS);
	assert(Allowed(Runway(2400.f, 2000.f, 300.f, MOVING, 0.f), false, START, KEEP));
	// A small bank without income stays visible.
	assert(!Allowed(Runway(2400.f, 300.f, 300.f, MOVING, 0.f), false, START, KEEP));
	// Flats and Forests 24:19: 7,019 E and rising, builders asking for 1,600 E/s more
	// than the income while they wait for metal. The bank alone pays 7 s.
	assert(Allowed(Runway(7019.f, 1760.f, 3356.f, MOVING, 0.f), false, START, KEEP));
	// The same demand with a small bank stays visible.
	assert(!Allowed(Runway(3000.f, 1760.f, 3356.f, MOVING, 0.f), false, START, KEEP));
	// Switching on must not change the answer: the cloak's own pull is given back.
	assert(Runway(5000.f, 1000.f, 2000.f, MOVING, MOVING) == Runway(5000.f, 1000.f, 1000.f, MOVING, 0.f));
	// Cells 10:04 toggled about its limit. On at 5 s, it now runs down to 1 s.
	bool on = false; int toggles = 0;
	for (float bank = 5200.f; bank > 0.f; bank -= 100.f) {
		const bool next = Allowed(Runway(bank, 1000.f, 1000.f + (on ? MOVING : 0.f), MOVING, on ? MOVING : 0.f), on, START, KEEP);
		toggles += next != on; on = next;
	}
	assert(toggles == 2 && !on);
	// Lethal: 3,700 HP under 10 Grunts (740 dps) dies in 5 s; under one it does not.
	assert(Lethal(3700.f, 740.f, 5.f));
	assert(!Lethal(3700.f, 74.f, 5.f));
	assert(Lethal(300.f, 74.f, 5.f));
	assert(!Lethal(300.f, 0.f, 5.f));
	assert(!Lethal(300.f, 74.f, 0.f)); // doctrine_lethal_seconds 0: T3 only
	std::cout << "commander_retreat_cloak_test: ok\n";
	return 0;
}
