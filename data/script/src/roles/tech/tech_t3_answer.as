// Owner 2026-12-31: TECH's answer to enemy T3.
//  1. An enemy non-heavy T3 (T3AnswerLight) seen before we own a gantry: the first gantry is due at
//     T3AnswerMetal metal/s and T3AnswerEnergy energy/s (both 10 s minimums) instead of its ordinary gate, without
//     its turret block, funding horizon or finished advanced fusion; no new advanced fusion is started until it stands
//     (one already under construction is finished). An ordinary gate that is already open stays open: never later.
//  2. That gantry builds the t3rush pair on any plan and each unit leaves at once, down the FRONT lane nearest the
//     last T3 seen (tech_rush_squad.as, BattleSquads::TrackLaneSeen).
//  3. Any enemy T3 (heavy too) seen with a gantry standing: a waiting rush squad leaves with T3AnswerMinEach of each
//     unit of its pair; the rest of the pair and its utility join it where it stands (tech_rush_squad.as).
// 1 Hz from Tech_EconomyUpdate: one pass over the ground contacts (a cached lookup by unit type each), only until the
// first gantry stands and while a rush squad still waits or fills. Sightings latch. Log [TECH][T3Answer].
#include "../../define.as"
#include "../../unit.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

namespace TechT3Answer {
    const int NOT_T3 = 0, LIGHT = 1, HEAVY = 2;
    array<int> kinds;            // by unit type id
    int lightFrame = -1;         // first enemy non-heavy T3 seen, -1 none
    int anyFrame = -1;           // first enemy T3 of any kind seen, -1 none
    int lastFrame = -1;          // the last sighting, and where
    AIFloat3 lastPos;
    string lastName = "";
    bool owned = false;          // a gantry of ours has stood
    bool rushed = false;         // ... after an enemy non-heavy T3 was seen: its units leave at once
    bool gateOpen = false, near = false, held = false;
    int nextLog = 0;

    bool Enabled() {
        return Global::AISettings::Role == AiRole::TECH && Global::RoleSettings::Tech::T3AnswerEnabled
            && TechGantryScale::Enabled();
    }
    // The first gantry is wanted now: an enemy non-heavy T3 was seen and none of ours has stood yet
    bool Active() { return lightFrame >= 0 && !owned && Enabled(); }
    // Both incomes reached: TechGantryScale / TechGantry order the first gantry on this alone
    bool GateOpen() { return gateOpen && Active(); }
    // GantryNanoPrebuildShare of both incomes: the gantry's turret block may go up ahead of it
    bool NearGate() { return near && Active(); }
    bool Rushed() { return rushed; }
    bool AnySeen() { return anyFrame >= 0; }
    // Losing every reactor comes first: TECH's reactor recovery builds fusion, turrets, then an advanced fusion, and holds new
    // gantries meanwhile, so this hold gives way to it (else each waits for the other). That change is not in this branch yet:
    // when the two are merged, return ReactorRecovery::Active() here.
    bool RecoveryFirst() { return false; }
    // No new advanced fusion until the gantry stands. Lifted while a due gantry finds no site for
    // T3AnswerAfusReleaseSeconds, so a base with no room for one is not left without reactors.
    bool HoldsAfus() { return held; }
    // The held reactors leave the energy half of the gate to plain fusions. A bank of floating energy hides that
    // need from the energy rows (they weigh the bank, the gate weighs the income), so the reactor builders ask here.
    bool EnergyShort() {
        return held && Economy::GetMinEnergyIncomeLast10s() < Global::RoleSettings::Tech::T3AnswerEnergy
            && Economy::GetMinMetalIncomeLast10s() >= Global::RoleSettings::Tech::T3AnswerFusionMetal
            && !TechChain::NukeRush();
    }
    // Rule t3answer.fusion: one fusion at a time; BuildByLayout sends a second builder to help the one going up
    IUnitTask@ FusionWork(CCircuitUnit@ u) {
        if (!EnergyShort() || u is null) return null;
        const string name = UnitHelpers::GetFusionNameForSide(Global::AISettings::Side);
        CCircuitDef@ d = ai.GetCircuitDef(name);
        if (d is null || !u.circuitDef.CanBuild(d)) return null;
        if (aiBuilderMgr.GetUnfinishedCount(d) > 0) return TechBuild::AssistNearestOf(u, name);
        TechBuild::LiftCapForRole(name);
        return TechBuild::BuildByLayout(u, name, Task::BuildType::ENERGY, true);
    }

