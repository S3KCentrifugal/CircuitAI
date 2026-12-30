#pragma once
#include <algorithm>

// Owner 2026-12-29: the one rule every commander retreat asks about its cloak.
// 20 live games: 42 minutes of visible retreat with the energy to hide, much of
// it because each retreat owner had its own fixed bank limit. Pure arithmetic,
// no engine calls (tests/commander_retreat_cloak_test.cpp).
namespace circuit { namespace commander { namespace retreatcloak {

constexpr float ENDLESS = 1e9f;

// Seconds the bank plus spare income keeps a cloak of `cost` E/s running. `pull`
// is everything the team asks for, a running cloak included; `running` gives that
// cloak's own upkeep back so it is not counted twice (0 while uncloaked). A pull
// above income is not charged to the bank: it includes builders that wait for
// metal and spend nothing. In 248 half-second samples of four test games with
// 5,000 E or more banked, the asked-for pull said the bank would lose 1,600 to
// 6,300 E in 5 s; one of them ended under 1,000 E.
inline float Runway(float bank, float income, float pull, float cost, float running) {
	const float drain = cost - std::max(0.f, income + running - pull);
	return drain <= 1.f ? ENDLESS : bank / drain;
}

// On at `start` seconds, kept down to `keep`: the gap stops the on/off flicker.
inline bool Allowed(float runway, bool on, float start, float keep) {
	return runway >= (on ? keep : start);
}

// The enemies in D-gun reach that can hit the commander kill it within `seconds`.
inline bool Lethal(float health, float dps, float seconds) {
	return dps > 0.f && seconds > 0.f && health <= dps * seconds;
}

}}} // namespace circuit::commander::retreatcloak
