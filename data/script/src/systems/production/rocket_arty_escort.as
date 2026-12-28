// Owner 2026-12-05/06: T2 artillery escort battle groups. Settings: settings/shared/rocket_arty_escort.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../settings/shared/rocket_arty_escort.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../construction/lifecycle.as"

/******************************************************************************

T2 ARTILLERY ESCORT BATTLE GROUPS

Owner 2026-12-05: "when a single AI has 3 or more living Boreas, Ambassadors or
Negotiators, it produces 3 Prometheus, Bulls or Tigers (match by faction) and
puts them all in a battle group that moves with the artillery."

Owner 2026-12-06 widened it: Ambassador, Negotiator, Boreas, Arbiter, Thanatos
and Tremor get guards from their own T2 factory once at least 3 of them are
alive and close together, one escort per launcher in the cluster (two per
Tremor), plus a flak, a radar and a jammer:

  launcher (def)             factory   escort per launcher       support (flak, radar, jammer)
  Ambassador (armmerl)       armavp    1 Bull (armbull)          Shredder, Prophet, Umbra
  Negotiator (corvroc)       coravp    1 Tiger (correap)         Fury, Omen, Obscurer
  Tremor (cortrem)           coravp    2 Tiger (correap)         Fury, Omen, Obscurer
  Boreas (legavroc)          legavp    1 Prometheus (legaheattank)  Charon, Pheme, Cicero (LegionVehicleSupport)
  Arbiter (corhrk)           coralab   1 Sumo (corcan)           Manticore, Augur, Deceiver
  Thanatos (leghrk)          legalab   1 Phalanx (legshot)       Aquilon, Euclid, Tiresias

(def ids and names checked against language/en/units.json and the factories'
buildoptions 2026-12-06; the support kinds are SquadUtility::KindsFor.)

The artillery is NOT handed to the squad: its own controller keeps it (artillery
snipe, ghost volleys, target tiers, ApproachArty99, synced volleys, join calls
and retreats all unchanged). The squad only follows it: once ArtyCount launchers
of one kind (vehicle or bot) are alive, in no battle squad (a FRONT t2_artillery
squad has its own screen) and escorted by no squad of ours, a finished T2 plant
of that kind opens one native battle squad (behaviour.json "squad_formations"
t2_rocket_escort, control/group/BattleSquads.h) and

  - makes it an escort of the launchers clustered around the one with the most
    such launchers within ClusterRadius (BattleSquadFollow);
  - queues the escorts (EscortsPerLauncher per launcher, TremorEscorts per
    Tremor, at most MaxEscorts) and SupportEach flak, radar and jammer, with
    the unit caps of those kinds lifted for as long as they are owed
    (SquadUtility::Hold).

The units wait at the rally until all are out or the gather time passes, then
the squad launches and the native escort mode (CBattleSquads::DecideEscort)
keeps the escorts screen_ahead in front of the launchers' centroid with the
flak, radar and jammer halfway, steps out toward an armed enemy unit near the
guns (escort_leash at most), and moves wherever the guns move. When every
escorted launcher is gone the squad is released and its units go back to
ordinary military orders. One vehicle group and one bot group gather per AI at
a time.

Cost: the launcher index is kept on UnitAdded/UnitRemoved (O(1) each, plus the
O(G) producer match while a group gathers). The count runs at most once per
CheckSeconds per kind from a T2 plant's ask: O(A x S) for A launchers and S
escort squads, O(A^2) for the cluster (A is small). Commands: the queued
recruits and one squad creation per group.

******************************************************************************/

namespace RocketArtyEscort {
    class Gather {
        bool bot = false;
        int squad = -1;            // the gathering escort, -1 none
        int plantId = -1;
        int started = -1;
        int deadline = -1;
        int nextCheck = 0;
        array<int> slots;          // def ids still to come out of the plant
        array<string> slotNames;   // their names, for the cap holds
        AIFloat3 rally;
        bool fort = false;         // for fort_launchers.as
        array<string> todo;        // fort: not ordered yet; handed out one per factory ask
    }

    array<int> arty;           // our finished escortable launchers (index)
    array<int> escorts;        // our escort squads, gathering or launched
    array<int> members;        // unit ids we handed to a gathering squad
    Gather vehGather;
    Gather botGather;
    int groups = 0;

