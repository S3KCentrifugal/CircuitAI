#include "control/kernel/CommanderHelp.h"
#include <cstdio>
#include <cstdlib>

using namespace circuit::commander::help;
#define CHECK(x) do { if (!(x)) { std::printf("FAILED %s:%d %s\n", __FILE__, __LINE__, #x); std::exit(1); } } while (0)

int main()
{
	// In reach before a walk, even when the walk is to a higher tech unit.
	std::vector<Offer> offers = {{1, 400, 3, true}, {2, 90, 1, false}, {3, 60, 1, false}, {4, 100, 2, false}};
	Shortlist(offers, 3);
	CHECK(offers.size() == 3);
	CHECK(offers[0].id == 4 && offers[1].id == 3 && offers[2].id == 2);
	// Equal offers: the lowest id, so the choice never alternates.
	offers = {{9, 50, 0, false}, {5, 50, 0, false}};
	Shortlist(offers, 4);
	CHECK(offers.size() == 2 && offers[0].id == 5);
	offers.clear();
	Shortlist(offers, 4);
	CHECK(offers.empty());
	// The commander stops as soon as the site is in reach, and does not move for one that is.
	Spot stand = StandPoint({0, 0}, {300, 400}, 100);
	CHECK(std::fabs(stand.x - 240) < .01f && std::fabs(stand.z - 320) < .01f);
	stand = StandPoint({7, 9}, {50, 9}, 100);
	CHECK(stand.x == 7 && stand.z == 9);
	// 300 build time left at 100 a second is 3 s of work: not worth a 5 s walk.
	CHECK(!WorthWalk(300, 100, 185, 37, 3));
	CHECK(!WorthWalk(900, 100, 185, 37, 3));
	CHECK(WorthWalk(1000, 100, 185, 37, 3));
	CHECK(!WorthWalk(300, 100, 37, 37, 3));
	CHECK(WorthWalk(400, 100, 37, 37, 3));
	CHECK(Direct(300, 300) && Direct(400, 300) && !Direct(500, 300) && !Direct(-1, 300));
	CHECK(WorthWalk(10, 100, 0, 37, 3));
	// Lane window.
	CHECK(WalkAllowed(500, 400, 150, 1000, 1300, 400));
	CHECK(!WalkAllowed(560, 400, 150, 1000, 1300, 400));
	CHECK(!WalkAllowed(100, 400, 150, 800, 1300, 400));
	std::puts("commander_help_test OK");
	return 0;
}
