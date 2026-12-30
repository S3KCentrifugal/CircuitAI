#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../settings/shared/heavy_lane_group.as"
#include "../world/coverage_lanes.as"
#include "../world/lanes.as"
#include "../world/land_route.as"

/******************************************************************************

DELIVERED HEAVY LANE GROUP (owner 2026-12-18)

TECH's T2 heavy rush (roles/tech/tech_heavy_rush.as) builds Mammoths, Fatboys or
Incinerators and its heavy delivery (tech_heavy_delivery.as) gives each one to
the nearest FRONT. Until now the FRONT's whole military chain could pick the
gift up: native default tasks, the lane reserve, defensive groups, battle
squads, each of them re-ordering it (Thermal Shock 2026-12-18: two Mammoths
received conflicting orders back and forth).

Now TECH announces each gift to its recipient (barbheavylane|<id>) a moment
before GiveUnits. The recipient puts it in this one battlegroup, one unit at a
time as each is dropped off. The group is one native route task; every member
has its own route: an attack-move (FIGHT) one step down the lane nearest to it,
the next step once it gets there. FIGHT is how a Mammoth engages: it stops to
fight what it meets and walks on. The native commander snipe (behaviour.json
commander_snipe: armfboy, corsumo, leginc) works on any fighter task, so it
keeps sniping commanders. The lane end leads on to the nearest enemy start.

Forward only (owner 2026-12-29, Baryon Tar Lake): the members hold position, so the
engine's attack-move stops to shoot what is in reach but never chases it off the line
and then walks back to it. A member joins its lane at a point ahead of it (JoinAt), and
a lane that would be a long detour is dropped for the land route to the enemy start.

Nothing else may take a member: AiUnitAdded / AiMakeTask return early for it,
the lane reserve and defensive groups skip it (Owns), and a member found on any
other task (not a player order or a retreat) is taken back and logged.

Cost: one dictionary lookup per AiMakeTask / UnitAdded; Tick once a second over
the members (a finite batch, at most HeavyRushCountMax per TECH).

******************************************************************************/
namespace HeavyLaneGroup {
    const string MSG = "barbheavylane";

    class Member {
        int id = -1;
        int joined = 0;
        array<AIFloat3> lane;       // the lane, from our side to the enemy's; fixed at joining
        string laneName;
        float joinAt = -1.0f;       // the progress to join `lane` at, ahead of the unit; -1 once used
        float goalAt = -1.0f;       // the progress along `lane` of the current goal; only grows
        AIFloat3 goal = AIFloat3(-1.0f, 0.0f, -1.0f);
        bool pushing = false;       // past the lane's end, on to enemy starts
        array<AIFloat3> visited;    // enemy starts already reached
        float bestDistance = 1e30f; // closest it has come to the current goal
        int progressFrame = 0;      // when that last improved
        int nextTakenLog = 0;
    }

    CRouteTask@ route;
    dictionary members;            // id -> Member@
    array<int> pending;            // announced, not ours yet
    array<int> pendingAt;
    int nextTick = 0;

    bool Enabled() { return Global::HeavyLaneGroup::Enabled; }
    bool Owns(int id) { return members.exists("" + id); }
    void Log(const string &in s) { GenericHelpers::LogUtil("[HeavyLane] " + s, 1); }

    // ---------------------------------------------------------------- TECH side

    // Called by the TECH heavy delivery one update before GiveUnits.
    void Announce(int unitId, int recipient)
    {
        if (!Enabled() || recipient < 0 || recipient == ai.teamId) return;
        AiSendMessage(MSG + "|" + unitId, recipient);
        Log("announced cargo=" + unitId + " to team " + recipient);
    }

    // ---------------------------------------------------------------- recipient side

    bool HandleMessage(const string &in msg, int from)
    {
        if (msg.findFirst(MSG + "|") != 0) return false;
        if (!Enabled()) return true;
        array<string>@ p = msg.split("|");
        if (p.length() < 2) return true;
        const int id = int(parseInt(p[1]));
        CCircuitUnit@ u = ai.GetTeamUnit(id);
        if (u !is null && ai.IsOwnedUnit(u)) {
            // UnitGiven came first: the unit may already sit on another task
            Adopt(u, "team " + from + " (after hand-over)");
            Take(u, Get(id));
            return true;
        }
        if (pending.find(id) < 0) { pending.insertLast(id); pendingAt.insertLast(ai.frame); }
        Log("team " + from + " sends heavy " + id);
        return true;
    }

    // Military::AiUnitAdded, before any other owner sees it. True: ours.
    bool UnitAdded(CCircuitUnit@ u)
    {
        if (u is null) return false;
        if (Owns(u.id)) return true;
        const int at = pending.find(u.id);
        if (at < 0) return false;
        pending.removeAt(uint(at)); pendingAt.removeAt(uint(at));
        Adopt(u, "hand-over");
        return true;
    }

