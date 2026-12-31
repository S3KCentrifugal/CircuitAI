// Land route length and travel time (owner 2026-12-08: "check whether recruiting/answering FRONTs are
// pruned when cut off by water or mountains, or when the land route is so long they'd arrive too late").
//
// Mechanism: the native lane grid point route (aiBattle.GetLandRouteLength, 64-elmo cells, the movement class's
// static passability; threat weight 0 and no water ceiling, so only terrain decides). The route's length is
// the sum of its cell-to-cell steps; travel seconds = length / a unit's speed (CCircuitDef.GetSpeed, elmos/s).
// The engine's own Pathing_getApproximateLength was rejected: it runs a full engine path search on the sim
// thread per call, and a target it cannot reach still returns a partial path's length (no "unreachable").
//
// Determinism: Responders() and the air emergency ranking run on every allied AI and must agree. Inputs are
// quantised (start positions to whole elmos as the roster carries them, the site to its Bucket centre) and
// the lane terrain is the same on every AI, so every AI computes the same lengths.
//
// Cost: one Dijkstra on the lane grid (O(G log G), G = map cells / 4096) per new (class, site bucket), shared by
// every seat that asks for that site. The lane terrain is built once a game, so a length is kept for good (perf
// 2026-12-30: a two-minute cache with one search per seat was 12% of all script time).
#include "../../global.as"
#include "../../helpers/units/unit_helpers.as"
#include "lanes.as"

namespace LandRoute {
    const float Bucket = 256.0f;        // site quantisation, elmos
    const float NONE = -1.0f;           // no land route (cut off by water or cliffs)
    const float UNKNOWN = -2.0f;        // an endpoint has no passable ground nearby: cannot tell
    dictionary lengths;                 // "cls:fx:fz:tx:tz" -> double length

