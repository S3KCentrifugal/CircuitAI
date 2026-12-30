// Plasma shields for the advanced fusions, TECH and AIR (owner 2026-12-29): "only after 2 afus stand AND a long range
// plasma cannon is detected in range. the shields should cover, but be placed on the edges that fit multiple afus in
// between it and the nanos that assist production", and never in the way of the tight pattern.
//
// Detected: an identified enemy cannon in radar or sight now, or remembered at a spot not seen empty since (the battle
// snapshot's contacts and ghosts). In range: its height-aware range reaches one of our standing advanced fusions.
// Site: free ground outside every economy, factory and turret zone, within EcoShieldCover of an advanced fusion that no
// own shield covers, with EcoShieldAfusBetween reactor bays (standing or planned) between it and the nearest of the
// turrets that serve them. The site covering most advanced fusions wins, then most planned bays, then the nearest.
// One shield at a time by a T2 constructor and at most one helper; at most EcoShieldMaximum from this rule. The cannon
// gone from the snapshot stops new orders; a frame under way is still finished.
//
// Cost: asked by T2 constructors looking for work. The state (own advanced fusions and shields, contacts) is read at most
// once per EcoShieldScanSeconds and only with EcoShieldMinAfus standing; a site search tests at most about 500 points
// against the zone rectangles and EcoShieldProbes placements, once per 15 s while an advanced fusion is uncovered.
namespace EcoShields {
    const string ROOT = "eco.shield.";
    const int StartSeconds = 120;   // an order with no frame by then is dropped, with its site
    const float Step = 64.0f;
    const int InPool = 96;           // the same inside the economy box
    const int Pool = 192;            // best sites kept per search; a search tests EcoShieldProbes of them and the next one goes on from there
    int poolFrom = 0;
    const int AskSeconds = 15;      // owed this long with no T2 constructor asking: an assisting one is taken
    array<AIFloat3> standing;    // completed advanced fusions
    array<AIFloat3> uncovered;   // of them, those no own shield covers
    array<AIFloat3> bays;        // planned and taken advanced fusion bays
    array<AIFloat3> avoid;       // sites a builder never started
    bool threatened = false;
    string threatName = "";
    int scanFrame = -100000, searchRetry = 0, shortSince = -1, logFrame = -100000;
    IUnitTask@ construction, helping;
    int builderId = -1, helperId = -1, orderFrame = -1, orderIndex = -1;

