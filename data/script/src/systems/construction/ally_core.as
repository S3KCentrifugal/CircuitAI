#include "../../define.as"
#include "../../global.as"
#include "../../helpers/spatial/map_helpers.as"

/******************************************************************************

ALLY CORE
data/script/src/systems/construction/ally_core.as

The part of an ally's base no lolcannon or LRPC block is sited in (owner,
2026-12-26): the native ally zone within Global::AllyCore::Radius of an allied
factory, so no spot the native zone allows is refused. A search calls
Gather() once and then asks Blocks(p) for each candidate: O(allied factories).

******************************************************************************/
namespace AllyCore {

    array<AIFloat3> at;     // allied factories when the search began

    void Gather()
    {
        at.resize(0);
        if (Global::AllyCore::Radius <= 0.0f) return;
        const int n = aiTerrainMgr.CollectAllyFactories();
        for (int i = 0; i < n; ++i) at.insertLast(aiTerrainMgr.AllyFactoryPos(i));
    }

    bool Blocks(const AIFloat3 &in p)
    {
        const float r = Global::AllyCore::Radius;
        // ground near one of our own factories is never in the ally zone, whoever builds beside it
        if (!aiTerrainMgr.IsZoneAlly(p)) return false;
        if (r < 0.0f) return true;
        for (uint i = 0; i < at.length(); ++i) if (MapHelpers::SqDist(at[i], p) < r * r) return true;
        return false;
    }

    // for the searches' "no site" lines: the candidates refused here, and how many of the
    // candidates tested sat in the wide native zone the search used to skip
    string Note(int core, int zone)
    {
        return core + " in an ally's core (" + int(Global::AllyCore::Radius) + " round " + at.length() + " allied factories; "
            + zone + " in the wide ally zone)";
    }
}
