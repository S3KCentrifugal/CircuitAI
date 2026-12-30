// Where the economy's next construction turret goes (owner 2026-12-29): "the main turret block should be built closest
// to the afus, but if the main t2 lab or t2 air plant or t1 air plant is too far away from that main block, at least 6
// turrets build near enough ... The main block should be built in range of the afus, but not to the extent that the
// others are robbed early."
//
// Played (Coastlines Dry 12-29 live): the turrets filled from the advanced lab. The first lab was refunded, the next one
// was planned south of the pad, and about 30 turrets went up 700 to 900 elmos from the advanced fusions they were for.
//
// Order of the next turret:
//   1. the advanced lab until PlantTurrets stand in reach of it (as before: the first turrets are the lab's);
//   2. the advanced fusions until PlantTurretsMainFirst stand in reach of them;
//   3. the T2, then the T1 aircraft plant until PlantTurrets stand in reach;
//   4. the advanced fusions: the planned slot nearest the middle of them and the reactor bay in work.
// Turrets are counted whoever ordered them, so a plant beside the main block needs none of its own. The planned slots
// (the tight pattern) are only taken in another order; a plant no planned slot reaches gets slots of its own on free
// ground outside every economy zone.
//
// Cost: asked per turret order, never per tick. The snapshot (own turrets, at most three advanced fusion defs, three
// plants) is kept for one second; a slot pick is two native queries per turret group; a site search is at most
// PlantTurretProbes placement tests, once per PlantTurretRetrySeconds while a plant is short.
namespace TurretAim {
    const string ROOT = "eco.plantTurrets.";
    class Plant {
        int kind = 0;          // 0 advanced lab, 1 T2 aircraft plant, 2 T1 aircraft plant
        int id = -1;           // -1: planned, not standing
        AIFloat3 pos;
        float half = 48.0f;
        int have = 0;
    }
    array<Plant@> plants;
    array<AIFloat3> turrets;   // own construction turrets and their frames, then the orders without a frame
    array<int> ordered;        // turret slots ordered through Ordered(); pruned once framed or dropped
    array<AIFloat3> reactors;  // own advanced fusions and their frames
    AIFloat3 afus(-1.0f, 0.0f, -1.0f);   // the point the main block fills from; x < 0: none known
    int frame = -100000;
    array<int> siteRetry = {0, 0, 0};
    int aimLog = -100000;

    bool Enabled() { return Global::RoleSettings::Tech::TurretsNearAfus; }
    string Name(int kind) { return kind == 0 ? "T2 lab" : kind == 1 ? "T2 air plant" : "T1 air plant"; }
    float Reach() { return Global::RoleSettings::Tech::PlantTurretReach; }

    void Clear()
    {
        plants.resize(0); turrets.resize(0); ordered.resize(0); reactors.resize(0);
        afus = AIFloat3(-1.0f, 0.0f, -1.0f); frame = -100000; aimLog = -100000;
        for (uint i = 0; i < siteRetry.length(); ++i) siteRetry[i] = 0;
    }
    void Ordered(int slot)
    {
        if (slot < 0 || ordered.find(slot) >= 0) return;
        ordered.insertLast(slot);
        frame = -100000;   // the next pick counts it
    }

