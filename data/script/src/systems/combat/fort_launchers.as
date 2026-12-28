// Owner 2026-12-27: rocket artillery against entrenched positions. Settings: settings/shared/fort_launchers.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../settings/shared/fort_launchers.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../world/lanes.as"
#include "../world/coverage_lanes.as"
#include "../production/lane_porc_arty.as"

/******************************************************************************

FORT LAUNCHERS

Owner 2026-12-27 (Nuclear Winter Bar, three high-ground Gauntlets; Brush Guard
and Commander Dive squads of tanks and bots died under them, no artillery came):
"For the kind of entrenched position that includes at least one gauntlet, at
least 1 rocket artillery should be produced, up to 3 for 3, and when those are
in the squad, their overriding target should be enemy static artillery and
static anti-ground defenses." Legion bot players add Thanatos the same way.

FRONT only.

  position  enemy static artillery (finished, or 20 s after it was first seen
            under construction; ghosts too) within PositionRadius of each other,
            that a defensive squad with units of ours challenges (called, standing or
            fighting within SquadRadius, or did StickySeconds ago), or that
            stands in our own lane. One per AI: the most guns, then the nearest;
            kept while it stands.
  quota     one launcher per static artillery piece, 1 to MaxLaunchers.
  build     free launchers we own first; the rest at any T2 factory of ours that
            has turned out its first T2 constructor, ahead of fighters and squad
            recruits. Not stopped by the defense artillery halt (DefensiveGroups
            ArtyHalted): a Brush Guard that never ended blocked every launcher.
  duty      native (ArtilleryTask.cpp ArtyFortStep): they are the squad's
            artillery but keep the artillery task, so the squad does not drive
            them into the guns. Static artillery first, then anti-ground porc,
            before commanders and everything else, from outside the guns' true
            reach, or in and out together where a gun outranges them. They stay
            on the position when the squad ends and serve the next one.
  squad     a squad called under those guns waits up to SquadWaitSeconds for the
            first launcher on order.
  escort    the launchers wait beside their factory for each other and for an escort
            of their own (rocket_arty_escort.as builds it from the first launcher
            on, at least MinEscorts tanks or bots, flak, radar and jammer), then go
            together, whether a squad of ours is called there or not. Arena 12-27:
            13 Ambassadors walked out one by one and died to tanks; two more died
            joining a Brush Guard squad with one unit left there.
  company   native (behaviour.json "fort_launchers" company_*): out there a launcher
            needs fighters beside it, does not walk ahead of them, and goes back to
            its rally without them or when enemies in sight outweigh them, where it
            waits for a new escort. The same between positions: launchers stay on
            the list when the guns are gone, take ordinary artillery targets with
            their escort, and serve the next position (arena 12-27: three Arbiters
            released at the rally walked 3500 elmos into the enemy army alone).
  losses    MaxLosses launchers lost in LossWindowSeconds with no gun killed: no
            new one until the oldest loss is that old.

Cost: O(enemy units) native + O(P^2) for P static artillery every ScanSeconds;
O(own launchers) per factory ask while a position stands. No unit orders.

******************************************************************************/
namespace FortLaunchers {
    class Order { int lab = -1, frame = 0, dead = -1; string name; IUnitTask@ task; }

    array<int> artyIds;              // def ids of the static artillery
    bool loaded = false;
    bool active = false;             // a position stands
    AIFloat3 site(-1.0f, 0.0f, -1.0f);
    int guns = 0, quota = 0, seen = 0, opened = 0;
    string key;                      // the squad (or "lane") that challenged it
    array<AIFloat3> gunPos; array<CCircuitDef@> gunDef;   // its static artillery now
    array<AIFloat3> calls; array<int> callFrames; array<string> callKeys;   // where our squads were lately
    array<int> duty;                 // launchers on it
    array<Order@> orders;
    dictionary waits;                // op key -> first frame it waited (int64)
    int lastScan = -100000, lastLog = -100000, retryAt = 0, built = 0;
    array<int> held;                 // launchers waiting for the escort
    AIFloat3 holdAt(-1.0f, 0.0f, -1.0f);
    int holdSince = -1;              // the first of them was out
    bool cameBack = false;           // one of them came back for want of company
    array<int> losses;               // frames launchers were lost, no gun killed since
    bool lossLogged = false;