    bool Enabled()
    {
        return Global::RoleSettings::Tech::EcoShields
            && (Global::AISettings::Role == AiRole::TECH || Global::AISettings::Role == AiRole::AIR);
    }
    array<string> CannonNames() { return array<string> = {"armbrtha", "corint", "leglrpc", "armvulc", "corbuzz", "legstarfall"}; }
    array<string> ShieldNames() { return array<string> = {"armgate", "corgate", "legdeflector"}; }
    CCircuitDef@ Definition()
    {
        const string side = Global::AISettings::Side;
        return ai.GetCircuitDef(side == "cortex" ? "corgate" : side == "legion" ? "legdeflector" : "armgate");
    }
    // A slot inside one of our own economy zones gives back only itself: ReleasePersistentBuilding frees the slot's zone too.
    const string INBOX = "eco.shield.inbox.";
    void Free(int slot)
    {
        if (slot < 0) return;
        if (aiTerrainMgr.GetLayoutInt(INBOX + slot, 0) == 1) {
            aiTerrainMgr.SetLayoutInt(INBOX + slot, 0);
            aiTerrainMgr.ReleaseReservation(slot);
        } else aiTerrainMgr.ReleasePersistentBuilding(slot);
    }
    int Slot(int n) { return aiTerrainMgr.GetLayoutInt(ROOT + n, -1); }
    void Clear()
    {
        standing.resize(0); uncovered.resize(0); bays.resize(0); avoid.resize(0);
        threatened = false; threatName = ""; scanFrame = -100000; searchRetry = 0; shortSince = -1; logFrame = -100000;
        @construction = null; @helping = null; builderId = -1; helperId = -1; orderFrame = -1; orderIndex = -1; tickFrame = -100000; owedSince = -1; poolFrom = 0;
    }
    int CompletedAfus()
    {
        const array<string> names = UnitHelpers::GetAllAdvancedFusionReactors();
        int n = 0;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            if (d !is null) n += d.count - aiBuilderMgr.GetUnfinishedCount(d);
        }
        return n;
    }

    // ------------------------------------------------------------ the state
    bool Reaches(int defId, const AIFloat3 &in from, const array<int> &in ids, const array<string> &in names)
    {
        const int k = ids.find(defId);
        if (k < 0) return false;
        CCircuitDef@ d = ai.GetCircuitDef(names[k]);
        for (uint i = 0; i < standing.length(); ++i) {
            float range = aiBattle.EffectiveRange(d, from, standing[i]);
            if (range <= 0.0f) range = d.GetMaxRange();
            if (MapHelpers::SqDist(from, standing[i]) <= range * range) {
                threatName = names[k] + " at " + int(from.x) + "," + int(from.z);
                return true;
            }
        }
        return false;
    }
    bool Threat()
    {
        const array<string> names = CannonNames();
        array<int> ids;
        for (uint i = 0; i < names.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(names[i]);
            ids.insertLast(d is null ? -2 : int(d.id));
        }
        for (int i = 0; i < aiBattle.GetGroundContactCount(); ++i)
            if (Reaches(aiBattle.GetGroundContactDefId(i), aiBattle.GetGroundContactPos(i), ids, names)) return true;
        for (int i = 0; i < aiBattle.GetGhostCount(); ++i)
            if (Reaches(aiBattle.GetGhostDefId(i), aiBattle.GetGhostPos(i), ids, names)) return true;
        return false;
    }
    void AddBays(int zone, int group, CCircuitDef@ d)
    {
        if (zone <= 0 || group <= 0 || d is null) return;
        array<int> ids;
        aiTerrainMgr.GetScopedReservationIds(zone, group, d, ids);
        for (uint i = 0; i < ids.length(); ++i) {
            const int state = aiTerrainMgr.GetReservationState(ids[i]);
            if (state >= 0 && state <= 3) bays.insertLast(aiTerrainMgr.GetReservationPos(ids[i]));
        }
    }
    void Bays()
    {
        bays = standing;
        CCircuitDef@ d = TurretAim::AfusDef();
        if (Global::AISettings::Role == AiRole::AIR) {
            for (uint i = 0; i < AirEcoLayout::blocks.length(); ++i)
                AddBays(AirEcoLayout::blocks[i].zone, AirEcoLayout::blocks[i].reactorGroup, d);
        } else if (CompactEco::Active())
            AddBays(aiTerrainMgr.GetLayoutInt(CompactEco::PAD + ".zone", 0), CrampedPad::Group(CompactEco::PAD, "reactor"), d);
        else if (Layout::HasSpine()) AddBays(Layout::boxZone, Layout::SpineGroup(d), d);
        // a bay whose reactor stands is in both lists: once is enough
        for (int i = int(bays.length()) - 1; i >= int(standing.length()); --i)
            for (uint k = 0; k < standing.length(); ++k)
                if (MapHelpers::SqDist(bays[i], standing[k]) < 32.0f * 32.0f) { bays.removeAt(i); break; }
    }
    void Scan()
    {
        if (ai.frame < scanFrame + Global::RoleSettings::Tech::EcoShieldScanSeconds * SECOND && ai.frame >= scanFrame) return;
        scanFrame = ai.frame;
        standing.resize(0); uncovered.resize(0);
        array<Id> ids;
        const array<string> names = UnitHelpers::GetAllAdvancedFusionReactors();
        for (uint n = 0; n < names.length(); ++n) {
            CCircuitDef@ d = ai.GetCircuitDef(names[n]);
            if (d is null || d.count <= 0) continue;
            ai.GetOwnedUnitIdsForDef(d, ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u !is null && u.GetBuildProgress() >= 1.0f) standing.insertLast(u.GetPos(ai.frame));
            }
        }
        const bool was = threatened;
        threatened = int(standing.length()) >= Global::RoleSettings::Tech::EcoShieldMinAfus && Threat();
        if (threatened != was)
            GenericHelpers::LogUtil("[EcoShields] " + (threatened ? "enemy cannon reaches the advanced fusions: " + threatName
                : "no known enemy cannon reaches the advanced fusions") + ", " + standing.length() + " standing", 1);
        if (!threatened) return;
        array<AIFloat3> shields;
        TurretAim::Collect(ShieldNames(), shields);
        for (int n = 0; n < Global::RoleSettings::Tech::EcoShieldMaximum; ++n) {
            const int slot = Slot(n);
            const int state = slot >= 0 ? aiTerrainMgr.GetReservationState(slot) : -1;
            if (state >= 1 && state <= 3) shields.insertLast(aiTerrainMgr.GetReservationPos(slot));
        }
        const float r = Global::RoleSettings::Tech::EcoShieldCover;
        for (uint i = 0; i < standing.length(); ++i) {
            bool covered = false;
            for (uint k = 0; k < shields.length() && !covered; ++k) covered = MapHelpers::SqDist(standing[i], shields[k]) <= r * r;
            if (!covered) uncovered.insertLast(standing[i]);
        }
        if (uncovered.length() == 0) shortSince = -1;
        else if (shortSince < 0) shortSince = ai.frame;
    }

    // ------------------------------------------------------------ the site
    array<AIFloat3> zoneLow, zoneHigh;
    array<int> zoneIds;
    void AddZone(int zone)
    {
        if (zone <= 0) return;
        const AIFloat3 low = aiTerrainMgr.GetZoneCorner(zone, false);
        if (low.x < 0.0f) return;
        zoneIds.insertLast(zone); zoneLow.insertLast(low); zoneHigh.insertLast(aiTerrainMgr.GetZoneCorner(zone, true));
    }
    void Zones()
    {
        zoneLow.resize(0); zoneHigh.resize(0); zoneIds.resize(0);
        if (Global::AISettings::Role == AiRole::AIR) {
            for (uint i = 0; i < AirEcoLayout::blocks.length(); ++i) {
                AddZone(AirEcoLayout::blocks[i].zone);
                for (uint e = 0; e < AirEcoLayout::blocks[i].extra.length(); ++e) AddZone(AirEcoLayout::blocks[i].extra[e]);
            }
            for (uint i = 0; i < AirEcoLayout::modules.length(); ++i) AddZone(AirEcoLayout::modules[i].zone);
            for (uint i = 0; i < AirLayout::bays.length(); ++i) AddZone(AirLayout::bays[i].envelope);
            return;
        }
        for (int i = 0; i < Layout::ZoneCount(); ++i) AddZone(Layout::ZoneAt(i));
        for (uint i = 0; i < Layout::gridZones.length(); ++i) AddZone(Layout::gridZones[i]);
        for (uint i = 0; i < CompactEco::zones.length(); ++i) AddZone(CompactEco::zones[i]);
        AddZone(Layout::fwdZone);
        for (uint i = 0; i < Layout::overflowSupportGroups.length(); ++i) AddZone(aiTerrainMgr.GetGroupZone(Layout::overflowSupportGroups[i]));
    }
    bool InZone(const AIFloat3 &in p, float margin)
    {
        for (uint i = 0; i < zoneLow.length(); ++i)
            if (p.x > zoneLow[i].x - margin && p.x < zoneHigh[i].x + margin && p.z > zoneLow[i].z - margin && p.z < zoneHigh[i].z + margin) return true;
        return false;
    }
    // The one economy zone that holds the whole footprint at p, else 0.
    int HoldingZone(const AIFloat3 &in p, float half)
    {
        for (uint i = 0; i < zoneLow.length(); ++i)
            if (p.x - half >= zoneLow[i].x && p.x + half <= zoneHigh[i].x && p.z - half >= zoneLow[i].z && p.z + half <= zoneHigh[i].z) return zoneIds[i];
        return 0;
    }
    // Reactor bays between p and its nearest turret: ahead of the turret, short of p, and no further than two bays aside.
    int Between(const AIFloat3 &in p, const array<AIFloat3> &in turrets)
    {
        int near = -1;
        float nearSq = 1.0e30f;
        for (uint i = 0; i < turrets.length(); ++i) {
            const float sq = MapHelpers::SqDist(turrets[i], p);
            if (sq < nearSq) { nearSq = sq; near = int(i); }
        }
        if (near < 0 || nearSq < 1.0f) return 0;
        const float length = sqrt(nearSq);
        const float ux = (p.x - turrets[near].x) / length, uz = (p.z - turrets[near].z) / length;
        int n = 0;
        for (uint i = 0; i < bays.length(); ++i) {
            const float dx = bays[i].x - turrets[near].x, dz = bays[i].z - turrets[near].z;
            const float along = dx * ux + dz * uz, aside = abs(dx * uz - dz * ux);
            if (along > 16.0f && along < length && aside <= 230.0f) ++n;
        }
        return n;
    }
    int Search(CCircuitUnit@ worker, CCircuitDef@ d)
    {
        if (ai.frame < searchRetry || uncovered.length() == 0) return -1;
        searchRetry = ai.frame + 15 * SECOND;
        Bays(); Zones();
        TurretAim::Refresh();
        // the turrets that serve the reactors; a factory's own are no part of the pattern
        array<AIFloat3> turrets;
        for (uint i = 0; i < TurretAim::turrets.length(); ++i)
            for (uint k = 0; k < bays.length(); ++k)
                if (MapHelpers::SqDist(TurretAim::turrets[i], bays[k]) <= 440.0f * 440.0f) { turrets.insertLast(TurretAim::turrets[i]); break; }
        const float cover = Global::RoleSettings::Tech::EcoShieldCover;
        AIFloat3 low = uncovered[0], high = uncovered[0];
        for (uint i = 1; i < uncovered.length(); ++i) {
            low.x = AiMin(low.x, uncovered[i].x); low.z = AiMin(low.z, uncovered[i].z);
            high.x = AiMax(high.x, uncovered[i].x); high.z = AiMax(high.z, uncovered[i].z);
        }
        const float half = float(AiMax(d.GetFootprintX(), d.GetFootprintZ())) * SQUARE_SIZE;
        const float step = AiMax(Step, (AiMax(high.x - low.x, high.z - low.z) + 2.0f * cover) / 22.0f);   // <= about 500 points on a wide base
        int need = Global::RoleSettings::Tech::EcoShieldAfusBetween;
        if (shortSince >= 0 && ai.frame - shortSince > Global::RoleSettings::Tech::EcoShieldRelaxSeconds * SECOND) need = AiMin(need, 1);
        const AIFloat3 from = worker.GetPos(ai.frame);
        array<AIFloat3> sites;
        array<float> scores;
        array<int> behind;
        int inside = 0, thin = 0;
        // Played (Scylla 12-29): the economy box reached further than a shield covers on every side of the reactors. After
        // EcoShieldRelaxSeconds a shield may stand on ground of the box that no planned slot holds, the most bays between first.
        const bool relaxed = shortSince >= 0 && ai.frame - shortSince > Global::RoleSettings::Tech::EcoShieldRelaxSeconds * SECOND;
        array<AIFloat3> inSites;
        array<float> inScores;
        // gaps in the box are narrow: each search there looks at the grid a quarter step on
        const float shift = relaxed ? 0.25f * step * float((ai.frame / (15 * SECOND)) % 4) : 0.0f;
        for (float z = low.z - cover + shift; z <= high.z + cover; z += step) for (float x = low.x - cover + shift; x <= high.x + cover; x += step) {
            const AIFloat3 p(x, 0.0f, z);
            if (x < 64.0f || z < 64.0f || x >= AiTerrainWidth() - 64.0f || z >= AiTerrainHeight() - 64.0f) continue;
            int covers = 0;
            for (uint i = 0; i < uncovered.length(); ++i) if (MapHelpers::SqDist(p, uncovered[i]) <= cover * cover) ++covers;
            if (covers == 0) continue;
            const bool boxed = InZone(p, half + 8.0f);
            if (boxed) ++inside;
            if (boxed && !relaxed) continue;
            const int between = Between(p, turrets);
            if (boxed) {
                if (between < 1) continue;
                const float worth = 100.0f * float(covers) + 20.0f * float(AiMin(between, 8)) - 0.02f * sqrt(MapHelpers::SqDist(p, from));
                uint b = 0;
                while (b < inScores.length() && inScores[b] >= worth) ++b;
                if (int(b) >= InPool) continue;
                inScores.insertAt(b, worth); inSites.insertAt(b, p);
                if (int(inScores.length()) > InPool) { inScores.resize(InPool); inSites.resize(InPool); }
                continue;
            }
            if (between < need) { ++thin; continue; }
            int planned = 0;
            for (uint i = standing.length(); i < bays.length(); ++i) if (MapHelpers::SqDist(p, bays[i]) <= cover * cover) ++planned;
            const float score = 100.0f * float(covers) + 8.0f * float(planned) + 4.0f * float(AiMin(between, 4))
                - 0.02f * sqrt(MapHelpers::SqDist(p, from));
            uint k = 0;
            while (k < scores.length() && scores[k] >= score) ++k;
            if (int(k) >= Pool) continue;
            scores.insertAt(k, score); sites.insertAt(k, p); behind.insertAt(k, between);
            if (int(scores.length()) > Pool) { scores.resize(Pool); sites.resize(Pool); behind.resize(Pool); }
        }
        int probes = 0, ally = 0, ground = 0, reach = 0;
        // Played (Glitters 12-29, AIR with 9 to 12 advanced fusions): the same 32 best places were refused every time.
        if (poolFrom >= int(sites.length())) poolFrom = 0;
        const int first = poolFrom;
        for (uint i = uint(first); i < sites.length() && probes < Global::RoleSettings::Tech::EcoShieldProbes; ++i) {
            poolFrom = int(i) + 1;
            bool skip = aiBattle.IsFriendlyLane(sites[i]) || T3Unstick::Cleared(sites[i], half);
            for (uint k = 0; k < avoid.length() && !skip; ++k) skip = MapHelpers::SqDist(avoid[k], sites[i]) < 160.0f * 160.0f;
            if (skip) continue;
            ++probes;
            if (!aiTerrainMgr.IsAlliedSpaceFree(d, sites[i], 0)) { ++ally; continue; }
            if (!aiTerrainMgr.CanReserveBuilding(d, sites[i], 0)) { ++ground; continue; }
            if (!aiTerrainMgr.CanReachAtSafe(worker, sites[i], worker.circuitDef.GetBuildDistance())) { ++reach; continue; }
            const int slot = aiTerrainMgr.ReservePersistentBuilding(d, sites[i], 0);
            if (slot < 0) continue;
            aiTerrainMgr.SetLayoutInt("strict.slot." + slot, 1);
            poolFrom = 0;
            const AIFloat3 at = aiTerrainMgr.GetReservationPos(slot);
            GenericHelpers::LogUtil("[EcoShields] site " + int(at.x) + "," + int(at.z) + " score " + int(scores[i]) + ", " + behind[i]
                + " reactor bays between it and the turrets, " + uncovered.length() + " of " + standing.length() + " uncovered", 1);
            return slot;
        }
        int boxTried = 0;
        for (uint i = 0; i < inSites.length() && boxTried < Global::RoleSettings::Tech::EcoShieldProbes; ++i) {
            const int zone = HoldingZone(inSites[i], half);
            if (zone <= 0) continue;
            bool skip = false;
            for (uint k = 0; k < avoid.length() && !skip; ++k) skip = MapHelpers::SqDist(avoid[k], inSites[i]) < 160.0f * 160.0f;
            if (skip) continue;
            ++boxTried;
            const int slot = aiTerrainMgr.ReserveInZone(d, inSites[i], 0, zone, 0);
            if (slot < 0) continue;
            aiTerrainMgr.SetLayoutInt(INBOX + slot, 1);
            const AIFloat3 at = aiTerrainMgr.GetReservationPos(slot);
            if (!aiTerrainMgr.IsReservationBuildable(slot) || !aiTerrainMgr.CanReachAtSafe(worker, at, worker.circuitDef.GetBuildDistance())) { Free(slot); continue; }
            aiTerrainMgr.SetLayoutInt("strict.slot." + slot, 1);
            GenericHelpers::LogUtil("[EcoShields] site " + int(at.x) + "," + int(at.z) + " on unused ground of the economy box, " + boxTried
                + " tried, " + uncovered.length() + " of " + standing.length() + " uncovered", 1);
            return slot;
        }
        if (ai.frame - logFrame > 60 * SECOND) {
            logFrame = ai.frame;
            GenericHelpers::LogUtil("[EcoShields] no site: " + uncovered.length() + " uncovered, " + inside + " points in the economy, " + thin
                + " with under " + need + " bays between, " + sites.length() + " good, " + probes + " tried from " + first + " (allies' ground " + ally
                + ", not buildable " + ground + ", out of safe reach " + reach + "); in the box " + inSites.length() + " good, " + boxTried + " tried", 1);
        }
        return -1;
    }

    // ------------------------------------------------------------ the work
    bool Live(IUnitTask@ t, int id) { return t !is null && !t.IsDead() && ai.GetTeamUnit(id) !is null; }
    bool Busy()
    {
        if (construction is null) return false;
        if (Live(construction, builderId)) {
            IBuilderTask@ bt = cast<IBuilderTask>(construction);
            if (orderIndex < 0 || bt is null || bt.target !is null || ai.frame < orderFrame + StartSeconds * SECOND) return true;
            const int slot = Slot(orderIndex);
            GenericHelpers::LogUtil("[EcoShields] builder " + builderId + " never started slot " + slot + ": site dropped", 1);
            aiBuilderMgr.AbortTask(construction);
            if (slot >= 0) { avoid.insertLast(aiTerrainMgr.GetReservationPos(slot)); Free(slot); }
            aiTerrainMgr.SetLayoutInt(ROOT + orderIndex, -1);
        } else if (!construction.IsDead()) aiBuilderMgr.AbortTask(construction);
        @construction = null; builderId = -1; orderIndex = -1; scanFrame = -100000;
        return false;
    }
    // Played (Baryon 12-29): the shield's builder was handed to the eco recovery crew in the frame of its order and
    // the site was dropped two minutes later. Its order now comes before the shared programs. Two compares per ask.
    IUnitTask@ Crew(CCircuitUnit@ u)
    {
        return u !is null && u.id == builderId && Live(construction, builderId) ? construction : null;
    }
    CCircuitUnit@ Frame()
    {
        CCircuitDef@ d = Definition();
        if (d is null || aiBuilderMgr.GetUnfinishedCount(d) == 0) return null;
        for (int n = 0; n < Global::RoleSettings::Tech::EcoShieldMaximum; ++n) {
            const int slot = Slot(n);
            CCircuitUnit@ u = slot >= 0 ? aiTerrainMgr.GetReservationUnit(slot) : null;
            if (u !is null && u.GetBuildProgress() < 1.0f) return u;
        }
        return null;
    }
    IUnitTask@ Claim(CCircuitUnit@ worker, IUnitTask@ t, int index)
    {
        if (t is null) return null;
        @construction = t; builderId = worker.id; orderFrame = ai.frame; orderIndex = index;
        return t;
    }
    IUnitTask@ Work(CCircuitUnit@ worker)
    {
        if (!Enabled() || worker is null || worker.circuitDef is null) return null;
        CCircuitDef@ d = Definition();
        if (d is null || !worker.circuitDef.CanBuild(d)) return null;
        const bool busy = Busy();
        if (busy && worker.id == builderId) return construction;
        if (!busy && CompletedAfus() < Global::RoleSettings::Tech::EcoShieldMinAfus) return null;
        CCircuitUnit@ frame = Frame();
        if (frame !is null) {
            if (busy) {   // one helper
                if (Live(helping, helperId)) return worker.id == helperId ? helping : null;
                @helping = null; helperId = -1;
            }
            if (!aiTerrainMgr.CanReachAtSafe(worker, frame.GetPos(ai.frame), worker.circuitDef.GetBuildDistance())) return null;
            SBuildTask repair = TaskB::Repair(Task::Priority::HIGH, frame, 120 * SECOND);
            repair.isActive = false;
            IUnitTask@ t = aiBuilderMgr.Enqueue(repair);
            if (!busy) return Claim(worker, t, -1);
            if (t !is null) { @helping = t; helperId = worker.id; }
            return t;
        }
        if (busy) return null;
        Scan();
        if (!threatened || uncovered.length() == 0 || aiEconomyMgr.isEnergyStalling || !d.IsBuildAllowed()) return null;
        int index = -1;
        for (int n = 0; n < Global::RoleSettings::Tech::EcoShieldMaximum; ++n) {
            const int slot = Slot(n);
            const int state = slot >= 0 ? aiTerrainMgr.GetReservationState(slot) : -1;
            if (state >= 1 && state <= 3) continue;
            if (slot >= 0) { Free(slot); aiTerrainMgr.SetLayoutInt(ROOT + n, -1); }
            if (index < 0) index = n;
        }
        if (index < 0) return null;
        const int slot = Search(worker, d);
        if (slot < 0) return null;
        if (d.maxThisUnit <= d.count) d.maxThisUnit = d.count + 1;
        IUnitTask@ t = d.IsAvailable(ai.frame) ? aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::DEFENCE, Task::Priority::HIGH, d,
            aiTerrainMgr.GetReservationPos(slot), 0.0f, false, 120 * SECOND)) : null;
        if (t !is null && !AiPinReservation(t, slot)) { aiBuilderMgr.AbortTask(t); @t = null; }
        if (t is null) { Free(slot); return null; }
        aiTerrainMgr.SetLayoutInt(ROOT + index, slot);
        GenericHelpers::LogUtil("[EcoShields] shield " + (index + 1) + " ordered: " + worker.circuitDef.GetName() + " " + worker.id
            + ", threat " + threatName, 1);
        return Claim(worker, t, index);
    }
    // Played (Glitters 12-29): the converter seat helped one advanced fusion for 3.5 minutes and never asked while the
    // cannon stood. A shield owed AskSeconds with nobody on it takes the nearest T2 constructor that only assists,
    // guards or waits. One frame test per second; the worker list is read only while a shield is owed.
    int tickFrame = -100000, owedSince = -1;
    void Tick()
    {
        if (ai.frame < tickFrame + SECOND && ai.frame >= tickFrame) return;
        tickFrame = ai.frame;
        if (!Enabled() || Busy() || CompletedAfus() < Global::RoleSettings::Tech::EcoShieldMinAfus) { owedSince = -1; return; }
        Scan();
        if (!threatened || uncovered.length() == 0) { owedSince = -1; return; }
        if (owedSince < 0) owedSince = ai.frame;
        if (ai.frame - owedSince < AskSeconds * SECOND || ai.frame < searchRetry) return;
        CCircuitDef@ d = Definition();
        if (d is null) return;
        array<Id>@ workers = OwnedEconomy::Workers(d);
        CCircuitUnit@ best = null;
        float bestSq = 2500.0f * 2500.0f;
        for (uint i = 0; i < workers.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(workers[i]);
            if (u is null || u.circuitDef is null || !u.circuitDef.CanBuild(d)
                || (Global::AISettings::Role == AiRole::TECH && !TechGrowth::Available(u))) continue;
            IUnitTask@ task = u.task;
            if (task !is null && task.GetType() != int(Task::Type::IDLE) && task.GetType() != int(Task::Type::WAIT)) {
                IBuilderTask@ b = cast<IBuilderTask>(task);
                if (b is null || (b.GetBuildType() != int(Task::BuildType::REPAIR) && b.GetBuildType() != int(Task::BuildType::GUARD))) continue;
            }
            const float sq = MapHelpers::SqDist(u.GetPos(ai.frame), uncovered[0]);
            if (sq < bestSq) { bestSq = sq; @best = u; }
        }
        if (best is null) return;
        IUnitTask@ work = Work(best);
        if (work !is null) aiBuilderMgr.AssignTask(best, work);
    }
}
