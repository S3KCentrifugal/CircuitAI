// Owner 2026-11-24: the TECH t3rush opening's units (RoleTech::Tech_T3RushProduce: Razorback +
// Vanguard, Shiva + Catapult, Daedalus + Myrmidon, T3RushUnitCount in all from the gantries) form
// one native battle squad (behaviour.json "squad_formations" t3_rush, control/group/BattleSquads.h)
// instead of leaving one by one. On the first rush order the squad asks for its utility, 2 radar,
// 2 jammer, 2 flak of a T2 lab's type (systems/production/squad_utility.as: our lab, else an allied
// BARb's, since TECH reclaims its own T2 lab early). The squad holds at a rally off the gantry until
// every rush unit is out and the utility is in or its wait is over (an ally's: AllyEscortWaitSeconds
// after the last rush unit, owner 2026-12-30) or T3RushSquadGatherSeconds pass, then moves out as an artillery squad: assault mechs in front,
// utility in the middle, the long-range artillery at the back at its height-aware reach.
// Owner 2026-12-31 (enemy T3, roles/tech/tech_t3_answer.as): the gantry built against enemy T3 sends its first unit out at
// once down the lane of the last T3 seen, and any waiting squad leaves with T3AnswerMinEach of each unit of its pair once an
// enemy T3 was seen. Later units of the opening join the squad where it stands (join_radius: they do not pull it back); if it
// was destroyed by then, an answering gantry's next unit starts another.
// Settings: Global::RoleSettings::Tech::T3RushSquad*, T3Answer*. Log [TECH][RushSquad].
#include "../../define.as"
#include "../../unit.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

namespace TechRushSquad {
    int squad = -1;          // the held native squad, -1 none
    int started = -1;
    int deadline = -1;
    int expected = 0;        // rush units the hold waits for (less losses); utility: SquadUtility::Ready
    int admitted = 0;
    int allOut = -1;         // frame every rush unit still expected was out, -1 not yet
    array<int> members;
    array<string> rushNames;
    AIFloat3 rally;
    bool immediate = false;  // owner 2026-12-31: units leave as they come out, down the lane of the last enemy T3 seen
    int live = -1;           // the launched squad the rest of the opening still joins, -1 none
    int ordered = 0;         // rush units of the opening in all
    int made = 0;            // of those, out of the gantry so far (losses included)
    string tmpl;

    // Enemy T3 sightings still matter here: a squad waits, or its opening is not all out
    bool WantsSighting() { return squad >= 0 || live >= 0 || (immediate && made < ordered); }

    // Owner 2026-12-17 (Kolmogorov AI 8): a rush unit waiting at the rally for the rest (T3 unstick skips it). O(members).
    bool Holds(CCircuitUnit@ u) {
        return squad >= 0 && u !is null && members.find(u.id) >= 0;
    }

    bool Enabled() {
        return Global::RoleSettings::Tech::T3RushSquad && BattleSquads::Has("t3_rush");
    }

    // RoleTech::Tech_T3RushProduce, on the opening's first order. O(factories).
    // Owner 2026-12-12: Armada (Razorback + Vanguard) and Cortex (Shiva + Catapult) stand closer: screen
    // nearer the guns, utility between them (T3RushSquadCloseTemplate); Legion keeps t3_rush. O(1).
    string TemplateFor(const string &in side) {
        // owner 2026-12-12 later: Legion's Daedalus + Myrmidon get their own close template (with a screen leash)
        const string close = side == "legion" ? Global::RoleSettings::Tech::T3RushSquadCloseTemplateLegion
                                              : Global::RoleSettings::Tech::T3RushSquadCloseTemplate;
        if (close != "" && BattleSquads::Has(close)) return close;
        return "t3_rush";
    }

    void Begin(CCircuitUnit@ gantry, const array<string> &in pair, int total, const string &in side) {
        if (squad >= 0 || started >= 0 || !Enabled() || gantry is null) return;
        started = ai.frame;
        deadline = ai.frame + AiMax(60, Global::RoleSettings::Tech::T3RushSquadGatherSeconds) * SECOND;
        rally = BattleSquads::RallyFrom(gantry.GetPos(ai.frame), Global::RoleSettings::Tech::T3RushSquadRallyOffset);
        immediate = TechT3Answer::Rushed();
        tmpl = TemplateFor(side);
        if (immediate) {
            const string lane = side == "legion" ? Global::RoleSettings::Tech::T3AnswerTemplateLegion : Global::RoleSettings::Tech::T3AnswerTemplate;
            if (BattleSquads::Has(lane)) tmpl = lane;
        }
        squad = aiMilitaryMgr.BattleSquadCreate(tmpl, "t3 rush", rally);
        if (squad < 0) return;
        rushNames = pair;
        expected = total;
        ordered = total;
        allOut = -1;
        GenericHelpers::LogUtil("[TECH][RushSquad] battle squad " + squad + " (" + tmpl + ") holds at (" + int(rally.x) + ", " + int(rally.z)
            + ") for " + total + " rush units; " + (immediate ? "against enemy T3: each leaves at once" : "deadline " + (deadline / SECOND) + " s"), 1);
        // owner 2026-11-29: its radar, jammer and flak: our T2 lab, else an allied one (systems/production/squad_utility.as)
        SquadUtility::Request(squad, rally, false, "[TECH][RushSquad] t3 rush");
    }

