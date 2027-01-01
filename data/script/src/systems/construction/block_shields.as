// More shields for a lolcannon or a 6-LRPC block whose shields are being beaten (owner 2026-12-31): "identify when
// their shields are being overwhelmed or rapidly depleted, and add on tightly-packed shield generators (as tightly
// packed in a regular rectangular grid as nano turrets are for TECH and AIR) up to 8 per block, until the shields are
// not being overwhelmed or rapidly depleted".
//
// The blocks are the finished lolcannons (LolCannon::doneSites; TECH and FRONT) and LRPC blocks (LrpcBlock::doneSites,
// and the running one from its cover on; TECH) with a cannon standing. A block's shields are ours whose bubble reaches
// one of its cannons; one that could belong to two blocks counts for the nearer.
//
// Once a second the charge of each finished shield is read. A shield loses charge only to hits (it has no upkeep), so
// a fall is enemy fire, and a charge that stays short with the energy bank empty is missing energy: that never asks for
// another shield. Settings: settings/shared/block_shields.as (Trigger below). One shield is added at a time, watched
// SettleSeconds, and the next only follows if the shields are still being beaten.
//
// The first shield owed reserves the whole grid for the shields still allowed: one rectangle of touching footprints,
// filled row by row from the cannon outwards.
//
// Cost: per block and second one engine read per shield (8 at most). The own shield and cannon lists are read every
// 5 s, the constructors only while a shield is owed. A ground search tests a quarter of its spots a second for 4 s.
namespace BlockShields {
    class Block {
        bool lol;                 // a lolcannon, else an LRPC block
        AIFloat3 site;
        int facing = 0;
        array<AIFloat3> guns;
        // the shields: finished ones with their last charge, frames under way
        array<int> ids;
        array<float> charge;
        int frames = 0;
        // the last DropSeconds, one entry a second: the charge of all together, the hits taken
        array<float> pool, hits;
        int listFrame = -100000, flatSince = -1, lastHit = -100000, settleUntil = 0, trip = 0;
        int lostFrame = -100000;  // a shield of it was last found destroyed
        bool ready = false;       // its first shields stand, or their program is over
        // the shield owed
        string owed = "";
        int owedFrame = -1, added = 0, orderFrame = -1, slot = -1;
        IUnitTask@ task;
        array<int> crew, crewLosses;
        int nextClaim = 0, nextPower = 0, nextHold = 0, nextTrace = 0, nextStarved = 0;
        // the grid
        array<AIFloat3> spots;
        array<int> res, misses;
        array<AIFloat3> bad;
        int nextGround = 0, searchStep = -1;
        int frameId = -1;         // the shield being built
        string seen;              // the last search for constructors: how many there were to ask
        int workers = 0;
        bool loose = false;       // no ground reached every cannon of the LRPC block: spots that cover half of them will do
        array<int> freeAt;        // per lattice shift, its free spots as (row * 64 + column)
        array<int> freeShift;
        string Name() { return (lol ? "lolcannon" : "LRPC block") + " (" + int(site.x) + ", " + int(site.z) + ")"; }
    }
    array<Block@> blocks;
    int tickFrame = -100000, syncFrame = -100000;

    bool On()
    {
        return Global::BlockShields::On
            && (Global::AISettings::Role == AiRole::TECH || Global::AISettings::Role == AiRole::FRONT);
    }
    CCircuitDef@ Def() { return EcoShields::Definition(); }
    void Log(const string &in s) { GenericHelpers::LogUtil("[BlockShields] " + s, 1); }
    int Percent(float f) { return int(f * 100.0f + 0.5f); }

    bool IsCrew(int id)
    {
        for (uint i = 0; i < blocks.length(); ++i) if (blocks[i].crew.find(id) >= 0) return true;
        return false;
    }
    // Main AiMakeTask: a claimed builder keeps the shield's order
    IUnitTask@ Crew(CCircuitUnit@ u)
    {
        if (u is null) return null;
        for (uint i = 0; i < blocks.length(); ++i) {
            if (blocks[i].crew.find(u.id) < 0) continue;
            if (blocks[i].task !is null && !blocks[i].task.IsDead()) return blocks[i].task;
            return aiBuilderMgr.Enqueue(TaskB::Wait(SECOND));   // Advance settles a dead order within the second
        }
        return null;
    }

