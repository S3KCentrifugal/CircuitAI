// Owner 2026-12-24: lane siege response. Settings: settings/shared/lane_siege.as.
#include "../../define.as"
#include "../../unit.as"
#include "../../task.as"
#include "../../global.as"
#include "../../settings/shared/lane_siege.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/spatial/map_helpers.as"
#include "../../helpers/units/unit_helpers.as"
#include "../world/lanes.as"

/******************************************************************************

LANE SIEGE RESPONSE

Owner 2026-12-24: "a special commander + static defense + army response from
the most impacted lane where a beamer/twinguard/dragon's jaw is added to the
defense (out of range of enemy porc & units) and an amputator/gauntlet/agitator
is added slightly behind it, but in range of enemy porc or units or commander.
[...] more circumspect about staying out of range until they attack beyond
them, and when the new amputator/gauntlet/agitator is made, staying back to
guard them."

Evidence (Moonshine Run 2026-12-18): a commander and one constructor put up two
Beamers 1,900 elmos from an edge FRONT's start at 4:40-5:10. Until 13:30 the
AIs lost about 28,000 metal of units within 1,500 elmos of them and killed
about 5,000; the two FRONTs beside it earned 12-30 metal/s, so one Gauntlet
(1,250) cost a minute or two of income and outranges every tower there.

  forts    owner, same day: "a response for after the commander intercept
           and/or brush guard trigger, and specifically for when there are
           found to be static being built by the attacking forces of any kind
           (light laser towers, anti-air, construction turrets)". Every
           ScanSeconds each AI groups the enemy structures its ally team knows
           (seen or ghost, frames too) over half way to us; a group is a fort
           once one stands within TriggerRadius of a called site. Only finished
           land guns (or 20 s after first seen) hold the army back.
  answer   the FRONT nearest the fort by land route (Responders order), or the
           next one after NextLaneSeconds without an answer. A T1 constructor
           builds the turret at the first spot outside every known gun's true
           reach on the line to our start, then the gun behind it with the
           fort inside RangeShare of its true range. Our commander and another
           constructor help on the frame; labs start no new fighters while the
           gun is a frame and the bank is empty (SaveMaxSeconds at most).
  hold     army units of every AI inside a fort's reach walk back out: to the
           guard point where one stands, else toward their own start. Enemies
           past their porc's reach are fought as always. The reserve, Brush
           Guard and Intercept are held natively (BattleSquads FortStandOff).
           Not held: scouts, heavies, attack battle squads (they plan their
           own reach), and an army BreakRatio times the fort (its AI tells the
           allies).
  guard    from the gun's order on, the lane reserve's post is the gun, its
           share of the army GuardShare, and free fighters near it join.

Cost: forts O(P^2) for P forward porc every ScanSeconds; hold O(U x P) for U
army units within HoldScan of a fort, once a second; site search O(S x P) for
S <= 400 candidates, once per order. Orders: one move per held unit a second.

******************************************************************************/
namespace LaneSiege {
    const string MSG = "LSIEGE";

    class Fort {
        array<AIFloat3> pos; array<CCircuitDef@> def;      // its finished land guns (reach, army hold)
        array<AIFloat3> all; array<CCircuitDef@> allDef;   // every structure, frames too (what our gun shoots at)
        AIFloat3 push(-1.0f, 0.0f, -1.0f);                 // the site of the call it belongs to
        float metal = 0.0f, armed = 0.0f, share = 0.0f, hostile = 0.0f, beyond = 0.0f;   // beyond: hostile units out past its reach toward us
        AIFloat3 front;                     // its structure deepest on our side
        bool commander = false;
        bool opens = false;                 // it has more than metal extractors
        bool breaking = false;
    }
    class Trigger { string key; AIFloat3 site; int frame = 0; }    // a Commander Intercept, dive or Brush Guard call
    class Known { AIFloat3 pos, push; string key; int first = 0, seen = 0, breakUntil = -1, told = -100000; }          // fort age and break state across scans
    class Answer { int team = -1, frame = 0, stage = 0; AIFloat3 fort, guard; }      // an ally's (or our) answer

    array<Fort@> forts;
    array<Known@> known;
    array<Trigger@> triggers;
    array<Answer@> answers;
    array<AIFloat3> gunPos; array<CCircuitDef@> gunDef;    // every known enemy land gun (site clearance; unfinished too)
    array<int> comId, comSeen; array<AIFloat3> comPos;
    array<int> army;

    int lastTick = -100000, lastScan = -100000, lastLog = -100000, lastSend = -100000, lastWhy = -100000;
    int stage = 0;               // 0 none, 1 turret, 2 gun, 3 guard
    AIFloat3 fortAt, turretAt, gunAt;
    int turretId = -1, gunId = -1, builderId = -1, frameId = -1;
    int orderFrame = 0, orderWalk = 0, frameSince = -1, nextTry = 0, tries = 0, goneSince = -1;
    array<AIFloat3> badSites;        // native found no room at these: not chosen again in this answer (at most 16)
    int setback = 0;                 // frames shot down and sites enemy units came to in this answer: each moves the next turret back by SetBack
    IUnitTask@ order;
    array<int> helperIds; array<IUnitTask@> helperTasks;
    int held = 0, answered = 0, savedAsks = 0, launchHolds = 0;
    dictionary heldUnits;
    string whyText;
    bool published = false;

