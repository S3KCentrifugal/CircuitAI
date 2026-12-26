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
    // A finished building levels its footprint, the edge it shares with the next bay included; the engine then refuses a
    // reactor there when that edge is more than the unit's height tolerance (14.6 elmos) off the bay's own height. Played
    // (10000,3872): 2 of 8 bays rose 22 elmos across, turned unbuildable at 22 to 24 min and AIR ended at 7 on the pad.
    // The bays that touch a site of the pad more than SlopeLimit higher or lower. O(bays x sites), about 12 x 46 a plan.
    int SteepBays(const string &in name, CCircuitDef@ nano, CCircuitDef@ afus, CCircuitDef@ conv)
    {
        array<AIFloat3> at;
        array<float> half;
        const array<string> kinds = {"reactor", "support", "converter"};
        const array<CCircuitDef@> defs = {afus, nano, conv};
        int bays = 0;
        for (uint k = 0; k < kinds.length(); ++k) {
            array<int> ids;
            aiTerrainMgr.GetScopedReservationIds(0, Group(name, kinds[k]), defs[k], ids);
            for (uint i = 0; i < ids.length(); ++i) {
                at.insertLast(aiTerrainMgr.GetReservationPos(ids[i]));
                half.insertLast(float(defs[k].GetFootprintX()) * float(SQUARE_SIZE));
            }
            if (k == 0) bays = int(at.length());
        }
        int steep = 0;
        for (int i = 0; i < bays; ++i) {
            const float own = aiTerrainMgr.GetOriginalElevation(at[i]);
            for (uint j = 0; j < at.length(); ++j) {
                const float touch = half[i] + half[j] + 1.0f;
                if (int(j) == i || abs(at[i].x - at[j].x) > touch || abs(at[i].z - at[j].z) > touch
                    || abs(aiTerrainMgr.GetOriginalElevation(at[j]) - own) <= Global::CrampedPad::SlopeLimit) continue;
                ++steep;
                break;
            }
        }
        return steep;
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
        // the first pad with all the bays asked for level; else, of the pads tried, the best score by its level bays
        // Only origins close to the best score count. Played: the levellest pads stood 500 elmos forward among allied
        // plans and held 1 and 3 advanced fusions at 31 to 33 min; the level one at the back had 8.
        int tried = 0;
        float mostLevel = -1.0f, topScore = 0.0f;
        AIFloat3 levelSite(-1.0f, 0.0f, -1.0f);
        for (bool last = false; !last; ++tried) {
            int best = -1;
            for (uint i = 0; i < scores.length(); ++i) if (scores[i] > 0.0f && (best < 0 || scores[i] > scores[best])) best = int(i);
            last = best < 0 || tried >= Global::CrampedPad::Tries
                || (mostLevel >= 0.0f && scores[best] < topScore * Global::CrampedPad::LevelScoreShare);
            if (last && mostLevel < 0.0f) break;
            const AIFloat3 c = last ? levelSite : sites[best];
            const float score = last ? 0.0f : scores[best];
            // spread the tries: the native search already covers this origin's neighbours
            for (uint i = 0; i < sites.length(); ++i)
                if (MapHelpers::SqDist(sites[i], c) < 1.1f * step * 1.1f * step) scores[i] = 0.0f;
            if (!aiTerrainMgr.PlanAirEcoPad(name, nano, afus, conv, c, facing, Global::CrampedPad::MinRows, Global::CrampedPad::MaxRows,
                Global::CrampedPad::MinAfus + fusions, Global::CrampedPad::Converters, 200, Global::CrampedPad::SearchRadius,
                Global::CrampedPad::NeighbourClearance, 0.0f, 99, 99)) continue;
            // native accepts 80% of the asked bays; MinAfus of them must remain, the fusions give way
            const int level = Count(name, "reactor") - SteepBays(name, nano, afus, conv);
            if (Serves(name, 0) && !last && level < Global::CrampedPad::MinAfus + fusions) {
                if (score * float(level) > mostLevel) { mostLevel = score * float(level); levelSite = c; }
                topScore = AiMax(topScore, score);
            } else if (Serves(name, 0)) {
                const AIFloat3 at = Centre(name);
                GenericHelpers::LogUtil("[CrampedPad] " + name + " at " + int(at.x) + "," + int(at.z) + " " + int(FromStart(name)) + " from start, 4x"
                    + aiTerrainMgr.GetLayoutInt(name + ".rows", 0) + " turrets=" + Count(name, "support") + " afusBays=" + Count(name, "reactor") + " level=" + level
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
