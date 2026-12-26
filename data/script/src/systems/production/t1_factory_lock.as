// T1 factory lock (owner 2026-12-01). Settings: settings/shared/t1_factory_lock.as.
#include "../../define.as"
#include "../../global.as"
#include "../../settings/shared/t1_factory_lock.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../construction/lifecycle.as"

/******************************************************************************

T1 FACTORY LOCK

Once any T2 factory of this AI (T2 bot lab, vehicle plant, aircraft plant or
shipyard) has stood finished for AfterT2Seconds (120 s), every T1 bot lab and
T1 vehicle plant of the AI builds only

  - constructors (UnitHelpers::GetConstructorTier > 0) and rez bots, when an
    existing provider asks for them: FRONT's constructor seats and T2 lab crew,
    builder recovery, RezReplenish, constructor donations, FRONT's recovery
    minimum, native build power;
  - Air Emergency defence units, when AirEmergencyDefense asks for them.

It is a hard override: Factory::AiMakeTask sends a locked lab here instead of
its normal chain, so no other provider (response.json counters through native
firepower, rare units, waves, scouts, raids, flank, siege ...) is asked for it.
A disallowed recruit native or a provider hands back is aborted before any
factory takes it (only when no factory holds it yet), so a stale order cannot
starve native's build-power pick, which comes after pending orders.

Not locked: a lab Spam pumps (repeat task) or would pump now (Spam is asked and
its spam unit order is kept: the lab becomes a spam-lane factory), the edge lane
lab, and RezReplenish's rez lab. A recruit already under way when the lock
starts finishes (one unit per lab at most); every later ask comes here.

The timer: Factory::AiUnitAdded / AiUnitRemoved keep the finish frame of every
standing T2 factory; the lock holds while one of them has stood AfterT2Seconds.
A lost T2 factory releases the lock if no other has stood that long.

Early start (owner 2026-12-25, EarlyFromBackupFrame): a T2 bot lab ordered by
FRONT's backup rule (front.as WatchOrder) starts the lock when its frame is
begun. It is one lock from the frame through the finished lab, so the timer
starts no second one and no new constructor budget. It lifts when that lab is
lost, or while the frame gains no progress for EarlyIdleSeconds.

T1 constructor cap (owner 2026-12-18, CapT1Constructors): while the lock holds,
every T1 bot lab and T1 vehicle plant (exempt labs too) makes a T1 constructor,
from any provider, only while fewer than T1Constructors (5) T1 constructors are
alive, in frames or ordered, not counting FRONT's commander-group constructor
(FrontConstructors' COMMANDER seat), whose replacement always passes. Owner
2026-12-26: the ones already alive when the lock starts count against the cap
(it was 5 more orders after the lock began, whatever stood then); a constructor
that dies frees its place. GateConstructor is applied to each provider's answer
in the locked chain, to DefensiveGroups::ConstructorTask and to
Factory::AiMakeTask's final answer; an over-cap recruit nobody holds yet is
aborted. A recruit let through once is kept (deduplicated by handle) and
forgotten by Factory::AiTaskRemoved. While the metal bank is at
CapReleaseMetalShare (90%) of storage (owner 2026-12-18 17:37) the cap is
released: the normal routine makes T1 constructors for build power again; below
it the cap is back, and those constructors count while they live.

Cost: one dictionary lookup per factory ask while unlocked; locked asks run a
handful of providers that already ran for these labs. No scans, no commands.
The cap adds a cached def lookup per T1 constructor recruit, a scan of the
let-through list (a handful, pruned on removal) and the living count: one count
read and one pending-index read per T1 ground constructor def (9 defs, O(1)
each, no unit scan), only for a T1 constructor ask while the lock holds.

Log (level 1): "[T1Lock] on/off ...", "[T1Lock] blocked <def> lab=<id> from <src>"
(first time per def and lab), "[T1Lock] stat ..." every LogSeconds while on,
"[T1Lock] con ..." per charged, refunded or capped T1 constructor recruit (the
cap line first time per lab and def).

******************************************************************************/
namespace T1FactoryLock {