    // Military::AiMakeTask, first. A member's only task is the group's route.
    IUnitTask@ MilitaryTask(CCircuitUnit@ u)
    {
        if (u is null || !Owns(u.id)) return null;
        return cast<IUnitTask>(Route());
    }

    void UnitRemoved(CCircuitUnit@ u)
    {
        if (u is null || !Owns(u.id)) return;
        members.delete("" + u.id);
        Log("member " + u.circuitDef.GetName() + " " + u.id + " lost; " + members.getSize() + " left");
    }

    void TaskRemoved(IUnitTask@ t) { if (route !is null && t is route) @route = null; }
    void Load() { @route = null; }

    CRouteTask@ Route()
    {
        if (route !is null && !route.IsDead()) return route;
        IUnitTask@ t = aiMilitaryMgr.Enqueue(TaskF::Route());
        IFighterTask@ ft = cast<IFighterTask>(t);
        @route = ft is null ? null : cast<CRouteTask>(ft);
        // Per-member routes of one point: the last (only) point is a FIGHT order.
        if (route !is null) {
            route.SetTraversal(true, Global::HeavyLaneGroup::ArriveRadius, true);
            route.SetHoldPosition(Global::HeavyLaneGroup::HoldPosition);
        }
        return route;
    }

    Member@ Get(int id)
    {
        Member@ m;
        if (!members.get("" + id, @m)) return null;
        return m;
    }

    // ---------------------------------------------------------------- joining

    void Adopt(CCircuitUnit@ u, const string &in how)
    {
        if (Owns(u.id)) return;
        Member@ m = Member();
        m.id = u.id;
        m.joined = ai.frame;
        m.progressFrame = ai.frame;
        PickLane(m, u.GetPos(ai.frame));
        members.set("" + u.id, @m);
        // owners that may have indexed it already let go of it
        const int squad = aiMilitaryMgr.BattleSquadOf(u.id);
        if (squad >= 0) aiMilitaryMgr.BattleSquadRemove(squad, u);
        Log("joined " + u.circuitDef.GetName() + " " + u.id + " (" + how + "), lane " + m.laneName
            + ", " + members.getSize() + " member(s)");
    }

    // Where a unit at pos joins `path`: the progress with the least JoinLegWeight x (straight leg to it)
    // + the lane left from there. A point beside or behind the unit always costs more than one ahead.
    // walk: the unweighted leg + the rest of the lane. Samples every 128 elmos. O(length / 128 x points).
    float JoinAt(const array<AIFloat3>& in path, const AIFloat3 &in pos, float &out walk)
    {
        const float len = CoverageLanes::Length(path);
        float best = 1e30f, at = 0.0f;
        walk = 1e30f;
        for (float s = 0.0f; ; s += 128.0f) {
            const float p = AiMin(s, len);
            int index;
            const float leg = sqrt(pos.SqDistance2D(CoverageLanes::PointAt(path, p, index)));
            const float cost = leg * Global::HeavyLaneGroup::JoinLegWeight + len - p;
            if (cost < best) { best = cost; at = p; walk = leg + len - p; }
            if (s >= len) break;
        }
        return at;
    }

    // The land route from pos to `to`, pos and `to` included; empty when there is none. O(1 grid route).
    array<AIFloat3> LandPath(const AIFloat3 &in pos, const AIFloat3 &in to)
    {
        array<AIFloat3> path;
        const AIFloat3 a = LandRoute::Snap(pos, Lanes::BOT), b = LandRoute::Snap(to, Lanes::BOT);
        if (a.x < 0.0f || b.x < 0.0f) return path;
        array<AIFloat3>@ r = aiBattle.GetTerrainRoute(a, b, Lanes::BOT, 1.0f, 1.0f, 0.0f, 1.0e9f);
        if (r is null || r.length() == 0) return path;
        path.insertLast(pos);
        for (uint i = 0; i < r.length(); ++i) path.insertLast(r[i]);
        path.insertLast(b);
        return path;
    }

    // Joins m.lane at progress `join`. A leg longer than a step becomes part of the lane, along the land
    // route, so it is walked in steps too: over one long straight attack-move the unit's path bends away
    // from the line and the engine turns it back onto the line after every fight (Baryon 2026-12-29).
    void Join(Member@ m, const AIFloat3 &in pos, float join)
    {
        m.joinAt = join;
        int index;
        const AIFloat3 at = CoverageLanes::PointAt(m.lane, join, index);
        if (pos.distance2D(at) <= 1.25f * Global::HeavyLaneGroup::StepElmos) return;
        array<AIFloat3> path = LandPath(pos, at);
        if (path.length() < 2) return;
        for (uint i = uint(index) + 1; i < m.lane.length(); ++i) path.insertLast(m.lane[i]);
        m.lane = path;
        m.joinAt = -1.0f;
        m.goalAt = 0.0f;
    }