    void Log(const string &in s) { GenericHelpers::LogUtil("[LaneSiege] " + s, 1); }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + "," + int(p.z) + ")"; }
    float Dist(const AIFloat3 &in a, const AIFloat3 &in b) { return sqrt(MapHelpers::SqDist(a, b)); }
    bool Builds() { return Global::LaneSiege::Enabled && Global::AISettings::Role == AiRole::FRONT; }

    // ---------------- forts ----------------
    float Nearest(const AIFloat3 &in p, const array<AIFloat3> &in l)
    {
        float best = 1e30f;
        for (uint i = 0; i < l.length(); ++i) best = AiMin(best, MapHelpers::SqDist(p, l[i]));
        return sqrt(best);
    }

    void Commanders()
    {
        const int n = aiBattle.GetGroundContactCount();
        for (int i = 0; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || !d.IsRoleAny(Unit::Role::COMM.mask)) continue;
            const int id = aiBattle.GetGroundContactId(i);
            int k = comId.find(id);
            if (k < 0) { comId.insertLast(id); comSeen.insertLast(0); comPos.insertLast(AIFloat3()); k = int(comId.length()) - 1; }
            comSeen[k] = ai.frame; comPos[k] = aiBattle.GetGroundContactPos(i);
        }
        for (int k = int(comId.length()) - 1; k >= 0; --k)
            if (ai.frame - comSeen[k] > Global::LaneSiege::CommanderSeconds * SECOND) { comId.removeAt(k); comSeen.removeAt(k); comPos.removeAt(k); }
    }

    Known@ KnownAt(const AIFloat3 &in p)
    {
        for (uint i = 0; i < known.length(); ++i)
            if (MapHelpers::SqDist(known[i].pos, p) <= 900.0f * 900.0f) return known[i];
        return null;
    }

    // DefensiveGroups::Handle: a call by any ally. Own operations refresh theirs each scan.
    void Triggered(const string &in key, const AIFloat3 &in site)
    {
        for (uint i = 0; i < triggers.length(); ++i) if (triggers[i].key == key) { triggers[i].site = site; triggers[i].frame = ai.frame; return; }
        Trigger@ t = Trigger(); t.key = key; t.site = site; t.frame = ai.frame;
        triggers.insertLast(t);
    }
    Trigger@ TriggerAt(Fort@ f)
    {
        Trigger@ best = null; float bestSq = Global::LaneSiege::TriggerRadius * Global::LaneSiege::TriggerRadius;
        for (uint t = 0; t < triggers.length(); ++t) for (uint i = 0; i < f.all.length(); ++i) {
            const float sq = MapHelpers::SqDist(f.all[i], triggers[t].site);
            if (sq <= bestSq) { bestSq = sq; @best = triggers[t]; }
        }
        return best;
    }

    void Scan()
    {
        lastScan = ai.frame;
        forts.resize(0); gunPos.resize(0); gunDef.resize(0);
        Commanders();
        for (uint i = 0; i < DefensiveGroups::operations.length(); ++i)
            Triggered(DefensiveGroups::operations[i].key, DefensiveGroups::operations[i].site);
        for (int i = int(triggers.length()) - 1; i >= 0; --i)
            if (ai.frame - triggers[i].frame > Global::LaneSiege::TriggerSeconds * SECOND) triggers.removeAt(uint(i));
        const array<AIFloat3> ours = Lanes::AllyStarts(), theirs = Lanes::EnemyStarts();
        array<float>@ porc = aiMilitaryMgr.EnemyStatics(Global::LaneSiege::PorcMaxRange);
        if (porc is null || ours.length() == 0 || theirs.length() == 0) return;
        array<AIFloat3> spot; array<CCircuitDef@> spotDef; array<bool> gun;
        array<int> pick; array<float> shares;
        for (uint i = 0; i + 6 < porc.length(); i += 7) {
            CCircuitDef@ d = ai.GetCircuitDef(int(porc[i + 1]));
            if (d is null) continue;
            const AIFloat3 p(porc[i + 2], 0.0f, porc[i + 3]);
            const bool armed = porc[i + 6] > 0.5f;
            if (armed) { gunPos.insertLast(p); gunDef.insertLast(d); }
            if (d.costM < Global::LaneSiege::StaticMinMetal || pick.length() >= 96) continue;
            const float a = Nearest(p, ours), b = Nearest(p, theirs);
            const float s = b / AiMax(1.0f, a + b);
            if (s < Global::LaneSiege::FortMinShare) continue;
            spot.insertLast(p); spotDef.insertLast(d); gun.insertLast(armed && porc[i + 5] > 0.5f);
            pick.insertLast(int(spot.length()) - 1); shares.insertLast(s);
        }
        const float r2 = Global::LaneSiege::FortRadius * Global::LaneSiege::FortRadius;
        while (int(forts.length()) < Global::LaneSiege::FortMax && pick.length() > 0) {
            uint seed = 0;
            for (uint i = 1; i < pick.length(); ++i) if (shares[i] > shares[seed]) seed = i;
            Fort@ f = Fort();
            f.front = spot[pick[seed]]; f.share = shares[seed];
            for (int i = int(pick.length()) - 1; i >= 0; --i) {
                const AIFloat3 p = spot[pick[i]];
                if (MapHelpers::SqDist(p, f.front) > r2) continue;
                CCircuitDef@ d = spotDef[pick[i]];
                f.all.insertLast(p); f.allDef.insertLast(d); f.metal += d.costM;
                if (Global::LaneSiege::NotAlone.find(d.GetName()) < 0) f.opens = true;
                if (gun[pick[i]]) { f.pos.insertLast(p); f.def.insertLast(d); f.armed += d.costM; }
                pick.removeAt(uint(i)); shares.removeAt(uint(i));
            }
            const float cr = Global::LaneSiege::CommanderRadius;
            for (uint c = 0; c < comPos.length(); ++c) if (MapHelpers::SqDist(comPos[c], f.front) <= cr * cr) f.commander = true;
            Known@ k = KnownAt(f.front);
            // it takes a call to open it; after that it stays one while a structure stands there
            Trigger@ t = TriggerAt(f);
            if (k is null) {
                if (t is null || !f.opens) continue;
                @k = Known(); k.first = ai.frame; k.key = t.key; known.insertLast(k);
                string names;
                for (uint i = 0; i < f.allDef.length() && i < 6; ++i) names += (i > 0 ? "," : "") + f.allDef[i].GetName();
                Log("enemy fort at " + At(f.front) + " after " + t.key + ": " + names + " statics=" + f.all.length() + " guns=" + f.pos.length()
                    + " metal=" + int(f.metal) + " commander=" + (f.commander ? 1 : 0) + " share=" + int(f.share * 100.0f) + "%");
            }
            if (t !is null) k.push = t.site;
            f.push = k.push;
            k.pos = f.front; k.seen = ai.frame;
            forts.insertLast(f);
        }
        for (int i = int(known.length()) - 1; i >= 0; --i) if (ai.frame - known[i].seen > 60 * SECOND) known.removeAt(uint(i));
        for (int i = int(answers.length()) - 1; i >= 0; --i) if (ai.frame - answers[i].frame > 15 * SECOND) answers.removeAt(uint(i));
        // the armed units standing at each fort (seen or radar-identified)
        const int n = aiBattle.GetGroundContactCount();
        for (int i = 0; i < n && forts.length() > 0; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || !d.IsMobile() || d.GetMaxRange() <= 0.0f || d.IsRoleAny(Unit::Role::COMM.mask)) continue;
            const AIFloat3 p = aiBattle.GetGroundContactPos(i);
            for (uint f = 0; f < forts.length(); ++f)
                if (MapHelpers::SqDist(p, forts[f].front) <= 1200.0f * 1200.0f) {
                    forts[f].hostile += d.costM;
                    if (!Covers(forts[f], p, 0.0f) && Nearest(p, theirs) > Nearest(forts[f].front, theirs)) forts[f].beyond += d.costM;
                    break;
                }
        }
    }

    // Inside a gun of this fort: its true (height-aware) reach + margin.
    bool Covers(Fort@ f, const AIFloat3 &in p, float margin)
    {
        for (uint i = 0; i < f.pos.length(); ++i) {
            const float flat = f.def[i].GetMaxRange();
            const float sq = MapHelpers::SqDist(p, f.pos[i]);
            if (sq > (1.5f * flat + margin) * (1.5f * flat + margin)) continue;
            const float r = aiBattle.EffectiveRange(f.def[i], f.pos[i], p) + margin;
            if (sq < r * r) return true;
        }
        return false;
    }
    // Elmos outside the nearest known enemy gun's true reach (< 0 inside).
    float Clear(const AIFloat3 &in p)
    {
        float clear = 1e6f;
        for (uint i = 0; i < gunPos.length(); ++i) {
            const float d = Dist(p, gunPos[i]);
            if (d - 1.5f * gunDef[i].GetMaxRange() > clear) continue;
            clear = AiMin(clear, d - aiBattle.EffectiveRange(gunDef[i], gunPos[i], p));
        }
        return clear;
    }

    // ---------------- answers ----------------
    Answer@ AnswerAt(const AIFloat3 &in p)
    {
        for (uint i = 0; i < answers.length(); ++i) if (MapHelpers::SqDist(answers[i].fort, p) <= 1100.0f * 1100.0f) return answers[i];
        return null;
    }
    void Note(int team, const AIFloat3 &in fort, const AIFloat3 &in guard, int st)
    {
        for (uint i = 0; i < answers.length(); ++i) if (answers[i].team == team) { answers.removeAt(i); break; }
        if (st <= 0) return;
        Answer@ a = Answer();
        a.team = team; a.frame = ai.frame; a.fort = fort; a.guard = guard; a.stage = st;
        answers.insertLast(a);
    }
    void Send()
    {
        lastSend = ai.frame;
        Note(ai.teamId, fortAt, gunAt, stage);
        AiSendMessage(MSG + "|" + int(fortAt.x) + "|" + int(fortAt.z) + "|" + int(gunAt.x) + "|" + int(gunAt.z) + "|" + stage);
    }
    bool Handle(const string &in msg, int from)
    {
        if (msg.findFirst(MSG + "|") != 0) return false;
        const array<string>@ p = msg.split("|");
        if (p.length() == 4 && p[1] == "break") {
            Known@ k = KnownAt(AIFloat3(parseFloat(p[2]), 0.0f, parseFloat(p[3])));
            if (k !is null) k.breakUntil = ai.frame + Global::LaneSiege::BreakSeconds * SECOND;
        } else if (p.length() == 6) Note(from, AIFloat3(parseFloat(p[1]), 0.0f, parseFloat(p[2])), AIFloat3(parseFloat(p[3]), 0.0f, parseFloat(p[4])), parseInt(p[5]));
        return true;
    }

    // The fort this AI answers: we are its nearest lane, or the next one when nobody answered in NextLaneSeconds.
    Fort@ Mine()
    {
        Fort@ best = null;
        for (uint i = 0; i < forts.length(); ++i) {
            Fort@ f = forts[i];
            Answer@ a = AnswerAt(f.front);
            if (a !is null && a.team != ai.teamId) continue;
            Known@ k = KnownAt(f.front);
            const AIFloat3 site(float(int(f.front.x)), 0.0f, float(int(f.front.z)));
            const array<int> seats = DefensiveGroups::Responders(site, false, Global::LaneSiege::Lanes);
            const int rank = seats.find(ai.teamId);
            if (rank < 0 || k is null || ai.frame - k.first < rank * Global::LaneSiege::NextLaneSeconds * SECOND) continue;
            if (best is null || f.share > best.share) @best = f;
        }
        return best;
    }

    // ---------------- sites ----------------
    bool UnitsReach(const AIFloat3 &in p)
    {
        const float m = Global::LaneSiege::UnitMargin;
        const int n = aiBattle.GetGroundContactCount();
        for (int i = 0; i < n; ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null || !d.IsMobile()) continue;
            const float r = d.GetMaxRange();
            if (r <= 0.0f || r > 1800.0f) continue;
            if (MapHelpers::SqDist(p, aiBattle.GetGroundContactPos(i)) < (r + m) * (r + m)) return true;
        }
        return false;
    }
    bool OnMap(const AIFloat3 &in p)
    {
        return p.x >= 96.0f && p.z >= 96.0f && p.x <= float(AiTerrainWidth()) - 96.0f && p.z <= float(AiTerrainHeight()) - 96.0f;
    }
    bool Buildable(CCircuitDef@ d, CCircuitUnit@ u, const AIFloat3 &in p)
    {
        for (uint i = 0; i < badSites.length(); ++i) if (MapHelpers::SqDist(p, badSites[i]) < 150.0f * 150.0f) return false;
        return OnMap(p) && aiTerrainMgr.CanUpgradeTerrain(d, p) && !aiTerrainMgr.IsAllyLayoutBlocked(d, p, 0)
            && aiTerrainMgr.CanReachAt(u, p, u.circuitDef.GetBuildDistance());
    }
    // Structure metal a gun at p has inside RangeShare of its true range (the deepest counts double), + the push.
    float Bite(CCircuitDef@ gun, const AIFloat3 &in p, Fort@ f)
    {
        float m = 0.0f;
        for (uint i = 0; i < f.all.length(); ++i) {
            const float r = aiBattle.EffectiveRange(gun, p, f.all[i]) * Global::LaneSiege::RangeShare;
            if (MapHelpers::SqDist(p, f.all[i]) > r * r) continue;
            m += f.allDef[i].costM * (MapHelpers::SqDist(f.all[i], f.front) < 1.0f ? 2.0f : 1.0f);
        }
        if (m > 0.0f && f.push.x >= 0.0f) {      // and over the push itself
            const float r = aiBattle.EffectiveRange(gun, p, f.push) * Global::LaneSiege::RangeShare;
            if (MapHelpers::SqDist(p, f.push) <= r * r) m += Global::LaneSiege::PushWeight;
        }
        return m;
    }
    // The turret: the spot nearest the fort outside every known gun's reach by TurretMargin (minus the build shake),
    // from which a gun GunBehind further back still reaches the fort. x < 0: none.
    AIFloat3 TurretSite(CCircuitDef@ d, CCircuitDef@ gun, CCircuitUnit@ u, Fort@ f, string &out why)
    {
        AIFloat3 best(-1.0f, 0.0f, -1.0f);
        const AIFloat3 home = Global::Map::StartPos;
        const float len = Dist(f.front, home);
        if (len < 300.0f) { why = "fort at our start"; return best; }
        const float hx = (home.x - f.front.x) / len, hz = (home.z - f.front.z) / len;
        float bestScore = -1e30f;
        int inReach = 0, units = 0, noRoom = 0, noBite = 0;
        const float from = Global::LaneSiege::TurretMinDist, to = AiMin(len, from + Global::LaneSiege::SearchDepth + 400.0f);
        for (float along = from; along <= to; along += 64.0f) {
            for (float across = -Global::LaneSiege::SideMax; across <= Global::LaneSiege::SideMax + 1.0f; across += 105.0f) {
                const AIFloat3 p(f.front.x + hx * along - hz * across, 0.0f, f.front.z + hz * along + hx * across);
                if (!OnMap(p)) continue;
                const float clear = Clear(p) - Global::LaneSiege::Shake;
                if (clear < Global::LaneSiege::TurretMargin + setback * Global::LaneSiege::SetBack) { ++inReach; continue; }
                const float score = -AiMin(clear, 1000.0f) - 0.35f * abs(across);   // as far forward as it is safe
                if (score <= bestScore) continue;
                const AIFloat3 rear(p.x + hx * Global::LaneSiege::GunBehind, 0.0f, p.z + hz * Global::LaneSiege::GunBehind);
                if (Bite(gun, rear, f) <= 0.0f) { ++noBite; continue; }
                if (UnitsReach(p)) { ++units; continue; }
                if (!Buildable(d, u, p)) { ++noRoom; continue; }
                bestScore = score; best = p;
            }
        }
        if (best.x < 0.0f) why = "no turret site (in reach of guns " + inReach + ", of units " + units + ", no room " + noRoom + ", gun out of range " + noBite + ")";
        return best;
    }
    AIFloat3 GunSite(CCircuitDef@ gun, CCircuitUnit@ u, Fort@ f, const AIFloat3 &in turret, string &out why)
    {
        AIFloat3 best(-1.0f, 0.0f, -1.0f);
        const AIFloat3 home = Global::Map::StartPos;
        const float len = AiMax(1.0f, Dist(f.front, home));
        const float hx = (home.x - f.front.x) / len, hz = (home.z - f.front.z) / len;
        float bestScore = -1e30f;
        int inReach = 0, units = 0, noRoom = 0, noBite = 0;
        for (float along = Global::LaneSiege::GunBehind; along <= Global::LaneSiege::GunBehindMax; along += 48.0f) {
            for (float across = -240.0f; across <= 241.0f; across += 60.0f) {
                const AIFloat3 p(turret.x + hx * along - hz * across, 0.0f, turret.z + hz * along + hx * across);
                if (!OnMap(p)) continue;
                const float clear = Clear(p) - Global::LaneSiege::Shake;
                if (clear < Global::LaneSiege::GunMargin) { ++inReach; continue; }
                const float bite = Bite(gun, p, f);
                if (bite <= 0.0f) { ++noBite; continue; }
                const float score = bite - 0.6f * along - 0.3f * abs(across) + 0.3f * AiMin(clear, 500.0f);
                if (score <= bestScore) continue;
                if (UnitsReach(p)) { ++units; continue; }
                if (!Buildable(gun, u, p)) { ++noRoom; continue; }
                bestScore = score; best = p;
            }
        }
        if (best.x < 0.0f) why = "no gun site (in reach of guns " + inReach + ", of units " + units + ", no room " + noRoom + ", out of range " + noBite + ")";
        return best;
    }

    // ---------------- builders ----------------
    CCircuitDef@ Pick(const array<string> &in names, CCircuitUnit@ u)
    {
        const string side = UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ other = null;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d is null || !u.circuitDef.CanBuild(d)) continue;
            if (UnitHelpers::GetSideForUnitName(names[i]) == side) return d;
            if (other is null) @other = d;
        }
        return other;
    }
    // The straight walk stays outside every known gun's reach until TurretMargin before `to` (a fort or a site).
    bool LegClear(const AIFloat3 &in from, const AIFloat3 &in to)
    {
        if (Clear(from) < Global::LaneSiege::UnitMargin) return false;
        const float len = Dist(from, to);
        for (float s = 250.0f; s < len; s += 250.0f) {
            const AIFloat3 p(from.x + (to.x - from.x) * s / len, 0.0f, from.z + (to.z - from.z) * s / len);
            if (MapHelpers::SqDist(p, to) < 1000.0f * 1000.0f) return true;
            if (Clear(p) < 0.0f) return false;
        }
        return true;
    }
    // Our T1 constructor nearest `to` that can build `names`: the base seat only when no other is free.
    CCircuitUnit@ Builder(const array<string> &in names, const AIFloat3 &in to, int skip)
    {
        array<Id>@ ids = ai.GetOwnedUnitIds();
        CCircuitUnit@ best = null; float bestCost = 1e30f;
        if (ids is null) return best;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef is null || u.id == skip || !FrontConstructors::Eligible(u)) continue;
            if (helperIds.find(u.id) >= 0 || FrontPorcClusterCounter::Holds(u.id) || !FrontPorcClusterCounter::Free(u) || u.GetHealthPercent() < 0.5f) continue;
            const float d = Dist(u.GetPos(ai.frame), to);
            if (d > Global::LaneSiege::BuilderReach || Pick(names, u) is null) continue;
            if (!LegClear(u.GetPos(ai.frame), to)) continue;    // native pulls construction vehicles off a job through porc reach
            const float cost = d + (FrontConstructors::IsBase(u.id) ? 1500.0f : 0.0f);
            if (cost < bestCost) { bestCost = cost; @best = u; }
        }
        return best;
    }
    bool Holds(int id) { return id >= 0 && ((stage == 1 || stage == 2) && id == builderId || helperIds.find(id) >= 0); }
    // First for every FRONT builder (Builder::AiMakeTask): the siege's builder and helpers keep their order.
    IUnitTask@ Work(CCircuitUnit@ u)
    {
        if (u is null || stage == 0 || stage == 3) return null;
        if (u.id == builderId && order !is null && !order.IsDead()) return order;
        const int k = helperIds.find(u.id);
        if (k >= 0 && helperTasks[k] !is null && !helperTasks[k].IsDead()) return helperTasks[k];
        return null;
    }
    void ReleaseHelpers()
    {
        helperIds.resize(0); helperTasks.resize(0);
    }
    void Help(CCircuitUnit@ frame)
    {
        for (int i = int(helperIds.length()) - 1; i >= 0; --i)
            if (ai.GetTeamUnit(helperIds[i]) is null || helperTasks[i] is null || helperTasks[i].IsDead()) { helperIds.removeAt(uint(i)); helperTasks.removeAt(uint(i)); }
        const AIFloat3 at = frame.GetPos(ai.frame);
        CCircuitUnit@ com = Builder::GetCommander();
        if (Global::LaneSiege::CommanderHelps && com !is null && helperIds.find(com.id) < 0 && !FrontPorcClusterCounter::Busy(com)
            && !FrontPorcClusterCounter::OnFrame(com) && com.GetHealthPercent() >= Global::LaneSiege::CommanderMinHealth
            && Dist(com.GetPos(ai.frame), at) <= Global::LaneSiege::CommanderReach) Assist(com, frame);
        int cons = 0;
        for (uint i = 0; i < helperIds.length(); ++i) if (com is null || helperIds[i] != com.id) ++cons;
        if (stage != 2 || cons >= Global::LaneSiege::Helpers) return;
        CCircuitUnit@ con = Builder(Global::LaneSiege::Turrets, at, builderId);
        if (con !is null && !FrontConstructors::IsBase(con.id) && Dist(con.GetPos(ai.frame), at) <= Global::LaneSiege::HelperReach) Assist(con, frame);
    }
    void Assist(CCircuitUnit@ u, CCircuitUnit@ frame)
    {
        // Everybody on the frame shares its one order: native keeps one repair order per unit, so two helpers with an
        // order each knocked the other off every 3 s (Stronghold arena).
        IUnitTask@ t = order;
        if (t is null || t.IsDead()) return;
        helperIds.insertLast(u.id); helperTasks.insertLast(t);
        aiBuilderMgr.AssignTask(u, t);
        Log(u.circuitDef.GetName() + " " + u.id + " helps on " + frame.circuitDef.GetName() + " " + frame.id);
    }

    // ---------------- the answer ----------------
    void End(const string &in why)
    {
        Log("answer to the fort at " + At(fortAt) + " ended: " + why);
        IUnitTask@ dead = order; @order = null;
        if (dead !is null && !dead.IsDead()) aiBuilderMgr.AbortTask(dead);
        ReleaseHelpers();
        stage = 0; turretId = -1; gunId = -1; builderId = -1; frameId = -1; frameSince = -1; goneSince = -1; tries = 0; setback = 0; badSites.resize(0);
        nextTry = ai.frame + Global::LaneSiege::HoldOffSeconds * SECOND;
        CommanderGroup::next = 0;
        Send();
    }
    void Why(const string &in s)
    {
        if (ai.frame - lastWhy < (s == whyText ? Global::LaneSiege::LogSeconds : 5) * SECOND) return;
        lastWhy = ai.frame; whyText = s; Log(s);
    }
    bool Order(CCircuitUnit@ b, CCircuitDef@ d, const AIFloat3 &in at)
    {
        if (d.maxThisUnit >= 0 && d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        if (!d.IsAvailable(ai.frame)) { Why(d.GetName() + " not available"); return false; }
        IUnitTask@ o = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, d, at, Global::LaneSiege::Shake, true,
            Global::LaneSiege::OrderSeconds * SECOND));
        if (o is null) { Why(d.GetName() + " order refused"); return false; }
        IBuilderTask@ bo = cast<IBuilderTask>(o);
        // Native drops an order whose walk crosses any threat (Hades arena: the first order died after 10 s, five
        // times); the sites are already outside every known reach, and Advance checks them again each second.
        if (bo !is null) { bo.canAutoAbort = false; bo.siteIgnoreThreat = true; bo.siteRadius = Global::LaneSiege::SiteRadius; }
        @order = o; builderId = b.id; orderFrame = ai.frame; frameId = -1; frameSince = -1;
        orderWalk = AiMin(90, int(1.5f * Dist(b.GetPos(ai.frame), at) / AiMax(10.0f, b.circuitDef.GetSpeed())));   // seconds, bends included
        if (FrontConstructors::seats[FrontConstructors::COMMANDER] == b.id) aiBuilderMgr.SetCommanderCombatOption("commander_group_unit", -1.0f);
        aiBuilderMgr.AssignTask(b, o);
        return true;
    }
    // A finished turret (or gun) of ours that already does the job.
    int OwnNear(const array<string> &in names, const AIFloat3 &in at, float radius)
    {
        for (uint n = 0; n < names.length(); ++n) {
            CCircuitDef@ d = ai.GetCircuitDef(names[n]);
            if (d is null) continue;
            array<Id> ids; ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint k = 0; k < ids.length(); ++k) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[k]);
                if (u !is null && u.GetBuildProgress() >= 1.0f && MapHelpers::SqDist(u.GetPos(ai.frame), at) <= radius * radius) return u.id;
            }
        }
        return -1;
    }
    int OwnGunOn(Fort@ f)
    {
        for (uint n = 0; n < Global::LaneSiege::Standing.length(); ++n) {
            CCircuitDef@ d = ai.GetCircuitDef(Global::LaneSiege::Standing[n]);
            if (d is null) continue;
            array<Id> ids; ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint k = 0; k < ids.length(); ++k) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[k]);
                if (u !is null && u.GetBuildProgress() >= 1.0f && Bite(d, u.GetPos(ai.frame), f) > 0.0f) return u.id;
            }
        }
        return -1;
    }
    Fort@ FortNear(const AIFloat3 &in p)
    {
        Fort@ best = null; float bestSq = 1100.0f * 1100.0f;
        for (uint i = 0; i < forts.length(); ++i) {
            const float sq = MapHelpers::SqDist(forts[i].front, p);
            if (sq <= bestSq) { bestSq = sq; @best = forts[i]; }
        }
        return best;
    }

    void Open()
    {
        if (ai.frame < nextTry || ai.frame < Global::LaneSiege::StartSeconds * SECOND || forts.length() == 0) return;
        nextTry = ai.frame + 3 * SECOND;
        if (FrontRecovery::Active() || Economy::GetMinMetalIncomeLast10s() < Global::LaneSiege::MinMetalIncome) return;
        Fort@ f = Mine();
        if (f is null) return;
        fortAt = f.front;
        const int standing = OwnGunOn(f);
        if (standing >= 0) {
            gunId = standing; gunAt = ai.GetTeamUnit(standing).GetPos(ai.frame); turretAt = gunAt; stage = 3; ++answered;
            Log("fort at " + At(fortAt) + ": our gun " + standing + " at " + At(gunAt) + " already reaches it; the army guards it");
            Send(); return;
        }
        Next(f, 1);
    }
    // Orders the step: 1 the turret (skipped when one of ours stands there), 2 the gun.
    void Next(Fort@ f, int step)
    {
        CCircuitUnit@ b = ai.GetTeamUnit(builderId);
        if (b is null || !FrontPorcClusterCounter::Free(b)) @b = Builder(Global::LaneSiege::Guns, f.front, -1);
        if (b is null) { Why("fort at " + At(f.front) + ": no free T1 constructor"); return; }
        CCircuitDef@ turret = Pick(Global::LaneSiege::Turrets, b);
        CCircuitDef@ gun = Pick(Global::LaneSiege::Guns, b);
        if (turret is null || gun is null) { Why("constructor " + b.id + " has no turret or gun"); return; }
        string why;
        if (step == 1) {
            const AIFloat3 t = TurretSite(turret, gun, b, f, why);
            if (t.x < 0.0f) { Why("fort at " + At(f.front) + ": " + why); return; }
            const AIFloat3 g = GunSite(gun, b, f, t, why);
            if (g.x < 0.0f) { Why("fort at " + At(f.front) + ": turret site " + At(t) + " but " + why); return; }
            turretAt = t; gunAt = g;
            turretId = OwnNear(Global::LaneSiege::Turrets, t, Global::LaneSiege::TurretCover);
            if (turretId < 0) {
                if (!Order(b, turret, t)) return;
                stage = 1;
                Log("answers the fort at " + At(f.front) + " after " + KnownAt(f.front).key + " (statics " + f.all.length() + ", guns " + f.pos.length() + ", metal " + int(f.metal) + ", commander " + (f.commander ? 1 : 0) + "): "
                    + b.circuitDef.GetName() + " " + b.id + " builds " + turret.GetName() + " at " + At(t) + ", " + int(Clear(t)) + " outside their reach, then "
                    + gun.GetName() + " at " + At(g));
                Send(); return;
            }
        }
        const AIFloat3 g = GunSite(gun, b, f, turretAt, why);
        if (g.x < 0.0f) {      // the fort moved or grew: both sites are chosen again
            Why("fort at " + At(f.front) + ": " + why + " behind the turret at " + At(turretAt));
            stage = 1;
            if (++tries >= 20) End("no gun site");
            return;
        }
        if (!Order(b, gun, g)) return;
        gunAt = g; stage = 2;
        Log(b.circuitDef.GetName() + " " + b.id + " builds " + gun.GetName() + " at " + At(g) + ", " + int(Clear(g)) + " outside their reach, bite "
            + int(Bite(gun, g, f)) + ", " + int(Dist(g, turretAt)) + " behind the turret");
        Send();
    }

    void Advance()
    {
        Fort@ f = FortNear(fortAt);
        if (f is null) {
            if (goneSince < 0) goneSince = ai.frame;
            else if (ai.frame - goneSince >= Global::LaneSiege::GoneSeconds * SECOND && frameId < 0) { End("the fort is gone"); return; }
        } else { goneSince = -1; fortAt = f.front; }
        if (stage == 3) {
            CCircuitUnit@ g = ai.GetTeamUnit(gunId);
            if (g is null || !ai.IsOwnedUnit(g)) { End("our gun is gone"); return; }
            if (ai.frame - lastSend >= 4 * SECOND) Send();
            return;
        }
        if (FrontRecovery::Active()) { End("base recovery"); return; }
        IBuilderTask@ bt = cast<IBuilderTask>(order);
        if (bt !is null && bt.target !is null) {
            if (frameId < 0) { frameId = bt.target.id; frameSince = ai.frame; }
        }
        CCircuitUnit@ frame = ai.GetTeamUnit(frameId);
        if (frame !is null && frame.GetBuildProgress() >= 1.0f) { Built(frame); return; }
        if (frame !is null) Help(frame);
        CCircuitUnit@ b = ai.GetTeamUnit(builderId);
        const bool live = order !is null && !order.IsDead();
        if (!live || b is null || (frame is null && b.GetHealthPercent() < 0.5f)) {
            const bool lost = order !is null;
            if (live) aiBuilderMgr.AbortTask(order);     // its builder died or is hurt: nobody else walks there on it
            if (frameId >= 0 && frame is null) setback = AiMin(setback + 1, 3);   // the frame was shot down: the next one stands further back
            @order = null;
            if (frame !is null) {          // the frame stands: another constructor finishes it
                CCircuitUnit@ other = Builder(Global::LaneSiege::Guns, frame.GetPos(ai.frame), -1);
                if (other is null) { Why("frame " + frameId + " waits for a constructor"); return; }
                IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 180 * SECOND));
                if (t is null) return;
                @order = t; builderId = other.id; aiBuilderMgr.AssignTask(other, t);
                return;
            }
            if (lost && !live && b !is null && frameId < 0 && ai.frame - orderFrame <= 4 * SECOND) {   // no room there: another site
                if (badSites.length() < 16) badSites.insertLast(stage == 1 ? turretAt : gunAt);
                Log("no room at " + At(stage == 1 ? turretAt : gunAt) + ": another site");   // a standing turret keeps its gun step
            }
            builderId = -1; frameId = -1;
            if (lost && ++tries >= 10) { End("order lost " + tries + " times"); return; }
            if (ai.frame - orderFrame >= Global::LaneSiege::OrderSeconds * SECOND) { End("no order for " + Global::LaneSiege::OrderSeconds + " s"); return; }
            if (f !is null && ai.frame >= nextTry) { nextTry = ai.frame + 3 * SECOND; Next(f, stage); }
            return;
        }
        if (frameId < 0) {
            const AIFloat3 at = stage == 1 ? turretAt : gunAt;
            const bool late = ai.frame - orderFrame >= AiMax(Global::LaneSiege::FrameSeconds, orderWalk + 20) * SECOND;
            if (!late && UnitsReach(at)) {      // enemy units came to the site: another one, or wait for them to leave
                IUnitTask@ dead = order; @order = null; builderId = -1;
                aiBuilderMgr.AbortTask(dead);
                setback = AiMin(setback + 1, 3);
                Log("enemy units reach the site " + At(at) + ": again, further back");
                stage = 1; nextTry = ai.frame + 3 * SECOND;
                return;
            }
            if (late || Clear(at) < 0.0f) {
                IUnitTask@ dead = order; @order = null; builderId = -1;
                aiBuilderMgr.AbortTask(dead);
                Log((late ? "no frame after " + (ai.frame - orderFrame) / SECOND + " s" : "site " + At(at) + " came into their reach") + ": again");
                stage = 1;                 // both sites are chosen again
                if (++tries >= 6) End("no frame");
                return;
            }
        }
        if (!(b.task is order) && !FrontPorcClusterCounter::Busy(b)) aiBuilderMgr.AssignTask(b, order);
        if (ai.frame - lastSend >= 4 * SECOND) Send();
    }
    void Built(CCircuitUnit@ u)
    {
        const string took = "" + ((ai.frame - orderFrame) / SECOND) + " s";
        ReleaseHelpers();
        @order = null; frameId = -1; frameSince = -1;
        if (stage == 1) {
            turretId = u.id; turretAt = u.GetPos(ai.frame);
            Log("turret " + u.circuitDef.GetName() + " " + u.id + " stands at " + At(turretAt) + " after " + took);
            stage = 2; tries = 0;
            Fort@ f = FortNear(fortAt);
            if (f !is null) Next(f, 2);
            return;
        }
        gunId = u.id; gunAt = u.GetPos(ai.frame); stage = 3; builderId = -1; ++answered;
        CommanderGroup::next = 0;
        Log("gun " + u.circuitDef.GetName() + " " + u.id + " stands at " + At(gunAt) + " after " + took + "; the army guards it");
        Send();
    }

    // ---------------- metal for the gun ----------------
    // Factory::AiMakeTask: a fighter recruit nobody holds yet waits while the gun is a frame and the bank is empty.
    IUnitTask@ Save(CCircuitUnit@ lab, IUnitTask@ t)
    {
        if (t is null || stage != 2 || frameSince < 0 || lab is null || ai.frame - frameSince > Global::LaneSiege::SaveMaxSeconds * SECOND
            || aiEconomyMgr.metal.current >= Global::LaneSiege::SaveBank) return t;
        const CCircuitDef@ d = T1FactoryLock::_RecruitDef(t);
        if (d is null || d.GetBuildSpeed() > 0.0f || t.IsDead() || t.GetUnits().length() > 0) return t;
        if (++savedAsks == 1 || savedAsks % 20 == 0) Log("lab " + lab.id + " waits with " + d.GetName() + ": metal goes to the gun (" + savedAsks + " asks)");
        aiFactoryMgr.AbortTask(t);
        return null;
    }

    // ---------------- the army ----------------
    void UnitAdded(CCircuitUnit@ u)
    {
        if (u is null || u.circuitDef is null) return;
        const CCircuitDef@ d = u.circuitDef;
        if (!d.IsMobile() || d.IsAbleToFly() || d.GetMaxRange() <= 0.0f || d.GetBuildSpeed() > 0.0f) return;
        if (d.IsRoleAny(Unit::Role::COMM.mask) || d.IsRoleAny(Unit::Role::SCOUT.mask)) return;
        if (army.find(u.id) < 0) army.insertLast(u.id);
    }
    bool HoldOn() { return Global::LaneSiege::Hold && ai.frame < Global::LaneSiege::HoldUntilMinute * 60 * SECOND && forts.length() > 0; }

    // Battle squads are held natively (reserve, Brush Guard, Intercept) or plan their own reach (attack squads).
    bool Exempt(CCircuitUnit@ u)
    {
        return u.circuitDef.costM >= Global::LaneSiege::HoldExemptCost || aiMilitaryMgr.BattleSquadOf(u.id) >= 0;
    }

    AIFloat3 BackTo(Fort@ f)
    {
        Answer@ a = AnswerAt(f.front);
        return a !is null && a.guard.x >= 0.0f ? a.guard : Global::Map::StartPos;
    }
    // Native: no slot of our reserve, Brush Guard or Intercept inside these guns' reach (BattleSquads FortStandOff).
    void Publish()
    {
        array<float> rows;
        for (uint f = 0; f < forts.length(); ++f) {
            if (forts[f].breaking) continue;
            const AIFloat3 back = BackTo(forts[f]);
            for (uint i = 0; i < forts[f].pos.length(); ++i) {
                rows.insertLast(float(forts[f].def[i].id));
                rows.insertLast(forts[f].pos[i].x); rows.insertLast(forts[f].pos[i].z);
                rows.insertLast(back.x); rows.insertLast(back.z);
            }
        }
        if (rows.length() == 0 && !published) return;
        published = rows.length() > 0;
        aiMilitaryMgr.BattleSquadForts(rows, Global::LaneSiege::HoldMargin);
    }
    // An army strong enough goes in, and every ally's part of it with it.
    void Break(Known@ k)
    {
        if (ai.frame < k.told + 8 * SECOND) return;
        k.told = ai.frame;
        AiSendMessage(MSG + "|break|" + int(k.pos.x) + "|" + int(k.pos.z));
    }

    void HoldTick()
    {
        if (!HoldOn()) {
            if (published) { published = false; aiMilitaryMgr.BattleSquadForts(array<float>(), 0.0f); }
            return;
        }
        const float scan2 = Global::LaneSiege::HoldScan * Global::LaneSiege::HoldScan;
        array<CCircuitUnit@> near; array<int> of; array<float> mass(forts.length());
        for (uint f = 0; f < mass.length(); ++f) mass[f] = 0.0f;
        for (int i = int(army.length()) - 1; i >= 0; --i) {
            CCircuitUnit@ u = ai.GetTeamUnit(army[i]);
            if (u is null || !ai.IsOwnedUnit(u)) { army.removeAt(uint(i)); continue; }
            const AIFloat3 p = u.GetPos(ai.frame);
            int best = -1; float bestSq = scan2;
            for (uint f = 0; f < forts.length(); ++f) {
                const float sq = MapHelpers::SqDist(p, forts[f].front);
                if (sq < bestSq) { bestSq = sq; best = int(f); }
            }
            if (best < 0) continue;
            mass[best] += u.circuitDef.costM;
            near.insertLast(u); of.insertLast(best);
        }
        for (uint f = 0; f < forts.length(); ++f) {
            Known@ k = KnownAt(forts[f].front);
            const float need = Global::LaneSiege::BreakRatio * (forts[f].armed * Global::LaneSiege::PorcWeight + forts[f].hostile
                + (forts[f].commander ? Global::LaneSiege::CommanderWeight : 0.0f));
            if (k !is null && forts[f].pos.length() > 0 && mass[f] >= need) {
                Break(k);
                if (ai.frame >= k.breakUntil) Log("army of " + int(mass[f]) + " metal overwhelms the fort at " + At(forts[f].front) + " (need " + int(need) + "): no hold");
                k.breakUntil = ai.frame + Global::LaneSiege::BreakSeconds * SECOND;
            }
            forts[f].breaking = k !is null && ai.frame < k.breakUntil;
        }
        Publish();
        const float w = float(AiTerrainWidth()) - 64.0f, h = float(AiTerrainHeight()) - 64.0f;
        for (uint i = 0; i < near.length(); ++i) {
            Fort@ f = forts[of[i]];
            CCircuitUnit@ u = near[i];
            if (f.breaking || Exempt(u)) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            const float margin = Global::LaneSiege::HoldMargin;
            if (!Covers(f, p, margin + u.circuitDef.GetSpeed())) continue;
            const AIFloat3 to = BackTo(f);
            const float len = Dist(p, to);
            if (len < 1.0f) continue;
            // the first spot on the way back outside the fort's reach
            float back = 0.0f;
            AIFloat3 q = p;
            do {
                back = AiMin(len, back + 120.0f);
                q = AIFloat3(p.x + (to.x - p.x) * back / len, 0.0f, p.z + (to.z - p.z) * back / len);
            } while (back < len && Covers(f, q, margin + 60.0f));
            q.x = AiMax(64.0f, AiMin(w, q.x)); q.z = AiMax(64.0f, AiMin(h, q.z));
            u.CmdMoveTo(q);
            ++held; heldUnits.set("" + u.id, true);
        }
    }

    // Commander Intercept / Brush Guard muster: no launch into a fort's reach while the enemy stays under it, unless
    // `metal` overwhelms it.
    bool HoldsLaunch(const AIFloat3 &in site, float metal, float enemyMetal, const string &in key)
    {
        if (!HoldOn()) return false;
        for (uint i = 0; i < forts.length(); ++i) {
            Fort@ f = forts[i];
            if (!Covers(f, site, 0.0f)) continue;
            if (f.beyond >= Global::LaneSiege::BeyondMetal && f.beyond >= Global::LaneSiege::BeyondShare * f.hostile) continue;   // they come out: fight them
            const float need = Global::LaneSiege::BreakRatio * (f.armed * Global::LaneSiege::PorcWeight + AiMax(f.hostile, enemyMetal)
                + (f.commander ? Global::LaneSiege::CommanderWeight : 0.0f));
            if (metal >= need) {
                Known@ k = KnownAt(f.front);
                if (k !is null) { k.breakUntil = ai.frame + Global::LaneSiege::BreakSeconds * SECOND; Break(k); }
                Log(key + " goes into the fort at " + At(f.front) + ": " + int(metal) + " metal against " + int(need));
                return false;
            }
            if (!Global::LaneSiege::HoldLaunch) return false;   // launched groups stop at the edge of its reach natively
            if (++launchHolds == 1 || launchHolds % 30 == 0)
                Log(key + " not launched: its target stands under the fort at " + At(f.front) + ", " + int(metal) + " of " + int(need) + " metal");
            return true;
        }
        return false;
    }

    // The lane reserve while we guard (LaneReserve::Scan / Judge / Take).
    bool Guards() { return Builds() && stage >= 2 && ai.frame < Global::LaneSiege::HoldUntilMinute * 60 * SECOND; }   // a T1 gun does not tie up a T2 army
    float TakeShare(float normal) { return Guards() ? 1.0f : normal; }
    float CapShare(float normal) { return Guards() ? AiMax(normal, Global::LaneSiege::GuardShare) : normal; }
    void Pull()
    {
        if (!Guards() || LaneReserve::post.x < 0.0f) return;
        const float r2 = Global::LaneSiege::GuardPull * Global::LaneSiege::GuardPull;
        for (uint i = 0; i < army.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(army[i]);
            if (u is null || u.circuitDef is null || MapHelpers::SqDist(u.GetPos(ai.frame), gunAt) > r2 || !LaneReserve::Eligible(u, false)) continue;
            if (LaneReserve::reserveValue + u.circuitDef.costM > LaneReserve::army * CapShare(Global::LaneReserve::CapShare)) return;
            LaneReserve::Take(u, u.circuitDef.GetName() + " (siege guard)", false);
        }
    }

    // Main::AiUpdate; self-limited to once a second.
    void Tick()
    {
        if ((!Global::LaneSiege::Enabled && !Global::LaneSiege::Hold) || ai.frame < lastTick + SECOND) return;
        lastTick = ai.frame;
        const bool scan = ai.frame - lastScan >= Global::LaneSiege::ScanSeconds * SECOND;
        if (scan) Scan();
        if (Builds()) {
            if (stage == 0) Open(); else Advance();
            if (scan) Pull();
        }
        HoldTick();
        if (forts.length() > 0 && ai.frame - lastLog >= Global::LaneSiege::LogSeconds * SECOND) {
            lastLog = ai.frame;
            Log("status forts=" + forts.length() + " first=" + At(forts[0].front) + " guns=" + forts[0].pos.length() + " metal=" + int(forts[0].metal)
                + " hostile=" + int(forts[0].hostile) + " stage=" + stage + " answers=" + answers.length() + " done=" + answered + " held orders=" + held
                + " units=" + heldUnits.getSize() + " reserve=" + int(LaneReserve::reserveValue) + "/" + int(LaneReserve::army));
        }
    }
}
