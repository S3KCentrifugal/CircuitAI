#include "util/Performance.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"

#include "AISCommands.h"
#include "SSkirmishAICallback.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <map>
#include <memory>
#include <unordered_map>
#include <vector>

namespace circuit::performance {
const bool enabled = std::getenv("CIRCUIT_PERF_PHASES") != nullptr;
namespace {
using Clock = std::chrono::steady_clock;
constexpr std::array<const char*, PHASE_COUNT> names{
    "script", "tech-context", "eco-read", "tech-evaluate", "layout-place",
    "pack-candidates", "pocket", "pack-group", "can-pack", "command-state",
    "ranged-snapshot", "ranged-decision", "ranged-escort",
    "ranged-enemies", "ranged-friends", "ranged-state",
    "unit-route", "unit-terrain-refresh", "unit-terrain-build",
    "unit-route-threat", "unit-route-obstacles", "unit-route-search",
    "ranged-assist", "battle-ground-hazard",
    "commander-observe", "commander-decision",
    "commander-t3", "commander-fallback", "commander-deploy", "commander-handover", "commander-damage",
    "skirmisher-controller", "battle-group-decision",
    "support-controller",
    "factory-corridor", "ranged-history",
    "artillery-update", "artillery-query", "escort-controller", "rezzer-controller", "air-strike-target"
};
struct Stat {
    uint64_t calls = 0;
    double inclusive = 0, exclusive = 0, maximum = 0;
};
struct Open {
    int phase;
    Clock::time_point start;
    double children = 0;
    Stat* labelled = nullptr;
    const char* name = nullptr;  // of the label; the map node keeps it alive
};
struct OrderStat {
    uint64_t calls = 0, repeats = 0;
    double ms = 0;
};
struct LastOrder {
    int frame = -1000000;
    float a = 0, b = 0;
};
struct Team {
    std::array<Stat, PHASE_COUNT> stats{};
    std::vector<Open> stack;
    std::map<std::string, Stat> labels;
    std::map<std::pair<const char*, int>, OrderStat> orders;
    std::unordered_map<int64_t, LastOrder> last;  // unit and topic
    std::array<double, 30> slots{};               // time by frame of the second
};
// Time of all AIs of one ally team, by frame of the present minute: how even the frames are.
struct Side {
    std::array<float, 1800> frames{};
    int flushed = -1;
};
// Diagnostics can observe script execution on a worker without sharing mutable
// profiler state. Only the owning thread's AI Update calls Flush.
thread_local std::map<int, Team> teams;
thread_local std::map<int, Side> sides;

int (CALLING_CONV *engineCommand)(int, int, int, int, void*) = nullptr;
int (CALLING_CONV *engineFrame)(int) = nullptr;

int CALLING_CONV CountedCommand(int aiId, int toId, int commandId, int topic, void* data)
{
    if (topic < COMMAND_UNIT_BUILD || topic > COMMAND_UNIT_RECLAIM_FEATURE) return engineCommand(aiId, toId, commandId, topic, data);
    int unitId = -1, custom = 0;
    float a = 0, b = 0;
    bool comparable = true;
    switch (topic) {
        case COMMAND_UNIT_MOVE: { auto* c = static_cast<SMoveUnitCommand*>(data); unitId = c->unitId; a = c->toPos_posF3[0]; b = c->toPos_posF3[2]; } break;
        case COMMAND_UNIT_PATROL: { auto* c = static_cast<SPatrolUnitCommand*>(data); unitId = c->unitId; a = c->toPos_posF3[0]; b = c->toPos_posF3[2]; } break;
        case COMMAND_UNIT_FIGHT: { auto* c = static_cast<SFightUnitCommand*>(data); unitId = c->unitId; a = c->toPos_posF3[0]; b = c->toPos_posF3[2]; } break;
        case COMMAND_UNIT_ATTACK: { auto* c = static_cast<SAttackUnitCommand*>(data); unitId = c->unitId; a = float(c->toAttackUnitId); } break;
        case COMMAND_UNIT_STOP: { auto* c = static_cast<SStopUnitCommand*>(data); unitId = c->unitId; } break;
        case COMMAND_UNIT_CUSTOM: {
            auto* c = static_cast<SCustomUnitCommand*>(data); unitId = c->unitId; custom = c->cmdId;
            if (c->params_size > 0) a = c->params[0];
            if (c->params_size > 2) b = c->params[2];
        } break;
        default: comparable = false; break;
    }
    auto& team = teams[aiId];
    const char* source = "none";
    for (auto it = team.stack.rbegin(); it != team.stack.rend(); ++it) {
        source = it->phase >= 0 ? names[it->phase] : it->name;
        if (it->phase != SCRIPT) break;  // the script scope says less than the event around it
    }
    auto& stat = team.orders[{source, topic * 100000 + custom}];
    if (comparable) {
        auto& last = team.last[(int64_t(unitId) << 32) | uint32_t(topic * 100000 + custom)];
        const int frame = engineFrame(aiId);
        if (frame - last.frame <= 90 && std::abs(a - last.a) < 8.f && std::abs(b - last.b) < 8.f) ++stat.repeats;
        last = {frame, a, b};
    }
    ++stat.calls;
    const auto start = Clock::now();
    const int result = engineCommand(aiId, toId, commandId, topic, data);
    stat.ms += std::chrono::duration<double, std::milli>(Clock::now() - start).count();
    return result;
}
}

const SSkirmishAICallback* CountOrders(int skirmishAIId, const SSkirmishAICallback* callback)
{
    if (!enabled) return callback;
    static std::map<int, std::unique_ptr<SSkirmishAICallback>> tables;  // the engine keeps its table for the AI's life
    auto& table = tables[skirmishAIId];
    table = std::make_unique<SSkirmishAICallback>(*callback);
    engineCommand = callback->Engine_handleCommand;
    engineFrame = callback->Game_getCurrentFrame;
    table->Engine_handleCommand = &CountedCommand;
    return table.get();
}

void Begin(CCircuitAI* ai, int phase) {
    if (!enabled || phase < 0 || phase >= PHASE_COUNT) return;
    teams[ai->GetSkirmishAIId()].stack.push_back({phase, Clock::now(), 0});
}
void End(CCircuitAI* ai, int phase) {
    if (!enabled || phase < -1 || phase >= PHASE_COUNT) return;
    auto& team = teams[ai->GetSkirmishAIId()];
    if (team.stack.empty() || team.stack.back().phase != phase) return;
    const Open open = team.stack.back();
    team.stack.pop_back();
    const double ms = std::chrono::duration<double, std::milli>(Clock::now() - open.start).count();
    Stat* destination = open.labelled;
    if (destination == nullptr) {
        if (phase < 0) return;
        destination = &team.stats[phase];
    }
    auto& stat = *destination;
    ++stat.calls;
    stat.inclusive += ms;
    stat.exclusive += std::max<double>(0, ms - open.children);
    stat.maximum = std::max(stat.maximum, ms);
    if (!team.stack.empty()) {
        team.stack.back().children += ms;
    } else {
        const int frame = std::max(0, ai->GetLastFrame());
        team.slots[frame % 30] += ms;
        sides[ai->GetAllyTeamId()].frames[frame % 1800] += float(ms);
    }
}
void BeginLabel(CCircuitAI* ai, const std::string& label) {
    if (!enabled) return;
    auto& team = teams[ai->GetSkirmishAIId()];
    const auto it = team.labels.try_emplace(label).first;
    team.stack.push_back({-1, Clock::now(), 0, &it->second, it->first.c_str()});
}
void EndLabel(CCircuitAI* ai) { End(ai, -1); }
void UnwindScript(CCircuitAI* ai) {
    if (!enabled) return;
    auto& stack = teams[ai->GetSkirmishAIId()].stack;
    // A script exception bypasses its explicit End calls. Close only the
    // interrupted invocation's children; the native SCRIPT scope still owns it.
    while (!stack.empty() && stack.back().phase != SCRIPT) End(ai, stack.back().phase);
}
void FlushFrames(CCircuitAI* ai);
void Flush(CCircuitAI* ai) {
    if (!enabled) return;
    FlushFrames(ai);
    const auto it = teams.find(ai->GetSkirmishAIId());
    if (it == teams.end()) return;
    for (int phase = 0; phase < PHASE_COUNT; ++phase) {
        auto& stat = it->second.stats[phase];
        if (stat.calls == 0) continue;
        ai->LOG("[PerfPhase] team=%i frame=%i phase=%s calls=%llu inclusive_ms=%.6f exclusive_ms=%.6f max_ms=%.6f",
            ai->GetTeamId(), ai->GetLastFrame(), names[phase],
            static_cast<unsigned long long>(stat.calls), stat.inclusive, stat.exclusive, stat.maximum);
        stat = {};
    }
    for (auto& [label, stat] : it->second.labels) {
        if (stat.calls == 0) continue;
        ai->LOG("[PerfLabel] team=%i frame=%i label=%s calls=%llu inclusive_ms=%.6f exclusive_ms=%.6f max_ms=%.6f",
            ai->GetTeamId(), ai->GetLastFrame(), label.c_str(),
            static_cast<unsigned long long>(stat.calls), stat.inclusive, stat.exclusive, stat.maximum);
        stat = {};
    }
    for (auto& [key, stat] : it->second.orders) {
        if (stat.calls == 0) continue;
        ai->LOG("[PerfOrder] team=%i frame=%i source=%s topic=%i cmd=%i calls=%llu repeats=%llu ms=%.3f",
            ai->GetTeamId(), ai->GetLastFrame(), key.first, key.second / 100000, key.second % 100000,
            static_cast<unsigned long long>(stat.calls), static_cast<unsigned long long>(stat.repeats), stat.ms);
        stat = {};
    }
}
void FlushFrames(CCircuitAI* ai) {
    if (!enabled) return;
    auto& team = teams[ai->GetSkirmishAIId()];
    std::string text;
    for (double& ms : team.slots) {
        text += (text.empty() ? "" : ",") + std::to_string(int(ms + 0.5));
        ms = 0;
    }
    ai->LOG("[PerfSlot] team=%i frame=%i ms=%s", ai->GetTeamId(), ai->GetLastFrame(), text.c_str());
    auto& side = sides[ai->GetAllyTeamId()];
    if (side.flushed == ai->GetLastFrame()) return;
    side.flushed = ai->GetLastFrame();
    auto sorted = side.frames;
    std::sort(sorted.begin(), sorted.end());
    double sum = 0;
    for (float ms : sorted) sum += ms;
    ai->LOG("[PerfFrame] ally=%i frame=%i mean=%.3f p50=%.3f p95=%.3f p99=%.3f max=%.3f", ai->GetAllyTeamId(), ai->GetLastFrame(),
        sum / sorted.size(), sorted[sorted.size() / 2], sorted[sorted.size() * 95 / 100], sorted[sorted.size() * 99 / 100], sorted.back());
    side.frames = {};
}
void Release(CCircuitAI* ai) {
    if (enabled) teams.erase(ai->GetSkirmishAIId());
}
void Garbage(CCircuitAI* ai, unsigned current, unsigned destroyed, unsigned detected) {
    if (enabled) ai->LOG("[PerfGC] team=%i frame=%i current=%u destroyed=%u detected=%u",
        ai->GetTeamId(), ai->GetLastFrame(), current, destroyed, detected);
}
} // namespace circuit::performance