    bool IsVehLauncher(const string &in n) {
        return n == "armmerl" || n == "corvroc" || n == "legavroc" || n == "cortrem";   // Ambassador, Negotiator, Boreas, Tremor
    }
    bool IsBotLauncher(const string &in n) {
        return n == "corhrk" || n == "leghrk";   // Arbiter, Thanatos
    }
    bool IsLauncher(const string &in n) { return IsVehLauncher(n) || IsBotLauncher(n); }

    // Escorts one launcher asks for (owner 2026-12-06: twice as many Tigers per Tremor).
    int Weight(const string &in n) {
        return n == "cortrem" ? AiMax(0, Global::RocketArtyEscort::TremorEscorts) : AiMax(0, Global::RocketArtyEscort::EscortsPerLauncher);
    }

    bool Enabled() {
        return Global::RocketArtyEscort::Enabled && BattleSquads::Has(Global::RocketArtyEscort::Template);
    }

    // The T2 plant's escort (owner 2026-12-05/06; ids checked against language/en/units.json).
    string EscortFor(const string &in plant) {
        if (plant == "armavp") return "armbull";        // Bull
        if (plant == "coravp") return "correap";        // Tiger
        if (plant == "legavp") return "legaheattank";   // Prometheus (heat-ray tank; leghack shares the name)
        if (plant == "coralab") return "corcan";        // Sumo
        if (plant == "legalab") return "legshot";       // Phalanx
        return "";
    }

    // Flak, radar and jammer from the same plant (SquadUtility::KindsFor returns radar, jammer, flak).
    array<string> SupportFor(const string &in plant) {
        if (Global::RocketArtyEscort::SupportEach <= 0) return array<string>();
        if (plant == "legavp" && !Global::RocketArtyEscort::LegionVehicleSupport) return array<string>();
        return SquadUtility::KindsFor(plant);
    }

    Gather@ ByPlant(int producer) {
        if (vehGather.squad >= 0 && vehGather.plantId == producer) return @vehGather;
        if (botGather.squad >= 0 && botGather.plantId == producer) return @botGather;
        return null;
    }

