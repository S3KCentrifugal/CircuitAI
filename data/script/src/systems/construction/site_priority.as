// Site priority (owner, 2026-12-18): for TECH, after 2 gantries stand and the metal income holds
// 600/s (10 s minimum), the lolcannon site clearing takes priority over future gantry sites until
// a lolcannon stands; the same for the second LRPC block.
#include "../../define.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

/******************************************************************************

SITE PRIORITY

Played (Hellas Basin 12-17, TECH AI 8): its only clearable lolcannon sites lay on
the ground of its second Experimental Gantry, planned at 0:30 and ordered at
22:13; the clearing lease (ReserveClearingZone) was refused for our own layout
zone ("existing plans kept") and no lolcannon went up in two hours.

The gate (IsOn, per beneficiary: LOL the lolcannon program until our first
lolcannon stands, LRPC the LRPC block program from block 2 on, until the last
wanted block stands) holds while Global::SitePriority::Enabled, we are TECH, MinGantries of
our own gantries stand finished (counted every 5 s over Factory::factoryList)
and Economy::GetMinMetalIncomeLast10s() >= MinMetalIncome.

While it holds, LolCannon::PickClear / LrpcBlock::PickClear may yield (Yield)
the ground of our gantry clusters that have not started
(TechFactories::Unstarted: no gantry frame or live order, no turret ordered or
framed) where it overlaps the candidate site: TechFactories::ReleaseClusterGround
frees their slot, turret group, exit lane and envelope and leaves them held plans
with no ground, so PlanAhead places them elsewhere. Started clusters, standing
gantries and other AIs' plans are never touched. At most MaxYieldsPerSearch per
search and MaxYieldsPerProgram per beneficiary.

Each yielded ground goes on the keep-out list (at most KeepOutMax rectangles):
TechFactories::Plan steps a gantry candidate around it (KeptOut), so the plan
does not return before the clearing lease takes the ground. The list empties for
a beneficiary that stands, and KeepOutLingerSeconds after its gate went off.

Owner 2026-12-27, the third gantry (played Nuclear Winter Bar, TECH AI 8: PlanAhead keeps
PlannedFactoryClustersPerTier (2) future gantry sites, so the moment the first gantry's cluster
opened at 24:33 it held ground for a third one, ahead of the first LRPC
search (one gantry standing and 500 metal/s) and the lolcannon's (600)): the LRPC blocks and the
first lolcannon come first. While one of them is still to come (Holding), TechFactories::PlanAhead
holds ground for at most ThirdGantryAfter (2) gantries in all, and TechGantryScale neither orders
nor prebuilds a further one. A program that finds no site for ThirdGantrySearchSeconds (or one that
has a site and starts no cannon for as long) stops holding, and the whole hold ends ThirdGantryMaxHoldSeconds
past the third gantry's own income gate, so a map with no site for them still gets the gantry. A
third gantry already started is never stopped. Owner 2026-12-28: the LRPC blocks are four now (two
forward ones in the third gantry's place, LrpcBlock::ForwardBlocks), so that gantry comes after them.

Log [SitePriority]: on / off (with why), every yield, the keep-out list emptied.

Cost: Tick O(1) a second plus O(factories) every 5 s; Yield O(clusters) per
candidate, only in PickClear (no free site); KeptOut O(KeepOutMax) per gantry
candidate in Plan. No per-frame or per-unit work.

******************************************************************************/
namespace SitePriority {
    const int LOL = 0, LRPC = 1;
    const array<string> NAMES = { "lolcannon", "the next LRPC block" };