    void Log(const string &in s) { GenericHelpers::LogUtil("[FortLaunchers] " + s, 1); }
    bool Enabled() { return Global::FortLaunchers::Enabled && Global::AISettings::Role == AiRole::FRONT; }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + "," + int(p.z) + ")"; }
    bool Owns(int id) { return duty.find(id) >= 0; }
    bool IsLauncher(const string &in name) { return Global::FortLaunchers::Launchers.find(name) >= 0; }

    void Load()
    {
        loaded = true;
        for (uint i = 0; i < Global::FortLaunchers::StaticArtillery.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(Global::FortLaunchers::StaticArtillery[i]);
            if (d !is null) artyIds.insertLast(d.id);
        }
    }

    // ---------------- the position ----------------
    void Call(const string &in k, const AIFloat3 &in p)
    {
        if (p.x < 0.0f) return;
        for (uint i = 0; i < calls.length(); ++i)
            if (callKeys[i] == k && MapHelpers::SqDist(calls[i], p) <= 600.0f * 600.0f) { calls[i] = p; callFrames[i] = ai.frame; return; }
        if (calls.length() >= 48) { calls.removeAt(0); callFrames.removeAt(0); callKeys.removeAt(0); }
        calls.insertLast(p); callFrames.insertLast(ai.frame); callKeys.insertLast(k);
    }

    void Squads()
    {
        for (int i = int(calls.length()) - 1; i >= 0; --i)
            if (ai.frame - callFrames[i] > Global::FortLaunchers::StickySeconds * SECOND) {
                calls.removeAt(uint(i)); callFrames.removeAt(uint(i)); callKeys.removeAt(uint(i));
            }
        for (uint i = 0; i < DefensiveGroups::operations.length(); ++i) {
            DefensiveGroups::Operation@ op = DefensiveGroups::operations[i];
            if (op.squad < 0 || op.members.length() == 0) continue;      // another AI's call that none of our units answers
            Call(op.key, op.site);
            Call(op.key, op.enemy);
            Call(op.key, aiMilitaryMgr.BattleSquadPosition(op.squad));
        }
    }

    // Who challenges static artillery at p: a squad's key, "lane", or "".
    string Challenge(const AIFloat3 &in p, const array<AIFloat3>@ lane, const array<array<AIFloat3>@> &in allies)
    {
        const float r2 = Global::FortLaunchers::SquadRadius * Global::FortLaunchers::SquadRadius;
        for (int i = int(calls.length()) - 1; i >= 0; --i) if (MapHelpers::SqDist(calls[i], p) <= r2) return callKeys[i];
        if (lane is null) return "";
        float off;
        CoverageLanes::Progress(lane, p, off);
        if (off > Global::LanePorcArty::LaneHalfWidth) return "";
        for (uint a = 0; a < allies.length(); ++a) {
            float o;
            CoverageLanes::Progress(allies[a], p, o);
            if (o < off) return "";
        }
        return "lane";
    }

    void Scan()
    {
        lastScan = ai.frame;
        Squads();
        array<float>@ porc = aiMilitaryMgr.EnemyLandPorc(Global::FortLaunchers::PorcMaxRange);
        if (porc is null) return;
        array<AIFloat3> pos; array<CCircuitDef@> def;
        for (uint i = 0; i + 5 < porc.length() && pos.length() < 64; i += 6) {
            if (porc[i + 5] < 0.5f || artyIds.find(int(porc[i + 1])) < 0) continue;
            CCircuitDef@ d = ai.GetCircuitDef(int(porc[i + 1]));
            if (d is null) continue;
            pos.insertLast(AIFloat3(porc[i + 2], 0.0f, porc[i + 3])); def.insertLast(d);
        }
        const float r2 = Global::FortLaunchers::PositionRadius * Global::FortLaunchers::PositionRadius;
        // the current position first: its guns are those near its centre
        int best = -1, bestGuns = 0; float bestSq = 1e30f; string bestKey;
        if (active) {
            int near = -1; float nearSq = r2; int n = 0;
            for (uint i = 0; i < pos.length(); ++i) {
                const float sq = MapHelpers::SqDist(pos[i], site);
                if (sq > r2) continue;
                ++n;
                if (sq <= nearSq) { nearSq = sq; near = int(i); }
            }
            if (near >= 0) { best = near; bestGuns = n; bestKey = key; }
            else {
                // Its guns are gone: closed after GoneSeconds, and only then the next position (never seeded from the old site).
                if (ai.frame - seen < Global::FortLaunchers::GoneSeconds * SECOND) return;
                Log("the static artillery at " + At(site) + " is gone: " + duty.length() + " launcher(s) stay with their escort");
                End();
            }
        }
        if (best < 0) {
            array<AIFloat3>@ lane = null;
            array<array<AIFloat3>@> allies;
            if (Global::FortLaunchers::OwnLane && pos.length() > 0) {
                @lane = LanePorcArty::OurLane();
                const array<int>@ teams = CoverageLanes::LaneTeams();
                for (uint t = 0; t < teams.length(); ++t) {
                    if (teams[t] == ai.teamId) continue;
                    array<AIFloat3>@ p = CoverageLanes::LaneOf(teams[t]);
                    if (p !is null) allies.insertLast(p);
                }
            }
            for (uint i = 0; i < pos.length(); ++i) {
                const string by = Challenge(pos[i], lane, allies);
                if (by == "") continue;
                int n = 0;
                for (uint k = 0; k < pos.length(); ++k) if (MapHelpers::SqDist(pos[k], pos[i]) <= r2) ++n;
                const float sq = MapHelpers::SqDist(pos[i], Global::Map::StartPos);
                if (n < bestGuns || (n == bestGuns && sq >= bestSq)) continue;
                best = int(i); bestGuns = n; bestSq = sq; bestKey = by;
            }
        }
        if (best < 0) return;
        // centre and guns
        const AIFloat3 seed = active ? site : pos[best];
        gunPos.resize(0); gunDef.resize(0);
        AIFloat3 c(0.0f, 0.0f, 0.0f);
        string names;
        for (uint i = 0; i < pos.length(); ++i) {
            if (MapHelpers::SqDist(pos[i], seed) > r2) continue;
            gunPos.insertLast(pos[i]); gunDef.insertLast(def[i]);
            c.x += pos[i].x; c.z += pos[i].z;
            if (gunPos.length() <= 6) names += (names == "" ? "" : ",") + def[i].GetName();
        }
        if (gunPos.length() == 0) return;
        c.x = float(int(c.x / float(gunPos.length()))); c.z = float(int(c.z / float(gunPos.length())));
        const int was = quota;
        if (active && int(gunPos.length()) < guns) losses.resize(0);   // it works: replacements are worth it
        guns = int(gunPos.length());
        quota = AiMax(1, AiMin(Global::FortLaunchers::MaxLaunchers, guns));
        seen = ai.frame;
        if (!active || MapHelpers::SqDist(c, site) > 100.0f * 100.0f) site = c;
        if (!active) { opened = ai.frame; active = true; key = bestKey; }
        for (int i = int(calls.length()) - 1; i >= 0; --i)
            if (MapHelpers::SqDist(calls[i], site) <= Global::FortLaunchers::SquadRadius * Global::FortLaunchers::SquadRadius) { key = callKeys[i]; break; }
        if (was != quota)
            Log("entrenched position at " + At(site) + ", challenged by " + key + ": " + guns + " static artillery (" + names + "): " + quota + " rocket artillery");
    }

    void End()
    {
        gunPos.resize(0); gunDef.resize(0);
        active = false; guns = 0; quota = 0; key = "";
        waits.deleteAll();
    }
    void Close()
    {
        for (uint i = 0; i < duty.length(); ++i) aiMilitaryMgr.FortLauncherClear(duty[i]);
        duty.resize(0); gunPos.resize(0); gunDef.resize(0); held.resize(0);
        holdSince = -1;
        active = false; guns = 0; quota = 0; key = "";
        waits.deleteAll();
    }

    // ---------------- the escort ----------------
    void Hold(CCircuitUnit@ u)
    {
        if (!Global::FortLaunchers::WaitForEscort || held.find(u.id) >= 0) return;
        if (held.length() == 0) {
            holdSince = ai.frame;
            cameBack = false;
            if (u.GetProducerId() >= 0 && ai.GetTeamUnit(u.GetProducerId()) !is null)
                holdAt = BattleSquads::RallyFrom(ai.GetTeamUnit(u.GetProducerId()).GetPos(ai.frame), Global::RocketArtyEscort::RallyOffset);
            else if (holdAt.x < 0.0f) holdAt = BattleSquads::RallyFrom(Global::Map::StartPos, Global::RocketArtyEscort::RallyOffset);
            Log(u.circuitDef.GetName() + " " + u.id + " waits at " + At(holdAt) + " for the others and an escort");
        }
        else RocketArtyEscort::Attach(u, held);
        held.insertLast(u.id);
    }
    void Escort()
    {
        // out there without company: back to the rally and a new escort
        for (uint i = 0; i < duty.length(); ++i) {
            if (held.find(duty[i]) >= 0 || aiMilitaryMgr.FortLauncherMode(duty[i]) != 7) continue;
            CCircuitUnit@ u = ai.GetTeamUnit(duty[i]);
            if (u is null) continue;
            Log(u.circuitDef.GetName() + " " + u.id + " lost its company at " + At(u.GetPos(ai.frame)));
            Hold(u);
            cameBack = true;
        }
        if (held.length() == 0 || (cameBack && ai.frame - holdSince < Global::FortLaunchers::ReturnSeconds * SECOND)) return;
        const int escort = RocketArtyEscort::EscortState(held);   // 0 none, 1 gathering, 2 launched
        if (escort != 2 || (orders.length() > 0 && ai.frame - holdSince < Global::FortLaunchers::HoldSeconds * SECOND)) return;
        Log(held.length() + " launcher(s) go " + (active ? "to " + At(site) : "out") + " after " + ((ai.frame - holdSince) / SECOND) + " s with their escort");
        held.resize(0);
        holdSince = -1;
    }
    void Order1(int id, int gather)
    {
        aiMilitaryMgr.FortLauncher(id, site, active ? Global::FortLaunchers::DutyRadius : 0.0f, gather);
        if (Global::FortLaunchers::WaitForEscort) aiMilitaryMgr.FortLauncherHold(id, holdAt, held.find(id) >= 0);
    }

    // ---------------- the launchers ----------------
    bool Free(CCircuitUnit@ u)
    {
        return u !is null && u.circuitDef !is null && ai.IsOwnedUnit(u) && u.GetBuildProgress() >= 1.0f && DefensiveGroups::Eligible(u, false);
    }
    void Join(CCircuitUnit@ u, const string &in how)
    {
        if (Owns(u.id)) return;
        duty.insertLast(u.id);
        Log(u.circuitDef.GetName() + " " + u.id + " " + how + ": rocket artillery " + duty.length() + "/" + quota + " of " + key
            + " against " + guns + " static artillery at " + At(site));
    }
    void Crew()
    {
        for (int i = int(duty.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ u = ai.GetTeamUnit(duty[i]);
            if (u is null || !ai.IsOwnedUnit(u) || aiMilitaryMgr.BattleSquadOf(duty[i]) >= 0) {
                const int h = held.find(duty[i]);
                if (h >= 0) held.removeAt(uint(h));
                aiMilitaryMgr.FortLauncherClear(duty[i]); duty.removeAt(uint(i));
            }
        }
        for (int i = int(orders.length()) - 1; i >= 0; --i) {
            Order@ o = orders[i];
            CCircuitUnit@ lab = ai.GetTeamUnit(o.lab);
            if (o.task is null || o.task.IsDead()) { if (o.dead < 0) o.dead = ai.frame; }
            if (lab is null || (o.dead >= 0 && ai.frame - o.dead > Global::FortLaunchers::TicketGraceSeconds * SECOND)) orders.removeAt(uint(i));
        }
        if (!active) {
            Escort();
            for (uint i = 0; i < duty.length(); ++i) Order1(duty[i], 1);
            return;
        }
        // free launchers we already own (LandSiege, gifts), nearest first
        while (int(duty.length()) < quota) {
            CCircuitUnit@ best = null;
            float bestSq = Global::FortLaunchers::ArriveRadius * Global::FortLaunchers::ArriveRadius;
            for (uint n = 0; n < Global::FortLaunchers::Launchers.length(); ++n) {
                CCircuitDef@ d = ai.GetCircuitDef(Global::FortLaunchers::Launchers[n]);
                if (d is null || d.count <= 0) continue;
                array<Id> ids; ai.GetOwnedUnitIdsForDef(d, ids);
                for (uint k = 0; k < ids.length(); ++k) {
                    if (Owns(ids[k])) continue;
                    CCircuitUnit@ u = ai.GetTeamUnit(ids[k]);
                    if (!Free(u)) continue;
                    const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), site);
                    if (sq < bestSq) { bestSq = sq; @best = u; }
                }
            }
            if (best is null) break;
            Join(best, "taken from the field");
            Hold(best);
        }
        // the ones here and on order: as the guns die the quota falls, but the group still goes in together
        const int gather = AiMin(Global::FortLaunchers::MaxLaunchers, int(duty.length()) + int(orders.length()));
        Escort();
        for (uint i = 0; i < duty.length(); ++i) Order1(duty[i], AiMax(1, gather));
    }

    // Factory::AiMakeTask, right after the constructors: the next launcher this position is short of.
    IUnitTask@ Produce(CCircuitUnit@ f)
    {
        if (!active || !Enabled() || f is null || f.circuitDef is null || ai.frame < retryAt || f.GetBuildProgress() < 1.0f) return null;
        if (int(duty.length()) + int(orders.length()) >= quota) return null;
        while (losses.length() > 0 && ai.frame - losses[0] > Global::FortLaunchers::LossWindowSeconds * SECOND) { losses.removeAt(0); lossLogged = false; }
        if (int(losses.length()) >= Global::FortLaunchers::MaxLosses) {
            if (!lossLogged) Log(losses.length() + " launchers lost and no gun killed: no new one for " + (Global::FortLaunchers::LossWindowSeconds - (ai.frame - losses[0]) / SECOND) + " s");
            lossLogged = true;
            return null;
        }
        const string lab = f.circuitDef.GetName();
        const bool bot = UnitHelpers::IsT2BotLab(lab);
        if ((!bot && !UnitHelpers::IsT2VehicleLab(lab)) || Lifecycle::IsRetiring(f)) return null;
        if (Economy::GetMinMetalIncomeLast10s() < Global::FortLaunchers::MinMetalIncome) return null;
        CCircuitDef@ d = null;
        for (uint i = 0; i < Global::FortLaunchers::Launchers.length() && d is null; ++i) {
            CCircuitDef@ one = ai.GetCircuitDef(Global::FortLaunchers::Launchers[i]);
            if (one !is null && f.circuitDef.CanBuild(one)) @d = one;
        }
        if (d is null || !LanePorcArty::ConsOut(f, UnitHelpers::GetSideForUnitName(lab), bot)) return null;
        IUnitTask@ task = null;
        if (d.IsAvailable(ai.frame))
            @task = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER, Task::Priority::HIGH, d, f.GetPos(ai.frame), 64.0f), true);
        if (task is null) {
            retryAt = ai.frame + Global::FortLaunchers::RetrySeconds * SECOND;
            Log(lab + " " + f.id + " cannot order " + d.GetName() + " now");
            return null;
        }
        Order@ o = Order();
        o.lab = f.id; o.frame = ai.frame; o.name = d.GetName(); @o.task = task;
        orders.insertLast(o);
        Log(lab + " " + f.id + " builds " + o.name + " " + (duty.length() + orders.length()) + "/" + quota + " for " + key
            + " against " + guns + " static artillery at " + At(site));
        return task;
    }

    // Military::AiUnitAdded and AiMakeTask (either may come first): our order is out. True: nobody else takes it.
    bool UnitAdded(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || orders.length() == 0 || u.GetBuildProgress() < 1.0f) return false;
        if (Owns(u.id)) return true;
        for (uint i = 0; i < orders.length(); ++i) {
            Order@ o = orders[i];
            if (o.lab != u.GetProducerId() || o.name != u.circuitDef.GetName() || u.GetProductionFrame() < o.frame) continue;
            orders.removeAt(i);
            ++built;
            Join(u, "built");
            Hold(u);
            Order1(u.id, AiMin(Global::FortLaunchers::MaxLaunchers, int(duty.length()) + int(orders.length())));
            return true;
        }
        return false;
    }
    void UnitRemoved(CCircuitUnit@ u)
    {
        if (u is null) return;
        const int i = duty.find(u.id);
        if (i < 0) return;
        duty.removeAt(uint(i));
        const int h = held.find(u.id);
        if (h >= 0) held.removeAt(uint(h));
        losses.insertLast(ai.frame);
        const int company = aiMilitaryMgr.FortLauncherCompany(u.id), mode = aiMilitaryMgr.FortLauncherMode(u.id);
        aiMilitaryMgr.FortLauncherClear(u.id);
        Log((u.circuitDef is null ? "launcher" : u.circuitDef.GetName()) + " " + u.id + " lost at " + At(u.GetPos(ai.frame)) + " mode " + mode + " with " + company + " fighter(s) beside it: " + duty.length() + "/" + quota + " left");
    }
    // The artillery task, never a squad's: the native duty step drives it.
    IUnitTask@ MilitaryTask(CCircuitUnit@ u)
    {
        if (u is null || (!Owns(u.id) && !UnitAdded(u))) return null;
        return aiMilitaryMgr.DefaultMakeTask(u);
    }

    // DefensiveGroups launch check: the squad is called under the static artillery and its first launcher is on order.
    bool SquadWaits(const AIFloat3 &in at, const string &in opKey)
    {
        if (!active || duty.length() > 0 || orders.length() == 0) return false;
        bool under = false;
        for (uint i = 0; i < gunPos.length() && !under; ++i) {
            const float r = aiBattle.EffectiveRange(gunDef[i], gunPos[i], at);
            under = MapHelpers::SqDist(at, gunPos[i]) < r * r;
        }
        if (!under) return false;
        int64 first = 0;
        if (!waits.get(opKey, first)) {
            first = ai.frame;
            waits.set(opKey, first);
            Log(opKey + " waits for its first rocket artillery, at most " + Global::FortLaunchers::SquadWaitSeconds + " s");
        }
        return ai.frame - int(first) < Global::FortLaunchers::SquadWaitSeconds * SECOND;
    }

    // Main::AiUpdate; self-limited.
    void Tick()
    {
        if (!Enabled() || ai.frame - lastScan < Global::FortLaunchers::ScanSeconds * SECOND) return;
        if (!loaded) Load();
        Scan();
        Crew();
        if (active && ai.frame - lastLog >= Global::FortLaunchers::LogSeconds * SECOND) {
            lastLog = ai.frame;
            string who;
            for (uint i = 0; i < duty.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(duty[i]);
                if (u !is null) who += " " + u.circuitDef.GetName() + " " + u.id + " " + At(u.GetPos(ai.frame)) + " mode " + aiMilitaryMgr.FortLauncherMode(u.id);
            }
            Log("status position=" + At(site) + " by " + key + " static artillery=" + guns + " launchers=" + duty.length() + "/" + quota
                + " on order=" + orders.length() + " built=" + built + who);
        }
    }
    void LoadGame() { Close(); orders.resize(0); }
}