    dictionary t2Since;        // T2 factory id -> int finish frame (standing only)
    bool on = false;
    int onFrame = -1;
    int lastLogFrame = -100000;
    int blockedTotal = 0;
    dictionary blockedSeen;    // "lab|def" already logged
    dictionary builtByDef;     // def -> int recruits handed to locked labs
    dictionary allowedCache;   // def name -> bool
    // T1 constructor cap (owner 2026-12-18): recruits let through this lock, with whether each is the commander seat's
    array<IUnitTask@> charged;
    array<bool> chargedCommander;
    int conUsed = 0;           // non-commander T1 constructor recruits let through this lock (log only)
    int conCommander = 0;      // commander-group T1 replacements let through
    int conCapped = 0;         // T1 constructor recruits refused over the cap
    dictionary t1ConCache;     // def name -> bool (tier 1 constructor)
    // Owner 2026-12-26: every T1 constructor a T1 bot lab or vehicle plant of any side can build
    // (BAR armlab/armvp, corlab/corvp, leglab/legvp buildoptions; the amphibious ones from the vehicle plants)
    const array<string> t1GroundCons = {"armck","corck","legck","armcv","corcv","legcv","armbeaver","cormuskrat","legotter"};

    // Early start (owner 2026-12-25)
    array<IUnitTask@> earlyOrders;   // live backup-rule T2 orders, dropped in OrderRemoved
    int earlyId = -1;                // the lab one of them framed (by id only; -1 = none)
    float earlyProgress = 0.f;       // its build progress at the last look
    int earlyGainFrame = -1;         // when that last rose

    // front.as: the backup rule ordered this T2 bot lab
    void WatchOrder(IUnitTask@ t)
    {
        if (t is null || !Global::T1FactoryLock::EarlyFromBackupFrame) return;
        for (uint i = 0; i < earlyOrders.length(); ++i) if (earlyOrders[i] is t) return;
        earlyOrders.insertLast(t);
    }

    // Builder::AiTaskRemoved
    void OrderRemoved(IUnitTask@ t)
    {
        for (uint i = 0; i < earlyOrders.length(); ++i)
            if (earlyOrders[i] is t) { earlyOrders.removeAt(i); return; }
    }

    // The early lab, framed or finished; null (and forgotten) once it is gone or its id is another unit's.
    CCircuitUnit@ _EarlyLab()
    {
        if (earlyId < 0) return null;
        CCircuitUnit@ f = ai.GetTeamUnit(earlyId);
        if (f !is null && f.circuitDef !is null && IsT2Factory(f.circuitDef.GetName())) return f;
        GenericHelpers::LogUtil("[T1Lock] early lab " + earlyId + " lost min=" + (float(ai.frame) / MINUTE), 1);
        earlyId = -1;
        return null;
    }

    // Once a second: a watched order's new frame, and whether the frame still gains progress.
    void _UpdateEarly()
    {
        CCircuitUnit@ f = _EarlyLab();
        for (uint i = 0; f is null && i < earlyOrders.length(); ++i) {
            if (earlyOrders[i] is null || earlyOrders[i].IsDead()) continue;
            IBuilderTask@ b = cast<IBuilderTask>(earlyOrders[i]);
            if (b is null || b.target is null) continue;
            earlyId = b.target.id;
            earlyProgress = 0.f;
            earlyGainFrame = ai.frame;
            @f = _EarlyLab();
            if (f !is null) GenericHelpers::LogUtil("[T1Lock] early: backup-rule " + f.circuitDef.GetName() + " " + earlyId
                + " begun min=" + (float(ai.frame) / MINUTE), 1);
        }
        if (f is null) return;
        const float p = f.GetBuildProgress();
        if (p > earlyProgress || p >= 1.f) earlyGainFrame = ai.frame;
        earlyProgress = p;
    }

    bool _EarlyActive()
    {
        return Global::T1FactoryLock::EarlyFromBackupFrame && _EarlyLab() !is null
            && ai.frame - earlyGainFrame < Global::T1FactoryLock::EarlyIdleSeconds * SECOND;
    }

    bool _NoT2() { return t2Since.getSize() == 0 && earlyId < 0; }