    // The land route from pos to the nearest enemy start; empty when there is none. O(1 grid route).
    array<AIFloat3> StraightRoute(const AIFloat3 &in pos, float &out length)
    {
        array<AIFloat3> path;
        length = -1.0f;
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        AIFloat3 to = AIFloat3(-1.0f, 0.0f, -1.0f);
        float best = 1e30f;
        for (uint i = 0; i < starts.length(); ++i) {
            const float d = pos.SqDistance2D(starts[i]);
            if (d < best) { best = d; to = starts[i]; }
        }
        if (to.x < 0.0f) return path;
        path = LandPath(pos, to);
        if (path.length() >= 2) length = CoverageLanes::Length(path);
        return path;
    }

    // The FRONT lane (ours or a FRONT ally's) with the shortest way on to the enemy, joined ahead of the
    // unit; the straight land route when every lane is a detour (MaxDetour); else the nearest ground
    // D-127 lane, else the enemy starts. Fixed for the member's life. O(lanes x length / 128 x points).
    void PickLane(Member@ m, const AIFloat3 &in pos)
    {
        m.lane.resize(0);
        float best = 1e30f, join = -1.0f, straight;
        const array<AIFloat3> direct = StraightRoute(pos, straight);
        const array<int>@ teams = CoverageLanes::LaneTeams();
        for (uint t = 0; t < teams.length(); ++t) {
            array<AIFloat3>@ path = CoverageLanes::LaneOf(teams[t]);
            if (path is null || path.length() < 2) continue;
            float d;
            const float at = JoinAt(path, pos, d);
            if (d < best) {
                best = d; join = at; m.lane = path;
                m.laneName = teams[t] == ai.teamId ? "our FRONT lane" : "team " + teams[t] + "'s FRONT lane";
            }
        }
        if (direct.length() >= 2 && (m.lane.length() < 2 || best > straight * Global::HeavyLaneGroup::MaxDetour)) {
            m.laneName = "straight land route (" + int(straight) + (m.lane.length() < 2 ? ", no FRONT lane)"
                : ", nearest FRONT lane " + int(best) + ")");
            m.lane = direct;
            m.goalAt = 0.0f;
            return;
        }
        if (m.lane.length() >= 2) { Join(m, pos, join); return; }
        const int lane = BattleSquads::LaneAt(pos);
        if (lane >= 0) {
            m.lane = BattleSquads::Ahead(lane, 0);
            const array<AIFloat3> enemies = Lanes::EnemyStarts();
            float first = 1e30f, last = 1e30f;
            for (uint i = 0; i < enemies.length(); ++i) {
                first = AiMin(first, m.lane[0].SqDistance2D(enemies[i]));
                last = AiMin(last, m.lane[m.lane.length() - 1].SqDistance2D(enemies[i]));
            }
            if (first < last) m.lane.reverse();
            m.laneName = "ground lane " + (lane + 1);
            Join(m, pos, JoinAt(m.lane, pos, best));
            return;
        }
        m.laneName = "none (enemy starts)";
        m.pushing = true;
    }

    // ---------------------------------------------------------------- update

    // Puts the member on the group route and sends its first step at once.
    void Take(CCircuitUnit@ u, Member@ m)
    {
        CRouteTask@ r = Route();
        if (u is null || m is null || r is null) return;
        IUnitTask@ task = cast<IUnitTask>(r);
        if (u.task !is task && !aiMilitaryMgr.TransferUnit(u, task)) return;
        m.goal = AIFloat3(-1.0f, 0.0f, -1.0f);
        Step(u, m, r);
    }

    AIFloat3 NextStart(Member@ m, const AIFloat3 &in pos)
    {
        const array<AIFloat3> starts = Lanes::EnemyStarts();
        AIFloat3 at = AIFloat3(-1.0f, 0.0f, -1.0f);
        float best = 1e30f;
        for (uint i = 0; i < starts.length(); ++i) {
            bool done = false;
            for (uint k = 0; k < m.visited.length(); ++k) if (m.visited[k].SqDistance2D(starts[i]) < 1.0f) { done = true; break; }
            if (done) continue;
            const float d = pos.SqDistance2D(starts[i]);
            if (d < best) { best = d; at = starts[i]; }
        }
        return at;
    }

