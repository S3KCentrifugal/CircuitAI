// Owner 2026-12-25: the named battlegroup record of the unit monitor's feed
// (control/kernel/SquadRecord.h). The Brush Guard line is also the widget test's input
// (tests/unit_monitor_widget_test.py): change both together.
#include "control/kernel/SquadRecord.h"

#undef NDEBUG
#include <cassert>
#include <cstdio>
#include <limits>

using namespace circuit::squad_record;
using circuit::battle_group::Order;
using circuit::defensive::Phase;

int main() {
	View v;
	v.id = 12; v.label = "Brush Guard"; v.templateName = "brush_guard"; v.taskId = "0x1a";
	v.defense = 2; v.launched = true; v.phase = Phase::PEEL; v.target = 77;
	v.x = 100.4f; v.z = 200.f; v.goalX = 900.f; v.goalZ = 800.f;
	v.own = 1500.f; v.hostile = 0.f; v.momentum = -0.256f; v.killed = 300.f; v.lost = 450.f; v.ageSeconds = 95;
	v.members = {1, 2, 3};
	assert(Format(v) == "S,12,Brush Guard,brush_guard,brush,pulling_back,none,1,0,0x1a,77,100,200,900,800,1500,0,-0.26,300,450,95,1:2:3,;");

	// No route, target or goal yet; an escort lists its guns.
	View e;
	e.id = 3; e.label = "bot artillery escort 1"; e.templateName = "t2_rocket_escort"; e.escort = true;
	e.members = {9}; e.escorted = {20, 21};
	assert(Format(e) == "S,3,bot artillery escort 1,t2_rocket_escort,escort,gathering,none,0,0,-,-1,-1,-1,-1,-1,0,0,0.00,0,0,0,9,20:21;");

	// A label cannot forge a field or a record, and a value is never "nan".
	e.label = "a,b;c:d|e\nf"; e.own = std::numeric_limits<float>::quiet_NaN();
	const std::string forged = Format(e);
	assert(forged.find("S,3,a b c d e f,") == 0 && forged.find("nan") == std::string::npos);
	assert(forged.find(';') == forged.size() - 1);

	const auto state = [](View s) { return std::string(State(s)); };
	View s; s.launched = true;
	s.order = Order::ATTACK; assert(state(s) == "attack" && std::string(Kind(s)) == "battle");
	s.shellMode = 1; assert(state(s) == "charging_shooter");
	s.shellMode = 2; assert(state(s) == "leaving_shelling");
	s.homeward = true; assert(state(s) == "walking_home");
	s = View{}; s.shellMode = 2; assert(state(s) == "leaving_shelling");   // pulled off its rally before the launch
	s = View{}; s.launched = true; s.defense = 1; assert(state(s) == "seeking" && std::string(Kind(s)) == "intercept");
	s.order = Order::HOLD; assert(state(s) == "hold");
	s.defenseState = 6; assert(state(s) == "patrolling");
	s.defenseState = 7; assert(state(s) == "unreachable");
	s = View{}; s.launched = true; s.defense = 4; s.phase = Phase::ASSAULT; s.defenseState = 4; assert(state(s) == "assaulting");
	s.defenseState = 5; assert(state(s) == "seeking");
	s = View{}; s.launched = true; s.defense = 2; s.defenseState = 1; assert(state(s) == "blocked_by_heavy_porc");
	s = View{}; s.launched = true; s.reserve = true; s.reserveMode = 2;
	assert(state(s) == "sniping" && std::string(Kind(s)) == "reserve");
	std::puts("squad_record_test: ok");
	return 0;
}
