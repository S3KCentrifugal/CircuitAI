// Emergency flak at the AIR and TECH bases (owner 2026-12-29).
//
// Played (Kolmogorov Remake 2026-12-29, live): two Dragons came up the east side, reached AI 14's spot at 28:21,
// AI 15's at 28:41 and TECH's at 29:25. AIR's builders saw a bank of 511 metal at 28:36 and ordered both flak
// its cap allowed (AirDefence, 1 + advanced plants), split their build power and finished neither. TECH
// ordered none: its perimeter flak (eco_flak.as) waits for a row near the end of its rule table.
//
// Rule: while a heavy armed aircraft, or a raid worth RaidMetal, is within LeadRadius of our start or
// AllyRadius of an allied start, AIR and TECH each build ONE flak at home at once. The nearest constructor that
// can build it leaves its job for it; the site is the one the most of our construction turrets reach; once the
// frame stands every construction turret in reach and every constructor within HelpRadius works on it.
// The next flak starts only after the first is finished, and only while the raid lasts and is worth more
// than the flak already standing (one per MetalPerFlak, at most MaxFlak).
//
// Cost: below the trigger one native call per second. During an alarm one pass over the air contacts and,
// when an order is due, one pass over our units and at most MaxProbes placement tests.
namespace HeavyAirFlak {
    const float HeavyMetal = 2000.0f;    // one armed aircraft this dear is an alarm by itself (Liche 2,200, Dragon 5,100)
    const float RaidMetal = 3000.0f;     // or this much armed aircraft together
    const float LeadRadius = 5500.0f;    // a Dragon flies 115 elmos/s: about 48 s of warning
    const float AllyRadius = 2500.0f;
    const float MetalPerFlak = 5000.0f;
    const int MaxFlak = 3;
    const float BaseRadius = 1400.0f;    // flak standing this near home counts; the site is inside it
    const float HelpRadius = 1200.0f;
    const int HoldSeconds = 40;          // the alarm outlives the last sighting this long
    const int StartSeconds = 10;         // an order without a frame this long after twice the way there goes to another constructor
    const int MaxProbes = 900;          // the whole base when it is full (arena 2026-12-29: TECH's 200 nearest spots were all taken)

    int next = 0, lastSeen = -100000, orderFrame = -1, leadId = -1, retry = 0;
    float raid = 0.0f;
    bool alarm = false, pulled = false;
    IUnitTask@ order;                    // the one flak under way
    IUnitTask@ assist;                   // the other constructors' shared work on its frame
    int slot = -1, startLimit = StartSeconds;
    dictionary failed;                   // constructor id -> frame until which it gets no order

    bool Role() { return Global::AISettings::Role == AiRole::AIR || Global::AISettings::Role == AiRole::TECH; }
    bool Alarm() { return alarm; }
    bool Ours(IUnitTask@ t) { return t !is null && (t is order || t is assist); }
    bool Busy() { return order !is null && !order.IsDead(); }
    CCircuitDef@ Definition() { return ai.GetCircuitDef(UnitHelpers::GetStaticT2AAFlakNameForSide(Global::AISettings::Side)); }
    AIFloat3 Home() { return Global::AISettings::Role == AiRole::TECH ? Layout::BaseCentre() : Global::Map::StartPos; }
    CCircuitUnit@ Frame() {
        IBuilderTask@ b = Busy() ? cast<IBuilderTask>(order) : null;
        return b is null || b.target is null || b.target.GetBuildProgress() >= 1.0f ? null : b.target;
    }

    // Armed aircraft near enough to matter. O(contacts x allied starts).
    float Raid() {
        const AIFloat3 home = Home();
        array<AIFloat3> allies = Lanes::AllyStarts();
        float total = 0.0f, dearest = 0.0f;
        const int n = aiBattle.GetAirContactCount();
        for (int i = 0; i < n; ++i) {
            if (!aiBattle.IsAirContactArmed(i)) continue;
            const AIFloat3 p = aiBattle.GetAirContactPos(i);
            bool near = MapHelpers::SqDist(p, home) <= LeadRadius * LeadRadius;
            for (uint a = 0; a < allies.length() && !near; ++a) near = MapHelpers::SqDist(p, allies[a]) <= AllyRadius * AllyRadius;
            if (!near) continue;
            const float cost = aiBattle.GetAirContactCost(i);
            total += cost; dearest = AiMax(dearest, cost);
        }
        return dearest >= HeavyMetal || total >= RaidMetal ? total : 0.0f;
    }

