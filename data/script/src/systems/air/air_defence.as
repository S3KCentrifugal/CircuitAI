#include "../../roles/air/air_build.as"

// AIR alone opts into this bounded base-defense policy. Native geometry still
// owns allied reservation exclusion and stockpile behavior is unchanged.
namespace AirDefence {
    dictionary retry;
    // Owner 2027-01-01 (Hellas Basin: 546 and 1,311 antinuke orders on one pad, AIR builders ~90% idle
    // for 20-28 minutes): native's unlogged safe-reach check aborts an unframed order on the builder's next
    // update when any enemy threat touches the pad, and an unarmed constructor tolerates none. This rule
    // runs ahead of the economy, so each T2 constructor spent every ask on an order that died at once.
    // The pad sits in the home base: its order ignores threat, as the eco pad's do (air_eco_layout.as
    // PlaceBlocks). Whatever else ends an order unbuilt costs AntiNukeRetrySeconds, never the next ask.
    IUnitTask@ antiOrder;
    int antiOrderFrame = 0;
    int antiRetryAfter = 0;
    int antiDrops = 0;
    // The unframed order nobody works on (native keeps it after its builder retreats or dies). O(1).
    IUnitTask@ ResumeAntiNuke(CCircuitUnit@ u, CCircuitDef@ d)
    {
        IBuilderTask@ t = cast<IBuilderTask>(antiOrder);
        if (t is null || t.IsDead()) return null;
        // Framed: the order did its work. Losing the antinuke later is no failed order and costs no wait.
        if (t.target !is null) { @antiOrder = null; return null; }
        if (t.buildDef !is d || u.task is antiOrder) return null;
        array<CCircuitUnit@>@ workers = t.GetUnits();
        if (workers !is null && workers.length() > 0) return null;
        return aiTerrainMgr.CanReachAt(u, t.GetBuildPos(), u.circuitDef.GetBuildDistance()) ? antiOrder : null;
    }
    // True while the last order's unbuilt end is still being waited out.
    bool AntiNukeHeld(CCircuitUnit@ u, int pad)
    {
        if (antiOrder !is null && antiOrder.IsDead()) {
            @antiOrder = null;
            if (aiTerrainMgr.GetReservationState(pad) == 0) {
                ++antiDrops;
                antiRetryAfter = ai.frame + Global::RoleSettings::Air::AntiNukeRetrySeconds * SECOND;
                GenericHelpers::LogUtil("[AIR][AntiNuke] order ended unbuilt after " + ((ai.frame - antiOrderFrame) / SECOND)
                    + " s slot=" + pad + " drops=" + antiDrops + " safe="
                    + aiTerrainMgr.CanReachAtSafe(u, aiTerrainMgr.GetReservationPos(pad), u.circuitDef.GetBuildDistance())
                    + "; next try in " + Global::RoleSettings::Air::AntiNukeRetrySeconds + " s", 1);
            }
        }
        return ai.frame < antiRetryAfter;
    }
    string Name(const string &in side, uint kind)
    {
        return kind == 0 ? UnitHelpers::GetAntiNukeNameForSide(side)
            : kind == 1 ? UnitHelpers::GetStaticT2AAFlakNameForSide(side) : UnitHelpers::GetStaticT2AARangeNameForSide(side);
    }
    int Planned(uint kind)
    {
        int count = 0;
        array<string> sides = { "armada", "cortex", "legion" };
        for (uint i = 0; i < sides.length(); ++i)
            count += AirEconomy::Planned(ai.GetCircuitDef(Name(sides[i], kind)), Task::BuildType::DEFENCE);
        return count;
    }
    IUnitTask@ Place(CCircuitUnit@ u, CCircuitDef@ d, bool anti)
    {
        int64 after = 0;
        if (retry.get(d.GetName(), after) && ai.frame < after) return null;
        if (anti) {
            const int pad = AirLayout::ReserveAntiNuke();
            if (pad < 0 || AntiNukeHeld(u, pad)) return null;
            const AIFloat3 p = aiTerrainMgr.GetReservationPos(pad);
            if (!aiTerrainMgr.CanReachAt(u, p, u.circuitDef.GetBuildDistance())) return null;
            IUnitTask@ t = AirLayout::Pinned(Task::BuildType::DEFENCE, Task::Priority::HIGH, d, pad);
            IBuilderTask@ order = cast<IBuilderTask>(t);
            if (order is null) return t;
            order.siteIgnoreThreat = true;
            order.canAutoAbort = false;
            @antiOrder = t;
            antiOrderFrame = ai.frame;
            GenericHelpers::LogUtil("[AIR][AntiNuke] ordered income=" + AirEconomy::metal + "/" + AirEconomy::energy + " slot=" + pad
                + " safe=" + aiTerrainMgr.CanReachAtSafe(u, p, u.circuitDef.GetBuildDistance()) + " by=" + u.circuitDef.GetName() + " " + u.id, 1);
            return t;
        }
        const AIFloat3 home = Global::Map::StartPos;
        AIFloat3 best(-1.0f, 0.0f, -1.0f);
        float score = 1.0e20f;
        for (int ring = 1; ring <= 15; ++ring) {
            for (int k = 0; k < 24; ++k) {
                const float angle = 6.2831853f * float(k) / 24.0f;
                const AIFloat3 p(home.x + cos(angle) * float(ring) * 96.0f, 0.0f, home.z + sin(angle) * float(ring) * 96.0f);
                if (!AirHome::Within(p, Global::RoleSettings::Air::HomeDefenceRadius) || !AirHome::Friendly(p)
                    || !AirLayout::Inside(p, 96.0f) || aiTerrainMgr.IsZoneAlly(p)) continue;
                const float rank = MapHelpers::SqDist(home, p);
                if (rank >= score || !aiTerrainMgr.CanReachAt(u, p, u.circuitDef.GetBuildDistance())
                    || !aiTerrainMgr.CanReserveBuilding(d, p, AirLayout::facing)) continue;
                score = rank; best = p;
            }
        }
        if (best.x >= 0.0f) {
            const int slot = aiTerrainMgr.ReserveBuilding(d, best, AirLayout::facing);
            if (slot >= 0) {
                const AIFloat3 snapped = aiTerrainMgr.GetReservationPos(slot);
                if (AirHome::Within(snapped, Global::RoleSettings::Air::HomeDefenceRadius)) {
                    IUnitTask@ t = AirLayout::Pinned(Task::BuildType::DEFENCE, Task::Priority::HIGH, d, slot);
                    if (t !is null) {
                        return t;
                    }
                }
                aiTerrainMgr.ReleaseReservation(slot);
            }
        }
        retry.set(d.GetName(), int64(ai.frame + 5 * SECOND));
        return null;
    }
    // Owner 2026-11-30: enemy air rushes AIR early. Once the T1 air plant stands and the
    // opening energy is up (OpeningAAWinds winds or OpeningAASolars solars finished), AIR
    // builds OpeningAATurrets light T1 AA turrets at home, once per game (done when finished).
    int Finished(const string &in name)
    {
        int count = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ unit = ai.GetTeamUnit(ids[i]);
            if (unit !is null && unit.circuitDef.GetName() == name && unit.GetBuildProgress() >= 1.0f) ++count;
        }
        return count;
    }
    IUnitTask@ OpeningAA(CCircuitUnit@ u)
    {
        const int wanted = Global::RoleSettings::Air::OpeningAATurrets;
        if (wanted <= 0 || aiTerrainMgr.GetLayoutInt("air.opening.aa.done", 0) != 0 || AirEconomy::t1 + AirEconomy::t2 == 0) return null;
        const string side = Global::AISettings::Side;
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetStaticAALightNameForSide(side));
        if (d is null || !AirBuild::Can(u, d)) return null;
        // Owner 2026-12-02 (Kings Assault, Legion AIR built no Bramble): the opening
        // ends only once `wanted` turrets are finished. Queued orders can expire
        // unbuilt (180 s pin timeout, e.g. during an energy stall), so while fewer
        // than `wanted` are finished or queued, the missing ones are ordered again.
        const int finished = Finished(d.GetName());
        if (finished >= wanted) {
            aiTerrainMgr.SetLayoutInt("air.opening.aa.done", 1);
            GenericHelpers::LogUtil("[AIR][OpeningAA] " + finished + " " + d.GetName() + " finished", 1);
            return null;
        }
        const int planned = AirEconomy::Planned(d, Task::BuildType::DEFENCE);
        if (planned >= wanted) return null;
        if (Finished(UnitHelpers::GetWindNameForSide(side)) < Global::RoleSettings::Air::OpeningAAWinds
            && Finished(UnitHelpers::GetSolarNameForSide(side)) < Global::RoleSettings::Air::OpeningAASolars) return null;
        IUnitTask@ t = Place(u, d, false);
        if (t !is null) GenericHelpers::LogUtil("[AIR][OpeningAA] order " + (planned + 1) + "/" + wanted + " " + d.GetName()
            + " frame=" + ai.frame, 1);
        return t;
    }
    IUnitTask@ MakeTask(CCircuitUnit@ u, bool antiOnly = false)
    {
        if (AirEconomy::recovery) return null;
        // The early dispatcher visits this before growth. Reject its fixed
        // time/income gate before allocating faction arrays or counting tasks.
        if (antiOnly && (ai.frame < Global::RoleSettings::Air::AntiNukeAfterSeconds * SECOND
            || AirEconomy::metal < Global::RoleSettings::Air::AntiNukeMetalIncome
            || AirEconomy::energy < Global::RoleSettings::Air::AntiNukeEnergyIncome)) return null;
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        for (uint i = 0; i < uint(antiOnly ? 1 : 3); ++i) {
            const bool anti = i == 0;
            // The persistent pad belongs to this AI's faction. A foreign gift
            // may assist it, but cannot claim it for another faction's unit.
            CCircuitDef@ d = ai.GetCircuitDef(Name(anti ? Global::AISettings::Side : side, i));
            const int cap = i == 1 ? AiMin(4, 1 + AirEconomy::t2) : 1;
            if (!AirBuild::Can(u, d)) continue;
            if (anti) {
                IUnitTask@ open = ResumeAntiNuke(u, d);
                if (open !is null) return open;
            }
            if (Planned(i) >= cap) continue;
            // owner 2026-12-29 (Kolmogorov: two flak ordered together under two Dragons, neither finished): the next
            // flak waits for the last one to stand, and in an air alarm heavy_air_flak.as builds them
            if (i == 1 && (HeavyAirFlak::Alarm() || HeavyAirFlak::Busy() || Planned(i) > Finished(d.GetName()))) continue;
            if (anti) {
                if (ai.frame < Global::RoleSettings::Air::AntiNukeAfterSeconds * SECOND
                    || AirEconomy::metal < Global::RoleSettings::Air::AntiNukeMetalIncome
                    || AirEconomy::energy < Global::RoleSettings::Air::AntiNukeEnergyIncome) continue;
            } else if (AirEconomy::EnemyAir() < (i == 1 ? 500.0f : 2500.0f) || AirEconomy::metal < 30.0f) continue;
            if (!anti && (AirEconomy::bankM < d.costM * 0.6f
                || !ProductionMath::Funded(AirEconomy::bankM, AirEconomy::metal * 0.2f, 150.0f, 0.0f, d.costM, 60.0f)
                || !ProductionMath::Funded(AirEconomy::bankE, AirEconomy::energy * 0.2f, 500.0f, 0.0f, d.costE, 60.0f))) continue;
            IUnitTask@ t = Place(u, d, anti);
            if (t !is null) {
                if (Planned(i) > cap) Invariants::Violation("INV-091", "AIR", "static defense class exceeded its shared faction cap");
                return t;
            }
        }
        return null;
    }
}
