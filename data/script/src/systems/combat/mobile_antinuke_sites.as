#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../settings/shared/mobile_antinuke.as"
#include "../../settings/shared/mobile_antinuke_sites.as"
#include "../../settings/shared/scout_raid.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/units/unitdef_helpers.as"
#include "../../manager/economy.as"
#include "../../roles/tech/tech_chain.as"
#include "../construction/silo_antinukes.as"
#include "../world/lanes.as"
#include "mobile_antinuke.as"

// TECH mobile antinukes (owner, 2026-12-31; Global::MobileAntiNukeSites).
//
// Owner: "have a routine for TECH's t2 factories that works alongside the extra antinukes that are built if enemy
// nuclear silos or nuclear launches or nuclear intercepted launches are detected. Also produce an equivalent number
// of mobile antinukes and have them split among the 6-lrpc blocks, and lolcannons".
//
// This file is the TECH side of MobileAntiNuke (mobile_antinuke.as), which keeps the units, orders and the trade:
// how many, when the lab may build one, which site each guards and where it parks.
//
// Wanted: one per silo counted by SiloAntiNukes (the static antinukes' own count), at least 1 once anything
// nuclear was seen, at most Max. The static ones are unchanged.
// Production: Ready() is the static extras' income gate, MinT2Constructors and no nuke rush in progress. Armada's
// T2 bot lab builds the Umbrella (armscab). Cortex's Saviour (cormabm) and Legion's Hera (legavantinuke) come from
// T2 vehicle plants, which TECH never builds: that TECH asks its allies (MobileAntiNuke trade; FRONTs and Armada
// TECHs answer a TECH, only FRONTs answer a FRONT).
// Sites: our own finished cannons only, read from the units, so nothing depends on how they were ordered.
// Sharing: an antinuke keeps its site. One without a site goes to the site with the fewest, then one no other
// guard already covers, then a lolcannon, then the nearest. While two sites differ by more than one, one moves.
// Parking: Spot(). No site yet: round our start, the side away from the enemy.
//
// Cost: every MobileAntiNuke::UpdateSeconds and only while we own a mobile antinuke: six unit-index reads and
// O(cannons^2) grouping (tens); a spot search (at most 12 x 7 cheap tests) on a new site, or when the
// RecheckSeconds check finds the spot unsafe or taken. No search while every spot holds.
namespace MobileAntiNukeSites {
    class Site {
        AIFloat3 pos;                // centre of its cannons
        array<AIFloat3> guns;
        bool lol = false;
        bool seen = false;
    }
    array<Site@> sites;
    string shareLogged;

    bool Active()
    {
        return Global::MobileAntiNuke::Enabled && Global::MobileAntiNukeSites::Enabled && Global::AISettings::Role == AiRole::TECH;
    }

    int Wanted(int silos, int launches)
    {
        if (silos <= 0 && launches <= 0) return 0;
        return AiMin(Global::MobileAntiNukeSites::Max, AiMax(1, silos));
    }