    void Update() {
        if (!Role() || ai.frame < next) return;
        next = ai.frame + SECOND;
        if (!alarm && !Busy() && aiBattle.GetArmedAirCost() < HeavyMetal) return;
        const float now = Raid();
        if (now > 0.0f) {
            lastSeen = ai.frame; raid = alarm ? AiMax(raid, now) : now;
            if (!alarm) {
                alarm = true;
                GenericHelpers::LogUtil("[HeavyAirFlak] alarm: armed air worth " + int(now) + " metal is close", 1);
            }
        } else if (alarm && ai.frame - lastSeen > HoldSeconds * SECOND) {
            alarm = false; raid = 0.0f;
            GenericHelpers::LogUtil("[HeavyAirFlak] alarm over", 1);
        }
        if (Busy()) { Follow(); return; }
        if (order !is null) Close();
        if (alarm && ai.frame >= retry) Start();
    }

    void Close() {
        // the pin keeps the ground of a finished flak; an unbuilt site is given back
        if (slot >= 0 && aiTerrainMgr.GetReservationState(slot) <= 0) aiTerrainMgr.ReleaseReservation(slot);
        @order = null; @assist = null; slot = -1; leadId = -1; orderFrame = -1; pulled = false;
    }

    // Our own flak near home, finished or framed.
    int Standing(const array<Id>@ ids, const AIFloat3 &in home, const CCircuitDef@ def) {
        int n = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && u.circuitDef is def && MapHelpers::SqDist(u.GetPos(ai.frame), home) <= BaseRadius * BaseRadius) ++n;
        }
        return n;
    }
    bool Turret(CCircuitUnit@ u) {
        return u !is null && !u.circuitDef.IsMobile() && UnitHelpers::IsT1Nano(u.circuitDef.GetName()) && u.GetBuildProgress() >= 1.0f;
    }
    bool Constructor(CCircuitUnit@ u) {
        if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.circuitDef.GetBuildSpeed() <= 0.0f
            || u.GetBuildProgress() < 1.0f || UnitHelpers::IsCommander(u.circuitDef) || UnitHelpers::GetConstructorTier(u.circuitDef) < 1
            || Team::Ferry::IsGift(u.id) || Team::Recovery::IsGift(u.id) || Team::TrappedLift::IsCargo(u.id)) return false;
        IUnitTask@ t = u.task;
        return t is null || (!t.IsExternalControlled() && t.GetType() != int(Task::Type::PLAYER) && t.GetType() != int(Task::Type::RETREAT));
    }

    void Start() {
        CCircuitDef@ def = Definition();
        if (def is null) return;
        const AIFloat3 home = Home();
        array<Id>@ ids = ai.GetOwnedUnitIds();
        const int want = AiMax(1, AiMin(MaxFlak, int(raid / MetalPerFlak + 0.999f)));
        if (Standing(ids, home, def) >= want) return;
        array<AIFloat3> turrets;
        CCircuitUnit@ lead = null; float bestSq = 1.0e30f;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            if (Turret(u)) { if (MapHelpers::SqDist(p, home) <= 4.0f * BaseRadius * BaseRadius) turrets.insertLast(p); continue; }
            if (!Constructor(u) || !u.circuitDef.CanBuild(def)) continue;
            int64 until = 0;
            if (failed.get("" + u.id, until) && ai.frame < until) continue;
            // travel time decides: aircraft beat bots from afar
            const float sq = MapHelpers::SqDist(p, home) / AiMax(1.0f, u.circuitDef.GetSpeed() * u.circuitDef.GetSpeed());
            if (sq < bestSq) { bestSq = sq; @lead = u; }
        }
        if (lead is null) { retry = ai.frame + 3 * SECOND; Say("no constructor that can build " + def.GetName()); return; }
        const AIFloat3 site = Site(def, lead, home, turrets);
        if (site.x < 0.0f) { failed.set("" + lead.id, int64(ai.frame + 60 * SECOND)); retry = ai.frame + 2 * SECOND; return; }   // the next one tries
        slot = aiTerrainMgr.ReserveBuilding(def, site, 0);
        if (slot < 0) { retry = ai.frame + 2 * SECOND; return; }
        if (def.maxThisUnit >= 0 && def.maxThisUnit <= def.count) def.maxThisUnit = def.count + 1;
        const AIFloat3 at = aiTerrainMgr.GetReservationPos(slot);
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::NOW, def, at, 0.0f, true, 180 * SECOND));
        if (t is null || !AiPinReservation(t, slot)) {
            if (t !is null) aiBuilderMgr.AbortTask(t);
            aiTerrainMgr.ReleaseReservation(slot); slot = -1; retry = ai.frame + 2 * SECOND;
            return;
        }
        @order = t; @assist = null; pulled = false; leadId = lead.id; orderFrame = ai.frame;
        const float way = AiMax(0.0f, sqrt(MapHelpers::SqDist(at, lead.GetPos(ai.frame))) - lead.circuitDef.GetBuildDistance());
        startLimit = StartSeconds + int(2.0f * way / AiMax(20.0f, lead.circuitDef.GetSpeed()));
        aiBuilderMgr.AssignTask(lead, t);
        int reach = 0;
        const float r = TurretReach();
        for (uint k = 0; k < turrets.length(); ++k) if (MapHelpers::SqDist(turrets[k], at) <= r * r) ++reach;
        GenericHelpers::LogUtil("[HeavyAirFlak] order " + def.GetName() + " at (" + int(at.x) + "," + int(at.z) + ") by "
            + lead.circuitDef.GetName() + " " + lead.id + " " + int(way) + " elmos away, turrets in reach " + reach + ", raid " + int(raid) + " metal", 1);
    }
    int said = -100000;
    void Say(const string &in what) {
        if (ai.frame - said < 15 * SECOND) return;
        said = ai.frame;
        GenericHelpers::LogUtil("[HeavyAirFlak] " + what, 1);
    }
    float TurretReach() {
        CCircuitDef@ d = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side));
        return d is null ? 380.0f : AiMax(100.0f, d.GetBuildDistance() - 10.0f);
    }

    // The free ground where the flak stands soonest: the constructor's way there plus the build with the turrets in
    // reach (up to 12 count). Arena 2026-12-29: TECH's bot was sent 750 elmos to the most turrets and never got there.
    AIFloat3 Site(CCircuitDef@ def, CCircuitUnit@ lead, const AIFloat3 &in home, const array<AIFloat3> &in turrets) {
        array<AIFloat3> spots; array<float> scores;
        const float r = TurretReach();
        CCircuitDef@ nano = ai.GetCircuitDef(UnitHelpers::GetT1NanoNameForSide(Global::AISettings::Side));
        const float turretPower = nano is null ? 200.0f : nano.GetBuildSpeed();
        const float speed = AiMax(20.0f, lead.circuitDef.GetSpeed()), arm = lead.circuitDef.GetBuildDistance();
        const AIFloat3 from = lead.GetPos(ai.frame);
        for (int gx = -14; gx <= 14; ++gx) for (int gz = -14; gz <= 14; ++gz) {
            const AIFloat3 p(home.x + gx * 96.0f, 0.0f, home.z + gz * 96.0f);
            const float dist = sqrt(MapHelpers::SqDist(p, home));
            if (dist > BaseRadius - 50.0f || p.x < 96.0f || p.z < 96.0f || p.x > AiTerrainWidth() - 96.0f || p.z > AiTerrainHeight() - 96.0f) continue;
            int reach = 0;
            for (uint k = 0; k < turrets.length() && reach < 12; ++k) if (MapHelpers::SqDist(turrets[k], p) <= r * r) ++reach;
            spots.insertLast(p); 
            const float walk = AiMax(0.0f, sqrt(MapHelpers::SqDist(p, from)) - arm) * 1.4f / speed;   // detours round the base
            scores.insertLast(-walk - def.GetBuildTime() / (lead.circuitDef.GetBuildSpeed() + reach * turretPower) - dist * 0.002f);
        }
        int zone = 0, taken = 0, space = 0, cut = 0;
        for (int probe = 0; probe < MaxProbes && spots.length() > 0; ++probe) {
            uint best = 0;
            // the best 150 in order, then whatever is left as it comes: ranking all 841 would cost a frame
            for (uint i = 1; probe < 150 && i < spots.length(); ++i) if (scores[i] > scores[best]) best = i;
            if (probe >= 150) best = spots.length() - 1;
            const AIFloat3 p = spots[best];
            spots.removeAt(best); scores.removeAt(best);
            if (aiTerrainMgr.IsZoneAlly(p)) { ++zone; continue; }
            if (!aiTerrainMgr.CanReserveBuilding(def, p, 0)) { ++taken; continue; }
            if (!aiTerrainMgr.IsAlliedSpaceFree(def, p, 0)) { ++space; continue; }
            if (!aiTerrainMgr.CanReachAt(lead, p, lead.circuitDef.GetBuildDistance())) { ++cut; continue; }
            return p;
        }
        Say("no site for " + def.GetName() + " by " + lead.circuitDef.GetName() + " " + lead.id + " at " + int(from.x) + "," + int(from.z) + " round "
            + int(home.x) + "," + int(home.z) + ": ally zone " + zone + ", taken " + taken + ", ally space " + space + ", out of reach " + cut);
        return AIFloat3(-1.0f, 0.0f, -1.0f);
    }

    void Follow() {
        CCircuitUnit@ frame = Frame();
        if (frame is null) {
            // no frame yet: the constructor was lost, or cannot get there
            if (ai.GetTeamUnit(leadId) is null || ai.frame - orderFrame > startLimit * SECOND) {
                GenericHelpers::LogUtil("[HeavyAirFlak] order dropped: constructor " + leadId
                    + (ai.GetTeamUnit(leadId) is null ? " lost" : " never started it"), 1);
                failed.set("" + leadId, int64(ai.frame + 60 * SECOND));
                aiBuilderMgr.AbortTask(order);
                Close();
            }
            return;
        }
        if (!pulled) { pulled = true; Pull(frame); }
        if (assist !is null && assist.IsDead()) @assist = null;
    }

    // Once per frame: turrets in reach drop their work (they ask again and TurretWork answers), and the
    // constructors around share one repair task on it.
    void Pull(CCircuitUnit@ frame) {
        const AIFloat3 at = frame.GetPos(ai.frame);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int turrets = 0, helpers = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.id == leadId) continue;
            const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), at);
            if (Turret(u)) {
                if (!InReach(u, at)) continue;
                ++turrets;
                if (u.task !is null && !u.task.IsDead() && u.task.GetType() != int(Task::Type::PLAYER)) aiFactoryMgr.AbortTask(u.task);
                continue;
            }
            if (sq > HelpRadius * HelpRadius || !Constructor(u)) continue;
            if (assist is null) @assist = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::NOW, frame, 90 * SECOND));
            if (assist is null) continue;
            aiBuilderMgr.AssignTask(u, assist); ++helpers;
        }
        GenericHelpers::LogUtil("[HeavyAirFlak] frame " + frame.id + " up after " + ((ai.frame - orderFrame) / SECOND)
            + " s: " + turrets + " turrets and " + helpers + " constructors on it", 1);
    }
    bool InReach(CCircuitUnit@ turret, const AIFloat3 &in at) {
        const float r = turret.circuitDef.GetBuildDistance() + 16.0f;
        return MapHelpers::SqDist(turret.GetPos(ai.frame), at) <= r * r;
    }

    // manager/builder.as AiMakeTaskAny, ahead of the role rungs: the lead keeps the order, helpers the frame.
    IUnitTask@ Work(CCircuitUnit@ u) {
        if (!Busy() || u is null) return null;
        if (u.id == leadId) return order;
        if (assist !is null && !assist.IsDead() && u.task is assist && Frame() !is null) return assist;
        return null;
    }
    // manager/factory.as, ahead of every other turret job
    IUnitTask@ TurretWork(CCircuitUnit@ u) {
        if (!Busy() || !Turret(u)) return null;
        CCircuitUnit@ frame = Frame();
        return frame is null || !InReach(u, frame.GetPos(ai.frame)) ? null : aiFactoryMgr.Enqueue(TaskS::Repair(Task::Priority::NOW, frame));
    }
    void TaskRemoved(IUnitTask@ task, bool done) {
        if (task is null) return;
        if (task is assist) { @assist = null; return; }
        if (task !is order) return;
        GenericHelpers::LogUtil("[HeavyAirFlak] flak " + (done ? "finished" : "not finished") + " after " + ((ai.frame - orderFrame) / SECOND) + " s", 1);
        Close();
    }
}
