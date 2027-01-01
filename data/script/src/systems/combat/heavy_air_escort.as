// T3 heavy fighter escort (owner, 2026-11-30).
//
// When one of our T3 heavies (Titan armbanth, Juggernaut corkorg, Behemoth
// corjugg (owner, 2027-01-01), Sol Invictus legeheatraymech) is hit by at least
// MinAttackers distinct capital aircraft
// (Dragon corcrwh, Tyrannus legfort, Liche armliche, any mix), or by at least
// MinGunships Hornets (armblade), or by at least MinGunships Wasps (corape)
// (owner, 2026-12-27; each gunship type is counted on its own), within
// AttackWindowSeconds, its owner asks the nearest allied AIR for fighters:
//
//     t3esc|call|<heavyId>   (to one AIR team; the sender's team id is the heavy's team)
//     t3esc|keep|<heavyId>|<1 or 0> (every KeepSeconds while the call stands; 1 = a group is at its count right now)
//     t3esc|end|<heavyId>|<why> (no hit for ReleaseSeconds from a group that met its count, or the heavy is gone)
//     t3esc|nack|<heavyId>   (AIR -> caller: cooldown, no wall fighters; the caller tries the next AIR)
//
// AIR side: at most one detachment per CooldownSeconds (owner: once per
// minute). Up to EscortFighters fighters, nearest first, leave the home fighter
// wall (AirScreen) for one CRouteTask that patrols a ring of PatrolRadius round
// the heavy (read with ai.GetFriendlyUnitPosition, nothing is trusted from the
// message but the id) and shoots the nearest armed aircraft within EngageRadius
// of it. On "end", a stale call (no keep for StaleSeconds), the heavy's death or
// an empty task, every surviving fighter is handed straight back to the wall
// (AirProduction::HomeTask, the wall's own entry) and the escort task aborted.
//
// Replacements (owner, 2027-01-01): ReplaceSeconds after more than half of an
// escort has died, if a group is still at its count on that heavy, AIR tops the
// escort back up to EscortFighters from the wall, survivors included. They do
// not wait for, or restart, the once-per-minute clock, which stays for calls
// from other heavies. With fewer than ReplaceMinFighters on the wall it tries
// again every second, so new fighters are not fed in one by one. An escort that
// died to the last fighter keeps its entry (task null) until then, or until the
// call ends or goes stale, or the caller's next ask can go to another AIR.
//
// Attack facts come from the DLL ledger (CMilitaryManager::AirAttackWatch /
// AirAttackers / AirAttackLast, fed by UnitDamaged with a visible attacker).
//
// Null safety: units, tasks and defs are looked up by id at every use and
// checked; a fighter is ours only while u.task is the escort task; the escort
// ledger lives in AirOperations::escorts, so HomeTask, waves and raids leave
// escorting fighters alone and drop them as soon as the task dies; a role
// switch away from AIR returns everything on the next tick.
// Cost: caller O(heavies) per second; AIR O(wall fighters) per detachment and
// O(escorts * (fighters + air contacts)) per second while an escort stands.
namespace HeavyAirEscort {
    const string MSG = "t3esc";

    // Settings (owner 2026-11-30 defaults)
    bool Enabled = true;
    int MinAttackers = 2;            // distinct Dragons / Tyrannus / Liches hitting the heavy...
    int MinGunships = 6;             // or distinct Hornets, or distinct Wasps, hitting it...
    int AttackWindowSeconds = 10;    // ...within this window
    int ReleaseSeconds = 30;         // fighters go home after this long with no hit from the attack that called them
    int CooldownSeconds = 60;        // AIR: one detachment per minute
    int CallerCooldownSeconds = 60;  // caller: a new call (not a refresh) at most once per minute
    int EscortFighters = 20;
    int ReplaceSeconds = 20;         // AIR: replacements this long after more than half of an escort has died...
    int ReplaceMinFighters = 5;      // ...once this many are free
    float PatrolRadius = 450.0f;
    float EngageRadius = 1300.0f;
    float RerouteDistance = 250.0f;
    int KeepSeconds = 5;
    int StaleSeconds = 20;