    // A recruit a gathering group still waits for: other owners (the commander group's jammer seat) must leave it.
    bool Wants(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null || (vehGather.squad < 0 && botGather.squad < 0)) return false;
        Gather@ g = ByPlant(unit.GetProducerId());
        return g !is null && unit.GetProductionFrame() >= g.started && members.find(unit.id) < 0
            && g.slots.find(unit.circuitDef.id) >= 0;
    }

    void UnitAdded(CCircuitUnit@ unit) {
        if (unit is null || unit.circuitDef is null) return;
        if (IsLauncher(unit.circuitDef.GetName()) && arty.find(unit.id) < 0) arty.insertLast(unit.id);
        if (vehGather.squad < 0 && botGather.squad < 0) return;
        Gather@ g = ByPlant(unit.GetProducerId());
        if (g is null || unit.GetProductionFrame() < g.started || members.find(unit.id) >= 0) return;
        const int k = g.slots.find(unit.circuitDef.id);
        if (k < 0) return;
        if (!aiMilitaryMgr.BattleSquadAdd(g.squad, unit)) return;
        SquadUtility::Unhold(g.slotNames[uint(k)]);
        g.slots.removeAt(uint(k));
        g.slotNames.removeAt(uint(k));
        members.insertLast(unit.id);
        GenericHelpers::LogUtil("[RocketEscort] squad " + g.squad + ": " + unit.circuitDef.GetName() + " " + unit.id + " joined, "
            + g.slots.length() + " to come", 1);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (unit is null) return;
        const int a = arty.find(unit.id);
        if (a >= 0) arty.removeAt(uint(a));
        const int m = members.find(unit.id);
        if (m >= 0) members.removeAt(uint(m));
    }

    // Drop escort squads that are gone. O(S).
    void Prune() {
        for (int i = int(escorts.length()) - 1; i >= 0; --i)
            if (aiMilitaryMgr.BattleSquadSize(escorts[i]) < 0 && escorts[i] != vehGather.squad && escorts[i] != botGather.squad)
                escorts.removeAt(uint(i));
    }

    // Live launchers of one kind that no escort of ours follows and no battle squad owns. O(A x S).
    array<int> Candidates(bool bot) {
        array<int> cand;
        for (uint i = 0; i < arty.length(); ++i) {
            CCircuitUnit@ a = ai.GetTeamUnit(arty[i]);
            if (a is null || a.circuitDef is null || a.GetBuildProgress() < 1.0f) continue;
            if (IsBotLauncher(a.circuitDef.GetName()) != bot || aiMilitaryMgr.BattleSquadOf(a.id) >= 0) continue;
            bool taken = false;
            for (uint s = 0; s < escorts.length() && !taken; ++s) taken = aiMilitaryMgr.BattleSquadFollows(escorts[s], a.id);
            if (!taken) cand.insertLast(a.id);
        }
        return cand;
    }

    // Owner 2026-12-27, for fort_launchers.as: launchers on an entrenched position get an escort from the first one on.
    int SquadOf(const array<int> &in ids) {
        for (uint s = 0; s < escorts.length(); ++s)
            for (uint i = 0; i < ids.length(); ++i) if (aiMilitaryMgr.BattleSquadFollows(escorts[s], ids[i])) return escorts[s];
        return -1;
    }
    // Factory, before the squads' own recruits: the escort of launchers that wait for one.
    IUnitTask@ ForFort(CCircuitUnit@ u) {
        Gather@ g = u is null ? null : ByPlant(u.id);
        if (g !is null && g.fort && g.todo.length() > 0) return Next(g, u);
        return FortLaunchers::held.length() > 0 && EscortState(FortLaunchers::held) == 0 ? FactoryMakeTask(u) : null;
    }
    int EscortState(const array<int> &in ids) {   // 0 none, 1 gathering, 2 launched
        const int s = SquadOf(ids);
        if (s < 0) return 0;
        if (s == vehGather.squad || s == botGather.squad) return 1;
        if (aiMilitaryMgr.BattleSquadArmed(s) >= Global::FortLaunchers::LaunchEscorts) return 2;
        aiMilitaryMgr.BattleSquadRelease(s);   // too few of them are left: a new escort
        const int k = escorts.find(s);
        if (k >= 0) escorts.removeAt(uint(k));
        return 0;
    }
    void Attach(CCircuitUnit@ u, const array<int> &in with) {
        const int s = SquadOf(with);
        if (s >= 0 && aiMilitaryMgr.BattleSquadFollow(s, u))
            GenericHelpers::LogUtil("[RocketEscort] squad " + s + " also escorts " + u.circuitDef.GetName() + " " + u.id, 1);
    }
    // Give back the cap holds of everything still owed. O(slots).
    void Drop(Gather@ g) {
        SquadUtility::UnholdAll(g.slotNames);
        g.slots.resize(0);
        g.slotNames.resize(0);
        g.todo.resize(0);
    }

    // The next unit of a fort escort. One at a time: in the plant's queue they waited behind every recruit a defensive
    // squad asked for, and the launchers stood at the rally for 18 minutes (arena 12-27).
    IUnitTask@ Next(Gather@ g, CCircuitUnit@ u) {
        while (g.todo.length() > 0) {
            const string name = g.todo[0];
            g.todo.removeAt(0);
            CCircuitDef@ d = ai.GetCircuitDef(name);
            IUnitTask@ t = null;
            if (d !is null && d.IsAvailable(ai.frame))
                @t = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, u.GetPos(ai.frame), 64.f), true);
            if (t !is null) return t;
            const int k = g.slotNames.find(name);   // cannot be had: not waited for
            if (k >= 0) { SquadUtility::Unhold(name); g.slots.removeAt(uint(k)); g.slotNames.removeAt(uint(k)); }
        }
        return null;
    }

    // Queue `count` of `name` at plant `u` for gather `g`, cap lifted; returns the first task, the count through `queued`.
    IUnitTask@ Queue(Gather@ g, CCircuitUnit@ u, const string &in name, int count, const AIFloat3 &in at, int &out queued) {
        queued = 0;
        IUnitTask@ first = null;
        CCircuitDef@ d = ai.GetCircuitDef(name);
        if (d is null || count <= 0 || !u.circuitDef.CanBuild(d)) return null;
        // lift the cap first (headless 12-06: Prophet sat at its unit cap, so IsAvailable refused it and Armada groups had no radar)
        SquadUtility::Hold(d, count);
        if (!d.IsAvailable(ai.frame)) { for (int i = 0; i < count; ++i) SquadUtility::Unhold(name); return null; }
        if (g.fort) {
            for (int i = 0; i < count; ++i) { g.slots.insertLast(d.id); g.slotNames.insertLast(name); g.todo.insertLast(name); }
            queued = count;
            return null;
        }
        for (int i = 0; i < count; ++i) {
            IUnitTask@ r = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, at, 64.f));
            if (r is null) { SquadUtility::Unhold(name); continue; }
            if (first is null) @first = r;
            g.slots.insertLast(d.id);
            g.slotNames.insertLast(name);
            ++queued;
        }
        return first;
    }

    // Factory MakeTask for a T2 vehicle plant or T2 bot lab: start an escort once ArtyCount launchers of its kind cluster unescorted.
    IUnitTask@ FactoryMakeTask(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null) return null;
        const string plant = u.circuitDef.GetName();
        const string escortName = EscortFor(plant);
        if (escortName == "") return null;
        const bool bot = !SquadUtility::IsVehicleLab(plant);
        Gather@ g = bot ? @botGather : @vehGather;
        g.bot = bot;
        if (g.squad >= 0 || ai.frame < g.nextCheck) return null;
        if (u.GetBuildProgress() < 1.0f || Lifecycle::IsRetiring(u) || !Enabled()) return null;
        g.nextCheck = ai.frame + AiMax(1, Global::RocketArtyEscort::CheckSeconds) * SECOND;
        int need = AiMax(1, Global::RocketArtyEscort::ArtyCount);
        const bool fort = FortLaunchers::held.length() > 0 && EscortState(FortLaunchers::held) == 0;
        if (fort) need = 1;
        if (int(arty.length()) < need) return null;
        Prune();
        array<int> cand = Candidates(bot);
        if (fort) {
            for (int i = int(cand.length()) - 1; i >= 0; --i) if (FortLaunchers::held.find(cand[i]) < 0) cand.removeAt(uint(i));
        }
        if (int(cand.length()) < need) return null;
        // the densest cluster: the launcher with the most others within ClusterRadius, and those others
        const float r2 = Global::RocketArtyEscort::ClusterRadius * Global::RocketArtyEscort::ClusterRadius;
        array<AIFloat3> pos;
        for (uint i = 0; i < cand.length(); ++i) pos.insertLast(ai.GetTeamUnit(cand[i]).GetPos(ai.frame));
        int best = -1, bestCount = 0;
        for (uint i = 0; i < cand.length(); ++i) {
            int n = 0;
            for (uint j = 0; j < cand.length(); ++j) if (pos[i].SqDistance2D(pos[j]) <= r2) ++n;
            if (n > bestCount) { bestCount = n; best = int(i); }
        }
        if (best < 0 || bestCount < need) return null;
        CCircuitDef@ escortDef = ai.GetCircuitDef(escortName);
        if (escortDef is null || !u.circuitDef.CanBuild(escortDef) || !escortDef.IsAvailable(ai.frame)) return null;

        const AIFloat3 at = u.GetPos(ai.frame);
        g.rally = BattleSquads::RallyFrom(at, Global::RocketArtyEscort::RallyOffset);
        g.squad = aiMilitaryMgr.BattleSquadCreate(Global::RocketArtyEscort::Template,
            (bot ? "bot" : "vehicle") + " artillery escort " + (groups + 1), g.rally);
        if (g.squad < 0) return null;
        ++groups;
        escorts.insertLast(g.squad);
        g.plantId = u.id; g.started = ai.frame; g.fort = fort;
        g.slots.resize(0); g.slotNames.resize(0);
        string guns = "";
        int followed = 0, want = 0;
        for (uint i = 0; i < cand.length(); ++i) {
            if (pos[uint(best)].SqDistance2D(pos[i]) > r2) continue;
            CCircuitUnit@ a = ai.GetTeamUnit(cand[i]);
            if (a is null || !aiMilitaryMgr.BattleSquadFollow(g.squad, a)) continue;
            ++followed;
            want += Weight(a.circuitDef.GetName());
            guns += (guns == "" ? "" : ", ") + a.circuitDef.GetName() + " " + a.id;
        }
        if (fort) want = AiMax(want, Global::FortLaunchers::MinEscorts);
        want = AiMin(want, AiMax(1, Global::RocketArtyEscort::MaxEscorts));
        int escortsQueued = 0;
        IUnitTask@ first = Queue(g, u, escortName, want, at, escortsQueued);
        string support = "";
        const array<string> kinds = SupportFor(plant);
        for (uint k = 0; k < kinds.length(); ++k) {
            int n = 0;
            IUnitTask@ r = Queue(g, u, kinds[k], Global::RocketArtyEscort::SupportEach, at, n);
            if (first is null) @first = r;
            if (n > 0) support += (support == "" ? "" : ", ") + kinds[k];
        }
        if (g.fort) @first = Next(g, u);
        int gather = AiMin(AiMax(30, Global::RocketArtyEscort::GatherMaxSeconds),
            AiMax(30, Global::RocketArtyEscort::GatherSeconds) + int(g.slots.length()) * AiMax(0, Global::RocketArtyEscort::GatherPerUnitSeconds));
        if (fort) gather = AiMin(gather, Global::FortLaunchers::EscortGatherSeconds);
        g.deadline = ai.frame + gather * SECOND;
        GenericHelpers::LogUtil("[RocketEscort] squad " + g.squad + " at plant " + u.id + " (" + plant + "): "
            + arty.length() + " launchers alive, " + cand.length() + " unescorted " + (bot ? "bot" : "vehicle") + ", escorts "
            + followed + ": " + guns + "; queued " + escortsQueued + " " + escortName + " (want " + want + ")"
            + (support == "" ? "" : " + " + support) + "; rally (" + int(g.rally.x) + ", " + int(g.rally.z) + "), gather "
            + gather + " s", 1);
        if (escortsQueued == 0) {
            Drop(g);
            aiMilitaryMgr.BattleSquadRelease(g.squad);
            escorts.removeAt(escorts.length() - 1);
            g.squad = -1;
        }
        return first;
    }

    // Launch once every unit is out or at the deadline. O(1) per gather.
    void UpdateOne(Gather@ g) {
        if (g.squad < 0) return;
        const int alive = aiMilitaryMgr.BattleSquadSize(g.squad);
        if (alive < 0) {
            GenericHelpers::LogUtil("[RocketEscort] squad " + g.squad + " ended while gathering", 1);
            Drop(g);
            g.squad = -1;
            return;
        }
        if (aiMilitaryMgr.BattleSquadFollowing(g.squad) <= 0) {
            GenericHelpers::LogUtil("[RocketEscort] squad " + g.squad + ": every escorted launcher died while gathering", 1);
            Drop(g);
            aiMilitaryMgr.BattleSquadRelease(g.squad);
            g.squad = -1;
            return;
        }
        if (g.slots.length() > 0 && ai.frame < g.deadline) return;
        if (g.fort && aiMilitaryMgr.BattleSquadArmed(g.squad) < Global::FortLaunchers::LaunchEscorts) {
            // never without fighters: wait on for the ones on order, or start over when none is
            if (g.slots.length() > 0 && ai.frame - g.started < 3 * Global::FortLaunchers::EscortGatherSeconds * SECOND) { g.deadline = ai.frame + 10 * SECOND; return; }
            GenericHelpers::LogUtil("[RocketEscort] squad " + g.squad + ": no fighters came, starts over", 1);
            Drop(g);
            aiMilitaryMgr.BattleSquadRelease(g.squad);
            const int k = escorts.find(g.squad);
            if (k >= 0) escorts.removeAt(uint(k));
            g.squad = -1;
            return;
        }
        if (alive <= 0) {
            Drop(g);
            aiMilitaryMgr.BattleSquadRelease(g.squad);
            g.squad = -1;
            return;
        }
        aiMilitaryMgr.BattleSquadLaunch(g.squad);   // not tracked by BattleSquads: no lane goal, it follows the guns
        GenericHelpers::LogUtil("[RocketEscort] squad " + g.squad + " launches with " + alive + " unit(s) escorting "
            + aiMilitaryMgr.BattleSquadFollowing(g.squad) + " launcher(s) after " + ((ai.frame - g.started) / SECOND) + " s ("
            + (g.slots.length() == 0 ? "complete" : g.slots.length() + " never came, deadline") + ")", 1);
        Drop(g);
        g.squad = -1;
    }

    // AiUpdate.
    void Update() {
        UpdateOne(@vehGather);
        UpdateOne(@botGather);
    }

    void LoadOne(Gather@ g) {
        if (g.squad >= 0) aiMilitaryMgr.BattleSquadRelease(g.squad);   // launched escorts keep following (native state)
        Drop(g);
        g.squad = -1; g.nextCheck = 0;
    }

    void Load() {
        LoadOne(@vehGather);
        LoadOne(@botGather);
        members.resize(0);
    }
}