    bool IsT2Factory(const string &in n)
    {
        return UnitHelpers::IsT2BotLab(n) || UnitHelpers::IsT2VehicleLab(n)
            || UnitHelpers::IsT2AircraftPlant(n) || UnitHelpers::IsT2Shipyard(n);
    }

    bool IsT1GroundLab(const string &in n) { return UnitHelpers::IsT1BotLab(n) || UnitHelpers::IsT1VehicleLab(n); }

    // Factory::AiUnitAdded (FACTORY usage = finished)
    void FactoryAdded(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || !IsT2Factory(u.circuitDef.GetName())) return;
        const string key = "" + u.id;
        if (!t2Since.exists(key)) t2Since.set(key, int64(ai.frame));
    }

    // Factory::AiUnitRemoved (destroyed, given, captured)
    void FactoryRemoved(CCircuitUnit@ u)
    {
        if (u is null) return;
        const string key = "" + u.id;
        if (t2Since.exists(key)) t2Since.delete(key);
        if (u.id == earlyId) earlyId = -1;
    }

    // O(standing T2 factories), a handful; asked per factory ask and once a second.
    bool Active()
    {
        if (!Global::T1FactoryLock::Enabled || _NoT2()) { _Set(false, ""); return false; }
        if (_EarlyActive()) { _Set(true, "" + earlyId); return true; }
        const int need = Global::T1FactoryLock::AfterT2Seconds * SECOND;
        array<string>@ keys = t2Since.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            int64 since = 0;   // int64: an int out-arg reads garbage (as-dictionary-int64)
            t2Since.get(keys[i], since);
            if (ai.frame - int(since) >= need) { _Set(true, keys[i]); return true; }
        }
        _Set(false, "");
        return false;
    }

    void _Set(bool now, const string &in key)
    {
        if (now == on) return;
        on = now;
        if (now) {
            onFrame = ai.frame;
            charged.resize(0); chargedCommander.resize(0);   // a new lock: a new T1 constructor budget
            conUsed = 0; conCommander = 0; conCapped = 0; conReleased = 0;
            CCircuitUnit@ f = ai.GetTeamUnit(int(parseInt(key)));
            GenericHelpers::LogUtil("[T1Lock] on min=" + (float(ai.frame) / MINUTE) + " t2="
                + (f is null || f.circuitDef is null ? key : f.circuitDef.GetName() + " " + key)
                + (int(parseInt(key)) == earlyId ? " (early, progress " + int(f is null ? 0.f : f.GetBuildProgress() * 100.f) + "%)" : "")
                + " T1 cons alive " + LivingT1Constructors() + "/" + Global::T1FactoryLock::T1Constructors
                + " (+ commander seat " + CommanderSeatConstructors() + ")", 1);
        } else {
            GenericHelpers::LogUtil("[T1Lock] off min=" + (float(ai.frame) / MINUTE) + " (no T2 factory stood "
                + Global::T1FactoryLock::AfterT2Seconds + " s, no early lab at work; T1 constructor cap lifted after " + conUsed
                + " let through + " + conCommander + " commander replacement(s), " + conCapped + " capped, "
                + LivingT1Constructors() + " alive)", 1);
        }
    }

    bool IsT1Constructor(const CCircuitDef@ d)
    {
        if (d is null) return false;
        const string n = d.GetName();
        bool ok = false;
        if (t1ConCache.get(n, ok)) return ok;
        ok = UnitHelpers::GetConstructorTier(d) == 1;
        t1ConCache.set(n, ok);
        return ok;
    }

    // Owner 2026-12-18 17:37: the metal bank at CapReleaseMetalShare (90%) of storage releases the cap.
    int conReleased = 0;       // T1 constructor recruits let through uncharged by a full metal bank
    bool releaseLogged = false;
    bool MetalReleases()
    {
        const float storage = aiEconomyMgr.metal.storage;
        const bool full = storage > 0.f && aiEconomyMgr.metal.current >= storage * Global::T1FactoryLock::CapReleaseMetalShare;
        if (full != releaseLogged) {
            releaseLogged = full;
            GenericHelpers::LogUtil("[T1Lock] con cap " + (full ? "released" : "back") + ": metal " + int(aiEconomyMgr.metal.current)
                + "/" + int(storage) + " (release at " + int(Global::T1FactoryLock::CapReleaseMetalShare * 100.f) + "%) min="
                + (float(ai.frame) / MINUTE), 1);
        }
        return full;
    }

    // FRONT's commander-group T1 constructor: the seat's unit, or its replacement while it is ordered or in its frame.
    int CommanderSeatConstructors()
    {
        if (Global::AISettings::Role != AiRole::FRONT) return 0;
        FrontConstructors::Load();
        if (FrontConstructors::seats[FrontConstructors::COMMANDER] >= 0) return 1;
        IUnitTask@ r = FrontConstructors::recruit;
        return r !is null && !r.IsDead() && FrontConstructors::recruitSeat == FrontConstructors::COMMANDER ? 1 : 0;
    }

    // Owner 2026-12-26: the T1 constructors that count against the cap: alive, in frames or ordered (the factory
    // manager's pending-recruit index: recruit orders with no frame yet), less FRONT's commander-group one.
    // O(9) count and index reads, no unit scan; asked only for a T1 constructor ask while the lock holds.
    array<CCircuitDef@> t1GroundConDefs;   // the defs of t1GroundCons this game has, resolved once
    bool t1GroundConDefsRead = false;
    int LivingT1Constructors()
    {
        if (!t1GroundConDefsRead) {
            t1GroundConDefsRead = true;
            for (uint i = 0; i < t1GroundCons.length(); ++i) {
                CCircuitDef@ d = ai.GetCircuitDef(t1GroundCons[i]);
                if (d !is null) t1GroundConDefs.insertLast(d);
            }
        }
        int n = -CommanderSeatConstructors();
        for (uint i = 0; i < t1GroundConDefs.length(); ++i)
            n += t1GroundConDefs[i].count + aiFactoryMgr.GetPendingRecruitCount(t1GroundConDefs[i]);
        return n < 0 ? 0 : n;
    }

    // Room for one more non-commander T1 constructor under the cap (or no cap now).
    bool ConstructorRoom()
    {
        return !Global::T1FactoryLock::CapT1Constructors || !Active() || MetalReleases()
            || LivingT1Constructors() < Global::T1FactoryLock::T1Constructors;
    }

    // Owner 2026-12-18: the T1 constructor cap. t unchanged unless it is a T1 constructor recruit for a T1 ground
    // lab while the lock holds and the budget is spent: then it is aborted (when nobody holds it yet) and null
    // comes back. The commander seat's replacement always passes. O(charged) per T1 constructor recruit.
    IUnitTask@ GateConstructor(CCircuitUnit@ u, IUnitTask@ t, const string &in src)
    {
        if (t is null || !Global::T1FactoryLock::CapT1Constructors || _NoT2()) return t;
        if (u is null || u.circuitDef is null || !IsT1GroundLab(u.circuitDef.GetName())) return t;
        const CCircuitDef@ d = _RecruitDef(t);
        if (!IsT1Constructor(d) || t.IsDead() || !Active()) return t;
        for (uint i = 0; i < charged.length(); ++i) if (charged[i] is t) return t;   // charged already
        if (t.GetUnits().length() > 0) return t;   // a recruit already under way finishes
        const bool commander = Global::AISettings::Role == AiRole::FRONT && FrontConstructors::IsCommanderSeatRecruit(t);
        if (!commander && MetalReleases()) { ++conReleased; return t; }   // a 90% full metal bank: normal routine
        // Owner 2026-12-26: t is itself an unframed order, so it is in the count: over the cap with it, refused
        const int alive = commander ? 0 : LivingT1Constructors();
        if (!commander && alive > Global::T1FactoryLock::T1Constructors) {
            ++conCapped;
            const string seen = "cap|" + u.id + "|" + d.GetName();
            if (!blockedSeen.exists(seen)) {
                blockedSeen.set(seen, true);
                GenericHelpers::LogUtil("[T1Lock] con capped " + d.GetName() + " lab=" + u.circuitDef.GetName() + " " + u.id
                    + " from " + src + " alive=" + (alive - 1) + "/" + Global::T1FactoryLock::T1Constructors
                    + " min=" + (float(ai.frame) / MINUTE), 1);
            }
            aiFactoryMgr.AbortTask(t);
            return null;
        }
        charged.insertLast(t); chargedCommander.insertLast(commander);
        if (commander) ++conCommander; else ++conUsed;
        GenericHelpers::LogUtil("[T1Lock] con " + (commander ? "commander replacement " : "charged ") + d.GetName()
            + " lab=" + u.circuitDef.GetName() + " " + u.id + " from " + src + " alive=" + alive + "/"
            + Global::T1FactoryLock::T1Constructors + " cmdr=" + conCommander + " min=" + (float(ai.frame) / MINUTE), 1);
        return t;
    }

    // Factory::AiTaskRemoved: a recruit let through is forgotten; one that ended unbuilt leaves the living
    // count by itself (the pending index drops it). O(charged).
    void TaskRemoved(IUnitTask@ t, bool done)
    {
        if (t is null || charged.length() == 0) return;
        for (uint i = 0; i < charged.length(); ++i) {
            if (charged[i] !is t) continue;
            if (!done) {
                if (chargedCommander[i]) --conCommander; else --conUsed;
                GenericHelpers::LogUtil("[T1Lock] con order ended unbuilt let-through=" + conUsed + " cmdr=" + conCommander, 1);
            }
            charged.removeAt(i); chargedCommander.removeAt(i);
            return;
        }
    }

    // A spam pump, the edge lane lab or the rez lab: not locked.
    bool Exempt(CCircuitUnit@ u)
    {
        const string key = "" + u.id;
        return Spam::repeatTask.exists(key) || EdgeLanes::IsEdgeLab(u) || u.id == RezReplenish::rezLabId;
    }

    bool Locked(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null || !on && _NoT2()) return false;
        if (!IsT1GroundLab(u.circuitDef.GetName())) return false;
        return Active() && !Exempt(u);
    }

    bool AllowedDef(const CCircuitDef@ d)
    {
        if (d is null) return false;
        const string n = d.GetName();
        bool ok = false;
        if (allowedCache.get(n, ok)) return ok;
        ok = UnitHelpers::GetConstructorTier(d) > 0 || UnitHelpers::GetAllRezBots().find(n) >= 0;
        allowedCache.set(n, ok);
        return ok;
    }

    // A recruit for a def the lock does not allow? Waits, repairs and the like pass.
    const CCircuitDef@ _RecruitDef(IUnitTask@ t)
    {
        if (t is null || t.GetType() != int(Task::Type::FACTORY)) return null;
        IBuilderTask@ bt = cast<IBuilderTask>(t);
        if (bt is null || bt.GetBuildType() != int(Task::BuildType::RECRUIT)) return null;
        return bt.buildDef;
    }

    void _Count(const CCircuitDef@ d)
    {
        if (d is null) return;
        int64 c = 0;
        builtByDef.get(d.GetName(), c);
        builtByDef.set(d.GetName(), c + 1);
    }

    // Keep an allowed task; abort a disallowed recruit nobody holds yet and return null.
    IUnitTask@ _Filter(CCircuitUnit@ u, IUnitTask@ t, const string &in src)
    {
        if (t is null || t.IsDead()) return null;
        const CCircuitDef@ d = _RecruitDef(t);
        if (d is null) return t;
        if (AllowedDef(d)) {
            @t = GateConstructor(u, t, src);   // owner 2026-12-18: the T1 constructor cap
            if (t !is null) _Count(d);
            return t;
        }
        ++blockedTotal;
        const string seen = "" + u.id + "|" + d.GetName();
        if (!blockedSeen.exists(seen)) {
            blockedSeen.set(seen, true);
            GenericHelpers::LogUtil("[T1Lock] blocked " + d.GetName() + " lab=" + u.circuitDef.GetName() + " " + u.id
                + " from " + src + " min=" + (float(ai.frame) / MINUTE), 1);
        }
        if (t.GetUnits().length() == 0) aiFactoryMgr.AbortTask(t);
        return null;
    }

    // Factory::AiMakeTask for a locked lab. Never null: a lab with nothing allowed waits.
    IUnitTask@ MakeTask(CCircuitUnit@ u)
    {
        if (Lifecycle::IsRetiring(u)) return null;
        // Air Emergency defence units: kept as AirEmergencyDefense orders them (FRONT only, by its own check)
        IUnitTask@ t = AirEmergencyDefense::FactoryMakeTask(u);
        if (t !is null) { _Count(_RecruitDef(t)); return t; }
        const string fname = u.circuitDef.GetName();
        const string side = UnitHelpers::GetSideForUnitName(fname);
        if (Global::AISettings::Role == AiRole::FRONT) {
            // FRONT's constructor seats (CommanderGroup::Recruit's first step; its T2/radar/jammer/decoy seats are not constructors)
            CommanderGroup::Update();
            @t = _Filter(u, FrontConstructors::Recruit(u, CommanderGroup::enabled), "seats");
            if (t !is null) return t;
            @t = _Filter(u, FrontT2LabCrew::FactoryMakeTask(u), "t2crew");
            if (t !is null) return t;
        }
        @t = _Filter(u, Team::Recovery::FactoryMakeTask(u), "recovery");
        if (t !is null) return t;
        @t = _Filter(u, RezReplenish::FactoryMakeTask(u), "rez");
        if (t !is null) return t;
        // Spam may take the lab as a lane pump: then it is a spam-lane factory and not locked
        @t = Spam::FactoryMakeTask(u);
        if (t !is null) {
            const CCircuitDef@ sd = _RecruitDef(t);
            if (sd is null || Spam::IsSpamDef(sd)) return t;
            @t = _Filter(u, t, "spam");   // constructors and rez bots kept (constructors under the cap)
            if (t !is null) return t;
        }
        @t = _Filter(u, Team::Donation::FactoryMakeTask(u), "donation");
        if (t !is null) return t;
        // FRONT's base-loss recovery minimum (Front_FactoryAiMakeTask's T1 constructor enforcement)
        if (Global::AISettings::Role == AiRole::FRONT) {
            array<string> ctors = UnitHelpers::IsT1BotLab(fname) ? UnitHelpers::GetT1BotConstructors(side)
                : UnitHelpers::GetT1VehicleConstructors(side);
            if (ctors.length() > 0 && ConstructorRoom()
                && UnitDefHelpers::GetUnitDefCount(ctors[0]) < FrontRecovery::MinT1Constructors()) {
                CCircuitDef@ c = ai.GetCircuitDef(ctors[0]);
                if (c !is null && c.IsAvailable(ai.frame)) {
                    @t = GateConstructor(u, aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER,
                        Task::Priority::HIGH, c, u.GetPos(ai.frame), 64.f)), "recovery-min");
                    if (t !is null) { _Count(c); return t; }
                }
            }
        }
        // native: pending orders, build power (constructors), firepower; only constructors and rez bots pass
        @t = _Filter(u, aiFactoryMgr.DefaultMakeTask(u), "native");
        if (t !is null) return t;
        return aiFactoryMgr.Enqueue(TaskS::Wait(false, 3 * SECOND));
    }

    // Main::AiUpdate (once a second): the timer and the stat line.
    void Update()
    {
        _UpdateEarly();
        Active();
        if (!on || ai.frame - lastLogFrame < Global::T1FactoryLock::LogSeconds * SECOND) return;
        lastLogFrame = ai.frame;
        string built = "";
        array<string>@ keys = builtByDef.getKeys();
        for (uint i = 0; i < keys.length(); ++i) {
            int64 c = 0;
            builtByDef.get(keys[i], c);
            built += " " + keys[i] + "=" + c;
        }
        GenericHelpers::LogUtil("[T1Lock] stat min=" + (float(ai.frame) / MINUTE) + " sinceMin="
            + (float(ai.frame - onFrame) / MINUTE) + " blocked=" + blockedTotal + " orders:" + (built.length() == 0 ? " none" : built)
            + " | T1 cons alive " + LivingT1Constructors() + "/" + Global::T1FactoryLock::T1Constructors
            + " let-through=" + conUsed + " cmdr=" + conCommander
            + " capped=" + conCapped + " metal-released=" + conReleased, 1);
    }
}
