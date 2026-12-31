// TECH after losing every reactor (owner 2026-12-30): the fusion again first, then the turret block, then
// the advanced fusion. Settings: Global::RoleSettings::Tech::ReactorRecovery*.
//
// Played (Darkside 2026-12-30, TECH team 8): one advanced fusion's explosion took the other two, the
// fusion and 25 construction turrets. The running plan (spam rush) had no fusion step, so nothing was
// owed before the advanced fusion: its first T2 air constructor started a 10,500 metal advanced fusion on
// +41 metal and +392 energy, five minutes to finish, and the fusion was ordered after it.
//
// Phase 1 FUSION: no finished fusion or advanced fusion stands and one stood before. T1 constructors build solars
//   (they cost no energy) until the income carries what follows. With no T2 constructor and no T2 plant left
//   one of them builds the T2 bot lab at home first (its lab and constructor take
//   22,900 energy, the aircraft plants and theirs 40,100; energy is what is short), or the T2 aircraft plant
//   when the lab has no site; the plant makes a constructor before anything else. Headless 12-30: with
//   9,350 metal banked the first T2 constructor came after 13 minutes, because above +200 metal T2 labs go
//   to front clusters that wait for their turrets. T2 constructors near
//   the base build or help the fusion. No advanced fusion and no construction turret starts. A gantry, a second T2
//   plant and a silo's stockpile take nothing until the fusion stands (Holds; headless 12-30: a silo took 500 to
//   1,000 energy a second, a gantry 960 to 1,800, a second T2 plant as much as the fusion).
//   While the energy bank is empty the targeting facilities are switched off, and with metal banked the T2 extractors too
//   (SwitchDrains; laptop headless 12-31, Cortex: 14 extractors, one targeting facility and a Juno took 455 of 600
//   energy a second on a full metal bank of 12,600, and the fusion stood at 69 % after 14 minutes).
// Phase 2 TURRETS: the fusion stands. The advanced fusion's ground is chosen and reserved first: a lost slot, else
//   free ground beside the lost one. T1 constructors (the only ones that build this turret) put up
//   ReactorRecoveryTurrets turrets in reach of it, those that still stand there counted in, and no others anywhere
//   (owner 2026-12-30: "fusion then only 16 turrets near to the afus, then the afus").
// Phase 3 AFUS: this system orders the advanced fusion on that ground itself and keeps the order staffed. Further
//   turrets wait until it stands. Headless 12-30: with two advanced fusions lost the ordinary growth had no order
//   standing for four minutes on a full metal bank.
//
// Cost: Tick reads four unit counts once a second. Only during a recovery: one pass over our units a second to
// count the block's turrets, and one every 2 s for what waits (Holds). Destroyed is O(1).
#include "../../define.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/spatial/map_helpers.as"

namespace ReactorRecovery {
    const int NONE = 0, FUSION = 1, TURRETS = 2, AFUS = 3;
    int phase = NONE;
    bool stoodBefore = false;       // a reactor finished since the start (or since a recovery was given up)
    int since = -1, phaseSince = -1, lastTick = -100000;
    int turretsHere = 0;            // construction turrets in reach of Site(), read once a second in a recovery
    int turretSlotFrame = -1;       // last frame a turret order for the block existed
    int stuckSince = -1;            // a T2 constructor asked and no fusion could be ordered since this frame
    AIFloat3 afusAt = AIFloat3(-1.0f, 0.0f, -1.0f);     // the last lost advanced fusion
    AIFloat3 fusionAt = AIFloat3(-1.0f, 0.0f, -1.0f);   // the last lost fusion, then the new one's ground

