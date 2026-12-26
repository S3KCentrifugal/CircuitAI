#include "../../define.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/spatial/layout_helpers.as"

// Owner 2026-12-25 (Coastlines Dry: AIR and TECH frequently found no good eco pad). A small pad shared by both
// roles: 4 columns x 4..6 rows of turrets with at least MinAfus advanced fusion bays in reach of 80% of them,
// planned by the native partial-fit planner (CTerrainManager::PlanAirEcoPad), which drops blocked turret sites one
// by one and keeps the block while 80% of them fit. All bays are held at once: the ground is scarce here.
// Cost: startup only. One BuildableFraction per origin (<= (2 * MaxDistance / Step)^2, ~280) and at most Tries
// native plans per search; a failed search waits RetrySeconds.
// State: the native layout ints "<name>.*" only (saved with the layout); nothing is kept here.
namespace CrampedPad {
    bool Enabled() { return Global::CrampedPad::Enabled && Global::Map::Config.CrampedEcoPad && !aiEconomyMgr.IsMetalMap(); }
    int Group(const string &in name, const string &in kind) { return aiTerrainMgr.GetLayoutInt(name + "." + kind, 0); }
    int Count(const string &in name, const string &in kind)
    {
        const int group = Group(name, kind);
        return group > 0 ? aiTerrainMgr.GetGroupCount(group, false) : 0;
    }
    AIFloat3 Centre(const string &in name)
    {
        return AIFloat3(float(aiTerrainMgr.GetLayoutInt(name + ".x", -1)), 0.0f, float(aiTerrainMgr.GetLayoutInt(name + ".z", -1)));
    }
    float FromStart(const string &in name) { return sqrt(MapHelpers::SqDist(Centre(name), Global::Map::StartPos)); }
    // A pad (this one or a role's normal one) that serves: enough bays left for MinAfus after `fusions`, near enough.
    bool Serves(const string &in name, int fusions)
    {
        return Count(name, "reactor") >= Global::CrampedPad::MinAfus + fusions && FromStart(name) <= Global::CrampedPad::MaxDistance;
    }
    void Release(const string &in name)
    {
        aiTerrainMgr.ReleaseGroup(Group(name, "support"));
        aiTerrainMgr.ReleaseGroup(Group(name, "reactor"));
        aiTerrainMgr.ReleaseGroup(Group(name, "converter"));
        const int zone = aiTerrainMgr.GetLayoutInt(name + ".zone", 0);
        if (zone > 0) aiTerrainMgr.ReleaseZone(zone);
        // one zone per run of sites when allied plans touched the bounds
        for (int i = 0; i < aiTerrainMgr.GetLayoutInt(name + ".sites", 0); ++i) {
            const int z = aiTerrainMgr.GetLayoutInt(name + ".sz" + i, 0);
            if (z > 0 && z != zone) aiTerrainMgr.ReleaseZone(z);
            aiTerrainMgr.SetLayoutInt(name + ".sz" + i, 0);
        }
        aiTerrainMgr.SetLayoutInt(name + ".sites", 0);
        aiTerrainMgr.SetLayoutInt(name + ".zone", 0);
    }
    // Allied starts (at most 16): ground nearer to one of them is its owner's first.
    array<AIFloat3> AllyStarts()
    {
        array<AIFloat3> result;
        for (int i = 0; i < aiSetupMgr.GetScriptStartCount() && result.length() < 16; ++i) {
            if (aiSetupMgr.IsScriptStartEnemy(i)) continue;
            const AIFloat3 pos = aiSetupMgr.GetScriptStart(i);
            if (MapHelpers::SqDist(pos, Global::Map::StartPos) >= 64.0f * 64.0f) result.insertLast(pos);
        }
        return result;
    }
    bool AllyGround(const AIFloat3 &in p, const array<AIFloat3>@ allies)
    {
        const float own = MapHelpers::SqDist(p, Global::Map::StartPos);
        for (uint i = 0; i < allies.length(); ++i) if (MapHelpers::SqDist(p, allies[i]) < own) return true;
        return false;
    }
    AIFloat3 Toward(int f)
    {
        return f == 0 ? AIFloat3(0.0f, 0.0f, 1.0f) : f == 1 ? AIFloat3(1.0f, 0.0f, 0.0f)
            : f == 2 ? AIFloat3(0.0f, 0.0f, -1.0f) : AIFloat3(-1.0f, 0.0f, 0.0f);
    }
    // walker: a land unit that must reach the pad (null: AIR's constructors fly).
    bool Plan(const string &in name, CCircuitDef@ nano, CCircuitDef@ afus, CCircuitDef@ conv, int facing, int fusions, CCircuitUnit@ walker)
    {
        if (nano is null || afus is null || conv is null) return false;
        const AIFloat3 start = Global::Map::StartPos;
        const AIFloat3 enemy = Toward(LayoutHelpers::FacingToward(start, LayoutHelpers::TerrainCentre()));
        const float step = AiMax(64.0f, Global::CrampedPad::Step), radius = Global::CrampedPad::MaxDistance;
        const float half = Global::CrampedPad::ScoreHalf;
        const int n = int(radius / step);
        const array<AIFloat3> allies = AllyStarts();
        array<AIFloat3> sites;
        array<float> scores;
        int off = 0, unreachable = 0, low = 0;
        for (int z = -n; z <= n; ++z) for (int x = -n; x <= n; ++x) {
            const AIFloat3 c(start.x + float(x) * step, 0.0f, start.z + float(z) * step);
            const float d = sqrt(MapHelpers::SqDist(c, start));
            if (d > radius || d < Global::CrampedPad::MinDistance) continue;
            if (c.x < 128.0f || c.z < 128.0f || c.x > AiTerrainWidth() - 128.0f || c.z > AiTerrainHeight() - 128.0f) { ++off; continue; }
            if (walker !is null && !aiTerrainMgr.CanReachAt(walker, c, Global::CrampedPad::ReachElmos)) { ++unreachable; continue; }
            const float ground = aiTerrainMgr.BuildableFraction(afus, c, half, half, facing);
            if (ground < Global::CrampedPad::MinScore) { ++low; continue; }
            const float forward = AiMax(0.0f, (c.x - start.x) * enemy.x + (c.z - start.z) * enemy.z);
            const float share = AllyGround(c, allies) ? Global::CrampedPad::AllyGroundShare : 1.0f;
            sites.insertLast(c);
            scores.insertLast(share * ground * AiMax(0.05f, 1.0f - Global::CrampedPad::DistanceWeight * d / radius
                - Global::CrampedPad::ForwardWeight * forward / radius));
        }
        int tried = 0;
        for (; tried < Global::CrampedPad::Tries; ++tried) {
            int best = -1;
            for (uint i = 0; i < scores.length(); ++i) if (scores[i] > 0.0f && (best < 0 || scores[i] > scores[best])) best = int(i);
            if (best < 0) break;
            const AIFloat3 c = sites[best];
            const float score = scores[best];
            // spread the tries: the native search already covers this origin's neighbours
            for (uint i = 0; i < sites.length(); ++i)
                if (MapHelpers::SqDist(sites[i], c) < 1.1f * step * 1.1f * step) scores[i] = 0.0f;
            if (!aiTerrainMgr.PlanAirEcoPad(name, nano, afus, conv, c, facing, Global::CrampedPad::MinRows, Global::CrampedPad::MaxRows,
                Global::CrampedPad::MinAfus + fusions, Global::CrampedPad::Converters, 200, Global::CrampedPad::SearchRadius,
                Global::CrampedPad::NeighbourClearance, 0.0f, 99, 99)) continue;
            // native accepts 80% of the asked bays; MinAfus of them must remain, the fusions give way
            if (Serves(name, 0)) {
                const AIFloat3 at = Centre(name);
                GenericHelpers::LogUtil("[CrampedPad] " + name + " at " + int(at.x) + "," + int(at.z) + " " + int(FromStart(name)) + " from start, 4x"
                    + aiTerrainMgr.GetLayoutInt(name + ".rows", 0) + " turrets=" + Count(name, "support") + " afusBays=" + Count(name, "reactor")
                    + " converterBays=" + Count(name, "converter") + " zones=" + aiTerrainMgr.GetLayoutInt(name + ".zones", 0) + " score=" + int(score * 100.0f)
                    + " try " + (tried + 1) + " of " + sites.length() + " origins", 1);
                return true;
            }
            Release(name);
        }
        GenericHelpers::LogUtil("[CrampedPad] " + name + ": no pad in " + tried + " tries (" + sites.length() + " origins, off map " + off
            + ", out of reach " + unreachable + ", little ground " + low + ")", 1);
        return false;
    }
}