    AIFloat3 Whole(const AIFloat3 &in p) { return AIFloat3(float(int(p.x)), 0.0f, float(int(p.z))); }
    AIFloat3 BucketCentre(const AIFloat3 &in p) {
        return AIFloat3((float(int(p.x / Bucket)) + 0.5f) * Bucket, 0.0f, (float(int(p.z / Bucket)) + 0.5f) * Bucket);
    }
    bool OnMap(const AIFloat3 &in p) {
        return p.x >= 16.0f && p.z >= 16.0f && p.x < float(AiTerrainWidth()) - 16.0f && p.z < float(AiTerrainHeight()) - 16.0f;
    }
    // p itself when its cell is passable for cls, else the first passable point on rings of 128/256/384 elmos
    // (8 angles each, fixed order); x < 0 when none. O(25) passability lookups.
    AIFloat3 Snap(const AIFloat3 &in p, int cls) {
        if (OnMap(p) && aiBattle.IsPassable(p, cls)) return p;
        for (int r = 1; r <= 3; ++r) {
            for (int k = 0; k < 8; ++k) {
                const float a = float(k) * 0.785398f;
                const AIFloat3 q(p.x + cos(a) * 128.0f * r, 0.0f, p.z + sin(a) * 128.0f * r);
                if (OnMap(q) && aiBattle.IsPassable(q, cls)) return q;
            }
        }
        return AIFloat3(-1.0f, 0.0f, -1.0f);
    }
    // Land route length from `from` to `to` for lane class cls (Lanes::BOT, Lanes::LAND, ...).
    // NONE: no route. UNKNOWN: an endpoint has no passable ground within 384 elmos.
    float Length(const AIFloat3 &in fromIn, const AIFloat3 &in toIn, int cls) {
        return Compute(Whole(fromIn), BucketCentre(toIn), cls);
    }
    // Owner 2026-12-08 (spam lane legs): Length between two exact points (both whole elmos, no bucket), for
    // legs whose ends are already on playable ground: a bucket centre beside a rim point can snap across a
    // channel onto another island and report a false NONE.
    float LengthBetween(const AIFloat3 &in fromIn, const AIFloat3 &in toIn, int cls) {
        return Compute(Whole(fromIn), Whole(toIn), cls);
    }
    float Compute(const AIFloat3 &in from, const AIFloat3 &in to, int cls) {
        const string key = "" + cls + ":" + int(from.x) + ":" + int(from.z) + ":" + int(to.x) + ":" + int(to.z);
        double known = 0.0;
        if (lengths.get(key, known)) return float(known);
        if (lengths.getSize() > 8192) lengths.deleteAll();
        float result = UNKNOWN;
        const AIFloat3 a = Snap(from, cls), b = Snap(to, cls);
        if (a.x >= 0.0f && b.x >= 0.0f) result = aiBattle.GetLandRouteLength(a, b, cls);   // -1 = NONE
        lengths.set(key, double(result));
        return result;
    }
    // The lane class a lab's ground units move as (vehicles LAND, every other ground lab BOT).
    int ClassOfFactory(const string &in factory) {
        return (UnitHelpers::IsT1VehicleLab(factory) || UnitHelpers::IsT2VehicleLab(factory)) ? Lanes::LAND : Lanes::BOT;
    }
    // Travel seconds for a unit of def d over a route of `length` elmos; < 0 when the route is NONE/UNKNOWN.
    float Seconds(float length, CCircuitDef@ d) {
        if (length < 0.0f || d is null) return length;
        return length / AiMax(10.0f, d.GetSpeed());
    }
    // Owner 2026-12-08: can this AI's land constructors walk from `from` to within `radius` of `to`? The side's
    // T1 construction bot's movement area (CanTraverse) at `to`, else at 8 points `radius` around it (a site on
    // a cliff cell is built from the foot). Used to keep TECH's weapon clusters and lolcannon sites off islands
    // and plateaus no land constructor reaches. True when the def is unknown (cannot tell). O(9) area lookups.
    bool GroundReach(const AIFloat3 &in from, const AIFloat3 &in to, float radius)
    {
        const string side = Global::AISettings::Side;
        const string name = side == "cortex" ? "corck" : (side == "legion" ? "legck" : "armck");
        return GroundReachBy(ai.GetCircuitDef(name), from, to, radius);
    }
    // GroundReach for a given walker def (Seat uses one fixed def, armck, so every allied AI whatever its side
    // judges every seat alike).
    bool GroundReachBy(CCircuitDef@ walker, const AIFloat3 &in from, const AIFloat3 &in to, float radius)
    {
        if (walker is null || !OnMap(from)) return true;
        if (OnMap(to) && aiTerrainMgr.CanTraverse(walker, from, to)) return true;
        for (int k = 0; k < 8; ++k) {
            const float a = float(k) * 0.785398f;
            const AIFloat3 q(to.x + cos(a) * radius, 0.0f, to.z + sin(a) * radius);
            if (OnMap(q) && aiTerrainMgr.CanTraverse(walker, from, q)) return true;
        }
        return false;
    }
    // One seat answering a site (FRONT responders, air emergency ranking). rank = land route length, or the
    // straight distance when the route is UNKNOWN. False when the seat is cut off (NONE), or its route takes
    // over maxSeconds (0 = no limit) at the mean speed of the `names` its start lab builds. why: for the log.
    const float SeatReach = 300.0f; // matches AirEmergency::ReachRadius
    bool Seat(const AIFloat3 &in start, const string &in factory, const AIFloat3 &in site, const array<string>@ names,
            int maxSeconds, float fallbackSpeed, float &out rank, string &out why)
    {
        const AIFloat3 from = Whole(start);
        const float length = Length(from, site, ClassOfFactory(factory));
        if (length == NONE) { rank = 1.0e30f; why = "no land route"; return false; }
        // Owner 2026-12-08 (Glacial Gap headless): the lane route snaps a site up to 384 elmos onto passable
        // ground, so a corner or cliff spot no bot can walk to still got a route, and the picked FRONT then passed
        // it on ("no unit from its 2 lab(s) can reach the spot"). Require the walk the lab check makes too:
        // a fixed T1 con bot to the site or a point SeatReach around it. O(9) area lookups.
        if (!GroundReachBy(ai.GetCircuitDef("armck"), from, site, SeatReach)) { rank = 1.0e30f; why = "no land route"; return false; }
        if (length < 0.0f) { rank = sqrt(from.SqDistance2D(site)); why = "route unknown, straight " + int(rank); return true; }
        rank = length;
        const float seconds = length / AiMax(10.0f, MeanSpeed(factory, names, fallbackSpeed));
        why = "route " + int(length) + " (" + int(seconds) + " s)";
        if (maxSeconds > 0 && seconds > float(maxSeconds)) { why = "route " + int(length) + " takes " + int(seconds) + " s > " + maxSeconds + " s"; return false; }
        return true;
    }
    // Mean speed (elmos/s) of the `names` a lab `factory` can build; fallback when it builds none of them.
    float MeanSpeed(const string &in factory, const array<string>@ names, float fallback) {
        CCircuitDef@ lab = ai.GetCircuitDef(factory);
        if (lab is null || names is null) return fallback;
        float sum = 0.0f; int n = 0;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || !lab.CanBuild(d) || d.GetSpeed() <= 0.0f) continue;
            sum += d.GetSpeed(); ++n;
        }
        return n > 0 ? sum / float(n) : fallback;
    }
}