    int Near(const AIFloat3 &in p, float radius)
    {
        int n = 0;
        for (uint i = 0; i < turrets.length(); ++i) if (MapHelpers::SqDist(turrets[i], p) <= radius * radius) ++n;
        return n;
    }
    void Collect(const array<string> &in names, array<AIFloat3>& out into)
    {
        into.resize(0);
        array<Id> ids;
        for (uint n = 0; n < names.length(); ++n) {
            CCircuitDef@ d = ai.GetCircuitDef(names[n]);
            if (d is null || d.count <= 0) continue;
            ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u !is null) into.insertLast(u.GetPos(ai.frame));
            }
        }
    }

    // ------------------------------------------------------------ the reactor side (TECH)
    CCircuitDef@ AfusDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side)); }
    // The bay the next advanced fusion takes (Layout::Place / CompactEco::PadBay); x < 0: none held.
    AIFloat3 NextBay()
    {
        int slot = -1;
        CCircuitDef@ d = AfusDef();
        if (CompactEco::Active()) {
            if (CompactEco::HasPad()) slot = aiTerrainMgr.NextSlotAny(CrampedPad::Group(CompactEco::PAD, "reactor"), CrampedPad::Centre(CompactEco::PAD));
        } else if (d !is null && Layout::SpineGroup(d) > 0)
            slot = aiTerrainMgr.NextSlotConnected(Layout::SpineGroup(d), Layout::TurretSeed());
        return slot >= 0 ? aiTerrainMgr.GetReservationPos(slot) : AIFloat3(-1.0f, 0.0f, -1.0f);
    }
    AIFloat3 FusionBay()
    {
        const int slot = CompactEco::Active() ? aiTerrainMgr.GetLayoutInt(CompactEco::PAD + ".fusion_slot", -1) : Layout::spineFusionSlot;
        return slot >= 0 ? aiTerrainMgr.GetReservationPos(slot) : AIFloat3(-1.0f, 0.0f, -1.0f);
    }
    // Half the reactor in work (its frame, else the next bay), half the advanced fusions standing round it: the block
    // stays beside the ones that stand and still reaches the one being built.
    void AimAtReactors()
    {
        afus = AIFloat3(-1.0f, 0.0f, -1.0f);
        AIFloat3 work(-1.0f, 0.0f, -1.0f);
        CCircuitDef@ d = AfusDef();
        if (d !is null && aiBuilderMgr.GetUnfinishedCount(d) > 0) {
            CCircuitUnit@ fr = aiBuilderMgr.FindUnfinishedNear(Layout::HasBox() ? Layout::boxCentre : Layout::HomeCentre(),
                Global::RoleSettings::Tech::TurretAimRadius, d);
            if (fr !is null) work = fr.GetPos(ai.frame);
        }
        if (work.x < 0.0f) work = NextBay();
        if (work.x < 0.0f && reactors.length() > 0) work = reactors[reactors.length() - 1];
        AIFloat3 sum(0.0f, 0.0f, 0.0f);
        int n = 0;
        const float limit = Global::RoleSettings::Tech::TurretAimRadius * 0.7f;
        for (uint i = 0; i < reactors.length(); ++i) {
            if (MapHelpers::SqDist(reactors[i], work) > limit * limit) continue;
            sum = sum + reactors[i];
            ++n;
        }
        if (n > 0) afus = (work + sum * (1.0f / float(n))) * 0.5f;
        else {
            const AIFloat3 fusion = FusionBay();
            if (work.x >= 0.0f && fusion.x >= 0.0f && MapHelpers::SqDist(work, fusion) < limit * limit) afus = (work + fusion) * 0.5f;
            else if (work.x >= 0.0f) afus = work;
            else afus = fusion;
        }
    }

    // ------------------------------------------------------------ the factories
    void AddPlant(int kind, CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || Lifecycle::IsRetiring(u)
            || TechFactories::IsClusterLab(u)) return;   // a factory cluster lays and refills its own turrets
        Plant p;
        p.kind = kind; p.id = u.id; p.pos = u.GetPos(ai.frame);
        p.half = float(AiMax(u.circuitDef.GetFootprintX(), u.circuitDef.GetFootprintZ())) * SQUARE_SIZE;   // cells of 16 elmos, halved
        plants.insertLast(p);
    }
    void Plants()
    {
        plants.resize(0);
        if (Global::AISettings::Role != AiRole::TECH) return;
        // The nuke rush refunds its lab for the silo: its few turrets are the reactor's and the silo's.
        const bool rush = TechChain::NukeRush();
        if (Factory::primaryT2BotLab !is null) { if (!rush) AddPlant(0, Factory::primaryT2BotLab); }
        else {
            CCircuitDef@ lab = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(Global::AISettings::Side));
            const bool building = lab !is null && aiBuilderMgr.GetUnfinishedCount(lab) > 0;
            // Before the T2 phase the turrets start where the lab is planned, as the box always did.
            if (lab !is null && !rush && (building || (!TechBuild::WasIntoT2() && Layout::labSlot >= 0))) {
                Plant p;
                p.kind = 0; p.pos = Layout::TurretSeed();
                p.half = float(AiMax(lab.GetFootprintX(), lab.GetFootprintZ())) * SQUARE_SIZE;
                if (p.pos.x >= 0.0f) plants.insertLast(p);
            }
        }
        if (rush) return;
        AddPlant(1, Factory::primaryT2AirPlant);
        AddPlant(2, Factory::primaryT1AirPlant);
    }

    void Refresh()
    {
        if (ai.frame - frame < SECOND && ai.frame >= frame) return;
        frame = ai.frame;
        Collect(UnitHelpers::GetT1NanoUnitNames(), turrets);
        for (int i = int(ordered.length()) - 1; i >= 0; --i) {
            if (aiTerrainMgr.GetReservationState(ordered[i]) == 1) turrets.insertLast(aiTerrainMgr.GetReservationPos(ordered[i]));
            else ordered.removeAt(i);
        }
        Collect(UnitHelpers::GetAllAdvancedFusionReactors(), reactors);
        if (Global::AISettings::Role == AiRole::TECH) AimAtReactors();
        Plants();
        for (uint i = 0; i < plants.length(); ++i) plants[i].have = Near(plants[i].pos, Reach());
        ReleaseUnused();
    }

    // The next plant that is owed a turret, in the order at the top of this file; null: the main block's turn.
    Plant@ Short()
    {
        const int want = Global::RoleSettings::Tech::PlantTurrets;
        const bool mainShort = afus.x >= 0.0f && Near(afus, Reach()) < Global::RoleSettings::Tech::PlantTurretsMainFirst;
        for (uint i = 0; i < plants.length(); ++i) {
            if (plants[i].have >= want) continue;
            if (plants[i].kind != 0 && mainShort) return null;
            return plants[i];
        }
        return null;
    }

    // ------------------------------------------------------------ the slot
    array<int> Groups()
    {
        array<int> g;
        if (Layout::nanoGroup > 0) g.insertLast(Layout::nanoGroup);
        for (uint i = 0; i < Layout::overflowSupportGroups.length(); ++i) g.insertLast(Layout::overflowSupportGroups[i]);
        if (CompactEco::Active()) for (uint i = 0; i < CompactEco::groups.length(); ++i) g.insertLast(CompactEco::groups[i]);
        return g;
    }
    // The free planned slot nearest `seed` within `within` of `centre`. A slot beside a turret that stands wins over a
    // nearer lone one while it is at most one turret further, so the block has no holes.
    int Pick(CCircuitUnit@ u, const array<int> &in groups, const AIFloat3 &in seed, const AIFloat3 &in centre, float within)
    {
        int best = -1;
        float bestD = 1.0e30f;
        for (uint i = 0; i < groups.length(); ++i) for (int pass = 0; pass < 2; ++pass) {
            const int slot = pass == 0 ? aiTerrainMgr.NextSlotConnected(groups[i], seed) : aiTerrainMgr.NextSlotAny(groups[i], seed);
            if (slot < 0 || slot == best || aiTerrainMgr.GetReservationState(slot) != 0) continue;
            const AIFloat3 p = aiTerrainMgr.GetReservationPos(slot);
            if (within > 0.0f && MapHelpers::SqDist(p, centre) > within * within) continue;
            const float d = sqrt(MapHelpers::SqDist(p, seed)) - (pass == 0 ? 56.0f : 0.0f);
            if (d < bestD && SupportSites::Usable(u, slot)) { bestD = d; best = slot; }
        }
        return best;
    }

    // Slots of a plant that no planned slot reaches: "eco.plantTurrets.<kind>.<n>", kept over reloads.
    string Key(int kind, int n) { return ROOT + kind + "." + n; }
    int Dedicated(int kind, int n) { return aiTerrainMgr.GetLayoutInt(Key(kind, n), -1); }
    void ReleaseUnused()
    {
        for (int kind = 0; kind < 3; ++kind) {
            AIFloat3 at(-1.0f, 0.0f, -1.0f);
            for (uint i = 0; i < plants.length(); ++i) if (plants[i].kind == kind) at = plants[i].pos;
            for (int n = 0; n < Global::RoleSettings::Tech::PlantTurrets; ++n) {
                const int slot = Dedicated(kind, n);
                if (slot < 0) continue;
                const int state = aiTerrainMgr.GetReservationState(slot);
                // the plant went or moved: its open slots free their ground (standing turrets stay)
                if (state >= 0 && (state != 0 || (at.x >= 0.0f
                    && MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(slot), at) <= Reach() * Reach()))) continue;
                if (state == 0) aiTerrainMgr.ReleasePersistentBuilding(slot);
                aiTerrainMgr.SetLayoutInt(Key(kind, n), -1);
            }
        }
    }
    int PlantSite(CCircuitUnit@ u, Plant@ p, CCircuitDef@ nano)
    {
        int open = -1;
        for (int n = 0; n < Global::RoleSettings::Tech::PlantTurrets; ++n) {
            const int slot = Dedicated(p.kind, n);
            if (slot < 0) { if (open < 0) open = n; continue; }
            if (aiTerrainMgr.GetReservationState(slot) == 0 && SupportSites::Usable(u, slot)) return slot;
        }
        if (open < 0 || ai.frame < siteRetry[p.kind]) return -1;
        // Nearest the main block first, so a turret between the two serves both; the ground against the plant is left
        // free for what comes out of it (CanReserveBuilding keeps the exit lane itself).
        const float size = float(AiMax(nano.GetFootprintX(), nano.GetFootprintZ())) * SQUARE_SIZE * 2.0f;
        const float inner = p.half + size * 0.5f + 32.0f;
        const float outer = Reach() - 16.0f;
        const int n = int(outer / size);
        array<AIFloat3> sites;
        array<float> scores;
        for (int z = -n; z <= n; ++z) for (int x = -n; x <= n; ++x) {
            const float dx = float(x) * size, dz = float(z) * size;
            if (AiMax(abs(dx), abs(dz)) < inner || dx * dx + dz * dz > outer * outer) continue;
            const AIFloat3 at(p.pos.x + dx, 0.0f, p.pos.z + dz);
            if (at.x < 64.0f || at.z < 64.0f || at.x >= AiTerrainWidth() - 64.0f || at.z >= AiTerrainHeight() - 64.0f) continue;
            float score = sqrt(dx * dx + dz * dz);
            if (afus.x >= 0.0f) score = score * 0.5f + AiMax(0.0f, sqrt(MapHelpers::SqDist(at, afus)) - Reach());
            uint k = 0;
            while (k < scores.length() && scores[k] <= score) ++k;
            scores.insertAt(k, score); sites.insertAt(k, at);
        }
        const int facing = Layout::facing;
        int probes = 0;
        for (uint i = 0; i < sites.length() && probes < Global::RoleSettings::Tech::PlantTurretProbes; ++i) {
            if (!Layout::OutsideEconomyZones(sites[i], size * 0.5f + 8.0f) || aiBattle.IsFriendlyLane(sites[i])
                || T3Unstick::Cleared(sites[i], size * 0.5f)) continue;
            ++probes;
            if (!aiTerrainMgr.IsAlliedSpaceFree(nano, sites[i], facing) || !aiTerrainMgr.CanReserveBuilding(nano, sites[i], facing)
                || !aiTerrainMgr.CanReachAtSafe(u, sites[i], u.circuitDef.GetBuildDistance())) continue;
            const int slot = aiTerrainMgr.ReservePersistentBuilding(nano, sites[i], facing);
            if (slot < 0) continue;
            aiTerrainMgr.SetLayoutInt(Key(p.kind, open), slot);
            GenericHelpers::LogUtil("[TurretAim] own turret site " + (open + 1) + " for the " + Name(p.kind) + " at " + int(p.pos.x) + ","
                + int(p.pos.z) + ": " + int(sites[i].x) + "," + int(sites[i].z), 1);
            return slot;
        }
        siteRetry[p.kind] = ai.frame + Global::RoleSettings::Tech::PlantTurretRetrySeconds * SECOND;
        GenericHelpers::LogUtil("[TurretAim] no turret site in reach of the " + Name(p.kind) + " at " + int(p.pos.x) + "," + int(p.pos.z)
            + " (" + probes + " places tried)", 1);
        return -1;
    }

    void Trace(const string &in what, int slot)
    {
        if (ai.frame - aimLog < 10 * SECOND) return;
        aimLog = ai.frame;
        const AIFloat3 p = aiTerrainMgr.GetReservationPos(slot);
        string line = "";
        for (uint i = 0; i < plants.length(); ++i) line += ", " + Name(plants[i].kind) + " " + plants[i].have;
        GenericHelpers::LogUtil("[TurretAim] next turret for " + what + " at " + int(p.x) + "," + int(p.z) + "; in reach: AFUS "
            + (afus.x >= 0.0f ? "" + Near(afus, Reach()) : "-") + line + "; " + turrets.length() + " turrets", 1);
    }

    // A slot for the plant that is owed one; -1: none is, or none can be reached.
    int ForPlant(CCircuitUnit@ u, CCircuitDef@ nano)
    {
        if (!Enabled() || u is null || nano is null) return -1;
        Refresh();
        Plant@ p = Short();
        if (p is null) return -1;
        // on the plant's side that faces the main block
        AIFloat3 seed = p.pos;
        if (afus.x >= 0.0f) {
            const float d = sqrt(MapHelpers::SqDist(p.pos, afus));
            if (d > 1.0f) seed = p.pos + (afus - p.pos) * (AiMin(d, Reach() * 0.6f) / d);
        }
        const array<int> groups = Groups();
        int slot = Pick(u, groups, seed, p.pos, Reach());
        if (slot < 0) slot = PlantSite(u, p, nano);
        if (slot >= 0) Trace("the " + Name(p.kind), slot);
        return slot;
    }
    // The main block's next slot; -1: no reactor ground known, or no planned slot free near it.
    int ForMain(CCircuitUnit@ u)
    {
        if (!Enabled() || u is null) return -1;
        Refresh();
        if (afus.x < 0.0f) return -1;
        const array<int> groups = Groups();
        const int slot = Pick(u, groups, afus, afus, 0.0f);
        if (slot >= 0) Trace("the main block", slot);
        return slot;
    }
    // A cluster's own free slots, nearest the advanced fusions (EconomyCluster's batches). O(slots), at most 3 reach tests.
    int Among(CCircuitUnit@ u, const array<int>@ slots)
    {
        if (!Enabled() || u is null || slots is null || slots.length() == 0) return -1;
        Refresh();
        if (afus.x < 0.0f) return -1;
        array<int> left = slots;
        for (int tries = 0; tries < 3; ++tries) {
            int best = -1;
            float bestSq = 1.0e30f;
            for (uint i = 0; i < left.length(); ++i) {
                if (left[i] < 0 || aiTerrainMgr.GetReservationState(left[i]) != 0) continue;
                const float sq = MapHelpers::SqDist(aiTerrainMgr.GetReservationPos(left[i]), afus);
                if (sq < bestSq) { bestSq = sq; best = int(i); }
            }
            if (best < 0) return -1;
            if (SupportSites::Usable(u, left[best])) return left[best];
            left[best] = -1;
        }
        return -1;
    }
}