    void Classify(const array<string> &in names, int kind) {
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null) continue;   // a faction the game does not load
            if (int(kinds.length()) <= d.id) kinds.resize(d.id + 1);
            kinds[d.id] = kind;
        }
    }
    int KindOf(int defId) {
        return defId >= 0 && defId < int(kinds.length()) ? kinds[defId] : NOT_T3;
    }
    bool GantryStands(CCircuitDef@ d) { return d !is null && d.count > aiBuilderMgr.GetUnfinishedCount(d); }

    // O(ground contacts). Of several in view the one nearest our start is remembered.
    void Scan() {
        const int n = aiBattle.GetGroundContactCount();
        float best = 1.0e30f;
        bool light = false;
        int seenDef = -1;
        for (int i = 0; i < n; ++i) {
            const int id = aiBattle.GetGroundContactDefId(i);
            const int kind = KindOf(id);
            if (kind == NOT_T3) continue;
            light = light || kind == LIGHT;
            const AIFloat3 p = aiBattle.GetGroundContactPos(i);
            const float d = p.SqDistance2D(Global::Map::StartPos);
            if (d < best) { best = d; lastPos = p; seenDef = id; }
        }
        if (seenDef < 0) return;
        lastFrame = ai.frame;
        CCircuitDef@ def = ai.GetCircuitDef(seenDef);
        lastName = def is null ? "?" : def.GetName();
        const string at = lastName + " at (" + int(lastPos.x) + ", " + int(lastPos.z) + ")";
        if (anyFrame < 0) {
            anyFrame = ai.frame;
            GenericHelpers::LogUtil("[TECH][T3Answer] first enemy T3 seen: " + at + ", our gantry " + (owned ? "stands" : "does not stand yet"), 1);
        }
        if (light && lightFrame < 0) {
            lightFrame = ai.frame;
            if (!owned) GenericHelpers::LogUtil("[TECH][T3Answer] enemy non-heavy T3 before our gantry (" + at + "): gantry at +"
                + int(Global::RoleSettings::Tech::T3AnswerMetal) + " metal and +" + int(Global::RoleSettings::Tech::T3AnswerEnergy)
                + " energy, new advanced fusions held; now +" + int(Economy::GetMinMetalIncomeLast10s()) + " and +"
                + int(Economy::GetMinEnergyIncomeLast10s()), 1);
        }
    }
    // An advanced fusion ordered but not begun when the hold starts is called off. Runs only while such an order is
    // out (normally one pass over our units, once).
    void DropUnbegunAfus() {
        CCircuitDef@ afus = ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(Global::AISettings::Side));
        if (afus is null || aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::ENERGY), afus) == 0) return;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.task is null || !u.circuitDef.IsMobile()) continue;
            IBuilderTask@ order = cast<IBuilderTask>(u.task);
            if (order is null || order.IsDead() || order.buildDef !is afus || order.target !is null) continue;
            GenericHelpers::LogUtil("[TECH][T3Answer] advanced fusion order of " + u.circuitDef.GetName() + " " + u.id + " called off before it began", 1);
            aiBuilderMgr.AbortTask(u.task);
            return;   // the unit list may be stale after the callbacks; another order waits for the next second
        }
    }

    void Tick() {
        if (!Enabled()) { gateOpen = near = held = false; return; }
        if (kinds.length() == 0) {
            Classify(Global::RoleSettings::Tech::T3AnswerLight, LIGHT);
            Classify(Global::RoleSettings::Tech::T3AnswerHeavy, HEAVY);
        }
        if (!owned && (GantryStands(ai.GetCircuitDef(UnitHelpers::GetLandGantryForSide(Global::AISettings::Side)))
            || GantryStands(TechGantryScale::waterDef))) {
            owned = true;
            rushed = lightFrame >= 0;
            if (rushed) GenericHelpers::LogUtil("[TECH][T3Answer] our gantry stands " + ((ai.frame - lightFrame) / SECOND)
                + " s after the sighting: its pair leaves unit by unit, advanced fusions resume", 1);
        }
        if (!owned || TechRushSquad::WantsSighting()) Scan();
        if (!Active()) { gateOpen = near = held = false; return; }
        const float mi = Economy::GetMinMetalIncomeLast10s(), ei = Economy::GetMinEnergyIncomeLast10s();
        const float wantM = Global::RoleSettings::Tech::T3AnswerMetal, wantE = Global::RoleSettings::Tech::T3AnswerEnergy;
        const float share = Global::RoleSettings::Tech::GantryNanoPrebuildShare;
        const bool window = Economy::IncomeWindowReady();
        const bool open = window && mi >= wantM && ei >= wantE;
        if (open && !gateOpen) GenericHelpers::LogUtil("[TECH][T3Answer] gate open " + ((ai.frame - lightFrame) / SECOND)
            + " s after the sighting: +" + int(mi) + " metal, +" + int(ei) + " energy", 1);
        gateOpen = open;
        near = window && share > 0.0f && mi >= share * wantM && ei >= share * wantE;
        const int release = Global::RoleSettings::Tech::T3AnswerAfusReleaseSeconds;
        const bool stuck = release > 0 && TechGantryCrew::DueFor(release);
        const bool hold = !stuck && !RecoveryFirst();
        if (held && stuck) GenericHelpers::LogUtil("[TECH][T3Answer] no gantry could be ordered for " + release
            + " s: advanced fusions resume meanwhile", 1);
        held = hold;
        if (held) DropUnbegunAfus();
        if (ai.frame >= nextLog) {
            nextLog = ai.frame + 30 * SECOND;
            GenericHelpers::LogUtil("[TECH][T3Answer] waiting for the gantry: +" + int(mi) + "/" + int(wantM) + " metal, +" + int(ei) + "/"
                + int(wantE) + " energy, have=" + TechGantryScale::have + " due=" + (TechGantryScale::Due() ? 1 : 0)
                + (TechChain::NukeRush() || TechChain::nukeFundingSilo >= 0 ? " blocked=nuke" : "") + (held ? "" : " afus=free"), 1);
        }
    }
    // INV-010: the pair of an answering gantry is admitted below the plan's combat gate
    bool Admits(CCircuitUnit@ product) {
        return rushed && product !is null && product.circuitDef !is null
            && TechRushSquad::rushNames.find(product.circuitDef.GetName()) >= 0;
    }
}