    const array<string> HeavyNames = { "armbanth", "corkorg", "corjugg", "legeheatraymech" };
    const array<string> CapitalNames = { "corcrwh", "legfort", "armliche" };
    const array<string> HornetNames = { "armblade" };
    const array<string> WaspNames = { "corape" };

    // One trigger: attackers of these types are counted together against need.
    class Group {
        string label;
        array<CCircuitDef@> defs;
        int need = 1;
        Group() {}
        Group(const string &in l, const array<string> &in names, int n)
        {
            label = l; need = AiMax(1, n);
            for (uint i = 0; i < names.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(names[i]);
                if (d !is null) defs.insertLast(d);
            }
        }
        int Attackers(int heavyId) const
        {
            int n = 0;
            for (uint i = 0; i < defs.length(); ++i)
                n += aiMilitaryMgr.AirAttackers(heavyId, defs[i], ai.frame - AttackWindowSeconds * SECOND);
            return n;
        }
        int Last(int heavyId) const
        {
            int last = -1;
            for (uint i = 0; i < defs.length(); ++i) last = AiMax(last, aiMilitaryMgr.AirAttackLast(heavyId, defs[i]));
            return last;
        }
    }
    array<Group@> groups;   // filled by Watch(), so never empty while a heavy is tracked

    bool watched = false;
    void Watch()
    {
        if (watched) return;
        watched = true;
        groups.insertLast(Group("capital", CapitalNames, MinAttackers));
        groups.insertLast(Group("Hornet", HornetNames, MinGunships));
        groups.insertLast(Group("Wasp", WaspNames, MinGunships));
        for (uint v = 0; v < HeavyNames.length(); ++v) {
            CCircuitDef@ victim = ai.GetCircuitDef(HeavyNames[v]);
            if (victim is null) continue;
            for (uint g = 0; g < groups.length(); ++g)
                for (uint a = 0; a < groups[g].defs.length(); ++a) aiMilitaryMgr.AirAttackWatch(victim, groups[g].defs[a]);
        }
    }
    bool IsHeavy(const CCircuitDef@ d) { return d !is null && HeavyNames.find(d.GetName()) >= 0; }

    /************************************************************************
     Caller side (any role that owns a heavy)
     ************************************************************************/
    class Call {
        int heavyId = -1;
        bool active = false;
        int airTeam = -1;
        int callFrame = -100000;
        int keepFrame = -100000;
        array<int> tried;   // AIR teams that said no to this call
        int met = 0;        // bit per group that reached its count during this call: only their hits keep it alive
    }
    dictionary heavies;     // heavy id -> Call@
    int lastNewCall = -100000;

    void UnitAdded(CCircuitUnit@ u)
    {
        if (!Enabled || u is null || !IsHeavy(u.circuitDef)) return;
        Watch();
        const string key = "" + u.id;
        if (!heavies.exists(key)) { Call@ c = Call(); c.heavyId = u.id; heavies.set(key, @c); }
    }
    void UnitRemoved(CCircuitUnit@ u)
    {
        if (u is null) return;
        const string key = "" + u.id;
        Call@ c = null;
        if (!heavies.get(key, @c)) return;
        if (c !is null && c.active) End(c, "heavy lost");
        heavies.delete(key);
    }