    // ------------------------------------------------------------ the blocks
    Block@ At(const AIFloat3 &in p, bool lol)
    {
        for (uint i = 0; i < blocks.length(); ++i)
            if (blocks[i].lol == lol && MapHelpers::SqDist(blocks[i].site, p) < 96.0f * 96.0f) return blocks[i];
        return null;
    }
    void Add(const AIFloat3 &in p, bool lol, int facing)
    {
        if (p.x < 0.0f || At(p, lol) !is null) return;
        Block b;
        b.lol = lol; b.site = p; b.facing = facing;
        blocks.insertLast(b);
        CCircuitDef@ d = Def();
        Log("watching the shields of " + b.Name() + (d is null ? "" : ": " + d.GetName() + " holds " + int(d.GetMaxShield()) + ", recharges "
            + int(d.GetShieldRegen()) + "/s for " + int(d.GetShieldRegenEnergy()) + " energy/s"));
    }
    bool Listed(const array<AIFloat3> &in sites, const AIFloat3 &in p)
    {
        for (uint k = 0; k < sites.length(); ++k) if (MapHelpers::SqDist(sites[k], p) < 96.0f * 96.0f) return true;
        return false;
    }
    void Sync()
    {
        if (ai.frame < syncFrame + 5 * SECOND && ai.frame >= syncFrame) return;
        syncFrame = ai.frame;
        for (uint i = 0; i < LolCannon::doneSites.length(); ++i)
            Add(LolCannon::doneSites[i], true, i < LolCannon::doneFacings.length() ? LolCannon::doneFacings[i] : 0);
        for (uint i = 0; i < LrpcBlock::doneSites.length(); ++i) Add(LrpcBlock::doneSites[i], false, LrpcBlock::facing);
        for (int i = int(blocks.length()) - 1; i >= 0; --i) {
            if (blocks[i].lol ? Listed(LolCannon::doneSites, blocks[i].site)
                : CoverRunning(blocks[i]) || Listed(LrpcBlock::doneSites, blocks[i].site)) continue;
            Log(blocks[i].Name() + " is gone: no longer watched");
            Drop(blocks[i]);
            blocks.removeAt(i);
        }
    }
    void FreeGrid(Block@ b)
    {
        for (uint i = 0; i < b.res.length(); ++i) if (b.res[i] >= 0) aiTerrainMgr.ReleaseReservation(b.res[i]);
        b.spots.resize(0); b.res.resize(0); b.misses.resize(0);
    }
    void Drop(Block@ b)
    {
        if (b.task !is null && !b.task.IsDead()) aiBuilderMgr.AbortTask(b.task);
        @b.task = null; b.crew.resize(0);
        FreeGrid(b);
    }
    bool CoverRunning(Block@ b)
    {
        if (b.lol) return LolCannon::coverPlaced && (LolCannon::phase == LolCannon::STORES || LolCannon::phase == LolCannon::EXTRAS)
            && MapHelpers::SqDist(LolCannon::site, b.site) < 96.0f * 96.0f;
        return LrpcBlock::phase == LrpcBlock::COVER && MapHelpers::SqDist(LrpcBlock::site, b.site) < 96.0f * 96.0f;
    }
    int BaseShields(Block@ b) { return b.lol ? Global::LolCannon::ExtraShields : Global::LrpcBlock::Shields; }
    int Count(Block@ b) { return int(b.ids.length()) + b.frames; }

    // The block's cannons and shields; a finished shield missing from the new list was destroyed
    void Lists(Block@ b, CCircuitDef@ d)
    {
        if (ai.frame < b.listFrame + 5 * SECOND && ai.frame >= b.listFrame) return;
        b.listFrame = ai.frame;
        array<Id> own;
        b.guns.resize(0);
        CCircuitDef@ gun = b.lol ? LolCannon::Gun() : LrpcBlock::Def(LrpcBlock::GUN);
        if (gun !is null) {
            ai.GetOwnedUnitIdsForDef(gun, own);
            const float r = b.lol ? 96.0f : Global::LrpcBlock::CountRadius;
            for (uint i = 0; i < own.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(own[i]);
                if (u !is null && u.GetBuildProgress() >= 1.0f && MapHelpers::SqDist(u.GetPos(ai.frame), b.site) <= r * r) b.guns.insertLast(u.GetPos(ai.frame));
            }
        }
        const float cover = d.GetShieldRadius();
        array<int> ids;
        array<float> charge;
        b.frames = 0;
        bool grown = false;
        ai.GetOwnedUnitIdsForDef(d, own);
        for (uint i = 0; i < own.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(own[i]);
            if (u is null) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            bool covers = false;
            for (uint k = 0; k < b.guns.length() && !covers; ++k) covers = MapHelpers::SqDist(p, b.guns[k]) < cover * cover;
            if (!covers) continue;
            const float mine = MapHelpers::SqDist(p, b.site);
            bool nearer = false;
            for (uint k = 0; k < blocks.length() && !nearer; ++k)
                nearer = blocks[k] !is b && blocks[k].guns.length() > 0 && MapHelpers::SqDist(p, blocks[k].site) < mine;
            if (nearer) continue;
            if (u.GetBuildProgress() < 1.0f) { ++b.frames; continue; }
            const int k = b.ids.find(int(own[i]));
            if (k < 0) grown = true;
            ids.insertLast(int(own[i]));
            charge.insertLast(k < 0 ? u.GetShieldPower() : b.charge[k]);
        }
        for (uint i = 0; i < b.ids.length(); ++i) if (ids.find(b.ids[i]) < 0 && ai.GetTeamUnit(b.ids[i]) is null) {
            b.lostFrame = ai.frame;
            Log(b.Name() + ": a shield was destroyed, " + ids.length() + " left");
        }
        if (grown || ids.length() != b.ids.length()) { b.pool.resize(0); b.hits.resize(0); }
        b.ids = ids; b.charge = charge;
        if (!b.ready) b.ready = int(b.ids.length()) >= BaseShields(b) || !CoverRunning(b);
    }