    // Military UnitAdded: a rush unit from a gantry made since the start (utility: SquadUtility).
    void UnitAdded(CCircuitUnit@ unit) {
        if ((squad < 0 && live < 0 && !(immediate && made < ordered)) || unit is null || unit.circuitDef is null
            || unit.GetProductionFrame() < started) return;
        if (members.find(unit.id) >= 0) return;
        const string n = unit.circuitDef.GetName();
        bool mine = false;
        if (rushNames.find(n) >= 0) {
            CCircuitUnit@ p = ai.GetTeamUnit(unit.GetProducerId());
            mine = p !is null && p.circuitDef !is null && UnitHelpers::IsGantryLab(p.circuitDef.GetName());
        }
        if (!mine) return;
        if (squad < 0) {
            if (live >= 0 && aiMilitaryMgr.BattleSquadSize(live) >= 0) {
                ++made;
                const bool joins = aiMilitaryMgr.BattleSquadAdd(live, unit);
                GenericHelpers::LogUtil("[TECH][RushSquad] " + n + " " + unit.id + " (" + made + "/" + ordered + ") "
                    + (joins ? "joins" : "was refused by") + " squad " + live + " where it stands", 1);
                if (made >= ordered) live = -1;
                return;
            }
            live = -1;
            if (!immediate) return;   // an ordinary rush squad is gone: its last units take ordinary work, as before
            squad = aiMilitaryMgr.BattleSquadCreate(tmpl, "t3 answer", rally);
            if (squad < 0) return;
            members.resize(0); admitted = 0; allOut = -1;
            expected = ordered - made;
            deadline = ai.frame + AiMax(60, Global::RoleSettings::Tech::T3RushSquadGatherSeconds) * SECOND;
        }
        if (!aiMilitaryMgr.BattleSquadAdd(squad, unit)) return;
        members.insertLast(unit.id);
        ++admitted; ++made;
        GenericHelpers::LogUtil("[TECH][RushSquad] held " + admitted + "/" + expected + " " + n + " " + unit.id, 1);
    }

    void UnitRemoved(CCircuitUnit@ unit) {
        if (squad < 0 || unit is null) return;
        const int k = members.find(unit.id);
        if (k < 0) return;
        members.removeAt(uint(k));
        expected = AiMax(0, expected - 1);
        --admitted;
    }

    // Owner 2026-12-31: T3AnswerMinEach of each unit of the pair wait here. O(members), only once an enemy T3 was seen.
    bool PairReady() {
        for (uint k = 0; k < rushNames.length(); ++k) {
            int n = 0;
            for (uint i = 0; i < members.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(members[i]);
                if (u !is null && u.circuitDef !is null && u.circuitDef.GetName() == rushNames[k]) ++n;
            }
            if (n < Global::RoleSettings::Tech::T3AnswerMinEach) return false;
        }
        return rushNames.length() > 0;
    }

    // AiUpdate: launch once full or at the deadline. O(1).
    void Update() {
        if (squad < 0) return;
        const int alive = aiMilitaryMgr.BattleSquadSize(squad);
        if (alive < 0) { squad = -1; return; }
        // owner 2026-11-29: full = every rush unit out (members: rush units only) and the utility in or its wait over
        const bool allIn = members.length() > 0 && int(members.length()) >= expected;
        if (!allIn) allOut = -1;
        else if (allOut < 0) allOut = ai.frame;
        // owner 2026-12-30 (Carrot Mountains: the ten stood 2 min for an ally's utility that never came)
        const bool full = allIn && SquadUtility::Ready(squad);
        const bool allyLate = !full && SquadUtility::AllyWaitOver(squad, allOut);
        const bool atOnce = immediate && members.length() > 0;
        const bool early = !atOnce && !full && !allyLate && TechT3Answer::Enabled() && TechT3Answer::AnySeen() && PairReady();
        if (!full && !allyLate && !atOnce && !early && ai.frame < deadline) return;
        if (alive <= 0) {
            aiMilitaryMgr.BattleSquadRelease(squad);
            GenericHelpers::LogUtil("[TECH][RushSquad] deadline with no unit out: no squad", 1);
            squad = -1;
            return;
        }
        aiMilitaryMgr.BattleSquadLaunch(squad);
        if (atOnce) {
            BattleSquads::TrackLaneSeen(squad, rally, TechT3Answer::lastPos);
            BattleSquads::LeadByAnchor(squad);
            GenericHelpers::LogUtil("[TECH][RushSquad] battle squad " + squad + " leaves at once with " + alive + " unit(s), " + made + "/" + ordered
                + " out, against " + TechT3Answer::lastName + " last seen " + ((ai.frame - TechT3Answer::lastFrame) / SECOND) + " s ago", 1);
            live = made < ordered ? squad : -1;
            squad = -1;
            return;
        }
        BattleSquads::Track(squad, rally);
        BattleSquads::LeadByAnchor(squad);   // owner 2026-12-17: lane progress from the squad, not a straggler
        // Owner 2026-12-17 (headless Kolmogorov: a rush squad's lane check swapped it to a lane it joined by land
        // 3,000 elmos back toward its own base): the rush squad keeps the lane it launched on.
        BattleSquads::KeepLane(squad);
        // Owner 2026-12-21 (Kolmogorov): its vehicles leave as their own heavy squad when the hills make their land route far
        // longer than the walkers' climb (BattleSquads::CheckSplit).
        BattleSquads::SplitByMove(squad);
        GenericHelpers::LogUtil("[TECH][RushSquad] battle squad " + squad + " moves out with " + alive + " unit(s) after "
            + ((ai.frame - started) / SECOND) + " s (" + (full ? "rush units out" : allyLate ? "ally utility wait over, " + ((ai.frame - allOut) / SECOND) + " s after the last rush unit"
            : early ? "enemy T3 seen, " + made + "/" + ordered + " rush units out, the rest join it" : "deadline, " + expected + " rush expected") + ", "
            + SquadUtility::Waiting(squad) + " utility still coming)", 1);
        if (early && made < ordered) live = squad;
        squad = -1;
    }

    void Load() { squad = -1; live = -1; immediate = false; }
}