    void Log(const string &in s) { GenericHelpers::LogUtil("[SitePriority] " + s, 1); }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + ", " + int(p.z) + ")"; }

    bool Tech() { return Global::AISettings::Role == AiRole::TECH; }

    // ---------------------------------------------------------------- the gate

    int gantries = 0, nextCount = 0;
    // Our own finished gantries, counted at most every 5 s over the factory list (O(factories)).
    // A gantry that dies leaves the list at once (AiUnitRemoved): the next count drops.
    int Gantries()
    {
        if (ai.frame < nextCount) return gantries;
        nextCount = ai.frame + 5 * SECOND;
        int n = 0;
        for (uint i = 0; i < Factory::factoryList.length(); ++i) {
            CCircuitUnit@ f = Factory::factoryList[i];
            if (!ai.IsOwnedUnit(f) || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            if (UnitHelpers::IsGantryLab(f.circuitDef.GetName())) ++n;
        }
        gantries = n;
        return n;
    }

    // The beneficiary stands (its priority is over for good)
    bool Done(int who)
    {
        if (who == LOL) return LolCannon::Built() >= 1;
        return LrpcBlock::blocksDone >= LrpcBlock::BlocksWanted();
    }
    // The beneficiary is the one this rule speaks for now (LRPC: block 2 is the next block)
    bool Wanted(int who)
    {
        if (who == LOL) return Global::SitePriority::Lolcannon && LolCannon::Enabled() && LolCannon::RoleMay();
        return Global::SitePriority::LrpcSecond && LrpcBlock::On() && LrpcBlock::blocksDone >= 1;
    }
    // "" when the gate holds for who, else why not. O(1) (the gantry count is cached).
    string Why(int who)
    {
        if (!Global::SitePriority::Enabled) return "disabled";
        if (!Tech()) return "not TECH";
        if (!Wanted(who)) return "not wanted";
        if (Done(who)) return NAMES[who] + " stands";
        const int g = Gantries();
        if (g < Global::SitePriority::MinGantries) return g + "/" + Global::SitePriority::MinGantries + " gantries stand";
        const float m = Economy::GetMinMetalIncomeLast10s();
        if (!Economy::IncomeWindowReady() || m < Global::SitePriority::MinMetalIncome)
            return "metal 10 s min " + int(m) + " < " + int(Global::SitePriority::MinMetalIncome);
        return "";
    }
    bool IsOn(int who) { return Why(who).length() == 0; }

    // ---------------------------------------------------------------- the keep-out list

    array<AIFloat3> koLo, koHi;
    array<int> koWho;
    array<bool> wasOn = { false, false };
    array<int> offSince = { -1, -1 };    // the frame the gate last went off, -1 while on / never on
    array<int> yields = { 0, 0 };        // per beneficiary, until it stands
    int searchYields = 0;

    void AddKeepOut(const AIFloat3 &in lo, const AIFloat3 &in hi, int who)
    {
        const int cap = AiMax(1, Global::SitePriority::KeepOutMax);
        while (int(koLo.length()) >= cap) { koLo.removeAt(0); koHi.removeAt(0); koWho.removeAt(0); }
        koLo.insertLast(lo); koHi.insertLast(hi); koWho.insertLast(who);
    }
    void DropKeepOut(int who, const string &in why)
    {
        int n = 0;
        for (int i = int(koLo.length()) - 1; i >= 0; --i) {
            if (koWho[i] != who) continue;
            koLo.removeAt(i); koHi.removeAt(i); koWho.removeAt(i);
            ++n;
        }
        if (n > 0) Log("keep-out list for " + NAMES[who] + " emptied (" + n + " rectangle(s)): " + why);
    }
    // A gantry candidate whose ground (centre c, half sizes hx / hz) overlaps a yielded site. O(KeepOutMax).
    bool KeptOut(const AIFloat3 &in c, float hx, float hz)
    {
        for (uint i = 0; i < koLo.length(); ++i)
            if (c.x + hx > koLo[i].x && c.x - hx < koHi[i].x && c.z + hz > koLo[i].z && c.z - hz < koHi[i].z) return true;
        return false;
    }

    // Economy AiUpdateEconomy, once a second (manager/economy.as): the on / off lines and the keep-out lifetime
    int nextTick = 0;
    void Tick()
    {
        if (!Global::SitePriority::Enabled || !Tech() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        TickThird();
        for (int who = LOL; who <= LRPC; ++who) {
            const string why = Why(who);
            const bool on = why.length() == 0;
            if (on && !wasOn[who])
                Log("on: " + Gantries() + " gantries stand, metal 10 s min " + int(Economy::GetMinMetalIncomeLast10s()) + " >= "
                    + int(Global::SitePriority::MinMetalIncome) + "; " + NAMES[who] + " outranks future gantry sites");
            else if (!on && wasOn[who]) Log("off for " + NAMES[who] + ": " + why);
            if (on) offSince[who] = -1;
            else if (wasOn[who]) offSince[who] = ai.frame;
            wasOn[who] = on;
            if (Done(who)) DropKeepOut(who, NAMES[who] + " stands");
            else if (!on && offSince[who] >= 0 && ai.frame - offSince[who] >= Global::SitePriority::KeepOutLingerSeconds * SECOND)
                DropKeepOut(who, "the gate is off " + Global::SitePriority::KeepOutLingerSeconds + " s (" + why + ")");
        }
    }

    // ---------------------------------------------------------------- the third gantry (owner 2026-12-27)

    array<int> searched = { 0, 0 };      // seconds without a site since its gate opened, per beneficiary
    array<bool> gaveWay = { false, false };
    array<bool> wasUnder = { false, false };
    int thirdHeld = 0;                   // seconds the third gantry was held past its own income gate
    bool thirdExpired = false;
    string thirdWhy = "";                // what holds it, "" nothing
    string thirdLogged = "";
    int nextThirdLog = 0;

    bool Coming(int who)
    {
        if (who == LOL) return LolCannon::Enabled() && LolCannon::RoleMay() && LolCannon::Built() < 1 && LolCannon::Gun() !is null;
        return LrpcBlock::StillWanted();
    }
    bool Underway(int who) { return who == LOL ? LolCannon::Underway() : LrpcBlock::Underway(); }
    bool IncomeOpen(int who) { return who == LOL ? LolCannon::IncomeOpen() : (Gantries() >= 1 && LrpcBlock::IncomeOpen()); }
    string ThirdName(int who)
    {
        return who == LOL ? "the lolcannon" : "the LRPC blocks (" + LrpcBlock::blocksDone + " of " + LrpcBlock::BlocksWanted() + " stand)";
    }

    // Public: the LRPC blocks or the lolcannon still come before a third gantry
    bool Holding() { return thirdWhy.length() > 0; }
    // Public (TechGantryScale): with `have` gantries standing or ordered the next one waits. A third cluster
    // that is already open (its turrets or gantry started) goes on. O(clusters).
    bool HoldsNext(int have)
    {
        return Holding() && have >= Global::SitePriority::ThirdGantryAfter && OpenClusters() <= Global::SitePriority::ThirdGantryAfter;
    }
    // Public (TechFactories::PlanAhead): no ground for a further gantry. O(clusters).
    bool HoldsGround()
    {
        if (!Holding()) return false;
        int planned = 0;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i)
            if (TechFactories::clusters[i].tier >= 3 && TechFactories::clusters[i].ahead && TechFactories::clusters[i].labRes >= 0) ++planned;
        return AiMax(OpenClusters(), TechGantryScale::have) + planned >= Global::SitePriority::ThirdGantryAfter;
    }
    int OpenClusters()
    {
        int n = 0;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i)
            if (TechFactories::clusters[i].tier >= 3 && !TechFactories::clusters[i].ahead && TechFactories::clusters[i].labRes >= 0) ++n;
        return n;
    }

    // Once a second (Tick): O(1) but for the cached gantry count
    void TickThird()
    {
        if (!Global::SitePriority::ThirdGantryHold) { thirdWhy = ""; return; }
        const bool due = TechGantryScale::NextWouldBeDue() && TechGantryScale::have >= Global::SitePriority::ThirdGantryAfter;
        string why = "";
        for (int who = LRPC; who >= LOL; --who) {
            if (!Coming(who)) continue;
            string how;
            const bool under = Underway(who);
            // a program whose cannon does not start (no T2 constructor, crews held at home by enemy air) does not
            // hold for ever either
            const bool stuck = under && (who == LOL ? LolCannon::GunNotBegun() : LrpcBlock::GunsNotBegun());
            if (under && (!stuck || !wasUnder[who])) { searched[who] = 0; gaveWay[who] = false; }
            wasUnder[who] = under;
            if (under && !stuck) how = "under way";
            // owner 2026-12-28: the forward blocks waiting for the lolcannon are not searching yet
            else if (who == LRPC && LrpcBlock::WaitsForLolCannon()) how = "after the lolcannon";
            else {
                if (due || under || IncomeOpen(who)) ++searched[who];
                if (searched[who] >= Global::SitePriority::ThirdGantrySearchSeconds) {
                    if (!gaveWay[who]) {
                        gaveWay[who] = true;
                        Log("third gantry: " + ThirdName(who) + " " + (under ? "started no cannon in " : "found no site in ") + searched[who] + " s and no longer holds it");
                    }
                    continue;
                }
                how = under ? (who == LOL ? "its cannon not started" : "its cannons not started") : (searched[who] > 0 ? "no site yet" : "waiting for income");
            }
            why += (why.length() > 0 ? " and " : "") + ThirdName(who) + ", " + how;
        }
        if (due && why.length() > 0 && !thirdExpired) {
            ++thirdHeld;
            if (Global::SitePriority::ThirdGantryMaxHoldSeconds > 0 && thirdHeld >= Global::SitePriority::ThirdGantryMaxHoldSeconds) {
                thirdExpired = true;
                Log("third gantry: held " + thirdHeld + " s past its income gate, the hold ends (" + why + ")");
            }
        }
        if (thirdExpired) why = "";
        thirdWhy = why;
        if (why != thirdLogged || (due && why.length() > 0 && ai.frame >= nextThirdLog)) {
            thirdLogged = why;
            nextThirdLog = ai.frame + 60 * SECOND;
            if (why.length() == 0) Log("third gantry: nothing holds it" + (thirdHeld > 0 ? " (it waited " + thirdHeld + " s)" : ""));
            else Log("third gantry waits for " + why + (due ? "; due, held " + thirdHeld + " s" : ""));
        }
    }

    // ---------------------------------------------------------------- the yield

    // A site search begins (LolCannon::PickClear, LrpcBlock::PickClear)
    void NewSearch() { searchYields = 0; }

    // The candidate site (centre c, half sizes hx / hz) for who was refused for reserved ground: with the gate on,
    // our unstarted gantry clusters whose ground overlaps it give it up (TechFactories::ReleaseClusterGround), up to
    // MaxYieldsPerSearch this search and MaxYieldsPerProgram for who. Returns how many yielded (0: none, the
    // candidate stays refused). Called with no task dispatch between the release and the caller's re-test. O(clusters).
    int Yield(int who, const AIFloat3 &in c, float hx, float hz)
    {
        if (!IsOn(who)) return 0;
        int n = 0;
        // why nothing yielded (logged once per search): our clusters overlapping the site and why each stays
        string stays = "";
        int overl = 0;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            if (searchYields >= Global::SitePriority::MaxYieldsPerSearch || yields[who] >= Global::SitePriority::MaxYieldsPerProgram) break;
            TechFactories::Cluster@ k = TechFactories::clusters[i];
            if (k is null || k.labRes < 0) continue;
            AIFloat3 lo, hi;
            TechFactories::ClusterGround(k, lo, hi);
            if (c.x + hx <= lo.x || c.x - hx >= hi.x || c.z + hz <= lo.z || c.z - hz >= hi.z) continue;
            ++overl;
            if (!TechFactories::Unstarted(k)) {
                if (overl <= 3) stays += " " + k.defName + " slot=" + k.labRes + " at " + At(k.pos) + " (tier " + k.tier
                    + (k.built || k.labSeen ? ", standing" : (k.started ? ", started" : (k.ahead ? ", held, not unstarted" : ", planned, not unstarted"))) + ")";
                continue;
            }
            const AIFloat3 at = k.pos;
            const int slot = k.labRes;
            const string def = k.defName;
            TechFactories::ReleaseClusterGround(k, "site priority: yield unstarted");
            AddKeepOut(lo, hi, who);
            ++searchYields; ++yields[who]; ++n;
            Log("yield " + def + " cluster slot=" + slot + " at " + At(at) + " for " + NAMES[who] + " site " + At(c) + " ("
                + yields[who] + "/" + Global::SitePriority::MaxYieldsPerProgram + " for it)");
        }
        if (lastNoYield != ai.frame) { lastNoYield = ai.frame; noYieldLogs = 0; }
        if (n == 0 && searchYields == 0 && noYieldLogs++ < 3) {
            Log("no gantry plan of ours yields for " + NAMES[who] + " site " + At(c) + ": " + overl + " of our "
                + TechFactories::clusters.length() + " factory clusters overlap it" + (stays.length() > 0 ? ":" + stays : "")
                + (yields[who] >= Global::SitePriority::MaxYieldsPerProgram ? " (yield cap reached)" : ""));
        }
        return n;
    }
    int lastNoYield = -1, noYieldLogs = 0;   // the no-yield line: at most 3 sites per search
}  // namespace SitePriority