    // ------------------------------------------------------------ the charge
    float Pool(Block@ b)
    {
        float sum = 0.0f;
        for (uint i = 0; i < b.charge.length(); ++i) sum += b.charge[i];
        return sum;
    }
    bool BankEmpty(float need) { return aiEconomyMgr.isEnergyEmpty || aiEconomyMgr.energy.current < need; }
    void Sample(Block@ b, CCircuitDef@ d)
    {
        const float full = d.GetMaxShield(), regen = d.GetShieldRegen();
        float taken = 0.0f, now = 0.0f, was = 0.0f;
        // one was destroyed since the list was made: not a drained one; the list is made anew and the count starts over
        for (uint i = 0; i < b.ids.length(); ++i) if (ai.GetTeamUnit(b.ids[i]) is null) { b.listFrame = -100000; return; }
        const bool dry = BankEmpty(d.GetShieldRegenEnergy() * float(b.ids.length()));
        for (uint i = 0; i < b.ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(b.ids[i]);
            const float c = u.GetShieldPower(), p = b.charge[i];
            // what it should hold had nothing hit it; one held at nothing takes and regains nothing
            float due = p;
            if (!dry && p > 1.0f) due = AiMin(full, p + regen);
            if (c < due - 0.25f * regen) taken += due - c;
            now += c; was += p;
            b.charge[i] = c;
        }
        // the recharge lags a slow update by a part of a second: a fall is a hit, a slow rise is not
        if (taken > 0.0f && now >= was && taken < regen * float(b.ids.length()) * 1.5f) taken = 0.0f;
        b.pool.insertLast(now); b.hits.insertLast(taken);
        const uint keep = uint(AiMax(2, Global::BlockShields::DropSeconds + 1));
        while (b.pool.length() > keep) b.pool.removeAt(0);
        while (b.hits.length() > keep) b.hits.removeAt(0);
        if (taken > 0.0f) b.lastHit = ai.frame;
        const bool flat = b.ids.length() > 0 && now < Global::BlockShields::StarvedBelow * full * float(b.ids.length()) && now <= was + 1.0f && dry;
        if (!flat) b.flatSince = -1;
        else if (b.flatSince < 0) b.flatSince = ai.frame;
    }
    bool Starved(Block@ b) { return b.flatSince >= 0 && ai.frame - b.flatSince >= Global::BlockShields::StarvedSeconds * SECOND; }
    bool UnderFire(Block@ b) { return ai.frame - b.lastHit <= Global::BlockShields::DropSeconds * SECOND; }
    float Share(Block@ b, CCircuitDef@ d)
    {
        const float full = d.GetMaxShield() * float(b.ids.length());
        return full > 0.0f ? Pool(b) / full : 0.0f;
    }
    float HitRate(Block@ b)
    {
        float sum = 0.0f;
        for (uint i = 0; i < b.hits.length(); ++i) sum += b.hits[i];
        return b.hits.length() > 0 ? sum / float(b.hits.length()) : 0.0f;
    }
    float Fall(Block@ b, CCircuitDef@ d)
    {
        const float full = d.GetMaxShield() * float(b.ids.length());
        if (full <= 0.0f || b.pool.length() < 2) return 0.0f;
        float top = 0.0f;
        for (uint i = 0; i < b.pool.length(); ++i) top = AiMax(top, b.pool[i]);
        return (top - b.pool[b.pool.length() - 1]) / full;
    }
    // Why the shields are being beaten, "" when they hold
    string Trigger(Block@ b, CCircuitDef@ d)
    {
        if (!UnderFire(b)) return "";
        if (ai.frame - b.lostFrame <= Global::BlockShields::DropSeconds * SECOND) return "overwhelmed: a shield was destroyed under fire";
        if (b.ids.length() == 0) return "";
        const float share = Share(b, d), fall = Fall(b, d);
        for (uint i = 0; i < b.charge.length() && share <= Global::BlockShields::DownPool; ++i)
            if (b.charge[i] <= Global::BlockShields::DownShare * d.GetMaxShield()) return "overwhelmed: a shield is down, " + Percent(share) + "% charge left in all";
        if (share <= Global::BlockShields::LowShare) return "overwhelmed: " + Percent(share) + "% charge left";
        if (fall >= Global::BlockShields::DropShare)
            return "rapidly depleted: down " + Percent(fall) + "% in " + (b.pool.length() - 1) + " s to " + Percent(share) + "%";
        return "";
    }