    string FusionName() { return UnitHelpers::GetFusionNameForSide(Global::AISettings::Side); }
    string AfusName() { return UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side); }
    bool On() { return Global::RoleSettings::Tech::ReactorRecovery && Global::AISettings::Role == AiRole::TECH; }
    bool Active() { return phase != NONE; }
    // No advanced fusion starts while the fusion or the turret block is owed.
    bool placing = false;       // this system's own advanced fusion order is being placed
    bool HoldsAfus() { return phase != NONE && !placing; }
    bool FusionOwed() { return phase == FUSION; }
    void Log(const string &in s) {
        GenericHelpers::LogUtil("[TECH][ReactorRecovery] " + s + " | M +" + int(aiEconomyMgr.metal.income) + " bank " + int(aiEconomyMgr.metal.current)
            + ", E +" + int(aiEconomyMgr.energy.income) + " bank " + int(aiEconomyMgr.energy.current), 1);
    }

    // ---- the way back to a T2 constructor ----
    IUnitTask@ plantTask;           // the T2 plant order
    bool landBuilder = false;       // a constructor that can build the bot lab is near (read every 5 s)
    int labNoSite = 0;              // the bot lab had no site: the aircraft plant may be ordered until this frame
    int plantRetry = 0;             // no plant order before this frame (a site search is not cheap)
    array<string> PlantNames() {
        const string side = Global::AISettings::Side;
        array<string> names = {UnitHelpers::GetT2BotLabForSide(side), UnitHelpers::GetT2AirPlantForSide(side)};
        return names;
    }
    bool HasT2Builder() { return EcoRecovery::T2Constructors() > 0; }
    // A T2 plant makes a constructor before anything else (tech.as).
    bool NeedsT2Builder() { return phase == FUSION && !HasT2Builder(); }
    bool PlantStands() {
        array<string> names = PlantNames();
        for (uint i = 0; i < names.length(); ++i) if (TechBuild::FinishedOf(names[i]) > 0) return true;
        return false;
    }
    bool CanBuildPlant(CCircuitUnit@ u) {
        array<string> names = PlantNames();
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null && u.circuitDef.CanBuild(d)) return true;
        }
        return false;
    }
    IUnitTask@ PlantWork(CCircuitUnit@ u) {   // its own order passes the hold on T2 plants
        HoldPlants(false);
        IUnitTask@ t = _PlantWork(u);
        HoldPlants(phase != NONE);
        return t;
    }
    // The lab against the standing turrets with its way out tested: on a free cell between them its constructors could
    // not walk off its yard (headless 12-31, Legion and Cortex: the fusion was ordered, and nobody came).
    IUnitTask@ OrderLabAt(CCircuitDef@ d, const AIFloat3 &in hub, float most = 400.0f) {
        Layout::RegisterFactoryZones();
        const int id = aiTerrainMgr.PackFactoryFlush(d, hub);
        if (id < 0) return null;
        const AIFloat3 p = aiTerrainMgr.GetReservationPos(id);
        if (p.distance2D(hub) > most) { aiTerrainMgr.ReleaseReservation(id); return null; }
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, d, p, null, 0.0f, false, true, 300 * SECOND));
        if (t is null) { aiTerrainMgr.ReleaseReservation(id); return null; }
        if (!AiPinReservation(t, id)) { aiBuilderMgr.AbortTask(t); return null; }
        Log(d.GetName() + " with a free way out at " + int(p.x) + "," + int(p.z) + ", " + int(p.distance2D(hub)) + " from " + int(hub.x) + "," + int(hub.z));
        return t;
    }
    int plantWaitLog = 0;
    void PlantWaits(const string &in why) {
        if (ai.frame < plantWaitLog) return;
        plantWaitLog = ai.frame + 20 * SECOND;
        Log("the T2 plant waits: " + why + " | retry " + (plantRetry - ai.frame) / SECOND + " s, no lab site for " + (labNoSite - ai.frame) / SECOND + " s");
    }
    IUnitTask@ _PlantWork(CCircuitUnit@ u) {
        if (plantTask !is null && plantTask.IsDead()) { @plantTask = null; plantRetry = AiMax(plantRetry, ai.frame + 2 * SECOND); }
        if (plantTask !is null) {   // never left unstaffed
            if (u.task is plantTask) return plantTask;
            IBuilderTask@ b = cast<IBuilderTask>(plantTask);
            if (plantTask.GetUnits().length() > 0 || !CanBuildPlant(u)) return null;
            return (b is null || b.buildDef is null || u.circuitDef.CanBuild(b.buildDef)) ? plantTask : null;
        }
        if (HasT2Builder() || PlantStands()) return null;
        array<string> names = PlantNames();
        for (uint i = 0; i < names.length(); ++i) {   // a frame somebody left
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || aiBuilderMgr.GetUnfinishedCount(d) <= 0) continue;
            @plantTask = TechBuild::AssistNearestOf(u, names[i]);
            if (plantTask !is null) return plantTask;
        }
        // the reading right after the loss is still the old income (headless 12-30: the aircraft plant was ordered
        // 2 s after it, then stood at +113 energy for 9 minutes)
        if (ai.frame < since + 10 * SECOND || ai.frame < plantRetry || aiEconomyMgr.metal.income < Global::RoleSettings::Tech::MinimumMetalIncomeForT2Lab
            || Economy::GetMinEnergyIncomeLast10s() < Global::RoleSettings::Tech::ReactorRecoveryPlantEnergyIncome) { PlantWaits("income or retry"); return null; }
        // One or two builders with turrets that put a solar up in seconds: energy for the lab first. Extractors, juno and
        // anti-nuke took 200 of 248 (headless 12-31), and with its only builder at the lab nothing raised the income: 48 %
        // in 14 minutes.
        // Not with energy in the bank (same day: it waited two minutes with 13,000).
        if (builders <= 2 && hubs.length() > 0 && ai.frame < since + 300 * SECOND && aiEconomyMgr.energy.current < 5000.0f
            && (EnergyUnder(Global::RoleSettings::Tech::ReactorRecoverySolarEnergyIncome) || Dry())) { PlantWaits("few builders, solars first"); return null; }
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            if (i > 0 && landBuilder && ai.frame >= labNoSite) continue;   // the bot lab costs 12,000 energy less
            TechBuild::LiftCapForRole(names[i]);
            if (!d.IsAvailable(ai.frame)) {
                PlantWaits(names[i] + " not available: allowed " + (d.IsBuildAllowed() ? 1 : 0) + " cap " + d.maxThisUnit + " count " + d.count);
                if (i == 0) labNoSite = ai.frame + 60 * SECOND;
                continue;
            }
            // One or two builders left: the lab goes beside the standing turrets too (headless 12-31: a lone constructor
            // worked 7 minutes on it out of their reach).
            if (builders <= 2) {
                FindHubs();
                for (uint k = 0; k < hubs.length() && plantTask is null; ++k) @plantTask = OrderLabAt(d, hubs[k]);
                for (uint k = 0; k < hubs.length() && plantTask is null; ++k) @plantTask = OrderFree(u, Task::BuildType::FACTORY, d, hubs[k], 176.0f, 340.0f);
            }
            if (plantTask is null) @plantTask = Layout::OrderFactory(d, 300 * SECOND, true);
            // the layout has no factory site without a standing turret (headless 12-30: all turrets lost, the last
            // constructor built solars for 14 minutes)
            if (plantTask is null) @plantTask = OrderLabAt(d, Layout::BaseCentre(), 2200.0f);
            if (plantTask is null) @plantTask = OrderFree(u, Task::BuildType::FACTORY, d, Layout::BaseCentre(), 128.0f, 1100.0f);
            // a full base had no room for 5 to 7 minutes (headless 12-31, two losses at 26 and 27 minutes)
            if (plantTask is null) @plantTask = OrderFree(u, Task::BuildType::FACTORY, d, Layout::BaseCentre(), 1150.0f, 2200.0f);
            if (plantTask is null) { PlantWaits(names[i] + " has no site"); if (i == 0) labNoSite = ai.frame + 60 * SECOND; continue; }
            Log("no T2 constructor left: " + names[i] + " ordered" + (hubs.length() > 0 && builders <= 2 ? " (few builders)" : "") + " at home by " + u.circuitDef.GetName() + " " + u.id);
            return plantTask;
        }
        plantRetry = ai.frame + 10 * SECOND;
        return null;
    }

    // ---- a T1 plant for the turret block ----
    // Only T1 constructors can begin a construction turret. With none left the T2 constructor puts up a T1 plant, and
    // that makes them (8v8 headless 12-31, Cortex: one T2 constructor waited 120 s beside 1,500 metal, then began the
    // advanced fusion with 0 of the 16 turrets).
    IUnitTask@ t1Task;
    int t1Retry = 0;
    int turretHands = 1;            // finished T1 constructors in the base, read once a second in the turret phase
    array<string> T1PlantNames() {
        const string side = Global::AISettings::Side;
        array<string> names = {UnitHelpers::GetT1BotLabForSide(side), UnitHelpers::GetT1AirPlantForSide(side)};
        return names;
    }
    void CountTurretHands() {
        turretHands = 0;
        if (Layout::nano is null) return;
        const float r2 = Global::RoleSettings::Tech::ReactorRecoveryRadius * Global::RoleSettings::Tech::ReactorRecoveryRadius;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && u.circuitDef !is null && u.circuitDef.IsMobile() && u.GetBuildProgress() >= 1.0f && !UnitHelpers::IsCommander(u.circuitDef)
                && u.circuitDef.CanBuild(Layout::nano) && MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) <= r2) ++turretHands;
        }
    }
    // T2 constructors cannot build a solar either: with energy starved the T1 plant comes before the fusion, 5 minutes at
    // most (headless 12-31, Cortex: a lone T2 constructor had the fusion at 5 % after 3 minutes on +81 energy).
    int t1First = -1;               // the T1 plant went before the fusion since this frame
    bool T1First() {
        if (phase != FUSION || turretHands > 0 || ai.frame < since + 10 * SECOND || !Starved()) return false;
        if (t1First >= 0) return ai.frame - t1First < 300 * SECOND;
        CCircuitUnit@ f = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ReactorRecoveryRadius, ai.GetCircuitDef(FusionName()));
        if (f !is null && f.GetBuildProgress() >= 0.5f) return false;
        t1First = ai.frame;
        Log("no T1 constructor and no energy: a T1 plant goes before the fusion");
        return true;
    }
    // A T1 plant makes a constructor before anything else: one for the solars, two for the turrets. Asked ahead of every
    // other provider and of the limits on T1 constructors (factory.as; headless 12-31, Cortex: the new lab made two
    // resurrection bots with the last energy).
    bool NeedsTurretBuilder() { return (phase == TURRETS && turretHands < 2) || T1First(); }
    IUnitTask@ T1PlantTask(CCircuitUnit@ f) {
        if (!NeedsTurretBuilder() || f is null || f.circuitDef is null) return null;
        array<string> plants = T1PlantNames();
        const string side = Global::AISettings::Side, name = f.circuitDef.GetName();
        if (name != plants[0] && name != plants[1]) return null;
        array<string> bots = UnitHelpers::GetT1BotConstructors(side);
        if (name == plants[0] && bots.length() == 0) return null;
        CCircuitDef@ d = ai.GetCircuitDef(name == plants[0] ? bots[0] : UnitHelpers::GetT1AirConstructorNameForSide(side));
        if (d is null) return null;
        if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        IUnitTask@ t = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::NOW, d, f.GetPos(ai.frame), 64.f));
        if (t !is null) Log(name + " " + f.id + " makes a T1 constructor first");
        return t;
    }
    // Every 3 s: the T2 constructors leave the fusion for the T1 plant.
    void T1Crew() {
        if (ai.frame < t1Look || !T1First()) return;
        t1Look = ai.frame + 3 * SECOND;
        CCircuitDef@ fus = ai.GetCircuitDef(FusionName());
        const float r2 = Global::RoleSettings::Tech::ReactorRecoveryRadius * Global::RoleSettings::Tech::ReactorRecoveryRadius;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; fus !is null && i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f || UnitHelpers::IsCommander(u.circuitDef) || !u.circuitDef.CanBuild(fus)
                || Untouchable(u) || MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r2) continue;
            IUnitTask@ t = T1PlantWork(u);
            if (t !is null && t !is u.task) aiBuilderMgr.AssignTask(u, t);
        }
    }
    int t1Look = 0;
    IUnitTask@ T1PlantWork(CCircuitUnit@ u) {
        if (t1Task !is null && t1Task.IsDead()) { @t1Task = null; t1Retry = AiMax(t1Retry, ai.frame + 2 * SECOND); }
        if (turretHands > 0 || (phase != TURRETS && !T1First())) return null;
        array<string> names = T1PlantNames();
        bool stands = false;
        for (uint i = 0; i < names.length(); ++i) if (TechBuild::FinishedOf(names[i]) > 0) stands = true;
        if (stands) {   // its first constructor is helped
            array<Id>@ ids = ai.GetOwnedUnitIds();
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ l = ai.GetTeamUnit(ids[i]);
                if (l is null || l.circuitDef is null || l.GetBuildProgress() < 1.0f || (l.circuitDef.GetName() != names[0] && l.circuitDef.GetName() != names[1])) continue;
                CCircuitUnit@ made = aiBuilderMgr.FindProducedNear(l.GetPos(ai.frame), TechFactories::LabYardRadius);
                if (made !is null && made.GetBuildProgress() < 1.0f) return HelpFrame(u, made);
            }
            return phase == FUSION ? aiBuilderMgr.Enqueue(TaskB::Wait(2 * SECOND)) : null;   // not back to the fusion for a moment
        }
        if (t1Task !is null) {
            if (u.task is t1Task) return t1Task;
            IBuilderTask@ b = cast<IBuilderTask>(t1Task);
            if (b !is null && b.target !is null) return HelpFrame(u, b.target);
            return t1Task.GetUnits().length() == 0 && b !is null && b.buildDef !is null && u.circuitDef.CanBuild(b.buildDef) ? t1Task : null;
        }
        for (uint i = 0; i < names.length(); ++i) {   // a frame somebody left
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || aiBuilderMgr.GetUnfinishedCount(d) <= 0) continue;
            IUnitTask@ t = TechBuild::AssistNearestOf(u, names[i]);
            if (t !is null) return t;
        }
        if (ai.frame < t1Retry) return null;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            TechBuild::LiftCapForRole(names[i]);
            if (!d.IsAvailable(ai.frame)) continue;
            @t1Task = Layout::OrderFactory(d, 300 * SECOND, true);
            if (t1Task is null) @t1Task = OrderLabAt(d, Layout::BaseCentre(), 2200.0f);
            if (t1Task is null) @t1Task = OrderFree(u, Task::BuildType::FACTORY, d, Layout::BaseCentre(), 128.0f, 1100.0f);
            if (t1Task is null) @t1Task = OrderFree(u, Task::BuildType::FACTORY, d, Layout::BaseCentre(), 1150.0f, 2200.0f);
            if (t1Task is null) continue;
            Log("no T1 constructor left for the turrets: " + names[i] + " ordered by " + u.circuitDef.GetName() + " " + u.id);
            return t1Task;
        }
        t1Retry = ai.frame + 10 * SECOND;
        return null;
    }

    // No more T1 air constructors than the ordinary target until the fusion stands (same game: 11 became 61).
    bool HoldsAirConstructors() { return phase == FUSION && TechForward::T1AirCons() >= Global::RoleSettings::Tech::T1AirConstructorTarget; }
    int PlantFrames() {
        array<string> names = PlantNames();
        int n = 0;
        for (uint i = 0; i < names.length(); ++i) n += aiBuilderMgr.GetUnfinishedCount(ai.GetCircuitDef(names[i]));
        return n;
    }
    // The order of this system a builder holds: eco_recovery.as does not recruit it away.
    bool HoldsOrder(CCircuitUnit@ u) {
        if (phase == NONE || u is null || u.task is null) return false;
        if (u.task is plantTask || u.task is t1Task || u.task is afusTask || u.task is clearTask || HoldsTurretOrder(u)) return true;
        if (phase == TURRETS && standBy.find(u.id) >= 0) return true;
        IBuilderTask@ b = cast<IBuilderTask>(u.task);
        return b !is null && !b.IsDead() && b.buildDef !is null && (b.buildDef.GetName() == FusionName() || (phase == FUSION && b.buildDef is SolarDef()));
    }
    // ---- energy that costs no energy ----
    // Solars by the constructors that cannot build the fusion, until the energy income carries the plant and the
    // fusion. eco_recovery.as has no energy site to offer when the base lived on reactors alone (headless 12-30:
    // not one solar in 9 minutes).
    CCircuitDef@ SolarDef() { return ai.GetCircuitDef(UnitHelpers::GetSolarNameForSide(Global::AISettings::Side)); }
    int solarHands = 0;   // constructors on a solar (counted every 5 s; an order without a builder is not one)
    // The readings of the first 10 s still hold the old income.
    bool EnergyUnder(float income) { return ai.frame < since + 10 * SECOND || Economy::GetMinEnergyIncomeLast10s() < income; }
    // Upkeep eats what is left: a frame that costs energy hardly moves, a solar does (headless 12-30: the last
    // constructor stood 2 minutes on each mex at +75 energy, 60 of it used by the advanced mexes).
    // The upkeep can be higher than the gates (headless 12-30: 780 for extractors, a targeting facility and a juno;
    // the lab stood at 0 % for 5 minutes at +250 to +700): with the energy bank under 30 % and metal for solars in the
    // bank they go on, up to ReactorRecoveryDryEnergyIncome.
    bool Dry() {
        CCircuitDef@ d = SolarDef();
        return d !is null && aiEconomyMgr.energy.current < 0.3f * aiEconomyMgr.energy.storage && aiEconomyMgr.metal.current >= 4.0f * d.costM
            && EnergyUnder(Global::RoleSettings::Tech::ReactorRecoveryDryEnergyIncome);
    }
    bool Starved() { return phase == FUSION && (EnergyUnder(Global::RoleSettings::Tech::ReactorRecoveryPlantEnergyIncome) || Dry()); }
    // eco_recovery.as leaves this builder to the solars
    bool WantsForSolar(CCircuitUnit@ u) {
        CCircuitDef@ d = SolarDef();
        return Starved() && d !is null && u.circuitDef.CanBuild(d) && aiEconomyMgr.metal.current >= d.costM
            && solarHands < Global::RoleSettings::Tech::ReactorRecoverySolars;
    }
    // Energy waits for metal: the constructors go to the lost extractors instead (headless 12-30: ten solars were built
    // on a full energy bank at +19 metal, and the T2 plant took five minutes).
    bool MetalShort(CCircuitDef@ d) {
        return !Starved() && aiEconomyMgr.energy.current >= 0.6f * aiEconomyMgr.energy.storage && aiEconomyMgr.metal.current < 4.0f * d.costM;
    }
    IUnitTask@ SolarWork(CCircuitUnit@ u) {
        CCircuitDef@ d = SolarDef();
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        IBuilderTask@ cur = cast<IBuilderTask>(u.task);
        if (cur !is null && !cur.IsDead() && cur.buildDef is d) return u.task;
        if ((!EnergyUnder(Global::RoleSettings::Tech::ReactorRecoverySolarEnergyIncome) && !Dry()) || ai.frame < solarRetry
            || solarHands >= Global::RoleSettings::Tech::ReactorRecoverySolars || MetalShort(d)) return null;
        for (int i = int(solarTasks.length()) - 1; i >= 0; --i) {
            if (solarTasks[i] is null || solarTasks[i].IsDead()) { solarTasks.removeAt(i); continue; }
            if (solarTasks[i].GetUnits().length() == 0) { ++solarHands; return solarTasks[i]; }   // its slot stays claimed until the order ends
        }
        if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        if (!d.IsAvailable(ai.frame)) return null;
        IUnitTask@ t = null;
        FindHubs();
        for (uint i = 0; i < hubs.length() && t is null; ++i) @t = OrderInZone(u, Task::BuildType::ENERGY, d, hubs[i], 80.0f, 340.0f);
        for (uint i = 0; i < hubs.length() && t is null; ++i) @t = OrderFree(u, Task::BuildType::ENERGY, d, hubs[i], 80.0f, 340.0f);
        if (t is null && hubs.length() > 0) hubs.resize(0);   // no ground at any of them: asked again with the next count
        if (t is null) @t = Layout::Place(Task::BuildType::ENERGY, Task::Priority::HIGH, d, 120 * SECOND, u);
        if (t is null) @t = OrderFree(u, Task::BuildType::ENERGY, d, u.GetPos(ai.frame), 96.0f, 1200.0f);   // the layout has no site
        if (t is null) solarRetry = ai.frame + 5 * SECOND; else { ++solarHands; solarTasks.insertLast(t); }
        return t;
    }
    // The recovery's solars go beside the largest group of standing construction turrets, which build them (headless 12-31:
    // one T1 constructor needed 35 s for each solar out of reach of all 47 turrets, 12 minutes to the fusion's frame).
    // The layout reserves most ground among the turrets, so several places are tried: the turret with the most others
    // round it, then up to 7 more at least 200 elmos apart, each with 3 others or more within 300.
    int hubFrame = 0;
    array<AIFloat3> hubs;
    void FindHubs() {
        if (ai.frame < since + 5 * SECOND) { hubs.resize(0); hubFrame = 0; return; }   // the turrets of the lost base still count
        if (ai.frame < hubFrame) return;
        hubFrame = ai.frame + 20 * SECOND;
        hubs.resize(0);
        if (Layout::nano is null) return;
        array<AIFloat3> at; array<int> near;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ t = ai.GetTeamUnit(ids[i]);
            if (t is null || !(t.circuitDef is Layout::nano) || t.GetBuildProgress() < 1.0f) continue;
            const AIFloat3 p = t.GetPos(ai.frame);
            if (MapHelpers::SqDist(p, Global::Map::StartPos) <= 2500.0f * 2500.0f) at.insertLast(p);
        }
        for (uint i = 0; i < at.length(); ++i) {
            int n = 0;
            for (uint k = 0; k < at.length(); ++k) if (MapHelpers::SqDist(at[i], at[k]) <= 300.0f * 300.0f) ++n;
            near.insertLast(n);
        }
        while (hubs.length() < 8) {
            int best = -1;
            for (uint i = 0; i < at.length(); ++i) {
                if (near[i] < 4 || (best >= 0 && near[i] <= near[best])) continue;
                bool apart = true;
                for (uint k = 0; k < hubs.length() && apart; ++k) apart = MapHelpers::SqDist(at[i], hubs[k]) >= 200.0f * 200.0f;
                if (apart) best = int(i);
            }
            if (best < 0) break;
            if (hubs.length() == 0) Log("solars go beside " + near[best] + " standing turrets at " + int(at[best].x) + "," + int(at[best].z));
            hubs.insertLast(at[best]);
        }
    }
    // The base's own layout zone holds the ground among its turrets: its free cells take the solars, planned slots stay
    // (headless 12-31, Cortex: every place round 24 turrets was refused as "our layout zone").
    IUnitTask@ OrderInZone(CCircuitUnit@ u, Task::BuildType type, CCircuitDef@ d, const AIFloat3 &in at, float from, float to) {
        array<int> zones;
        array<int> groups = {Layout::nanoGroup, Layout::fwdGroup};
        for (uint i = 0; i < groups.length(); ++i) {
            const int z = groups[i] > 0 ? aiTerrainMgr.GetGroupZone(groups[i]) : 0;
            if (z > 0 && zones.find(z) < 0) zones.insertLast(z);
        }
        for (int ring = 0; ring < 6 && zones.length() > 0; ++ring) {
            const float rad = from + (to - from) * float(ring) / 5.0f;
            for (int k = 0; k < 16; ++k) {
                const float a = 6.2831853f * float(k) / 16.0f;
                AIFloat3 p(at.x + cos(a) * rad, 0.0f, at.z + sin(a) * rad);
                if (p.x < 64.0f || p.z < 64.0f || p.x > float(aiTerrainMgr.GetTerrainWidth()) - 64.0f || p.z > float(aiTerrainMgr.GetTerrainHeight()) - 64.0f) continue;
                p = aiTerrainMgr.CanonicalBuildPosition(d, p, 0);
                if (d is Layout::nano && Bad(p)) continue;
                if ((fusionAt.x >= 0.0f && MapHelpers::SqDist(p, fusionAt) < 160.0f * 160.0f) || (afusAt.x >= 0.0f && MapHelpers::SqDist(p, afusAt) < 160.0f * 160.0f)) continue;
                if (!aiTerrainMgr.CanReachAtSafe(u, p, u.circuitDef.GetBuildDistance())) continue;
                for (uint i = 0; i < zones.length(); ++i) {
                    const int slot = aiTerrainMgr.ReserveInZone(d, p, 0, zones[i], 0);
                    if (slot < 0) continue;
                    if (!aiTerrainMgr.IsReservationBuildable(slot)) { aiTerrainMgr.ReleaseReservation(slot); continue; }
                    const AIFloat3 q = aiTerrainMgr.GetReservationPos(slot);
                    IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(type, Task::Priority::HIGH, d, q, 0.0f, true, 200 * SECOND));
                    if (t is null) { aiTerrainMgr.ReleaseReservation(slot); return null; }
                    if (!AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); return null; }
                    Log(d.GetName() + " among the turrets at " + int(p.x) + "," + int(p.z) + " by " + u.circuitDef.GetName() + " " + u.id);
                    return t;
                }
            }
        }
        return null;
    }
    int solarRetry = 0;
    array<IUnitTask@> solarTasks;   // the solar orders of this system

    // Every 5 s: builders on long tasks do not ask, and eco_recovery.as hands its crew the next site directly
    // (headless 12-30: no T1 constructor asked here for 5 minutes). The nearest free one goes to the plant while
    // it has no builder, one more to a solar.
    // Nobody free for PlantForceSeconds: the nearest one leaves its frame (energy is short, so frames stand for
    // minutes: headless 12-30, two constructors sat on advanced solars for 8 minutes with the lab unordered).
    int recruitFrame = 0;
    int plantFreeFrame = 0;     // the last frame the plant had a builder, needed none, or a free one was found
    int statusFrame = 0;
    int builders = 99;          // constructors counted every 5 s
    bool IsReactorOrPlant(CCircuitUnit@ f) {
        const string n = f.circuitDef.GetName();
        return n == FusionName() || n == AfusName() || PlantNames().find(n) >= 0;
    }
    // A healthy commander at home builds solars too while energy is starved (headless 12-30: with every
    // constructor lost it stood 2 minutes on an energy storage at +45 energy).
    bool CommanderSolar(CCircuitUnit@ u) {
        return Starved() && !Untouchable(u) && u.GetHealthPercent() >= 0.4f && MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) <= 1500.0f * 1500.0f;
    }
    void CommanderHelps(CCircuitUnit@ u) {
        if (!CommanderSolar(u)) return;
        IBuilderTask@ b = cast<IBuilderTask>(u.task);
        if (b !is null && !b.IsDead() && b.target !is null && (b.target.circuitDef is SolarDef() || IsReactorOrPlant(b.target) || b.target.GetBuildProgress() >= 0.8f)) return;
        IUnitTask@ t = SolarWork(u);
        if (t !is null && t !is u.task) aiBuilderMgr.AssignTask(u, t);
        if (Trace) Log("TRACE commander order " + (t is null ? "none" : "made") + " taken " + (t !is null && u.task is t ? "yes" : "no"));
    }
    void Recruit() {
        if (ai.frame < recruitFrame) return;
        recruitFrame = ai.frame + 5 * SECOND;
        const bool plant = NeedsT2Builder() && !PlantStands()
            && (plantTask is null || plantTask.IsDead() || plantTask.GetUnits().length() == 0);
        CCircuitDef@ lab = ai.GetCircuitDef(PlantNames()[0]);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        const AIFloat3 at = Site();
        const float r2 = Global::RoleSettings::Tech::ReactorRecoveryRadius * Global::RoleSettings::Tech::ReactorRecoveryRadius;
        CCircuitUnit@ best = null, solar = null, busy = null;
        float bestSq = 1.0e30f, solarSq = 1.0e30f, busySq = 1.0e30f;
        int cons = 0, kept = 0;
        landBuilder = false;
        solarHands = 0;
        CCircuitDef@ sun = SolarDef();
        CCircuitDef@ fus = ai.GetCircuitDef(FusionName());
        array<CCircuitUnit@> pull;   // on a frame that costs energy while there is none
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && u.circuitDef !is null && UnitHelpers::IsCommander(u.circuitDef)) { CommanderHelps(u); continue; }
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f || !CanBuildPlant(u)
                || MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r2) continue;
            const bool land = lab !is null && u.circuitDef.CanBuild(lab);
            if (land) landBuilder = true;
            ++cons;
            IBuilderTask@ held = cast<IBuilderTask>(u.task);
            const bool onSolar = held !is null && !held.IsDead() && held.buildDef !is null && held.buildDef is sun;
            if (onSolar) ++solarHands;
            float sq = MapHelpers::SqDist(u.GetPos(ai.frame), at);
            if (TechBuild::KeepCurrent(u) !is null) {
                ++kept;
                if (!onSolar && !HoldsOrder(u) && held !is null && (held.target is null || (held.target.GetBuildProgress() < 0.8f && held.target.circuitDef !is sun && !IsReactorOrPlant(held.target)))) pull.insertLast(u);   // also on the way to one
                if (!land) sq += 1.0e9f;
                if (sq < busySq) { busySq = sq; @busy = u; }
                continue;
            }
            if (!HoldsOrder(u) && (Starved() || EcoRecovery::CrewSite(u.id) < 0) && sq < solarSq) { solarSq = sq; @solar = u; }
            if (!land) sq += 1.0e9f;   // a land constructor first
            if (sq < bestSq) { bestSq = sq; @best = u; }
        }
        builders = cons;
        if (ai.frame - statusFrame >= 30 * SECOND) {
            statusFrame = ai.frame;
            Log("status: constructors " + cons + " (" + kept + " on a frame) | T2 plant " + (HasT2Builder() ? "not needed" : PlantStands() ? "stands" : plantTask is null || plantTask.IsDead() ? "not ordered" : "ordered")
                + " frames " + PlantFrames() + " | on solars " + solarHands + " | lowest energy of 10 s +" + int(Economy::GetMinEnergyIncomeLast10s())
                + " | turrets " + turretsHere);
        }
        // An air constructor cannot build the bot lab: with a land one about it does not count as free (headless 12-30:
        // it was asked for 5 minutes while the land constructor went on with solars).
        if (plant && landBuilder && ai.frame >= labNoSite && best !is null && lab !is null && !best.circuitDef.CanBuild(lab)) @best = null;
        if (!plant || best !is null) plantFreeFrame = ai.frame;
        else if (busy !is null && ai.frame - plantFreeFrame >= Global::RoleSettings::Tech::ReactorRecoveryPlantForceSeconds * SECOND) @best = busy;
        CCircuitUnit@ sent = null;
        if (plant && best !is null) {
            IUnitTask@ t = PlantWork(best);
            if (t !is null && t !is best.task) {
                @sent = best;
                aiBuilderMgr.AssignTask(best, t);
                Log(best.circuitDef.GetName() + " " + best.id + " put on the T2 plant");
            }
        }
        if (solar !is null) pull.insertAt(0, solar);
        if (!Starved()) pull.resize(solar is null ? 0 : 1);
        for (uint i = 0; i < pull.length() && i < 3; ++i) {
            if (pull[i] is sent) continue;
            IUnitTask@ t = fus !is null && pull[i].circuitDef.CanBuild(fus) ? Work(pull[i]) : SolarWork(pull[i]);
            if (t !is null && t !is pull[i].task) aiBuilderMgr.AssignTask(pull[i], t);
            if (Trace) Log("TRACE pull " + pull[i].id + " order " + (t is null ? "none" : "made") + " taken " + (t !is null && pull[i].task is t ? "yes" : "no") + " retry " + (solarRetry - ai.frame) + " hands " + solarHands);
        }
        if (Trace) for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || !CanBuildPlant(u)) continue;
            IBuilderTask@ b = cast<IBuilderTask>(u.task);
            Log("TRACE unit " + u.id + " progress " + int(u.GetBuildProgress() * 100.0f) + " task " + (u.task is null ? -1 : u.task.GetType()) + " build " + (b is null || b.buildDef is null ? "-" : b.buildDef.GetName())
                + " target " + (b is null || b.target is null ? "-" : b.target.circuitDef.GetName() + int(b.target.GetBuildProgress() * 100.0f)) + " kept " + (TechBuild::KeepCurrent(u) !is null ? 1 : 0));
        }
    }
    bool Trace = false;

    int Pending(CCircuitDef@ d) {
        return d is null ? 0 : aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY), d) + aiBuilderMgr.GetUnfinishedCount(d);
    }
    // Is the lost ground of `d` this system's to rebuild? (eco_recovery.as leaves it alone)
    bool Owns(CCircuitDef@ d) {
        return phase != NONE && d !is null && (d.GetName() == FusionName() || d.GetName() == AfusName()
            || (phase == FUSION && PlantNames().find(d.GetName()) >= 0));
    }
    // The only turrets of a recovery are the block's (owner 2026-12-30).
    bool HoldsTurrets() { return phase != NONE; }

    // ---- what waits ----
    array<CCircuitDef@> gantryDefs, plantDefs, siloDefs, mexDefs, targetDefs;
    void AddDefs(array<CCircuitDef@>@ to, const array<string> &in names) {
        for (uint i = 0; i < names.length(); ++i) { CCircuitDef@ d = ai.GetCircuitDef(names[i]); if (d !is null) to.insertLast(d); }
    }
    void ReadDefs() {
        if (plantDefs.length() > 0) return;
        AddDefs(gantryDefs, UnitHelpers::GetAllLandGantries()); AddDefs(gantryDefs, UnitHelpers::GetAllWaterGantries());
        AddDefs(plantDefs, UnitHelpers::GetAllT2BotLabs()); AddDefs(plantDefs, UnitHelpers::GetAllT2VehicleLabs()); AddDefs(plantDefs, UnitHelpers::GetAllT2AircraftPlants());
        AddDefs(siloDefs, UnitHelpers::GetAllNukeSilos());
        array<string> junos = {"armjuno", "corjuno", "legjuno"}, targets = {"armtarg", "cortarg", "legtarg"};
        AddDefs(siloDefs, junos);   // 12,000 energy a missile
        AddDefs(mexDefs, UnitHelpers::GetAllT2Mexes()); AddDefs(targetDefs, targets);
    }
    bool Has(const array<CCircuitDef@>@ defs, const CCircuitDef@ d) {
        for (uint i = 0; i < defs.length(); ++i) if (defs[i] is d) return true;
        return false;
    }
    void HoldPlants(bool hold) { for (uint i = 0; i < plantDefs.length(); ++i) plantDefs[i].SetBuildHeld(hold); }
    void HoldTurretOrders(bool hold) { if (Layout::nano !is null) Layout::nano.SetBuildHeld(hold); }
    bool Mine(IUnitTask@ t) {
        if (t is plantTask || t is t1Task || t is fusTask || t is afusTask) return true;
        for (uint i = 0; i < turretTasks.length(); ++i) if (turretTasks[i] is t) return true;
        return false;
    }
    bool InReach(CCircuitUnit@ u) { return Layout::nano !is null && u.GetPos(ai.frame).distance2D(Site()) <= Layout::nano.GetBuildDistance(); }
    // ---- what is switched off ----
    // T2 extractors take 20 energy a second each, a targeting facility 100. Off only in the FUSION phase
    // with an empty energy bank, the extractors only on a metal bank that carries the fusion; on again at the latest when
    // the fusion stands.
    array<Id> offMexes, offTargets;
    void Switch(array<Id>@ ids, const array<CCircuitDef@>@ defs, array<Id>@ off, bool wantOff, const string &in what) {
        if (!wantOff && off.length() == 0) return;
        int n = 0;
        if (wantOff) {
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u is null || u.circuitDef is null || !Has(defs, u.circuitDef) || u.GetBuildProgress() < 1.0f || off.find(ids[i]) >= 0) continue;
                u.CmdOnOff(false); off.insertLast(ids[i]); ++n;
            }
        } else {
            for (uint i = 0; i < off.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(off[i]);
                if (u is null) continue;
                u.CmdOnOff(true); ++n;
            }
            off.resize(0);
        }
        if (n > 0) Log(what + (wantOff ? " switched off: " : " switched on: ") + n);
    }
    void SwitchDrains(array<Id>@ ids) {
        const float bank = aiEconomyMgr.energy.current, most = aiEconomyMgr.energy.storage, metal = aiEconomyMgr.metal.current;
        const bool dry = phase == FUSION && bank < Global::RoleSettings::Tech::ReactorRecoveryDrainOffShare * most;
        const bool full = phase != FUSION || bank > Global::RoleSettings::Tech::ReactorRecoveryDrainOnShare * most;
        if (dry || full) Switch(ids, targetDefs, offTargets, dry, "targeting facilities");
        if (dry && metal >= Global::RoleSettings::Tech::ReactorRecoveryMexOffMetal) Switch(ids, mexDefs, offMexes, true, "T2 extractors");
        else if (full || metal < Global::RoleSettings::Tech::ReactorRecoveryMexOnMetal) Switch(ids, mexDefs, offMexes, false, "T2 extractors");
    }
    int holdFrame = 0, foreignFrames = 0;   // turret frames in reach of the block that are not this system's orders
    bool holding = false;
    // The T2 plant that makes the constructor goes on: the bot lab nearest home, else the aircraft plant.
    CCircuitUnit@ KeeperPlant(array<Id>@ ids) {
        array<string> names = PlantNames();
        for (uint n = 0; n < names.length(); ++n) {
            CCircuitUnit@ best = null; float bestSq = 1.0e30f;
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u is null || u.circuitDef is null || u.circuitDef.GetName() != names[n] || u.GetBuildProgress() < 1.0f) continue;
                const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos);
                if (sq < bestSq) { bestSq = sq; @best = u; }
            }
            if (best !is null) return best;
        }
        return null;
    }
    // Ending an order leaves its builders with the engine's build command, which they carry out all the same (headless
    // 12-30: a turret begun 20 s after the loss).
    void EndOrder(IUnitTask@ t) {
        array<CCircuitUnit@>@ hands = t.GetUnits();
        aiBuilderMgr.AbortTask(t);
        for (uint i = 0; hands !is null && i < hands.length(); ++i) if (hands[i] !is null) hands[i].CmdStop();
    }
    void Holds() {
        if (phase == NONE && !holding) return;
        if (phase != NONE && holding && ai.frame < holdFrame) return;
        holdFrame = ai.frame + 2 * SECOND;
        ReadDefs();
        const bool first = !holding;
        holding = phase != NONE;
        HoldTurretOrders(phase != NONE);
        // With the energy bank empty the construction turrets still build solars, which cost none (headless 12-30, Cortex: one
        // builder was left and put them up alone beside 35 waiting turrets; no fusion in 13 minutes).
        aiFactoryMgr.SetFreeFrames(phase != NONE);
        // What stands goes on with the fusion; a new gantry or T2 plant waits for the advanced fusion (headless 12-30: a
        // gantry begun beside the turret block took its energy, and the 16 turrets needed 340 s instead of 140 s).
        const bool plantsWait = phase == FUSION || (phase != NONE && HasT2Builder());
        HoldPlants(plantsWait);
        for (uint i = 0; i < gantryDefs.length(); ++i) gantryDefs[i].SetBuildHeld(phase != NONE);
        array<Id>@ ids = ai.GetOwnedUnitIds();
        SwitchDrains(ids);
        CCircuitUnit@ keeper = phase == FUSION ? KeeperPlant(ids) : null;
        TurretOrders();   // drops the orders that ended
        IBuilderTask@ pb = cast<IBuilderTask>(plantTask);
        CCircuitUnit@ plantFrame = null;
        if (pb !is null && !pb.IsDead()) @plantFrame = pb.target;
        const bool plantOwed = phase == FUSION && keeper is null && !HasT2Builder();
        int gantries = 0, plants = 0, silos = 0, frames = 0, orders = 0;
        foreignFrames = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || u.circuitDef.IsMobile()) continue;
            const CCircuitDef@ d = u.circuitDef;
            const float done = u.GetBuildProgress();
            bool wait = false;
            if (phase != NONE && Has(gantryDefs, d)) { wait = done < 0.9f || (phase == FUSION && done >= 1.0f); if (wait) ++gantries; }
            else if (phase == FUSION && Has(siloDefs, d)) { wait = done >= 1.0f; if (wait) ++silos; }
            else if (plantsWait && Has(plantDefs, d)) {
                wait = done >= 1.0f ? phase == FUSION && u !is keeper : done < 0.9f && !(plantOwed && (plantFrame is null || plantFrame is u));
                if (wait) ++plants;
            } else if (phase != NONE && d is Layout::nano && done < 1.0f) {
                const bool here = phase != FUSION && InReach(u);
                wait = !here && done < 0.9f;
                if (wait) ++frames;
                if (here) {
                    bool own = false;
                    for (uint k = 0; k < turretTasks.length(); ++k) { IBuilderTask@ b = cast<IBuilderTask>(turretTasks[k]); if (b !is null && b.target is u) own = true; }
                    if (!own) ++foreignFrames;
                }
            }
            if (wait != u.IsSpendingPaused()) u.SetSpendingPaused(wait);
            // What a waiting plant is producing waits with it. Turrets a reclaim moved to the builder side repaired it by
            // the frame or guarded the plant (headless 12-31: a heavy unit finished in a waiting gantry on 1,700 energy
            // a second, the T2 lab came 7 minutes late).
            if (wait && done >= 1.0f && u.circuitDef.GetBuildSpeed() > 0.0f) {
                CCircuitUnit@ f = aiBuilderMgr.FindProducedNear(u.GetPos(ai.frame), TechFactories::LabYardRadius);
                if (f !is null && f.GetBuildProgress() < 0.9f && !f.IsSpendingPaused()) { f.SetSpendingPaused(true); heldProducts.insertLast(f.id); }
            }
        }
        for (int i = int(heldProducts.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ f = ai.GetTeamUnit(heldProducts[i]);
            if (f !is null && phase == FUSION) continue;
            if (f !is null) f.SetSpendingPaused(false);
            heldProducts.removeAt(i);
        }
        if (phase == NONE) { DropGround(); Log("everything that waited goes on"); return; }
        for (uint i = 0; i < ids.length(); ++i) {   // builders on what waits
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || (!u.circuitDef.IsMobile() && u.circuitDef !is Layout::nano) || u.task is null || Untouchable(u)) continue;
            IBuilderTask@ b = cast<IBuilderTask>(u.task);
            if (b is null || b.IsDead() || Mine(u.task)) continue;
            const bool frame = b.target !is null && b.target.IsSpendingPaused();   // a paused plant too: a guard helps what it makes
            const bool order = b.target is null && b.buildDef !is null && !b.buildDef.IsBuildAllowed();
            if (!frame && !order) continue;
            EndOrder(u.task);
            ++orders;
        }
        if (first || ai.frame >= holdLog) {
            holdLog = ai.frame + 30 * SECOND;
            Log("waiting: gantries " + gantries + ", other T2 plants " + plants + ", silos " + silos + ", turret frames elsewhere " + frames + ", orders ended " + orders);
        }
    }
    int holdLog = 0;
    array<Id> heldProducts;

    void Destroyed(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null || u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f) return;
        const string n = u.circuitDef.GetName();
        if (n == AfusName()) afusAt = u.GetPos(ai.frame);
        else if (n == FusionName()) fusionAt = u.GetPos(ai.frame);
    }

    AIFloat3 Site() {
        if (phase == FUSION && fusionAt.x >= 0.0f) return fusionAt;
        if (phase != FUSION && ground.x >= 0.0f) return ground;
        if (phase == AFUS && afusTask !is null && !afusTask.IsDead()) {
            IBuilderTask@ b = cast<IBuilderTask>(afusTask);
            if (b !is null) return b.GetBuildPos();
        }
        if (afusAt.x >= 0.0f) return afusAt;
        return fusionAt.x >= 0.0f ? fusionAt : Layout::BaseCentre();
    }

    void Enter(int next, const string &in why) {
        if (phase == NONE) since = ai.frame;
        turretHands = 1; t1Retry = 0; t1First = -1;
        phase = next; phaseSince = ai.frame; turretSlotFrame = ai.frame; stuckSince = -1; turretsHere = 0; plantFreeFrame = ai.frame;
        pendingFrame = ai.frame; turretGain = ai.frame; turretsMost = 0; noSlotSince = -1; holdFrame = 0; fusFreeRetry = 0;
        if (clearTask !is null && !clearTask.IsDead() && next == TURRETS) aiBuilderMgr.AbortTask(clearTask);   // the fusion's ground
        if (next != AFUS) { @clearTask = null; clearFrame = 0; clears = 0; }
        if (next != AFUS) { DropGround(); badGround.resize(0); }
        standBy.resize(0);
        Log(why);
        Holds();
    }

    // An advanced fusion frame already past the setting's share is finished instead of starting over.
    bool AfusNearlyUp(CCircuitDef@ afus) {
        if (afus is null || aiBuilderMgr.GetUnfinishedCount(afus) <= 0) return false;
        CCircuitUnit@ f = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, afus);
        return f !is null && f.GetBuildProgress() >= Global::RoleSettings::Tech::ReactorRecoveryKeepAfusShare;
    }

    void Tick() {
        if (ai.frame < lastTick + SECOND) return;
        lastTick = ai.frame;
        if (!On()) { if (holding) { phase = NONE; Holds(); } return; }
        Holds();
        const int fusions = TechBuild::FinishedOf(FusionName()), afuses = TechBuild::FinishedOf(AfusName());
        if (fusions + afuses > 0) stoodBefore = true;
        if (afuses > 0) {
            if (phase != NONE) { phase = NONE; Log("an advanced fusion stands: over after " + (ai.frame - since) / SECOND + " s"); }
            return;
        }
        if (fusions == 0) {
            if (phase == FUSION) {
                CountTurrets();
                CountTurretHands();
                T1Crew();
                Recruit();
                ClearCrew();
                if (stuckSince >= 0 && ai.frame - stuckSince >= Global::RoleSettings::Tech::ReactorRecoveryStuckSeconds * SECOND) {
                    phase = NONE; stoodBefore = false;   // never again until a reactor stands
                    Log("no fusion could be placed for " + Global::RoleSettings::Tech::ReactorRecoveryStuckSeconds + " s: given up");
                }
                return;
            }
            if (!stoodBefore || MetalEconomy::Active() || TechChain::NukeRush()) return;
            CCircuitDef@ fus = ai.GetCircuitDef(FusionName());
            CCircuitDef@ afus = ai.GetCircuitDef(AfusName());
            if (fus is null || AfusNearlyUp(afus)) return;
            // an advanced fusion ordered but not begun goes back behind the fusion
            IBuilderTask@ order = cast<IBuilderTask>(Builder::EnergyBuildTask);
            if (order !is null && !order.IsDead() && order.target is null && order.buildDef is afus) aiBuilderMgr.AbortTask(order);
            Enter(FUSION, "every reactor is lost: fusion, then the turret block, then the advanced fusion");
            // its explosion can take the extractors without reaching that system's own count of losses
            if (EcoRecovery::On()) EcoRecovery::Start("every reactor lost");   // also with a gantry standing
            return;
        }
        if (phase == FUSION) Enter(TURRETS, "the fusion stands after " + (ai.frame - since) / SECOND + " s: turret block next");
        if (phase == AFUS) {
            if (ai.frame - phaseSince >= Global::RoleSettings::Tech::ReactorRecoveryAfusSeconds * SECOND
                && aiBuilderMgr.GetUnfinishedCount(ai.GetCircuitDef(AfusName())) == 0) {
                if (afusTask !is null && !afusTask.IsDead()) aiBuilderMgr.AbortTask(afusTask);
                phase = NONE;
                Log("no advanced fusion frame after " + Global::RoleSettings::Tech::ReactorRecoveryAfusSeconds + " s: left to the ordinary growth");
            } else ClearCrew();
            return;
        }
        if (phase != TURRETS) return;
        if (ground.x < 0.0f && ai.frame - phaseSince < 15 * SECOND && !PlanGround()) return;   // the turrets go where it will stand
        CountTurrets();
        CountTurretHands();
        if (turretsHere > turretsMost) { turretsMost = turretsHere; turretGain = ai.frame; }
        // Without metal for a turret, a T1 constructor to begin it or a T2 constructor for the reactor the clock stands still, 10 minutes at most: the
        // turrets come first (8v8 headless 12-31: bank 0, the reactor was next after 120 s with no turret).
        else if (gainSeen >= phaseSince && ai.frame - phaseSince < 600 * SECOND && (aiEconomyMgr.metal.current < 300.0f || turretHands == 0 || !HasT2Builder())) turretGain += ai.frame - gainSeen;
        gainSeen = ai.frame;
        string done;
        if (turretsHere >= Global::RoleSettings::Tech::ReactorRecoveryTurrets) done = "the turret block stands";
        else if (ai.frame - turretGain >= Global::RoleSettings::Tech::ReactorRecoveryTurretSeconds * SECOND) done = "no turret finished for " + Global::RoleSettings::Tech::ReactorRecoveryTurretSeconds + " s";
        else if (noSlotSince >= 0 && TurretOrders() == 0 && ai.frame - noSlotSince >= Global::RoleSettings::Tech::ReactorRecoverySlotSeconds * SECOND) done = "no turret slot in reach";
        if (done.length() == 0) { DropStuckTurrets(); TurretCrew(); return; }
        const int have = turretsHere;
        Enter(AFUS, done + " (" + have + " in reach): advanced fusion next, " + (ai.frame - since) / SECOND + " s after the loss");
    }

    // ---- the turret block and the advanced fusion ----
    int gainSeen = 0;               // the last look at turretGain
    array<IUnitTask@> turretTasks;
    array<int> turretSince;         // when each was ordered
    array<AIFloat3> badGround;      // where an order never became a frame
    IUnitTask@ afusTask;
    IUnitTask@ fusTask;      // the fusion order of this system
    int pendingFrame = 0;    // the last frame no foreign fusion order without a frame was in the way
    int freeRetry = 0, afusSearch = 0, fusFreeRetry = 0;
    int turretGain = 0, turretsMost = 0;    // the last frame the block grew
    int noSlotSince = -1;                   // no place for a turret since this frame
    // The advanced fusion's ground, reserved before the turrets so that they stand in its reach and not on it.
    AIFloat3 ground = AIFloat3(-1.0f, 0.0f, -1.0f);
    int groundSlot = -1;
    bool groundMine = false;    // reserved here, not a slot of the layout
    void DropGround() {
        if (groundMine && groundSlot >= 0 && aiTerrainMgr.GetReservationState(groundSlot) == 0) aiTerrainMgr.ReleaseReservation(groundSlot);
        ground = AIFloat3(-1.0f, 0.0f, -1.0f); groundSlot = -1; groundMine = false;
    }
    int ReserveNear(CCircuitUnit@ u, CCircuitDef@ d, const AIFloat3 &in at, float from, float to) {
        for (int ring = 0; ring < 8; ++ring) {
            const float rad = from + (to - from) * float(ring) / 7.0f;
            for (int k = 0; k < (rad < 1.0f ? 1 : 12); ++k) {
                const float a = 6.2831853f * (float(k) + 0.5f * float(ring % 2)) / 12.0f;
                const AIFloat3 p = aiTerrainMgr.CanonicalBuildPosition(d, AIFloat3(at.x + cos(a) * rad, 0.0f, at.z + sin(a) * rad), 0);
                if (p.x < 64.0f || p.z < 64.0f || p.x > float(aiTerrainMgr.GetTerrainWidth()) - 64.0f || p.z > float(aiTerrainMgr.GetTerrainHeight()) - 64.0f
                    || !aiTerrainMgr.CanReachAtSafe(u, p, u.circuitDef.GetBuildDistance())) continue;
                const int slot = aiTerrainMgr.ReservePackedBuilding(d, p, 0);
                if (slot >= 0) return slot;
            }
        }
        return -1;
    }
    bool PlanGround() {
        CCircuitDef@ d = ai.GetCircuitDef(AfusName());
        array<Id>@ ids = ai.GetOwnedUnitIds();
        CCircuitUnit@ u = null; float bestSq = 1.0e30f;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ c = ai.GetTeamUnit(ids[i]);
            if (c is null || c.circuitDef is null || d is null || !c.circuitDef.IsMobile() || c.GetBuildProgress() < 1.0f || !c.circuitDef.CanBuild(d)) continue;
            const float sq = MapHelpers::SqDist(c.GetPos(ai.frame), Global::Map::StartPos);
            if (sq < bestSq) { bestSq = sq; @u = c; }
        }
        if (u is null) return false;
        string how = "a lost slot";
        groundSlot = aiTerrainMgr.NextLostReservation(u, d, 8);
        if (groundSlot < 0) {
            how = "free ground"; groundMine = true;
            if (afusAt.x >= 0.0f) groundSlot = ReserveNear(u, d, afusAt, 0.0f, 384.0f);
            if (groundSlot < 0 && fusionAt.x >= 0.0f) groundSlot = ReserveNear(u, d, fusionAt, 128.0f, 900.0f);
        }
        if (groundSlot < 0) return false;
        ground = aiTerrainMgr.GetReservationPos(groundSlot);
        PlanLane(u.GetPos(ai.frame));
        CountTurrets();
        Log("the advanced fusion's ground: " + how + " at " + int(ground.x) + "," + int(ground.z) + ", " + turretsHere + " turrets already in reach");
        return true;
    }
    int TurretOrders() {
        for (int i = int(turretTasks.length()) - 1; i >= 0; --i)
            if (turretTasks[i] is null || turretTasks[i].IsDead()) { turretTasks.removeAt(i); turretSince.removeAt(i); }
        return int(turretTasks.length());
    }
    // The way in: a lane from the ground outwards that gets no turret. Turrets stand wall to wall, and a closed ring kept
    // every T2 constructor from the advanced fusion (8v8 headless 12-31, three games of four).
    AIFloat3 laneDir(0.0f, 0.0f, 0.0f);
    bool InLane(const AIFloat3 &in p) {
        if (ground.x < 0.0f || laneDir.x * laneDir.x + laneDir.z * laneDir.z < 0.5f) return false;
        const float dx = p.x - ground.x, dz = p.z - ground.z;
        const float along = dx * laneDir.x + dz * laneDir.z, side = dx * laneDir.z - dz * laneDir.x;
        return along > 0.0f && side < 60.0f && side > -60.0f;
    }
    void PlanLane(const AIFloat3 &in from) {
        laneDir = AIFloat3(0.0f, 0.0f, 0.0f);
        const float reach = Layout::nano is null ? 400.0f : Layout::nano.GetBuildDistance() + 60.0f;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        array<AIFloat3> at; array<float> half;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ s = ai.GetTeamUnit(ids[i]);
            if (s is null || s.circuitDef is null || s.circuitDef.IsMobile()) continue;
            const AIFloat3 q = s.GetPos(ai.frame);
            if (q.distance2D(ground) > reach + 100.0f) continue;
            at.insertLast(q); half.insertLast(s.circuitDef is Layout::nano ? 48.0f : 84.0f);
        }
        float best = 1.0e30f; int blocks = 0;
        for (int k = 0; k < 16; ++k) {
            const float a = 6.2831853f * float(k) / 16.0f, cx = cos(a), cz = sin(a);
            const AIFloat3 end(ground.x + cx * reach, 0.0f, ground.z + cz * reach);
            if (end.x < 64.0f || end.z < 64.0f || end.x > float(aiTerrainMgr.GetTerrainWidth()) - 64.0f || end.z > float(aiTerrainMgr.GetTerrainHeight()) - 64.0f) continue;
            int n = 0;
            for (uint i = 0; i < at.length(); ++i) {
                const float dx = at[i].x - ground.x, dz = at[i].z - ground.z, along = dx * cx + dz * cz, side = dx * cz - dz * cx;
                if (along > 0.0f && along < reach && side < half[i] && side > -half[i]) ++n;
            }
            const float cost = 10000.0f * float(n) + end.distance2D(from);
            if (cost < best) { best = cost; blocks = n; laneDir = AIFloat3(cx, 0.0f, cz); }
        }
        Log("the way to the advanced fusion's ground stays free of turrets towards " + int(ground.x + laneDir.x * reach) + "," + int(ground.z + laneDir.z * reach) + ", " + blocks + " structures in it");
    }
    bool Bad(const AIFloat3 &in p) {
        if (InLane(p)) return true;
        for (uint i = 0; i < badGround.length(); ++i) if (badGround[i].distance2D(p) < 40.0f) return true;
        return false;
    }
    // An order whose builder cannot begin keeps its place in the count of 16: it is given up after 30 s, and its ground
    // is not used again (headless 12-30: three such orders, 13 turrets stood).
    void DropStuckTurrets() {
        for (int i = TurretOrders() - 1; i >= 0; --i) {
            IBuilderTask@ b = cast<IBuilderTask>(turretTasks[i]);
            if (b is null || b.target !is null || ai.frame - turretSince[i] < 30 * SECOND) continue;
            const AIFloat3 p = b.GetBuildPos();
            array<CCircuitUnit@>@ hands = b.GetUnits();
            string who = "nobody";
            if (hands.length() > 0 && hands[0] !is null) who = hands[0].circuitDef.GetName() + " " + hands[0].id + " at " + int(hands[0].GetPos(ai.frame).distance2D(p));
            Log("a turret order at " + int(p.x) + "," + int(p.z) + " has no frame after 30 s (" + who + "): given up");
            if (hands.length() > 0) badGround.insertLast(p);   // without a builder the ground is not at fault
            EndOrder(turretTasks[i]);
        }
        TurretOrders();
    }
    // Free ground for `d` nearest `at`, on rings from `from` to `to` elmos. At most 8 rings of 12 places.
    IUnitTask@ OrderFree(CCircuitUnit@ u, Task::BuildType type, CCircuitDef@ d, const AIFloat3 &in at, float from, float to) {
        int taken = 0, far = 0, refused = 0, rejected = 0;
        for (int ring = 0; ring < 8; ++ring) {
            const float rad = from + (to - from) * float(ring) / 7.0f;
            for (int k = 0; k < 12; ++k) {
                const float a = 6.2831853f * (float(k) + 0.5f * float(ring % 2)) / 12.0f;
                AIFloat3 p(at.x + cos(a) * rad, 0.0f, at.z + sin(a) * rad);
                if (p.x < 64.0f || p.z < 64.0f || p.x > float(aiTerrainMgr.GetTerrainWidth()) - 64.0f || p.z > float(aiTerrainMgr.GetTerrainHeight()) - 64.0f) continue;
                p = aiTerrainMgr.CanonicalBuildPosition(d, p, 0);
                if (d is Layout::nano && Bad(p)) continue;
                // a solar never takes the reactors' ground
                if (type == Task::BuildType::ENERGY && d.costM < 1000.0f && ((fusionAt.x >= 0.0f && p.distance2D(fusionAt) < 160.0f) || (afusAt.x >= 0.0f && p.distance2D(afusAt) < 160.0f)
                    || (ground.x >= 0.0f && p.distance2D(ground) < 160.0f))) continue;
                if (!aiTerrainMgr.CanReserveBuilding(d, p, 0)) { ++taken; continue; }
                if (!aiTerrainMgr.CanReachAtSafe(u, p, u.circuitDef.GetBuildDistance())) { ++far; continue; }
                int rejection = 0;
                IUnitTask@ t = null;
                // EnqueueReserved takes no factory and no energy building (refusal 1): the ground is reserved here and
                // pinned to the order (headless 12-31, Armada: 18 lab orders refused at a time, no recovery in 12 minutes).
                if (type == Task::BuildType::FACTORY || type == Task::BuildType::ENERGY) {
                    const int slot = aiTerrainMgr.ReserveBuilding(d, p, 0);
                    if (slot < 0) { ++refused; rejected = 3; continue; }
                    const AIFloat3 q = aiTerrainMgr.GetReservationPos(slot);
                    if (type == Task::BuildType::FACTORY) @t = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, d, q, null, 0.0f, false, true, 300 * SECOND));
                    else @t = aiBuilderMgr.Enqueue(TaskB::Common(type, Task::Priority::HIGH, d, q, 0.0f, true, 200 * SECOND));
                    if (t is null) { aiTerrainMgr.ReleaseReservation(slot); rejection = 5; }
                    else if (!AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); @t = null; rejection = 4; }
                } else {
                    @t = aiBuilderMgr.EnqueueReserved(TaskB::Common(type, Task::Priority::HIGH, d, p, 0.0f, true, 200 * SECOND), 0, rejection);
                }
                if (t !is null) { Log(d.GetName() + " on free ground at " + int(p.x) + "," + int(p.z) + " by " + u.circuitDef.GetName() + " " + u.id); return t; }
                ++refused; rejected = rejection;
            }
        }
        if (ai.frame >= freeLog) { freeLog = ai.frame + 30 * SECOND; 
            string why = "", ally; array<int> none;
            for (int k = 0; k < 12; ++k) {
                const float r2 = k % 2 == 0 ? 0.5f * (from + to) : to;
                why += (k == 0 ? "" : "; ") + aiTerrainMgr.ClearedReserveBlock(d, AIFloat3(at.x + cos(0.5236f * k) * r2, 0.0f, at.z + sin(0.5236f * k) * r2), 0, none, false, ally);
            }
            Log("no free ground for " + d.GetName() + " within " + int(to) + " of " + int(at.x) + "," + int(at.z) + ": " + taken + " places taken, " + far + " out of the builder's safe reach, " + refused + " orders refused (" + rejected + ") | " + why);
        }
        return null;
    }
    int freeLog = 0;
    int TurretSlot(CCircuitUnit@ u, const AIFloat3 &in at) {
        const float reach = Layout::nano.GetBuildDistance();
        array<int> groups = {Layout::nanoGroup, Layout::fwdGroup};
        for (uint i = 0; i < Layout::overflowSupportGroups.length(); ++i) groups.insertLast(Layout::overflowSupportGroups[i]);
        // Nearest to the reactor first, then to four points round it: one bad slot must not hide those behind it
        // (headless 12-30: 10 turrets stood, the free slots were never asked for).
        for (int k = 0; k < (badGround.length() == 0 && ground.x < 0.0f ? 1 : 5); ++k) {
            const AIFloat3 from(at.x + (k == 1 ? 200.0f : k == 2 ? -200.0f : 0.0f), 0.0f, at.z + (k == 3 ? 200.0f : k == 4 ? -200.0f : 0.0f));
            for (uint i = 0; i < groups.length(); ++i) {
                const int s = SupportSites::Nearest(u, Layout::nano, groups[i], from);
                if (s >= 0 && aiTerrainMgr.GetReservationPos(s).distance2D(at) <= reach && !Bad(aiTerrainMgr.GetReservationPos(s))) return s;
            }
        }
        return -1;
    }
    IUnitTask@ HelpFrame(CCircuitUnit@ u, CCircuitUnit@ f) {
        if (f is null) return null;
        IBuilderTask@ b = cast<IBuilderTask>(u.task);
        if (b !is null && !b.IsDead() && b.target is f) return u.task;
        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, f, 60 * SECOND));
    }
    // With enough energy for no more solars the free T1 constructors help the T2 plant (8v8 headless 12-31: one air
    // constructor had it at 37 % after 5 minutes, two others stood idle beside 8,000 energy).
    IUnitTask@ HelpPlant(CCircuitUnit@ u) {
        IBuilderTask@ b = cast<IBuilderTask>(plantTask);
        if (phase != FUSION || b is null || b.IsDead() || b.target is null || b.target.GetBuildProgress() >= 1.0f || Starved()) return null;
        return HelpFrame(u, b.target);
    }
    IUnitTask@ BlockTurret(CCircuitUnit@ u) {   // its own order passes the hold on turrets
        HoldTurretOrders(false);
        IUnitTask@ t = _BlockTurret(u);
        HoldTurretOrders(phase != NONE);
        return t;
    }
    IUnitTask@ _BlockTurret(CCircuitUnit@ u) {
        CCircuitDef@ nano = Layout::nano;
        if (nano is null || !u.circuitDef.CanBuild(nano)) return null;
        for (int i = TurretOrders() - 1; i >= 0; --i)
            if (turretTasks[i] is u.task || turretTasks[i].GetUnits().length() == 0) return turretTasks[i];
        CountTurrets();
        if (int(turretTasks.length()) >= AiMin(Global::RoleSettings::Tech::ReactorRecoveryTurretHands,
            Global::RoleSettings::Tech::ReactorRecoveryTurrets - turretsHere - foreignFrames)) {
            CCircuitUnit@ f = foreignFrames > 0 ? aiBuilderMgr.FindUnfinishedNear(Site(), nano.GetBuildDistance(), nano) : null;
            return HelpFrame(u, f);
        }
        TechBuild::LiftCapForRole(nano.GetName());
        if (!nano.IsAvailable(ai.frame)) return null;
        const AIFloat3 at = Site();
        IUnitTask@ t = null;
        const int slot = TurretSlot(u, at);
        if (slot >= 0) {
            @t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::NANO, Task::Priority::HIGH, nano, aiTerrainMgr.GetReservationPos(slot), 0.0f, true, 120 * SECOND));
            if (t !is null && !AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); @t = null; }
            if (t !is null) EconomyCluster::NanoAdmitted(slot);
        }
        if (t is null && ai.frame >= freeRetry) {
            @t = OrderFree(u, Task::BuildType::NANO, nano, at, 112.0f, nano.GetBuildDistance() - 40.0f);
            // the free lane costs planned slots: the open cells of our own layout make up for them (headless 12-31: 11 of 16)
            if (t is null) @t = OrderInZone(u, Task::BuildType::NANO, nano, at, 112.0f, nano.GetBuildDistance() - 40.0f);
            if (t is null) { freeRetry = ai.frame + 5 * SECOND; if (noSlotSince < 0) noSlotSince = ai.frame; }
        }
        if (t !is null) { turretTasks.insertLast(t); turretSince.insertLast(ai.frame); turretSlotFrame = ai.frame; noSlotSince = -1; }
        return t;
    }
    // Every 3 s: the nearest T1 constructors without a started frame go to the block.
    void TurretCrew() {
        if (TurretOrders() > 0) turretSlotFrame = ai.frame;
        if (ai.frame < recruitFrame || Layout::nano is null) return;
        recruitFrame = ai.frame + 3 * SECOND;
        const float r2 = Global::RoleSettings::Tech::ReactorRecoveryRadius * Global::RoleSettings::Tech::ReactorRecoveryRadius;
        const AIFloat3 at = Site();
        const bool force = ai.frame - turretSlotFrame >= 10 * SECOND;   // nobody free: they leave frames under 80 %
        array<Id>@ ids = ai.GetOwnedUnitIds();
        array<CCircuitUnit@> crew;
        array<float> dist;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f || UnitHelpers::IsCommander(u.circuitDef) || !u.circuitDef.CanBuild(Layout::nano)
                || Untouchable(u) || HoldsTurretOrder(u) || MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r2) continue;
            if (TechBuild::KeepCurrent(u) !is null) {
                IBuilderTask@ held = cast<IBuilderTask>(u.task);
                if (!force || (held !is null && held.target !is null && held.target.GetBuildProgress() >= 0.8f)) continue;
            }
            const float d = MapHelpers::SqDist(u.GetPos(ai.frame), at);
            uint k = 0;
            while (k < dist.length() && dist[k] <= d) ++k;
            dist.insertAt(k, d); crew.insertAt(k, u);
        }
        CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(at, Layout::nano.GetBuildDistance(), Layout::nano);
        CCircuitDef@ fus = ai.GetCircuitDef(FusionName());
        for (uint i = 0; frame !is null && fus !is null && i < ids.length(); ++i) {   // T2 constructors cannot begin a turret, but help
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f || !u.circuitDef.CanBuild(fus) || UnitHelpers::IsCommander(u.circuitDef)
                || Untouchable(u) || HoldsOrder(u) || MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r2) continue;
            IBuilderTask@ b = cast<IBuilderTask>(u.task);
            if (b !is null && !b.IsDead() && b.target !is null) continue;
            IUnitTask@ t = HelpFrame(u, frame);
            if (t !is null && t !is u.task) aiBuilderMgr.AssignTask(u, t);
        }
        for (uint i = 0; i < crew.length() && i < 8; ++i) {
            IUnitTask@ t = BlockTurret(crew[i]);
            if (t is null) break;
            if (t !is crew[i].task) aiBuilderMgr.AssignTask(crew[i], t);
        }
    }
    bool HoldsTurretOrder(CCircuitUnit@ u) {
        if (u is null || u.task is null) return false;
        for (uint i = 0; i < turretTasks.length(); ++i) if (turretTasks[i] is u.task) return true;
        return false;
    }
    bool Untouchable(CCircuitUnit@ u) {
        return u.task !is null && (u.task.IsExternalControlled() || u.task.GetType() == int(Task::Type::PLAYER) || u.task.GetType() == int(Task::Type::RETREAT));
    }

    // The lost reactor lies on the ground its successor needs, and the builder with the order cleared it alone while the
    // others stood by (headless 12-30: 112 s from the order to the frame). Free constructors clear it together, the
    // advanced fusion's ground already while the turrets go up.
    IUnitTask@ clearTask;
    int clearFrame = 0, clears = 0;
    AIFloat3 ClearAt() {
        if (phase == FUSION) return fusTask is null || fusTask.IsDead() ? AIFloat3(-1.0f, 0.0f, -1.0f) : fusionAt;
        return ground;
    }
    IUnitTask@ ClearWork(CCircuitUnit@ u) {
        if (clearTask !is null && clearTask.IsDead()) @clearTask = null;
        if (clearTask !is null) return clearTask;
        const AIFloat3 at = ClearAt();
        CCircuitDef@ d = ai.GetCircuitDef(phase == FUSION ? FusionName() : AfusName());
        if (ai.frame < clearFrame || clears >= 3 || at.x < 0.0f || d is null || aiBuilderMgr.FindUnfinishedNear(at, 64.0f, d) !is null) return null;
        clearFrame = ai.frame + 20 * SECOND;   // ends at once on clear ground
        @clearTask = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::HIGH, at, 5000.0f, 120 * SECOND, 96.0f, false));
        if (clearTask !is null) ++clears;
        if (clearTask !is null) Log("clearing the " + d.GetName() + " ground at " + int(at.x) + "," + int(at.z));
        return clearTask;
    }
    // Two land T2 constructors wait at the advanced fusion's ground while its turrets go up: the block can close the way
    // to it (8v8 headless 12-31: all four stood north of the 16 turrets and never reached it in 180 s).
    array<Id> standBy;
    dictionary standMove;   // id -> frame of its last move order
    IUnitTask@ StandBy(CCircuitUnit@ u) {
        CCircuitDef@ d = ai.GetCircuitDef(AfusName());
        if (ground.x < 0.0f || d is null || u.circuitDef.IsAbleToFly() || !u.circuitDef.CanBuild(d)) return null;
        for (int i = int(standBy.length()) - 1; i >= 0; --i) if (ai.GetTeamUnit(standBy[i]) is null) standBy.removeAt(i);
        if (standBy.find(u.id) < 0) {
            if (standBy.length() >= 2) return null;
            standBy.insertLast(u.id);
            Log(u.circuitDef.GetName() + " " + u.id + " waits at the advanced fusion's ground, " + int(u.GetPos(ai.frame).distance2D(ground)) + " away");
        }
        // in the lane, where no turret pushes them off
        const float stand = AiMin(110.0f, 0.8f * u.circuitDef.GetBuildDistance());
        const AIFloat3 spot(ground.x + laneDir.x * stand, 0.0f, ground.z + laneDir.z * stand);
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Wait(2 * SECOND));
        int last = -100000;
        standMove.get("" + u.id, last);
        if (u.GetPos(ai.frame).distance2D(spot) > 48.0f && ai.frame - last >= 6 * SECOND) {
            standMove.set("" + u.id, ai.frame);
            u.CmdMoveTo(spot);
        }
        return t;
    }
    void ClearCrew() {   // up to 6 constructors with nothing to build
        if ((ai.frame / SECOND) % 3 != 0) return;
        if (clearTask is null && (ai.frame < clearFrame || clears >= 3)) return;
        const float r2 = Global::RoleSettings::Tech::ReactorRecoveryRadius * Global::RoleSettings::Tech::ReactorRecoveryRadius;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        array<CCircuitUnit@> free;
        int on = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.circuitDef.GetBuildSpeed() <= 0.0f || Layout::nano is null || !u.circuitDef.CanBuild(Layout::nano) && !u.circuitDef.CanBuild(ai.GetCircuitDef(FusionName()))
                || u.GetBuildProgress() < 1.0f || UnitHelpers::IsCommander(u.circuitDef) || Untouchable(u) || MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r2) continue;
            if (clearTask !is null && u.task is clearTask) { ++on; continue; }
            IBuilderTask@ b = cast<IBuilderTask>(u.task);
            if (HoldsOrder(u) || (b !is null && !b.IsDead() && (b.target !is null || b.buildDef !is null))) continue;
            free.insertLast(u);
        }
        for (uint i = 0; i < free.length() && on < 6; ++i, ++on) {
            IUnitTask@ t = ClearWork(free[i]);
            if (t is null) return;
            aiBuilderMgr.AssignTask(free[i], t);
        }
    }

    // The native order turns into help for an ally's same frame within 1000 elmos: the T2 constructors left for 3 minutes
    // with the 16 turrets standing (8v8 headless 12-31).
    void OwnFrame(IUnitTask@ t) {
        IBuilderTask@ b = cast<IBuilderTask>(t);
        if (b !is null) b.ownFrameOnly = true;
    }
    IUnitTask@ AfusWork(CCircuitUnit@ u) {
        CCircuitDef@ d = ai.GetCircuitDef(AfusName());
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        IUnitTask@ help = TechBuild::AssistNearestOf(u, AfusName());
        if (help !is null) return help;
        if (afusTask !is null && afusTask.IsDead()) { Log("the advanced fusion order ended without a frame"); @afusTask = null; afusSearch = ai.frame + 2 * SECOND; }
        if (afusTask !is null) return afusTask;   // everyone walks to it
        if (ai.frame < afusSearch) return null;
        TechBuild::LiftCapForRole(AfusName());
        if (!d.IsAvailable(ai.frame)) return null;
        string how = "lost slot";
        IUnitTask@ t = null;
        placing = true;
        const bool planned = groundSlot >= 0 && aiTerrainMgr.GetReservationState(groundSlot) == 0;
        const int slot = planned ? groundSlot : aiTerrainMgr.NextLostReservation(u, d, 8);
        if (planned) how = "beside its turrets";
        if (slot >= 0) {
            @t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::ENERGY, Task::Priority::HIGH, d, aiTerrainMgr.GetReservationPos(slot), 0.0f, true, 300 * SECOND));
            if (t !is null && !AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); @t = null; }
        }
        if (t is null && ground.x >= 0.0f && Layout::nano !is null) { how = "free ground beside its turrets"; @t = OrderFree(u, Task::BuildType::ENERGY, d, ground, 0.0f, 0.5f * Layout::nano.GetBuildDistance()); }
        if (t is null) { how = "layout"; @t = Layout::Place(Task::BuildType::ENERGY, Task::Priority::HIGH, d, 300 * SECOND, u); }
        if (t is null && ai.frame - phaseSince >= 10 * SECOND) {
            how = "free ground";
            if (afusAt.x >= 0.0f) @t = OrderFree(u, Task::BuildType::ENERGY, d, afusAt, 0.0f, 384.0f);
            if (t is null && fusionAt.x >= 0.0f) @t = OrderFree(u, Task::BuildType::ENERGY, d, fusionAt, 128.0f, 900.0f);
        }
        placing = false;
        if (t is null) { afusSearch = ai.frame + 5 * SECOND; return null; }
        @afusTask = t;
        OwnFrame(t);
        Builder::_SetEnergyBuildTask(t);
        IBuilderTask@ b = cast<IBuilderTask>(t);
        Log("advanced fusion ordered (" + how + ") by " + u.circuitDef.GetName() + " " + u.id + (b is null ? "" : " at " + int(b.GetBuildPos().x) + "," + int(b.GetBuildPos().z)));
        return t;
    }

    void CountTurrets() {
        CCircuitDef@ nano = Layout::nano;
        // Not the native build power there: that counts a gantry or a lab in reach as turrets too (headless 12-30:
        // 16 counted, 14 stood).
        turretsHere = 0;
        if (nano is null) return;
        const AIFloat3 at = Site();
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u !is null && u.circuitDef is nano && u.GetBuildProgress() >= 1.0f && u.GetPos(ai.frame).distance2D(at) <= nano.GetBuildDistance()) ++turretsHere;
        }
    }

    // While energy is starved a T2 constructor leaves any other frame under 80 % for the fusion (headless 12-30: the
    // only one left stood 12 minutes on a flak at +178 energy).
    bool LeavesFrame(CCircuitUnit@ u) {
        IBuilderTask@ b = cast<IBuilderTask>(u.task);
        if (!Starved() || b is null || b.IsDead() || HoldsOrder(u)) return false;
        return b.target is null || (b.target.GetBuildProgress() < 0.8f && b.target.circuitDef !is SolarDef() && !IsReactorOrPlant(b.target));
    }

    // T2 constructors near the base (T1 too for the plant, solars and the turret block), ahead of every other program (builder.as).
    IUnitTask@ Work(CCircuitUnit@ u) {
        if (phase == NONE || u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f) return null;   // still in its plant
        if (UnitHelpers::IsCommander(u.circuitDef)) return CommanderSolar(u) ? SolarWork(u) : null;
        if (clearTask !is null && u.task is clearTask && !clearTask.IsDead()) return clearTask;
        CCircuitDef@ fus = ai.GetCircuitDef(FusionName());
        if (fus is null || (!u.circuitDef.CanBuild(fus) && phase == AFUS)) return null;
        if (u.task !is null && (u.task.IsExternalControlled() || u.task.GetType() == int(Task::Type::PLAYER)
            || u.task.GetType() == int(Task::Type::RETREAT))) return null;
        const float r = Global::RoleSettings::Tech::ReactorRecoveryRadius;
        if (MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r * r) return null;
        if (!u.circuitDef.CanBuild(fus)) {
            // Native asks again the moment an order is assigned: its own order is the answer, or eco_recovery.as below
            // swaps it for a mex in the same frame (headless 12-30: three constructors never reached a solar).
            if (HoldsOrder(u)) return u.task;
            if (TechBuild::KeepCurrent(u) !is null && !LeavesFrame(u)) return null;
            if (phase == TURRETS) return BlockTurret(u);
            IUnitTask@ p = PlantWork(u);
            if (p is null) @p = SolarWork(u);
            return p !is null ? p : HelpPlant(u);
        }
        if (T1First()) {
            IUnitTask@ t1 = T1PlantWork(u);
            if (t1 !is null) return t1;
        }
        IBuilderTask@ cur = cast<IBuilderTask>(u.task);
        if (cur !is null && !cur.IsDead()) {
            if (cur.buildDef is fus) return u.task;                                                      // its fusion order
            if (cur.target !is null && cur.target.circuitDef is fus && cur.target.GetBuildProgress() < 1.0f) return u.task;   // helping it
        }
        IUnitTask@ keep = TechBuild::KeepCurrent(u);   // a started frame is finished first
        if (keep !is null && !LeavesFrame(u)) return keep;
        if (phase == AFUS) return AfusWork(u);
        if (phase == TURRETS) {   // it cannot build the turret itself
            CCircuitUnit@ f = Layout::nano is null ? null : aiBuilderMgr.FindUnfinishedNear(Site(), Layout::nano.GetBuildDistance(), Layout::nano);
            IUnitTask@ t1 = T1PlantWork(u);
            if (t1 !is null) return t1;
            IUnitTask@ clear = ClearWork(u);
            if (clear !is null) return clear;
            IUnitTask@ stand = StandBy(u);
            return stand !is null ? stand : HelpFrame(u, f);
        }
        if (TechBuild::FinishedOf(fus.GetName()) > 0) return null;   // it stands: Tick moves on within a second
        IUnitTask@ t = TechBuild::AssistNearestOf(u, fus.GetName());
        if (t !is null) { stuckSince = -1; return t; }
        // The order can lose its builder: it was made for a constructor still in its plant, which dropped it on the way
        // out (headless 12-30: no fusion in 12 minutes, four T2 constructors waited for that order).
        if (fusTask !is null && fusTask.IsDead()) @fusTask = null;
        if (fusTask !is null && fusTask.GetUnits().length() == 0) { stuckSince = -1; return fusTask; }
        if (fusTask !is null || aiBuilderMgr.GetUnfinishedCount(fus) > 0 || Pending(fus) == 0) pendingFrame = ai.frame;
        if (Pending(fus) > 0 && ai.frame - pendingFrame < 20 * SECOND) {   // ordered, its builder is on the way
            stuckSince = -1;
            return null;
        }
        TechBuild::LiftCapForRole(fus.GetName());
        // Not through BuildByLayout: a solar on order would turn this into help for the solar.
        if (fus.IsAvailable(ai.frame)) @t = Layout::Place(Task::BuildType::ENERGY, Task::Priority::HIGH, fus, 300 * SECOND, u);
        // The layout wants a standing turret beside it; the turrets come after the fusion.
        if (t is null && fus.IsAvailable(ai.frame) && ai.frame >= fusFreeRetry) {
            @t = OrderFree(u, Task::BuildType::ENERGY, fus, fusionAt.x >= 0.0f ? fusionAt : Layout::BaseCentre(), 0.0f, 900.0f);
            if (t is null) fusFreeRetry = ai.frame + 5 * SECOND;
        }
        if (t !is null) {
            Builder::_SetEnergyBuildTask(t);
            @fusTask = t;
            OwnFrame(t);
            stuckSince = -1;
            IBuilderTask@ b = cast<IBuilderTask>(t);
            if (b !is null) fusionAt = b.GetBuildPos();
            Log("fusion ordered by " + u.circuitDef.GetName() + " " + u.id + " at " + int(fusionAt.x) + "," + int(fusionAt.z));
            return t;
        }
        if (stuckSince < 0) stuckSince = ai.frame;
        return null;
    }
}
