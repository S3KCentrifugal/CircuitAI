/*
 * PerfOptions.h
 *
 * Switches for the late-game performance changes, so one game can run them on some teams
 * and the old behaviour on others (paired comparison, same DLL). Everything is on by default.
 *
 *   CIRCUIT_PERF_OFF="0,1,2:1,2;*:3"   teams 0-2 without items 1 and 2, item 3 off for everyone
 */

#ifndef SRC_CIRCUIT_UTIL_PERFOPTIONS_H_
#define SRC_CIRCUIT_UTIL_PERFOPTIONS_H_

#include <cstdlib>
#include <set>
#include <sstream>
#include <string>
#include <utility>

namespace circuit {
namespace perfopt {

enum Item: int {
	BOMBER_SUPPORT = 1,  // bomber support keeps its target, skips cheap units, sends what the target needs
	AIR_ORDERS = 2,      // air groups: an order only to units that lack it, spread over several frames
	STAGGER = 3,         // the AIs' once-a-second updates spread over the whole second
	TURRET_PATROL = 4,   // construction turrets: no patrol order while the last one is still queued
};

inline std::set<std::pair<int, int>> ParseOff(const char* text)
{
	std::set<std::pair<int, int>> off;  // (team or -1 for all, item)
	if (text == nullptr) return off;
	std::stringstream groups(text);
	for (std::string group; std::getline(groups, group, ';'); ) {
		const size_t colon = group.find(':');
		if (colon == std::string::npos) continue;
		std::stringstream teams(group.substr(0, colon));
		for (std::string team; std::getline(teams, team, ','); ) {
			std::stringstream items(group.substr(colon + 1));
			for (std::string item; std::getline(items, item, ','); ) {
				off.emplace(team == "*" ? -1 : std::atoi(team.c_str()), std::atoi(item.c_str()));
			}
		}
	}
	return off;
}

inline bool On(int teamId, int item)
{
	static const std::set<std::pair<int, int>> off = ParseOff(std::getenv("CIRCUIT_PERF_OFF"));
	return off.empty() || ((off.count({teamId, item}) == 0) && (off.count({-1, item}) == 0));
}

// The frame of each second on which an AI does its once-a-second work. In id order the AIs of a
// team land on neighbouring frames (0-7 of 30); steps of 11 keep any 8 at least 3 frames apart
// and any 16 on different frames.
inline int SecondSlot(int teamId, int skirmishAIId, int period)
{
	return On(teamId, STAGGER) ? (skirmishAIId * 11) % period : skirmishAIId % period;
}

} // namespace perfopt
} // namespace circuit

#endif // SRC_CIRCUIT_UTIL_PERFOPTIONS_H_