    // ------------------------------------------------------------ the grid
    AIFloat3 Spot(Block@ b, float pitchA, float pitchL, int row, int col, int half, int shift)
    {
        const float a = float(col - half) * pitchA + ((shift & 1) != 0 ? 0.5f * pitchA : 0.0f);
        const float l = float(row - half) * pitchL + ((shift & 2) != 0 ? 0.5f * pitchL : 0.0f);
        return LolCannon::At(b.site, Layout::Side(b.facing), a, Layout::Fwd(b.facing), l);
    }
    bool Usable(Block@ b, CCircuitDef@ d, const AIFloat3 &in q)
    {
        if (q.x < 64.0f || q.z < 64.0f || q.x > float(AiTerrainWidth()) - 64.0f || q.z > float(AiTerrainHeight()) - 64.0f) return false;
        const float r = Global::BlockShields::Reach;
        uint near = 0;
        for (uint k = 0; k < b.guns.length(); ++k) if (MapHelpers::SqDist(q, b.guns[k]) <= r * r) ++near;
        if (near < (b.loose ? (b.guns.length() + 1) / 2 : b.guns.length())) return false;
        for (uint k = 0; k < b.bad.length(); ++k) if (MapHelpers::SqDist(q, b.bad[k]) < 48.0f * 48.0f) return false;
        return !aiTerrainMgr.IsAllyLayoutBlocked(d, q, b.facing) && aiTerrainMgr.CanReserveBuilding(d, q, b.facing);
    }
    // What holds the ground within reach, most common first (one lattice, only when a search found nothing)
    string Held(Block@ b, CCircuitDef@ d, float pA, float pL, int half)
    {
        array<string> why;
        array<int> n;
        const array<Id> none;
        const int side = 2 * half + 1;
        for (int row = 0; row < side; ++row) for (int col = 0; col < side; ++col) {
            const AIFloat3 q = Spot(b, pA, pL, row, col, half, 0);
            bool far = false;
            for (uint k = 0; k < b.guns.length() && !far; ++k) far = MapHelpers::SqDist(q, b.guns[k]) > Global::BlockShields::Reach * Global::BlockShields::Reach;
            if (far) continue;
            string ad, w = aiTerrainMgr.ClearedReserveBlock(d, q, b.facing, none, false, ad);
            if (w.length() == 0) w = Usable(b, d, q) ? "free" : "ground the engine refuses";
            const int cut = w.findFirst(" (");
            if (cut > 0) w = w.substr(0, cut);
            const int k = why.find(w);
            if (k >= 0) ++n[k]; else { why.insertLast(w); n.insertLast(1); }
        }
        string all;
        for (uint j = 0; j < 6 && j < why.length(); ++j) {
            uint m = 0;
            for (uint k = 1; k < n.length(); ++k) if (n[k] > n[m]) m = k;
            if (n[m] <= 0) break;
            all += (j > 0 ? ", " : "") + why[m] + " " + n[m];
            n[m] = -1;
        }
        return all;
    }
    // One lattice shift a second; after the fourth the best rectangle is reserved. True: a grid was laid.
    bool Search(Block@ b, CCircuitDef@ d)
    {
        if (b.searchStep < 0) {
            if (ai.frame < b.nextGround) return false;
            b.searchStep = 0; b.freeAt.resize(0); b.freeShift.resize(0);
        }
        const float pA = LolCannonMath::Pitch(Layout::Across(d, b.facing)), pL = LolCannonMath::Pitch(Layout::Along(d, b.facing));
        const int half = int(Global::BlockShields::Reach / AiMin(pA, pL)) + 1, side = 2 * half + 1;
        const bool layoutOn = aiTerrainMgr.IsLayoutEnabled();
        if (!layoutOn && !aiTerrainMgr.SetLayoutEnabled(true)) return false;
        const int shift = b.searchStep;
        for (int row = 0; row < side; ++row) for (int col = 0; col < side; ++col)
            if (Usable(b, d, Spot(b, pA, pL, row, col, half, shift))) { b.freeAt.insertLast(row * 64 + col); b.freeShift.insertLast(shift); }
        ++b.searchStep;
        bool laid = false;
        if (b.searchStep >= 4) {
            b.searchStep = -1;
            laid = Lay(b, d, pA, pL, half);
            if (!laid && !b.loose && b.guns.length() > 1) { b.loose = true; b.nextGround = 0; }
            else if (laid) b.loose = false;
            else {
                b.loose = false;
                b.nextGround = ai.frame + Global::BlockShields::GroundRetrySeconds * SECOND;
                Log(b.Name() + ": no free ground for another shield within " + int(Global::BlockShields::Reach) + " of the cannons; tried again in "
                    + Global::BlockShields::GroundRetrySeconds + " s; spots held by: " + Held(b, d, pA, pL, half));
            }
        }
        if (!layoutOn) aiTerrainMgr.SetLayoutEnabled(false);
        return laid;
    }
    // The rectangle that holds the most of the shields still allowed, the squarest of those, then the nearest the cannon
    bool Lay(Block@ b, CCircuitDef@ d, float pA, float pL, int half)
    {
        const int want = Global::BlockShields::Maximum - Count(b);
        if (want <= 0 || b.freeAt.length() == 0) return false;
        const array<int> cols = {4, 2, 3, 2, 2, 4, 1, 3, 1, 2, 1, 1};
        const array<int> rows = {2, 4, 2, 3, 2, 1, 4, 1, 3, 1, 2, 1};
        float best = -1.0e30f;
        int bestSize = -1, bestAt = -1, bestShift = 0;
        array<array<bool>> open(4, array<bool>(64 * 64, false));
        for (uint i = 0; i < b.freeAt.length(); ++i) open[b.freeShift[i]][b.freeAt[i]] = true;
        for (uint i = 0; i < b.freeAt.length(); ++i) {
            const int shift = b.freeShift[i], row = b.freeAt[i] / 64, col = b.freeAt[i] % 64;
            for (uint s = 0; s < cols.length(); ++s) {
                const int size = cols[s] * rows[s];
                if (row + rows[s] > 64 || col + cols[s] > 64) continue;
                bool whole = true;
                for (int r = 0; r < rows[s] && whole; ++r) for (int c = 0; c < cols[s] && whole; ++c) whole = open[shift][(row + r) * 64 + col + c];
                if (!whole) continue;
                const AIFloat3 a = Spot(b, pA, pL, row, col, half, shift), z = Spot(b, pA, pL, row + rows[s] - 1, col + cols[s] - 1, half, shift);
                const AIFloat3 mid((a.x + z.x) * 0.5f, 0.0f, (a.z + z.z) * 0.5f);
                const float score = 10000.0f * float(AiMin(size, want)) - 2000.0f * float(AiMax(0, size - want))
                    - 500.0f * float(AiMax(cols[s] - rows[s], rows[s] - cols[s])) - sqrt(MapHelpers::SqDist(mid, b.site));
                if (score > best) { best = score; bestSize = int(s); bestAt = b.freeAt[i]; bestShift = shift; }
            }
        }
        if (bestSize < 0) return false;
        // row by row, the row nearest the cannon first
        array<AIFloat3> at;
        for (int r = 0; r < rows[bestSize]; ++r) for (int c = 0; c < cols[bestSize]; ++c)
            at.insertLast(Spot(b, pA, pL, bestAt / 64 + r, bestAt % 64 + c, half, bestShift));
        const AIFloat3 fwd = Layout::Fwd(b.facing);
        const float first = abs((at[0].x - b.site.x) * fwd.x + (at[0].z - b.site.z) * fwd.z);
        const float last = abs((at[at.length() - 1].x - b.site.x) * fwd.x + (at[at.length() - 1].z - b.site.z) * fwd.z);
        if (last < first) at.reverse();
        FreeGrid(b);
        string where;
        for (uint i = 0; i < at.length() && int(b.spots.length()) < want; ++i) {
            const int id = aiTerrainMgr.ReserveBuilding(d, at[i], b.facing);
            if (id < 0) continue;
            if (!aiTerrainMgr.IsReservationBuildable(id)) { aiTerrainMgr.ReleaseReservation(id); continue; }
            const AIFloat3 p = aiTerrainMgr.GetReservationPos(id);
            b.spots.insertLast(p); b.res.insertLast(id); b.misses.insertLast(0);
            where += " (" + int(p.x) + ", " + int(p.z) + ")";
        }
        if (b.spots.length() == 0) return false;
        Log("REPORT grid at " + b.Name() + ": " + cols[bestSize] + " x " + rows[bestSize] + " with no gaps, " + int(pA) + " apart, " + b.spots.length()
            + " spots for " + want + " more shields" + (b.loose ? ", each over half the cannons or more" : "") + ":" + where);
        return true;
    }
    int OpenSpot(Block@ b, CCircuitDef@ d)
    {
        for (uint i = 0; i < b.spots.length(); ++i) {
            if (b.misses[i] >= Global::BlockShields::SlotMisses) continue;
            if (aiBuilderMgr.FindOwnNear(b.spots[i], 30.0f, d) is null) return int(i);
        }
        return -1;
    }