    // Nearest AIR (by start) not in skip; -1 when none.
    int PickAir(const AIFloat3 &in at, const array<int> &in skip)
    {
        int best = -1; float bestSq = 1.0e30f;
        if (Global::AISettings::Role == AiRole::AIR && skip.find(ai.teamId) < 0) {
            best = ai.teamId; bestSq = MapHelpers::SqDist(Global::Map::StartPos, at);
        }
        array<Team::Roster::Entry@>@ airs = Team::Roster::WithRole(AiRole::AIR);
        for (uint i = 0; airs !is null && i < airs.length(); ++i) {
            Team::Roster::Entry@ e = airs[i];
            if (e is null || e.teamId < 0 || skip.find(e.teamId) >= 0) continue;
            const float sq = MapHelpers::SqDist(e.startPos, at);
            if (sq < bestSq || (sq == bestSq && e.teamId < best)) { bestSq = sq; best = e.teamId; }
        }
        return best;
    }
    string Counts(int heavyId)
    {
        string s;
        for (uint g = 0; g < groups.length(); ++g) s += " " + groups[g].label + "=" + groups[g].Attackers(heavyId) + "/" + groups[g].need;
        return s;
    }
    bool Send(Call@ c, CCircuitUnit@ u, const string &in why)
    {
        if (c is null || u is null) return false;
        const int air = PickAir(u.GetPos(ai.frame), c.tried);
        if (air < 0) return false;
        c.airTeam = air; c.active = true; c.callFrame = ai.frame; c.keepFrame = ai.frame;
        AiSendMessage(MSG + "|call|" + c.heavyId, air);
        GenericHelpers::LogUtil("[T3Escort] call AIR team " + air + " for " + u.circuitDef.GetName() + " " + c.heavyId
            + " (" + why + ") attackers" + Counts(c.heavyId), 1);
        return true;
    }
    void End(Call@ c, const string &in why)
    {
        if (c is null || !c.active) return;
        if (c.airTeam >= 0) AiSendMessage(MSG + "|end|" + c.heavyId + "|" + why, c.airTeam);
        GenericHelpers::LogUtil("[T3Escort] end heavy " + c.heavyId + " AIR team " + c.airTeam + ": " + why, 1);
        c.active = false; c.airTeam = -1; c.met = 0; c.tried.resize(0);
    }
    void CallerTick()
    {
        array<string>@ keys = heavies.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            Call@ c = null;
            if (!heavies.get(keys[i], @c) || c is null) { heavies.delete(keys[i]); continue; }
            CCircuitUnit@ u = ai.GetTeamUnit(c.heavyId);
            if (u is null) { End(c, "heavy lost"); heavies.delete(keys[i]); continue; }
            if (!Enabled) { End(c, "disabled"); continue; }
            if (u.GetBuildProgress() < 1.0f) continue;
            int now = 0;   // groups at their count right now
            for (uint g = 0; g < groups.length(); ++g) if (groups[g].Attackers(c.heavyId) >= groups[g].need) now |= 1 << g;
            if (c.active) {
                c.met |= now;
                int last = -1;
                for (uint g = 0; g < groups.length(); ++g) if ((c.met & (1 << g)) != 0) last = AiMax(last, groups[g].Last(c.heavyId));
                if (last < 0 || ai.frame - last >= ReleaseSeconds * SECOND) { End(c, "no hit from the attackers for " + ReleaseSeconds + " s"); continue; }
                // Still under attack a minute after the call: ask again (AIR refreshes, or detaches if it can).
                if (now != 0 && ai.frame - c.callFrame >= CallerCooldownSeconds * SECOND) {
                    c.tried.resize(0); Send(c, u, "still attacked");
                } else if (ai.frame - c.keepFrame >= KeepSeconds * SECOND) {
                    c.keepFrame = ai.frame; AiSendMessage(MSG + "|keep|" + c.heavyId + (now != 0 ? "|1" : "|0"), c.airTeam);
                }
                continue;
            }
            if (now == 0 || ai.frame - lastNewCall < CallerCooldownSeconds * SECOND) continue;
            c.tried.resize(0); c.met = now;
            if (Send(c, u, "attacked")) lastNewCall = ai.frame;
        }
    }
    // AIR said no: try the next nearest AIR at once, else wait for the next minute.
    void Nack(int heavyId, int fromAir, const string &in why)
    {
        Call@ c = null;
        if (!heavies.get("" + heavyId, @c) || c is null || !c.active || c.airTeam != fromAir) return;
        c.tried.insertLast(fromAir);
        CCircuitUnit@ u = ai.GetTeamUnit(heavyId);
        GenericHelpers::LogUtil("[T3Escort] AIR team " + fromAir + " declined heavy " + heavyId + " (" + why + ")", 1);
        c.active = false; c.airTeam = -1;
        if (u is null || !Send(c, u, "next AIR")) c.tried.resize(0);
    }

    /************************************************************************
     AIR side
     ************************************************************************/
    class Escort {
        int heavyId = -1;
        int heavyTeam = -1;
        CRouteTask@ task;     // null while every fighter is dead and replacements are due
        array<int> fighters;
        int sent = 0;         // fighters when it was last filled...
        int dead = 0;         // ...and how many of them have died since
        int lostFrame = -1;   // when more than half had died
        bool emptyWall = false;   // logged once per wait
        int startFrame = -1;
        int lastCall = -1;
        int lastAttack = -1;  // last word from the caller that a group is at its count
        AIFloat3 centre = AIFloat3(-1.0f, 0.0f, -1.0f);
        int target = -1;
    }
    dictionary escorts;          // "team:heavy" -> Escort@
    int lastDetach = -100000;

    string Key(int team, int heavy) { return "" + team + ":" + heavy; }

    array<AIFloat3>@ Ring(const AIFloat3 &in c)
    {
        array<AIFloat3> route;
        const float r = AiMax(128.0f, PatrolRadius);
        for (int k = 0; k < 4; ++k) {
            const float angle = 1.5707963f * float(k);
            route.insertLast(AirScreen::Clamp(AIFloat3(c.x + cos(angle) * r, 0.0f, c.z + sin(angle) * r)));
        }
        return route;
    }

    void Decline(int heavyId, int heavyTeam, const string &in why)
    {
        AiSendMessage(MSG + "|nack|" + heavyId + "|" + why, heavyTeam);
    }

    // Move wall fighters, nearest to the heavy first, into the escort until it holds
    // EscortFighters. Makes the task when there is none. "" = some joined, else why not.
    string Fill(Escort@ e, const AIFloat3 &in at, const string &in verb, int atLeast)
    {
        array<int> ids; array<float> dist;
        array<string>@ wall = AirScreen::routes.getKeys();
        for (uint i = 0; i < wall.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(wall[i]));
            if (!AirOperations::CanEscort(u)) continue;
            const float d = MapHelpers::SqDist(u.GetPos(ai.frame), at);
            uint p = 0; while (p < dist.length() && dist[p] <= d) ++p;
            ids.insertAt(p, u.id); dist.insertAt(p, d);
        }
        if (ids.length() == 0) return "no wall fighters";
        if (int(ids.length()) < atLeast) return "only " + ids.length() + " wall fighters";
        const bool fresh = e.task is null;
        if (fresh) {
            @e.task = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
            if (e.task is null) return "no task";
            e.task.SetAirControl(true); e.task.SetPatrol(true); e.task.SetRoute(Ring(at));
            e.centre = at; e.target = -1;
        }
        int joined = 0;
        for (uint i = 0; i < ids.length() && int(e.fighters.length()) < EscortFighters; ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!AirOperations::CanEscort(u) || !aiMilitaryMgr.TransferUnit(u, e.task)) continue;
            const string fk = "" + u.id;
            AirOperations::escorts.set(fk, @e.task);
            u.SetIdleMode(0); u.SetFireState(2);
            AirProduction::home.delete(fk); AirScreen::Removed(u.id);
            e.fighters.insertLast(u.id); ++joined;
        }
        if (joined == 0) {
            if (fresh) { e.task.Abort(); @e.task = null; }
            return "transfer failed";
        }
        e.sent = e.fighters.length(); e.dead = 0; e.lostFrame = -1; e.emptyWall = false;
        GenericHelpers::LogUtil("[AIR][T3Escort] " + verb + " " + joined + " of " + ids.length() + " wall fighters to heavy "
            + e.heavyId + " (team " + e.heavyTeam + ") at " + int(at.x) + "," + int(at.z) + ", escort now " + e.sent, 1);
        return "";
    }

    bool ReplaceDue(const Escort@ e) { return e.lostFrame >= 0 && ai.frame - e.lostFrame >= ReplaceSeconds * SECOND; }

    void Detach(int heavyId, int heavyTeam)
    {
        const string key = Key(heavyTeam, heavyId);
        Escort@ e = null;
        if (escorts.get(key, @e) && e !is null) {
            e.lastCall = ai.frame; e.lastAttack = ai.frame;
            if (e.task !is null || !ReplaceDue(e)) return;   // standing, or AirTick sends the replacements when due
            // All dead and overdue: AirTick keeps trying, unless there is another AIR the caller can ask.
            const AIFloat3 pos = ai.GetFriendlyUnitPosition(heavyId, heavyTeam);
            array<int> self = { ai.teamId };
            if (pos.x < 0.0f || PickAir(pos, self) < 0) return;
            const string none = Fill(e, pos, "replace", ReplaceMinFighters);
            if (none != "") { escorts.delete(key); Decline(heavyId, heavyTeam, none); }
            return;
        }
        escorts.delete(key);
        if (!AirEconomy::Active()) { Decline(heavyId, heavyTeam, "inactive"); return; }
        if (ai.frame - lastDetach < CooldownSeconds * SECOND) { Decline(heavyId, heavyTeam, "cooldown"); return; }
        const AIFloat3 at = ai.GetFriendlyUnitPosition(heavyId, heavyTeam);
        if (at.x < 0.0f) return;   // heavy already gone: nothing to protect
        @e = Escort(); e.heavyId = heavyId; e.heavyTeam = heavyTeam;
        e.startFrame = ai.frame; e.lastCall = ai.frame; e.lastAttack = ai.frame;
        const string no = Fill(e, at, "detach", 1);
        if (no != "") { Decline(heavyId, heavyTeam, no); return; }
        escorts.set(key, @e);
        lastDetach = ai.frame;
    }

    void Return(Escort@ e, const string &in why)
    {
        if (e is null) return;
        int back = 0;
        for (uint i = 0; i < e.fighters.length(); ++i) {
            const string fk = "" + e.fighters[i];
            IUnitTask@ owner = null;
            if (AirOperations::escorts.get(fk, @owner) && owner is e.task) AirOperations::escorts.delete(fk);
            CCircuitUnit@ u = ai.GetTeamUnit(e.fighters[i]);
            if (u is null || e.task is null || u.task !is e.task) continue;
            IUnitTask@ home = AirProduction::HomeTask(u);
            if (home !is null && aiMilitaryMgr.TransferUnit(u, home)) ++back;
        }
        if (e.task !is null && !e.task.IsDead()) e.task.Abort();
        @e.task = null;
        GenericHelpers::LogUtil("[AIR][T3Escort] return " + back + "/" + e.fighters.length() + " fighters from heavy "
            + e.heavyId + " (team " + e.heavyTeam + ") after " + (ai.frame - e.startFrame) / SECOND + " s: " + why, 1);
        e.fighters.resize(0);
    }

    void Release(int heavyId, int heavyTeam, const string &in why)
    {
        const string key = Key(heavyTeam, heavyId);
        Escort@ e = null;
        if (escorts.get(key, @e)) Return(e, why);
        escorts.delete(key);
    }

    void AirTick()
    {
        const bool air = Global::AISettings::Role == AiRole::AIR && AirEconomy::Active() && Enabled;
        array<string>@ keys = escorts.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            Escort@ e = null;
            if (!escorts.get(keys[i], @e) || e is null) { escorts.delete(keys[i]); continue; }
            if (!air) { Return(e, "AIR inactive"); escorts.delete(keys[i]); continue; }
            for (int f = int(e.fighters.length()) - 1; f >= 0; --f) {
                CCircuitUnit@ u = ai.GetTeamUnit(e.fighters[f]);
                if (u !is null && e.task !is null && u.task is e.task) continue;
                if (u is null) ++e.dead;
                IUnitTask@ owner = null; const string fk = "" + e.fighters[f];
                if (AirOperations::escorts.get(fk, @owner) && owner is e.task) AirOperations::escorts.delete(fk);
                e.fighters.removeAt(f);
            }
            const AIFloat3 at = ai.GetFriendlyUnitPosition(e.heavyId, e.heavyTeam);
            if (at.x < 0.0f) { Return(e, "heavy lost"); escorts.delete(keys[i]); continue; }
            if (ai.frame - e.lastCall > StaleSeconds * SECOND) { Return(e, "call went stale"); escorts.delete(keys[i]); continue; }
            if (e.lostFrame < 0 && e.dead * 2 > e.sent) {
                e.lostFrame = ai.frame;
                GenericHelpers::LogUtil("[AIR][T3Escort] " + e.dead + " of " + e.sent + " fighters dead at heavy " + e.heavyId
                    + " (team " + e.heavyTeam + "), replacements due in " + ReplaceSeconds + " s", 1);
            }
            if (e.fighters.length() == 0) {
                if (e.lostFrame < 0) { Return(e, "no fighters left"); escorts.delete(keys[i]); continue; }
                if (e.task !is null && !e.task.IsDead()) e.task.Abort();
                @e.task = null;
            } else if (e.task.IsDead()) { Return(e, "task ended"); escorts.delete(keys[i]); continue; }
            if (ReplaceDue(e) && ai.frame - e.lastAttack <= (KeepSeconds + 2) * SECOND) {
                const string no = Fill(e, at, "replace", ReplaceMinFighters);
                if (no != "" && !e.emptyWall) {
                    e.emptyWall = true;
                    GenericHelpers::LogUtil("[AIR][T3Escort] no replacements yet for heavy " + e.heavyId + ": " + no, 1);
                }
            }
            if (e.task is null) continue;   // still waiting for replacements
            if (MapHelpers::SqDist(at, e.centre) > RerouteDistance * RerouteDistance) { e.centre = at; e.task.SetRoute(Ring(at)); }
            // Shoot the nearest armed aircraft near the heavy, else patrol the ring.
            int target = -1; float best = EngageRadius * EngageRadius;
            for (int c = 0; c < aiBattle.GetAirContactCount(); ++c) {
                if (!aiBattle.IsAirContactArmed(c)) continue;
                const float sq = MapHelpers::SqDist(aiBattle.GetAirContactPos(c), at);
                if (sq < best) { best = sq; target = aiBattle.GetAirContactId(c); }
            }
            if (target != e.target) { e.target = target; e.task.SetAirTarget(target); if (target < 0) e.task.SetRoute(Ring(e.centre)); }
        }
    }

    // Team::CheckOrphaned, every 30 frames, every role.
    void Tick()
    {
        if (!heavies.isEmpty()) CallerTick();
        if (!escorts.isEmpty()) AirTick();
    }

    // Team::HandleMessage
    bool HandleMessage(const string &in msg, int fromTeamId)
    {
        if (msg.findFirst(MSG + "|") != 0) return false;
        array<string>@ p = msg.split("|");
        if (p is null || p.length() < 3) return true;
        const int heavy = parseInt(p[2]);
        if (heavy < 0) return true;
        if (p[1] == "nack") { Nack(heavy, fromTeamId, p.length() > 3 ? p[3] : "?"); return true; }
        if (Global::AISettings::Role != AiRole::AIR || !Enabled) {
            if (p[1] == "call") Decline(heavy, fromTeamId, "not AIR");
            return true;
        }
        if (p[1] == "call") Detach(heavy, fromTeamId);
        else if (p[1] == "keep") {
            Escort@ e = null;
            if (escorts.get(Key(fromTeamId, heavy), @e) && e !is null) {
                e.lastCall = ai.frame;
                if (p.length() > 3 && p[3] == "1") e.lastAttack = ai.frame;
            }
        }
        else if (p[1] == "end") Release(heavy, fromTeamId, p.length() > 3 ? p[3] : "caller ended");
        return true;
    }
}