    // The next attack-move goal, forward only. True when a new goal was sent.
    bool Step(CCircuitUnit@ u, Member@ m, CRouteTask@ r)
    {
        const AIFloat3 pos = u.GetPos(ai.frame);
        const float step = AiMax(128.0f, Global::HeavyLaneGroup::StepElmos);
        AIFloat3 next = AIFloat3(-1.0f, 0.0f, -1.0f);
        string what;
        if (!m.pushing && m.lane.length() >= 2) {
            float off;
            const float at = CoverageLanes::Progress(m.lane, pos, off);
            const float len = CoverageLanes::Length(m.lane);
            if (m.goalAt < len - 1.0f) {
                // first the joining point (at least a step ahead of where the unit stands), then on from there
                if (m.joinAt >= 0.0f) m.goalAt = AiMin(len, AiMax(m.joinAt, at + step));
                else m.goalAt = AiMin(len, AiMax(m.goalAt, at) + step);
                m.joinAt = -1.0f;
                int index;
                next = CoverageLanes::PointAt(m.lane, m.goalAt, index);
                what = "lane " + int(m.goalAt) + "/" + int(len);
            } else if (Global::HeavyLaneGroup::LaneEndPush > 0.0f) {
                m.pushing = true;
                Log(u.circuitDef.GetName() + " " + u.id + " reached its lane's end: on to the enemy starts");
            }
        }
        if (m.pushing && next.x < 0.0f) {
            if (m.goal.x >= 0.0f && pos.SqDistance2D(m.goal) < 600.0f * 600.0f) m.visited.insertLast(m.goal);
            next = NextStart(m, pos);
            what = "enemy start";
        }
        if (next.x < 0.0f) return false;   // nothing left: holds and fights where it stands
        m.goal = next;
        m.bestDistance = sqrt(pos.SqDistance2D(next));
        m.progressFrame = ai.frame;
        const array<AIFloat3> points = {next};
        if (!r.SetUnitRoute(u, points, Global::HeavyLaneGroup::ArriveRadius)) return false;
        Log(u.circuitDef.GetName() + " " + u.id + " attack-moves to " + int(next.x) + "," + int(next.z) + " (" + what + ")");
        return true;
    }

    void Tick()
    {
        if (!Enabled() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        for (int i = int(pending.length()) - 1; i >= 0; --i)
            if (ai.frame - pendingAt[i] > Global::HeavyLaneGroup::PendingSeconds * SECOND) {
                Log("announced heavy " + pending[i] + " never arrived");
                pending.removeAt(uint(i)); pendingAt.removeAt(uint(i));
            }
        if (members.getSize() == 0) return;
        array<string>@ keys = members.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            Member@ m = Get(int(parseInt(keys[i])));
            CCircuitUnit@ u = ai.GetTeamUnit(int(parseInt(keys[i])));
            if (m is null || u is null || !ai.IsOwnedUnit(u)) { members.delete(keys[i]); continue; }
            Update(u, m);
        }
    }

    void Update(CCircuitUnit@ u, Member@ m)
    {
        CRouteTask@ r = Route();
        if (r is null) return;
        IUnitTask@ t = u.task;
        if (t !is cast<IUnitTask>(r)) {
            // A player's order or a retreat keeps it for now; it comes back through AiMakeTask.
            if (t !is null && (t.GetType() == int(Task::Type::PLAYER) || t.GetType() == int(Task::Type::RETREAT)
                || t.IsExternalControlled())) return;
            if (ai.frame >= m.nextTakenLog && t !is null) {
                m.nextTakenLog = ai.frame + Global::HeavyLaneGroup::ReclaimLogSeconds * SECOND;
                Log(u.circuitDef.GetName() + " " + u.id + " found on another task (type " + t.GetType()
                    + ", squad " + aiMilitaryMgr.BattleSquadOf(u.id) + "): taken back");
            }
            const int squad = aiMilitaryMgr.BattleSquadOf(u.id);
            if (squad >= 0) aiMilitaryMgr.BattleSquadRemove(squad, u);
            Take(u, m);
            return;
        }
        if (m.goal.x < 0.0f) { Step(u, m, r); return; }   // joined through AiMakeTask: first step
        const float d = sqrt(u.GetPos(ai.frame).SqDistance2D(m.goal));
        if (d < m.bestDistance - 32.0f) { m.bestDistance = d; m.progressFrame = ai.frame; }
        if (r.IsAtEnd(u) || d <= Global::HeavyLaneGroup::ArriveRadius) { Step(u, m, r); return; }
        // No closer for 40 s (blocked goal, or a long fight that drifted): the next step down the lane.
        if (ai.frame - m.progressFrame > 40 * SECOND) {
            Log(u.circuitDef.GetName() + " " + u.id + " no closer to its goal for 40 s (" + int(d) + " away): next step");
            Step(u, m, r);
        }
    }
}