    // ------------------------------------------------------------ the crew
    // crews: also one the lolcannon's or the LRPC block's program holds for what it builds next
    bool Free(CCircuitUnit@ u, CCircuitDef@ d, bool crews)
    {
        if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || !u.circuitDef.CanBuild(d)) return false;
        const string name = u.circuitDef.GetName();
        if (!LolCannon::IsT2Air(name) && LolCannon::T2_GROUND.find(name) < 0) return false;
        if (EcoShields::builderId == u.id || IsCrew(u.id) || LolCannon::IsEvacuating(u.id)) return false;
        const bool held = LolCannon::IsCrew(u.id) || LrpcBlock::IsCrew(u.id);
        if (held && !crews) return false;
        if (Team::Ferry::IsGift(u.id) || Team::Recovery::IsGift(u.id)) return false;
        if (!held && Global::AISettings::Role == AiRole::TECH && (!TechGrowth::Available(u) || TechGrowth::Exclusive(u))) return false;
        if (u.task is null) return true;
        const int type = u.task.GetType();
        return type != int(Task::Type::PLAYER) && type != int(Task::Type::RETREAT) && !u.task.IsExternalControlled();
    }
    // The free T2 constructors soonest at the spot (an aircraft well ahead of a walker), by a safe way; one on a frame
    // of its own counts as later
    void Claim(Block@ b, CCircuitDef@ d, const AIFloat3 &in p)
    {
        for (int i = int(b.crew.length()) - 1; i >= 0; --i) if (ai.GetTeamUnit(b.crew[i]) is null) { b.crew.removeAt(i); b.crewLosses.insertLast(ai.frame); }
        if (int(b.crew.length()) >= Global::BlockShields::Crew || ai.frame < b.nextClaim) return;
        b.nextClaim = ai.frame + 5 * SECOND;
        array<Id>@ ids = OwnedEconomy::Workers(d);
        b.seen = ""; b.workers = int(ids.length());
        // free ones by a safe way; none: up to CrewBorrowed of a crew that waits to build something else (a standing
        // block comes first); none: any that reach it at all (the guns that shell a block make all of it unsafe)
        if (b.crew.length() > 0) Pick(b, d, p, ids, 0);
        else for (int pass = 0; pass < 3 && b.crew.length() == 0; ++pass) Pick(b, d, p, ids, pass);
    }
    void Pick(Block@ b, CCircuitDef@ d, const AIFloat3 &in p, array<Id>@ ids, int pass)
    {
        array<CCircuitUnit@> found;
        array<float> far;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!Free(u, d, pass > 0)) continue;
            float dist = sqrt(MapHelpers::SqDist(u.GetPos(ai.frame), p));
            if (dist > Global::BlockShields::CrewDistance) continue;
            dist = AiMax(0.0f, dist - u.circuitDef.GetBuildDistance()) / AiMax(1.0f, u.circuitDef.GetSpeed());   // seconds
            IBuilderTask@ t = u.task is null ? null : cast<IBuilderTask>(u.task);
            if (t !is null && t.target !is null && Task::BuildType(t.GetBuildType()) < Task::BuildType::REPAIR) dist += 60.0f;
            uint k = 0;
            while (k < far.length() && far[k] <= dist) ++k;
            far.insertAt(k, dist); found.insertAt(k, u);
        }
        const int most = pass == 0 ? Global::BlockShields::Crew : AiMin(Global::BlockShields::Crew, Global::BlockShields::CrewBorrowed);
        int probes = 0, taken = 0;
        for (uint i = 0; i < found.length() && int(b.crew.length()) < most && probes < 8; ++i) {
            ++probes;
            CCircuitUnit@ u = found[i];
            const float range = u.circuitDef.GetBuildDistance();
            if (pass < 2 ? !aiTerrainMgr.CanReachAtSafe(u, p, range) : !aiTerrainMgr.CanReachAt(u, p, range)) continue;
            if (LrpcBlock::IsCrew(u.id) || LolCannon::IsCrew(u.id)) { LrpcBlock::UnitRemoved(u); LolCannon::UnitRemoved(u); ++taken; }
            if (b.crew.length() == 0) b.trip = int(far[i]);
            b.crew.insertLast(u.id);
        }
        b.seen += (pass == 0 ? "" : ", ") + found.length() + (pass == 0 ? " free" : (pass == 1 ? " with the crews" : " by any way"));
        if (taken > 0 || (pass == 2 && b.crew.length() > 0))
            Log(b.Name() + ": " + b.crew.length() + " constructors, " + taken + " of them from a crew" + (pass == 2 ? ", no safe way" : ""));
    }
    void Assign(Block@ b)
    {
        for (uint i = 0; i < b.crew.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(b.crew[i]);
            if (u is null || b.task is null || u.task is b.task) continue;
            if (u.task !is null && (u.task.GetType() == int(Task::Type::RETREAT) || u.task.GetType() == int(Task::Type::PLAYER))) continue;
            aiBuilderMgr.AssignTask(u, b.task);
        }
    }

    // ------------------------------------------------------------ the shield owed
    bool Powered(Block@ b, CCircuitDef@ d)
    {
        const float one = d.GetShieldRegenEnergy();
        const SResourceInfo@ e = aiEconomyMgr.energy;
        return e.income - e.pull >= one
            || e.current >= one * float(Global::BlockShields::PowerBankSeconds) * float(b.ids.length() + 1);
    }
    void Hold(Block@ b, const string &in why)
    {
        if (ai.frame < b.nextHold) return;
        b.nextHold = ai.frame + 30 * SECOND;
        Log(b.Name() + ": the next shield waits: " + why);
    }
    void Settle(Block@ b, const string &in why)
    {
        if (b.crew.length() > 0 || b.owed.length() > 0) Log(b.Name() + ": " + why + "; " + b.crew.length() + " constructors released");
        if (b.task !is null && !b.task.IsDead()) aiBuilderMgr.AbortTask(b.task);
        @b.task = null; b.crew.resize(0); b.owed = ""; b.lostFrame = -100000; b.orderFrame = -1; b.slot = -1; b.frameId = -1;
        b.pool.resize(0); b.hits.resize(0);
        b.settleUntil = ai.frame + Global::BlockShields::SettleSeconds * SECOND;
        b.listFrame = -100000;
    }
    void Work(Block@ b, CCircuitDef@ d)
    {
        // the frame, once it stands: finished whatever the shields do. The order's own, wherever it was put down (FRONT
        // cannot pin an order to its spot), else one on a spot of the grid.
        IBuilderTask@ order = b.task is null || b.task.IsDead() ? null : cast<IBuilderTask>(b.task);
        if (order !is null && order.target !is null) b.frameId = order.target.id;
        CCircuitUnit@ frame = b.frameId >= 0 ? ai.GetTeamUnit(b.frameId) : null;
        if (frame is null) b.frameId = -1;
        if (frame is null && b.slot >= 0) {
            for (uint i = 0; i < b.spots.length() && frame is null; ++i) {
                CCircuitUnit@ u = aiBuilderMgr.FindOwnNear(b.spots[i], 30.0f, d);
                if (u is null || b.ids.find(u.id) >= 0) continue;
                @frame = u; b.frameId = u.id;
                if (int(i) == b.slot) break;
                b.slot = int(i);
                if (order !is null) aiBuilderMgr.AbortTask(b.task);
                @b.task = null;
            }
        }
        if (frame !is null && frame.GetBuildProgress() >= 1.0f) {
            ++b.added;
            if (b.slot >= 0) b.res[b.slot] = -1;
            const AIFloat3 fp = frame.GetPos(ai.frame);
            Log("REPORT added shield " + b.added + " at " + b.Name() + " unit " + frame.id + " at (" + int(fp.x) + ", " + int(fp.z)
                + ") " + (ai.frame - b.owedFrame) / SECOND + " s after it was owed; " + (b.ids.length() + (b.ids.find(frame.id) < 0 ? 1 : 0)) + " standing, at=" + ai.frame / SECOND + "s");
            Settle(b, "watching the shields for " + Global::BlockShields::SettleSeconds + " s");
            return;
        }
        if (frame !is null) {
            Claim(b, d, frame.GetPos(ai.frame));
            if (b.task is null || b.task.IsDead()) @b.task = aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND));
            Assign(b);
            return;
        }
        if (!UnderFire(b) && ai.frame - b.lastHit >= Global::BlockShields::CalmSeconds * SECOND
            && (b.ids.length() > 0 && Share(b, d) >= Global::BlockShields::CalmShare)) {
            Settle(b, "the fire stopped and the shields are back at " + Percent(Share(b, d)) + "%: no more needed");
            return;
        }
        if (b.task !is null && !b.task.IsDead()) {
            if (ai.frame - b.orderFrame < (Global::BlockShields::StartSeconds + b.trip) * SECOND) { Claim(b, d, b.spots[b.slot]); Assign(b); return; }
            aiBuilderMgr.AbortTask(b.task);
        }
        if (b.task !is null) {   // the order ended with nothing standing
            @b.task = null; b.crew.resize(0);
            if (b.slot >= 0 && b.slot < int(b.spots.length()) && ++b.misses[b.slot] >= Global::BlockShields::SlotMisses) {
                Log(b.Name() + ": " + b.misses[b.slot] + " orders at (" + int(b.spots[b.slot].x) + ", " + int(b.spots[b.slot].z) + ") came to nothing: spot given up");
                b.bad.insertLast(b.spots[b.slot]);
                if (b.res[b.slot] >= 0) { aiTerrainMgr.ReleaseReservation(b.res[b.slot]); b.res[b.slot] = -1; }
            }
            b.slot = -1;
        }
        if (Count(b) >= Global::BlockShields::Maximum) { Settle(b, "at its " + Global::BlockShields::Maximum + " shields"); return; }
        if (ai.frame < b.nextPower) return;
        if (!Powered(b, d)) {
            b.nextPower = ai.frame + Global::BlockShields::PowerRetrySeconds * SECOND;
            Hold(b, "no energy for it (" + int(aiEconomyMgr.energy.income) + " made, " + int(aiEconomyMgr.energy.pull) + " used, " + int(aiEconomyMgr.energy.current)
                + " banked; it recharges for " + int(d.GetShieldRegenEnergy()) + "/s)");
            return;
        }
        // not SiteSafety::Fight: its count of our losses would hold the shield back while shells tear the block down
        int armed = 0;
        if (SiteSafety::On() && SiteSafety::EnemyFight(b.site, Global::SiteSafety::FightRadius, armed) >= Global::SiteSafety::FightEnemyCost) {
            Hold(b, armed + " enemy armed ground units at the block");
            return;
        }
        if (b.crewLosses.length() > 0 && ai.frame - b.crewLosses[0] > Global::BlockShields::CrewLossSeconds * SECOND) b.crewLosses.removeAt(0);
        if (int(b.crewLosses.length()) >= Global::BlockShields::CrewLosses) { Hold(b, b.crewLosses.length() + " of its constructors were killed"); return; }
        const int n = OpenSpot(b, d);
        if (n < 0) { Search(b, d); return; }
        Claim(b, d, b.spots[n]);
        if (b.crew.length() == 0) { Hold(b, "no T2 constructor of ours reaches (" + int(b.spots[n].x) + ", " + int(b.spots[n].z) + "): " + b.seen + ", of " + b.workers); return; }
        Order(b, d, n);
    }
    void Order(Block@ b, CCircuitDef@ d, int n)
    {
        if (d.maxThisUnit <= d.count + 1) d.maxThisUnit = d.count + 2;   // a role cap yields to the block
        const bool pinned = aiTerrainMgr.IsLayoutEnabled();
        // FRONT runs without a layout: its order cannot be pinned, and its own reservation would refuse it
        if (!pinned && b.res[n] >= 0) { aiTerrainMgr.ReleaseReservation(b.res[n]); b.res[n] = -1; }
        if (pinned && b.res[n] < 0) b.res[n] = aiTerrainMgr.ReserveBuilding(d, b.spots[n], b.facing);   // the last order here took it along
        const bool pin = pinned && b.res[n] >= 0 && aiTerrainMgr.GetReservationState(b.res[n]) == 0;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, d, b.spots[n], 0.0f, true, 180 * SECOND));
        if (t !is null && pin && !AiPinReservation(t, b.res[n])) { aiBuilderMgr.AbortTask(t); @t = null; }
        if (t is null) { ++b.misses[n]; b.crew.resize(0); return; }
        if (pin) b.res[n] = -1;   // the order owns the spot now
        @b.task = t; b.slot = n; b.frameId = -1; b.orderFrame = ai.frame;
        Log(b.Name() + ": shield " + (Count(b) + 1) + " of at most " + Global::BlockShields::Maximum + " ordered at (" + int(b.spots[n].x) + ", " + int(b.spots[n].z)
            + ") by " + b.crew.length() + " T2 constructors, the first " + b.trip + " s away");
        Assign(b);
    }

    void Advance(Block@ b, CCircuitDef@ d)
    {
        Lists(b, d);
        if (b.guns.length() == 0) {   // the cannon is being rebuilt, or gone
            if (b.owed.length() > 0) Settle(b, "no cannon stands");
            return;
        }
        Sample(b, d);
        if (b.listFrame < 0) return;
        if (ReactorRecovery::Active()) {   // TECH lost every reactor: its constructors and energy go to the fusion first (reactor_recovery.as)
            if (b.owed.length() > 0) Settle(b, "every reactor is lost, the fusion comes first");
            return;
        }
        if (Global::BlockShields::TraceSeconds > 0 && ai.frame >= b.nextTrace) {
            b.nextTrace = ai.frame + Global::BlockShields::TraceSeconds * SECOND;
            string each;
            for (uint i = 0; i < b.charge.length(); ++i) each += " " + int(b.charge[i]);
            Log("TRACE " + b.Name() + " at=" + ai.frame / SECOND + "s shields=" + b.ids.length() + "+" + b.frames + " charge=" + Percent(Share(b, d)) + "% fall="
                + Percent(Fall(b, d)) + "% hits/s=" + int(HitRate(b)) + " energy=" + int(aiEconomyMgr.energy.current) + (Starved(b) ? " STARVED" : "")
                + (b.owed.length() > 0 ? " owed" : "") + " each:" + each);
        }
        if (Starved(b) && ai.frame >= b.nextStarved) {
            b.nextStarved = ai.frame + 60 * SECOND;
            Log("REPORT starved at " + b.Name() + ": " + Percent(Share(b, d)) + "% charge and not rising, energy bank " + int(aiEconomyMgr.energy.current)
                + ": short of energy, not of shields");
        }
        if (b.owed.length() == 0) {
            if (!b.ready || ai.frame < b.settleUntil || Starved(b)) return;
            const string why = Trigger(b, d);
            if (why.length() == 0) return;
            if (Count(b) >= Global::BlockShields::Maximum) {
                if (ai.frame < b.nextHold) return;
                b.nextHold = ai.frame + 60 * SECOND;
                Log("REPORT full at " + b.Name() + ": " + why + ", with all " + Count(b) + " shields; hits " + int(HitRate(b)) + "/s");
                return;
            }
            b.owed = why; b.owedFrame = ai.frame; b.nextHold = 0; b.nextPower = 0; b.nextClaim = 0;
            Log("REPORT owed at " + b.Name() + ": " + why + "; " + b.ids.length() + " standing at " + Percent(Share(b, d)) + "%, hits " + int(HitRate(b))
                + "/s against " + int(d.GetShieldRegen() * float(b.ids.length())) + "/s recharge, at=" + ai.frame / SECOND + "s");
        }
        Work(b, d);
    }

    // Economy AiUpdateEconomy: once a second
    void Tick()
    {
        if (ai.frame < tickFrame + SECOND && ai.frame >= tickFrame) return;
        tickFrame = ai.frame;
        if (!On()) return;
        // the running LRPC block, from its cover on (its site and facing are cleared for the next block)
        if (LrpcBlock::phase == LrpcBlock::COVER) Add(LrpcBlock::site, false, LrpcBlock::facing);
        Sync();
        if (blocks.length() == 0) return;
        CCircuitDef@ d = Def();
        if (d is null || d.GetMaxShield() <= 0.0f) return;
        for (uint i = 0; i < blocks.length(); ++i) Advance(blocks[i], d);
    }
}