    // May the economy pay for one now? (the static extras' gate)
    bool Ready()
    {
        return Economy::GetMinMetalIncomeLast10s() >= Global::RoleSettings::Tech::FirstAntiNukeMetalIncome
            && Economy::GetMinEnergyIncomeLast10s() >= Global::RoleSettings::Tech::FirstAntiNukeEnergyIncome
            && !TechChain::NukeRush()
            && UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors()) >= Global::MobileAntiNukeSites::MinT2Constructors;
    }

    string Name(Site@ s) { return s is null ? "our base" : (s.lol ? "lolcannon " : "LRPC block ") + MobileAntiNuke::XY(s.pos); }

    // ---------------- sites ----------------
    void Finished(const array<string>@ names, array<AIFloat3>@ at)
    {
        for (uint k = 0; k < names.length(); ++k) {
            CCircuitDef@ d = ai.GetCircuitDef(names[k]);
            if (d is null || d.count <= 0) continue;
            array<Id> ids; ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u !is null && u.GetBuildProgress() >= 1.0f) at.insertLast(u.GetPos(ai.frame));
            }
        }
    }

    // The known site this group is, else a new one when `enough` cannons stand.
    void Keep(array<AIFloat3>@ guns, bool lol, bool enough)
    {
        AIFloat3 c = MobileAntiNuke::Centre(guns);
        c.y = aiBattle.Height(c);
        const float same = Global::MobileAntiNukeSites::SameSite;
        Site@ s = null;
        float best = same * same;
        for (uint i = 0; i < sites.length(); ++i) {
            if (sites[i].seen || sites[i].lol != lol) continue;
            const float d = MapHelpers::SqDist(sites[i].pos, c);
            if (d < best) { best = d; @s = sites[i]; }
        }
        if (s is null) {
            if (!enough) return;
            @s = Site();
            s.lol = lol; s.pos = c;
            sites.insertLast(s);
            MobileAntiNuke::Log("site to guard: " + Name(s) + " (" + guns.length() + (guns.length() == 1 ? " cannon)" : " cannons)"));
        }
        s.pos = c; s.guns = guns; s.seen = true;
    }

    void ReadSites()
    {
        for (uint i = 0; i < sites.length(); ++i) sites[i].seen = false;
        array<AIFloat3> at;
        Finished(Global::MobileAntiNukeSites::LolCannons, at);
        for (uint i = 0; i < at.length(); ++i) {
            array<AIFloat3> one = {at[i]};
            Keep(one, true, true);
        }
        at.resize(0);
        Finished(Global::MobileAntiNukeSites::Lrpcs, at);
        const float gap = Global::MobileAntiNukeSites::LrpcGap;
        array<bool> used(at.length(), false);
        for (uint i = 0; i < at.length(); ++i) {
            if (used[i]) continue;
            used[i] = true;
            array<AIFloat3> group = {at[i]};
            for (uint m = 0; m < group.length(); ++m)
                for (uint j = 0; j < at.length(); ++j)
                    if (!used[j] && MapHelpers::SqDist(at[j], group[m]) <= gap * gap) { used[j] = true; group.insertLast(at[j]); }
            Keep(group, false, int(group.length()) >= Global::MobileAntiNukeSites::LrpcMin);
        }
        for (int i = int(sites.length()) - 1; i >= 0; --i) {
            if (sites[i].seen) continue;
            MobileAntiNuke::Log("site lost: " + Name(sites[i]));
            for (uint a = 0; a < MobileAntiNuke::antis.length(); ++a)
                if (MobileAntiNuke::antis[a].site is sites[i]) Move(MobileAntiNuke::antis[a], null);
            sites.removeAt(uint(i));
        }
    }

    // ---------------- sharing ----------------
    void Move(MobileAntiNuke::Anti@ a, Site@ s) { @a.site = s; a.hasPost = false; a.checkAt = 0; }

    // Ours to post: gifts are about to be handed over.
    bool Ours(MobileAntiNuke::Anti@ a) { return !MobileAntiNuke::IsGift(a.id); }

    int Guards(Site@ s)
    {
        int n = 0;
        for (uint i = 0; i < MobileAntiNuke::antis.length(); ++i)
            if (MobileAntiNuke::antis[i].site is s && Ours(MobileAntiNuke::antis[i])) ++n;
        return n;
    }

    // Is s inside the coverage of an antinuke that guards another site?
    bool CoveredByNeighbour(Site@ s)
    {
        for (uint i = 0; i < MobileAntiNuke::antis.length(); ++i) {
            MobileAntiNuke::Anti@ a = MobileAntiNuke::antis[i];
            if (a.site is null || a.site is s || !Ours(a)) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(a.id);
            if (u is null) continue;
            const float r = MobileAntiNuke::Coverage(u.circuitDef) * Global::MobileAntiNuke::CoverShare;
            if (MapHelpers::SqDist(a.hasPost ? a.post : a.site.pos, s.pos) <= r * r) return true;
        }
        return false;
    }

    Site@ Pick(const AIFloat3 &in from)
    {
        Site@ best = null;
        int bestN = 0, bestRank = 0;
        float bestD = 0.0f;
        for (uint i = 0; i < sites.length(); ++i) {
            Site@ s = sites[i];
            const int n = Guards(s);
            const int rank = (CoveredByNeighbour(s) ? 2 : 0) + (s.lol ? 0 : 1);
            const float d = MapHelpers::SqDist(s.pos, from);
            if (best !is null && (n > bestN || (n == bestN && (rank > bestRank || (rank == bestRank && d >= bestD))))) continue;
            @best = s; bestN = n; bestRank = rank; bestD = d;
        }
        return best;
    }

    void Share()
    {
        if (sites.length() == 0) return;
        for (uint i = 0; i < MobileAntiNuke::antis.length(); ++i) {
            MobileAntiNuke::Anti@ a = MobileAntiNuke::antis[i];
            CCircuitUnit@ u = ai.GetTeamUnit(a.id);
            if (a.site is null && u !is null && Ours(a)) Move(a, Pick(u.GetPos(ai.frame)));
        }
        // each pass takes one from the fullest site to the emptiest; the difference falls every time
        for (uint pass = 0; pass < MobileAntiNuke::antis.length(); ++pass) {
            Site@ full = null;
            int most = -1;
            for (uint i = 0; i < sites.length(); ++i) { const int n = Guards(sites[i]); if (n > most) { most = n; @full = sites[i]; } }
            Site@ thin = Pick(full.pos);
            if (most - Guards(thin) <= 1) break;
            MobileAntiNuke::Anti@ mover = null;
            float best = 1e30f;
            for (uint i = 0; i < MobileAntiNuke::antis.length(); ++i) {
                MobileAntiNuke::Anti@ a = MobileAntiNuke::antis[i];
                CCircuitUnit@ u = ai.GetTeamUnit(a.id);
                if (!(a.site is full) || u is null || !Ours(a)) continue;
                const float d = MapHelpers::SqDist(u.GetPos(ai.frame), thin.pos);
                if (d < best) { best = d; @mover = a; }
            }
            if (mover is null) break;
            Move(mover, thin);
        }
        string note;
        for (uint i = 0; i < sites.length(); ++i) note += (i == 0 ? "" : ", ") + Name(sites[i]) + " " + Guards(sites[i]);
        if (note != shareLogged) { shareLogged = note; MobileAntiNuke::Log("shared out: " + note); }
    }

    // ---------------- parking ----------------
    bool Safe(CCircuitUnit@ u, const AIFloat3 &in p)
    {
        // the scout raids' margin: one hazard grid serves both
        return aiTerrainMgr.CanMoveTo(u, p) && aiBattle.GroundHazard(p, Global::ScoutRaid::HazardMargin) <= 0.0f;
    }
    bool Free(const AIFloat3 &in p)
    {
        return aiTerrainMgr.CanReserveArea(p, 0, Global::MobileAntiNukeSites::PadHalf, Global::MobileAntiNukeSites::PadHalf);
    }
    bool Apart(MobileAntiNuke::Anti@ a, const AIFloat3 &in p)
    {
        const float r = Global::MobileAntiNukeSites::Spacing;
        for (uint i = 0; i < MobileAntiNuke::antis.length(); ++i) {
            MobileAntiNuke::Anti@ o = MobileAntiNuke::antis[i];
            if (!(o is a) && o.hasPost && MapHelpers::SqDist(o.post, p) < r * r) return false;
        }
        return true;
    }

    // The nearest ring spot, the side away from the enemy first; free ground first, else any safe ground.
    bool Spot(CCircuitUnit@ u, MobileAntiNuke::Anti@ a, AIFloat3 &out spot)
    {
        const AIFloat3 c = a.site is null ? Global::Map::StartPos : a.site.pos;
        const float keep = MobileAntiNuke::Coverage(u.circuitDef) * Global::MobileAntiNuke::CoverShare;
        const float lo = a.site is null ? Global::MobileAntiNukeSites::HomeRingMin : Global::MobileAntiNukeSites::RingMin;
        const float hi = a.site is null ? Global::MobileAntiNukeSites::HomeRingMax : Global::MobileAntiNukeSites::RingMax;
        AIFloat3 enemy;
        const AIFloat3 to = SiloAntiNukes::EnemyAxis(c, enemy);
        const float rear = atan2(-to.z, -to.x);
        bool have = false;
        for (int k = 0; k < 12; ++k) {
            const float t = rear + ((k % 2 == 0) ? 1.0f : -1.0f) * float((k + 1) / 2) * 0.5236f;   // 30 degrees
            for (float r = lo; r <= hi; r += Global::MobileAntiNukeSites::RingStep) {
                AIFloat3 p(c.x + cos(t) * r, 0.0f, c.z + sin(t) * r);
                if (!MobileAntiNuke::InMap(p) || !Apart(a, p)) continue;
                if (a.site !is null && MobileAntiNuke::Covered(a.site.guns, p, keep) < int(a.site.guns.length())) continue;
                const bool open = Free(p);
                if (!open && have) continue;
                p.y = aiBattle.Height(p);
                if (!Safe(u, p)) continue;
                spot = p; have = true;
                if (open) return true;
            }
        }
        return have;
    }

    void Park(CCircuitUnit@ u, MobileAntiNuke::Anti@ a)
    {
        if (ai.frame < a.checkAt) return;
        a.checkAt = ai.frame + Global::MobileAntiNukeSites::RecheckSeconds * SECOND;
        if (a.hasPost && Safe(u, a.post) && Free(a.post)) return;
        AIFloat3 p;
        if (!Spot(u, a, p)) {
            if (!a.hasPost) MobileAntiNuke::Log("antinuke " + a.id + ": no parking spot at " + Name(a.site) + "; it holds where it is");
            return;
        }
        if (a.hasPost && MapHelpers::SqDist(p, a.post) < 1.0f) return;
        array<AIFloat3> route = {p};
        a.task.SetRoute(route);
        a.post = p; a.hasPost = true; a.lastOrder = ai.frame;
        MobileAntiNuke::Log("antinuke " + a.id + " post " + MobileAntiNuke::XY(p) + ": guards " + Name(a.site) + " (stock " + u.GetStockpile() + ")");
    }

    // MobileAntiNuke::Control for a TECH (dead ones already dropped, at least one left)
    void Control()
    {
        ReadSites();
        Share();
        for (uint i = 0; i < MobileAntiNuke::antis.length(); ++i) {
            MobileAntiNuke::Anti@ a = MobileAntiNuke::antis[i];
            CCircuitUnit@ u = ai.GetTeamUnit(a.id);
            if (u is null || !Ours(a)) continue;
            if (a.task is null || a.task.IsDead() || !(u.task is a.task)) continue;   // re-admitted by AiMakeTask when idle
            Park(u, a);
        }
    }
}
