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
//   the base build or help the fusion; no advanced fusion starts; past ReactorRecoveryFusionTurrets in
//   reach of the fusion no new turret is ordered while it goes up.
// Phase 2 TURRETS: the fusion stands. T1 constructors (the only ones that build this turret) put up
//   ReactorRecoveryTurretHands turrets at a time in reach of the lost advanced fusion's ground, on the layout's
//   slots, else on free ground there, until ReactorRecoveryTurrets stand or ReactorRecoveryTurretSeconds passed.
//   Headless 12-30: asking only T2 constructors, the step ended after 20 s with 1 to 5 turrets in all games.
// Phase 3 AFUS: this system orders the advanced fusion itself and keeps the order staffed: a lost slot, the
//   layout's next site, else free ground in reach of the turrets. Headless 12-30: with two advanced fusions
//   lost the ordinary growth had no order standing for four minutes on a full metal bank.
//
// Cost: Tick reads four unit counts once a second. The native build power query (one walk of our units)
// runs once a second only during a recovery. Destroyed is O(1).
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
    IUnitTask@ PlantWork(CCircuitUnit@ u) {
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
            || Economy::GetMinEnergyIncomeLast10s() < Global::RoleSettings::Tech::ReactorRecoveryPlantEnergyIncome) return null;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            if (i > 0 && landBuilder && ai.frame >= labNoSite) continue;   // the bot lab costs 12,000 energy less
            TechBuild::LiftCapForRole(names[i]);
            if (!d.IsAvailable(ai.frame)) { if (i == 0) labNoSite = ai.frame + 60 * SECOND; continue; }
            @plantTask = Layout::OrderFactory(d, 300 * SECOND, true);
            // the layout has no factory site without a standing turret (headless 12-30: all turrets lost, the last
            // constructor built solars for 14 minutes)
            if (plantTask is null) @plantTask = OrderFree(u, Task::BuildType::FACTORY, d, Layout::BaseCentre(), 128.0f, 1100.0f);
            if (plantTask is null) { if (i == 0) labNoSite = ai.frame + 60 * SECOND; continue; }
            Log("no T2 constructor left: " + names[i] + " ordered at home by " + u.circuitDef.GetName() + " " + u.id);
            return plantTask;
        }
        plantRetry = ai.frame + 10 * SECOND;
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
        if (u.task is plantTask || u.task is afusTask || HoldsTurretOrder(u)) return true;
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
    IUnitTask@ SolarWork(CCircuitUnit@ u) {
        CCircuitDef@ d = SolarDef();
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        IBuilderTask@ cur = cast<IBuilderTask>(u.task);
        if (cur !is null && !cur.IsDead() && cur.buildDef is d) return u.task;
        if ((!EnergyUnder(Global::RoleSettings::Tech::ReactorRecoverySolarEnergyIncome) && !Dry()) || ai.frame < solarRetry
            || solarHands >= Global::RoleSettings::Tech::ReactorRecoverySolars) return null;
        for (int i = int(solarTasks.length()) - 1; i >= 0; --i) {
            if (solarTasks[i] is null || solarTasks[i].IsDead()) { solarTasks.removeAt(i); continue; }
            if (solarTasks[i].GetUnits().length() == 0) { ++solarHands; return solarTasks[i]; }   // its slot stays claimed until the order ends
        }
        if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        if (!d.IsAvailable(ai.frame)) return null;
        IUnitTask@ t = Layout::Place(Task::BuildType::ENERGY, Task::Priority::HIGH, d, 120 * SECOND, u);
        if (t is null) @t = OrderFree(u, Task::BuildType::ENERGY, d, u.GetPos(ai.frame), 96.0f, 1200.0f);   // the layout has no site
        if (t is null) solarRetry = ai.frame + 5 * SECOND; else { ++solarHands; solarTasks.insertLast(t); }
        return t;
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
        if (ai.frame - statusFrame >= 30 * SECOND) {
            statusFrame = ai.frame;
            Log("status: constructors " + cons + " (" + kept + " on a frame) | T2 plant " + (HasT2Builder() ? "not needed" : PlantStands() ? "stands" : plantTask is null || plantTask.IsDead() ? "not ordered" : "ordered")
                + " frames " + PlantFrames() + " | on solars " + solarHands + " | lowest energy of 10 s +" + int(Economy::GetMinEnergyIncomeLast10s())
                + " | turrets " + turretsHere);
        }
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
    // The metal and energy go to the T2 plant, then the fusion: no new turret once enough stand in its reach.
    // Without a T2 constructor any turrets on the map count: headless 12-30, 47 new turrets (150,000 energy) went up
    // while the first T2 constructor (11,000) waited 9 minutes in its plant.
    bool HoldsTurrets() {
        if (NeedsT2Builder() && Layout::nano !is null
            && TechBuild::FinishedOf(Layout::nano.GetName()) >= Global::RoleSettings::Tech::ReactorRecoveryFusionTurrets) return true;
        return phase == FUSION && turretsHere >= Global::RoleSettings::Tech::ReactorRecoveryFusionTurrets
            && (Pending(ai.GetCircuitDef(FusionName())) > 0 || PlantFrames() > 0);
    }

    void Destroyed(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null || u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f) return;
        const string n = u.circuitDef.GetName();
        if (n == AfusName()) afusAt = u.GetPos(ai.frame);
        else if (n == FusionName()) fusionAt = u.GetPos(ai.frame);
    }

    AIFloat3 Site() {
        if (phase == FUSION && fusionAt.x >= 0.0f) return fusionAt;
        if (phase == AFUS && afusTask !is null && !afusTask.IsDead()) {
            IBuilderTask@ b = cast<IBuilderTask>(afusTask);
            if (b !is null) return b.GetBuildPos();
        }
        if (afusAt.x >= 0.0f) return afusAt;
        return fusionAt.x >= 0.0f ? fusionAt : Layout::BaseCentre();
    }

    void Enter(int next, const string &in why) {
        if (phase == NONE) since = ai.frame;
        phase = next; phaseSince = ai.frame; turretSlotFrame = ai.frame; stuckSince = -1; turretsHere = 0; plantFreeFrame = ai.frame;
        pendingFrame = ai.frame;
        Log(why);
    }

    // An advanced fusion frame already past the setting's share is finished instead of starting over.
    bool AfusNearlyUp(CCircuitDef@ afus) {
        if (afus is null || aiBuilderMgr.GetUnfinishedCount(afus) <= 0) return false;
        CCircuitUnit@ f = aiBuilderMgr.FindUnfinishedNear(Layout::BaseCentre(), Global::RoleSettings::Tech::ChainAssistRadius, afus);
        return f !is null && f.GetBuildProgress() >= Global::RoleSettings::Tech::ReactorRecoveryKeepAfusShare;
    }

    void Tick() {
        if (!On() || ai.frame < lastTick + SECOND) return;
        lastTick = ai.frame;
        const int fusions = TechBuild::FinishedOf(FusionName()), afuses = TechBuild::FinishedOf(AfusName());
        if (fusions + afuses > 0) stoodBefore = true;
        if (afuses > 0) {
            if (phase != NONE) { phase = NONE; Log("an advanced fusion stands: over after " + (ai.frame - since) / SECOND + " s"); }
            return;
        }
        if (fusions == 0) {
            if (phase == FUSION) {
                CountTurrets();
                Recruit();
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
            return;
        }
        if (phase == FUSION) Enter(TURRETS, "the fusion stands after " + (ai.frame - since) / SECOND + " s: turret block next");
        if (phase == AFUS) {
            if (ai.frame - phaseSince >= Global::RoleSettings::Tech::ReactorRecoveryAfusSeconds * SECOND
                && aiBuilderMgr.GetUnfinishedCount(ai.GetCircuitDef(AfusName())) == 0) {
                if (afusTask !is null && !afusTask.IsDead()) aiBuilderMgr.AbortTask(afusTask);
                phase = NONE;
                Log("no advanced fusion frame after " + Global::RoleSettings::Tech::ReactorRecoveryAfusSeconds + " s: left to the ordinary growth");
            }
            return;
        }
        if (phase != TURRETS) return;
        CountTurrets();
        string done;
        if (turretsHere >= Global::RoleSettings::Tech::ReactorRecoveryTurrets) done = "the turret block stands";
        else if (ai.frame - phaseSince >= Global::RoleSettings::Tech::ReactorRecoveryTurretSeconds * SECOND) done = "turret time is up";
        else if (ai.frame - turretSlotFrame >= Global::RoleSettings::Tech::ReactorRecoverySlotSeconds * SECOND) done = "no turret slot in reach";
        if (done.length() == 0) { TurretCrew(); return; }
        const int have = turretsHere;
        Enter(AFUS, done + " (" + have + " in reach): advanced fusion next, " + (ai.frame - since) / SECOND + " s after the loss");
    }

    // ---- the turret block and the advanced fusion ----
    array<IUnitTask@> turretTasks;
    IUnitTask@ afusTask;
    IUnitTask@ fusTask;      // the fusion order of this system
    int pendingFrame = 0;    // the last frame no foreign fusion order without a frame was in the way
    int freeRetry = 0, afusSearch = 0;
    int TurretOrders() {
        for (int i = int(turretTasks.length()) - 1; i >= 0; --i)
            if (turretTasks[i] is null || turretTasks[i].IsDead()) turretTasks.removeAt(i);
        return int(turretTasks.length());
    }
    // Free ground for `d` nearest `at`, on rings from `from` to `to` elmos. At most 8 rings of 12 places.
    IUnitTask@ OrderFree(CCircuitUnit@ u, Task::BuildType type, CCircuitDef@ d, const AIFloat3 &in at, float from, float to) {
        for (int ring = 0; ring < 8; ++ring) {
            const float rad = from + (to - from) * float(ring) / 7.0f;
            for (int k = 0; k < 12; ++k) {
                const float a = 6.2831853f * (float(k) + 0.5f * float(ring % 2)) / 12.0f;
                AIFloat3 p(at.x + cos(a) * rad, 0.0f, at.z + sin(a) * rad);
                if (p.x < 64.0f || p.z < 64.0f || p.x > float(aiTerrainMgr.GetTerrainWidth()) - 64.0f || p.z > float(aiTerrainMgr.GetTerrainHeight()) - 64.0f) continue;
                p = aiTerrainMgr.CanonicalBuildPosition(d, p, 0);
                if (!aiTerrainMgr.CanReserveBuilding(d, p, 0) || !aiTerrainMgr.CanReachAtSafe(u, p, u.circuitDef.GetBuildDistance())) continue;
                int rejection = 0;
                IUnitTask@ t = aiBuilderMgr.EnqueueReserved(type == Task::BuildType::FACTORY
                    ? TaskB::Factory(Task::Priority::NOW, d, p, null, 0.0f, false, true, 300 * SECOND)
                    : TaskB::Common(type, Task::Priority::HIGH, d, p, 0.0f, true, 200 * SECOND), 0, rejection);
                if (t !is null) { Log(d.GetName() + " on free ground at " + int(p.x) + "," + int(p.z) + " by " + u.circuitDef.GetName() + " " + u.id); return t; }
            }
        }
        if (ai.frame >= freeLog) { freeLog = ai.frame + 30 * SECOND; Log("no free ground for " + d.GetName() + " within " + int(to) + " of " + int(at.x) + "," + int(at.z)); }
        return null;
    }
    int freeLog = 0;
    int TurretSlot(CCircuitUnit@ u, const AIFloat3 &in at) {
        const float reach = Layout::nano.GetBuildDistance();
        array<int> groups = {Layout::nanoGroup, Layout::fwdGroup};
        for (uint i = 0; i < Layout::overflowSupportGroups.length(); ++i) groups.insertLast(Layout::overflowSupportGroups[i]);
        for (uint i = 0; i < groups.length(); ++i) {
            const int s = SupportSites::Nearest(u, Layout::nano, groups[i], at);
            if (s >= 0 && aiTerrainMgr.GetReservationPos(s).distance2D(at) <= reach) return s;
        }
        return -1;
    }
    IUnitTask@ BlockTurret(CCircuitUnit@ u) {
        CCircuitDef@ nano = Layout::nano;
        if (nano is null || !u.circuitDef.CanBuild(nano) || !nano.IsAvailable(ai.frame)) return null;
        for (int i = TurretOrders() - 1; i >= 0; --i)
            if (turretTasks[i] is u.task || turretTasks[i].GetUnits().length() == 0) return turretTasks[i];
        if (int(turretTasks.length()) >= AiMin(Global::RoleSettings::Tech::ReactorRecoveryTurretHands, Global::RoleSettings::Tech::ReactorRecoveryTurrets - turretsHere)) return null;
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
            if (t is null) freeRetry = ai.frame + 5 * SECOND;
        }
        if (t !is null) { turretTasks.insertLast(t); turretSlotFrame = ai.frame; }
        return t;
    }
    // Every 3 s: the nearest T1 constructors without a started frame go to the block.
    void TurretCrew() {
        if (TurretOrders() > 0) turretSlotFrame = ai.frame;
        if (ai.frame < recruitFrame || Layout::nano is null) return;
        recruitFrame = ai.frame + 3 * SECOND;
        const float r2 = Global::RoleSettings::Tech::ReactorRecoveryRadius * Global::RoleSettings::Tech::ReactorRecoveryRadius;
        const AIFloat3 at = Site();
        array<Id>@ ids = ai.GetOwnedUnitIds();
        array<CCircuitUnit@> crew;
        array<float> dist;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.IsMobile() || u.GetBuildProgress() < 1.0f || UnitHelpers::IsCommander(u.circuitDef) || !u.circuitDef.CanBuild(Layout::nano)
                || Untouchable(u) || HoldsTurretOrder(u) || TechBuild::KeepCurrent(u) !is null || MapHelpers::SqDist(u.GetPos(ai.frame), Global::Map::StartPos) > r2) continue;
            const float d = MapHelpers::SqDist(u.GetPos(ai.frame), at);
            uint k = 0;
            while (k < dist.length() && dist[k] <= d) ++k;
            dist.insertAt(k, d); crew.insertAt(k, u);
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
        const int slot = aiTerrainMgr.NextLostReservation(u, d, 8);
        if (slot >= 0) {
            @t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::ENERGY, Task::Priority::HIGH, d, aiTerrainMgr.GetReservationPos(slot), 0.0f, true, 300 * SECOND));
            if (t !is null && !AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); @t = null; }
        }
        if (t is null) { how = "layout"; @t = Layout::Place(Task::BuildType::ENERGY, Task::Priority::HIGH, d, 300 * SECOND, u); }
        if (t is null && ai.frame - phaseSince >= 10 * SECOND) {
            how = "free ground";
            if (afusAt.x >= 0.0f) @t = OrderFree(u, Task::BuildType::ENERGY, d, afusAt, 0.0f, 384.0f);
            if (t is null && fusionAt.x >= 0.0f) @t = OrderFree(u, Task::BuildType::ENERGY, d, fusionAt, 128.0f, 900.0f);
        }
        placing = false;
        if (t is null) { afusSearch = ai.frame + 5 * SECOND; return null; }
        @afusTask = t;
        Builder::_SetEnergyBuildTask(t);
        IBuilderTask@ b = cast<IBuilderTask>(t);
        Log("advanced fusion ordered (" + how + ") by " + u.circuitDef.GetName() + " " + u.id + (b is null ? "" : " at " + int(b.GetBuildPos().x) + "," + int(b.GetBuildPos().z)));
        return t;
    }

    void CountTurrets() {
        CCircuitDef@ nano = Layout::nano;
        if (nano is null || nano.GetBuildSpeed() <= 0.0f) { turretsHere = 0; return; }
        turretsHere = int(aiBuilderMgr.GetStaticBuildPowerNear(Site(), nano.GetBuildDistance()) / nano.GetBuildSpeed() + 0.5f);
    }

    IUnitTask@ TurretWork(CCircuitUnit@ u) {
        if (Layout::nano is null || !u.circuitDef.CanBuild(Layout::nano)) return null;
        Layout::PrepareEconomySupport(Site(), u);
        return Layout::EconomySupport(u);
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
            return p !is null ? p : SolarWork(u);
        }
        IBuilderTask@ cur = cast<IBuilderTask>(u.task);
        if (cur !is null && !cur.IsDead()) {
            if (cur.buildDef is fus) return u.task;                                                      // its fusion order
            if (cur.target !is null && cur.target.circuitDef is fus && cur.target.GetBuildProgress() < 1.0f) return u.task;   // helping it
        }
        IUnitTask@ keep = TechBuild::KeepCurrent(u);   // a started frame is finished first
        if (keep !is null && !LeavesFrame(u)) return keep;
        if (phase == AFUS) return AfusWork(u);
        if (phase == TURRETS) return Layout::nano is null ? null : TechBuild::AssistNearestOf(u, Layout::nano.GetName());   // it cannot build the turret itself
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
            return turretsHere < Global::RoleSettings::Tech::ReactorRecoveryFusionTurrets ? TurretWork(u) : null;
        }
        TechBuild::LiftCapForRole(fus.GetName());
        // Not through BuildByLayout: a solar on order would turn this into help for the solar.
        if (fus.IsAvailable(ai.frame)) @t = Layout::Place(Task::BuildType::ENERGY, Task::Priority::HIGH, fus, 300 * SECOND, u);
        if (t !is null) {
            Builder::_SetEnergyBuildTask(t);
            @fusTask = t;
            stuckSince = -1;
            IBuilderTask@ b = cast<IBuilderTask>(t);
            if (b !is null) fusionAt = b.GetBuildPos();
            Log("fusion ordered by " + u.circuitDef.GetName() + " " + u.id + " at " + int(fusionAt.x) + "," + int(fusionAt.z));
            return t;
        }
        if (stuckSince < 0) stuckSince = ai.frame;
        return Layout::EconomySupport(u);   // the site waits for its first turret
    }
}
