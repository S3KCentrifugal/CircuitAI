// D-307: map-opted TECH economy, independent of the full factory-pair template.
namespace CompactEco {
    const string ROOT = "tech.compact";
    array<int> groups;
    array<int> zones;
    array<int> seeds;
    array<int> projects;
    array<int> expansionRetry;
    int failedSearchFrame = -100000;
    int moduleBanks = 0;
    int moduleRetryFrame = -100000;
    int searchCursor = 0;
    AIFloat3 searchOrigin(-1.0f, 0.0f, -1.0f);

    // Owner 2026-12-25 (Coastlines Dry): TECH's normal pad (Layout::PlanSpine) is tried first on compact maps too; while
    // it stands this module is off. Else the cramped pad (cramped_pad.as) is the first bank: PAD holds its bays.
    const string PAD = "tech.pad";
    bool normalPad = false;
    int padRetryFrame = 0;
    bool Configured() { return Global::AISettings::Role == AiRole::TECH && Global::Map::Config.TechCompactEconomy; }
    bool Active() { return !normalPad && Configured() && aiTerrainMgr.IsLayoutEnabled(); }
    bool HasPad() { return aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0) > 0; }

    // Called from Layout::Plan (frame ~150, before the first lab is placed) and, until a pad stands, from GrowModule.
    bool PlanPad(CCircuitUnit@ walker)
    {
        if (!CrampedPad::Enabled() || HasPad() || Layout::nano is null || ai.frame < padRetryFrame
            || ai.frame > Global::CrampedPad::GiveUpSeconds * SECOND) return false;
        padRetryFrame = ai.frame + Global::CrampedPad::RetrySeconds * SECOND;
        const string side = Global::AISettings::Side;
        const int direction = Layout::LabFacing();
        if (!CrampedPad::Plan(PAD, Layout::nano, ai.GetCircuitDef(UnitHelpers::GetAdvFusionNameForSide(side)),
            ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(side)), direction, Global::CrampedPad::TechFusions, walker)) return false;
        const int group = CrampedPad::Group(PAD, "support"), zone = aiTerrainMgr.GetLayoutInt(PAD + ".zone", 0);
        const AIFloat3 centre = CrampedPad::Centre(PAD);
        const int seed = aiTerrainMgr.NextSlotAny(group, centre);
        const int index = int(groups.length());
        aiTerrainMgr.SetLayoutInt(ROOT + ".group" + index, group);
        aiTerrainMgr.SetLayoutInt(ROOT + ".seed" + index, seed);
        aiTerrainMgr.SetLayoutInt(ROOT + ".project" + index, -1);
        groups.insertLast(group); zones.insertLast(zone); seeds.insertLast(seed); projects.insertLast(-1); expansionRetry.insertLast(0);
        aiTerrainMgr.SetLayoutInt(ROOT + ".count", int(groups.length()));
        aiTerrainMgr.SetLayoutInt(ROOT + ".module_banks", ++moduleBanks);
        // one reactor bay past MinAfus becomes the ordinary fusion's ground
        CCircuitDef@ fusion = ai.GetCircuitDef(UnitHelpers::GetFusionNameForSide(side));
        int fusionSlot = -1;
        if (fusion !is null && CrampedPad::Count(PAD, "reactor") > Global::CrampedPad::MinAfus) {
            const int bay = aiTerrainMgr.NextSlotAny(CrampedPad::Group(PAD, "reactor"), centre);
            if (bay >= 0) {
                const AIFloat3 at = aiTerrainMgr.GetReservationPos(bay);
                aiTerrainMgr.ReleaseReservation(bay);
                fusionSlot = aiTerrainMgr.PackNearGroup(zone, fusion, group, direction, at, 0.0f, 0.0f, 0);
            }
        }
        aiTerrainMgr.SetLayoutInt(PAD + ".fusion_slot", fusionSlot);
        PlanPadLab(centre, group, walker);
        RegisterFactories();
        return true;
    }

    // The T2 bot lab beside the pad, where LabMinTurrets of its turrets reach it; else beside the first lab as before
    // (Layout::ReserveCrampedLabSlot).
    void PlanPadLab(const AIFloat3 &in centre, int group, CCircuitUnit@ walker, bool support = true)
    {
        CCircuitDef@ lab = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(Global::AISettings::Side));
        if (lab is null || Layout::labSlot >= 0) return;
        const int id = Layout::CrampedLabSite(lab, centre, Global::CrampedPad::LabRadius, walker, 32.0f, support);
        const AIFloat3 at = id >= 0 ? aiTerrainMgr.GetReservationPos(id) : AIFloat3(-1.0f, 0.0f, -1.0f);
        const int reached = id >= 0 ? aiTerrainMgr.CountGroupSlotsWithin(group, at, Layout::nano.GetBuildDistance() + 72.0f) : 0;
        GenericHelpers::LogUtil("[CrampedPad] T2 lab " + (id < 0 ? "has no room by the pad" : "at " + int(at.x) + "," + int(at.z) + " "
            + int(sqrt(MapHelpers::SqDist(at, centre))) + " from the pad, " + reached + " pad turrets in reach"), 1);
        if (id < 0) return;
        if (reached < Global::CrampedPad::LabMinTurrets) {
            aiTerrainMgr.ReleaseReservation(id);
            aiTerrainMgr.SetLayoutInt(Layout::BOX + ".lab_slot", -1);
            return;
        }
        Layout::labSlot = id;
        aiTerrainMgr.SetLayoutInt(Layout::BOX + ".lab_slot", id);
    }

    // Nuke rush: TECH refunds its first advanced lab for the silo and builds one again when the silo stands. Played
    // (Coastlines Dry, 4 of 4 such games): the freed bay went to the T1 air plant and the new lab stood off the pad with 2
    // turret slots; one frame decayed and TECH had no advanced lab, and one T2 converter, until minute 34. The pad keeps
    // a bay for it. The pad's turrets serve it, so no turret ground of its own is asked for.
    int padLabRetry = 0;
    void HoldPadLab()
    {
        if (!HasPad() || Layout::labSlot >= 0 || ai.frame < padLabRetry) return;
        padLabRetry = ai.frame + Global::CrampedPad::RetrySeconds * SECOND;
        PlanPadLab(CrampedPad::Centre(PAD), CrampedPad::Group(PAD, "support"), null, false);
    }
    // The held bay moves when this builder cannot get within reach of it (the silo can stand right beside it).
    void MovePadLab(CCircuitUnit@ builder)
    {
        if (!HasPad() || Layout::labSlot < 0 || builder is null || ai.frame < padLabRetry
            || aiTerrainMgr.CanReachAtSafe(builder, aiTerrainMgr.GetReservationPos(Layout::labSlot), builder.circuitDef.GetBuildDistance())) return;
        padLabRetry = ai.frame + Global::CrampedPad::RetrySeconds * SECOND;
        aiTerrainMgr.ReleaseReservation(Layout::labSlot);
        Layout::labSlot = -1;
        aiTerrainMgr.SetLayoutInt(Layout::BOX + ".lab_slot", -1);
        PlanPadLab(CrampedPad::Centre(PAD), CrampedPad::Group(PAD, "support"), builder, false);
    }
    // The rebuilt lab comes before the advanced fusion's helpers. Played: the chain gave every constructor to the fusion
    // until +80 metal, which one T2 converter never reached, so no lab was ordered for 8 to 20 minutes. Once only: when
    // that lab has stood, the ordinary rules refund it (D-078) and order the next one.
    bool padLabRebuilt = false;
    IUnitTask@ RebuildPadLab(CCircuitUnit@ u)
    {
        if (padLabRebuilt || !HasPad() || u is null || u.circuitDef is null || UnitHelpers::IsCommander(u.circuitDef)) return null;
        CCircuitDef@ lab = ai.GetCircuitDef(UnitHelpers::GetT2BotLabForSide(Global::AISettings::Side));
        if (lab is null || !lab.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(lab)) return null;
        if (aiBuilderMgr.GetUnfinishedCount(lab) > 0) {
            CCircuitUnit@ frame = aiBuilderMgr.FindUnfinishedNear(CrampedPad::Centre(PAD), Global::RoleSettings::Tech::ChainAssistRadius, lab);
            return frame is null ? null : aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND));
        }
        if (TechFlank::NormalLabCount() > 0) { padLabRebuilt = true; return null; }
        if (aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), lab) > 0) return null;
        return Layout::T2LabTask(300 * SECOND, u);
    }

    // The pad's own bay for definition nearest its turrets that the worker reaches; -1 when it holds none.
    int PadBay(CCircuitDef@ definition, CCircuitUnit@ worker)
    {
        if (!HasPad()) return -1;
        const string side = Global::AISettings::Side, name = definition.GetName();
        int slot = -1;
        if (name == UnitHelpers::GetFusionNameForSide(side)) {
            slot = aiTerrainMgr.GetLayoutInt(PAD + ".fusion_slot", -1);
            if (slot < 0 || aiTerrainMgr.GetReservationState(slot) != 0 || !aiTerrainMgr.IsReservationBuildable(slot)
                || !aiTerrainMgr.CanReachAt(worker, aiTerrainMgr.GetReservationPos(slot), worker.circuitDef.GetBuildDistance())) return -1;
        } else if (name == UnitHelpers::GetAdvFusionNameForSide(side)) {
            slot = aiTerrainMgr.NextReachableSlot(worker, definition, 0, CrampedPad::Group(PAD, "reactor"), 8);
        } else if (name == UnitHelpers::GetAdvEnergyConverterNameForSide(side)) {
            slot = aiTerrainMgr.NextReachableSlot(worker, definition, 0, CrampedPad::Group(PAD, "converter"), 8);
        }
        const int index = slot >= 0 ? groups.find(CrampedPad::Group(PAD, "support")) : -1;
        if (index >= 0) {
            projects[index] = slot;
            aiTerrainMgr.SetLayoutInt(ROOT + ".project" + index, slot);
        }
        return slot;
    }

    void Clear()
    {
        groups.resize(0);
        zones.resize(0);
        seeds.resize(0);
        projects.resize(0);
        expansionRetry.resize(0);
        failedSearchFrame = -100000;
        moduleBanks = 0; moduleRetryFrame = -100000;
        searchCursor = 0; searchOrigin = AIFloat3(-1.0f, 0.0f, -1.0f);
        normalPad = false; padRetryFrame = 0; padLabRetry = 0; padLabRebuilt = false;
    }

    void Adopt()
    {
        Clear();
        const int count = aiTerrainMgr.GetLayoutInt(ROOT + ".count", 0);
        for (int index = 0; index < count; ++index) {
            const int group = aiTerrainMgr.GetLayoutInt(ROOT + ".group" + index, 0);
            const int zone = aiTerrainMgr.GetGroupZone(group);
            if (group <= 0 || zone <= 0) continue;
            groups.insertLast(group);
            zones.insertLast(zone);
            seeds.insertLast(aiTerrainMgr.GetLayoutInt(ROOT + ".seed" + index, -1));
            projects.insertLast(aiTerrainMgr.GetLayoutInt(ROOT + ".project" + index, -1));
            expansionRetry.insertLast(0);
        }
        moduleBanks = aiTerrainMgr.GetLayoutInt(ROOT + ".module_banks", 0);
        // The cramped advanced lab owns its initial two support slots.
        Layout::nanoGroup = aiTerrainMgr.GetLayoutInt(Layout::BOX + ".nano_group", 0);
        Layout::labSlot = aiTerrainMgr.GetLayoutInt(Layout::BOX + ".lab_slot", -1);
        RegisterFactories();
    }

    void RegisterFactories()
    {
        aiTerrainMgr.ClearFactoryZones();
        if (Layout::nanoGroup > 0) aiTerrainMgr.AddFactoryZone(aiTerrainMgr.GetGroupZone(Layout::nanoGroup), Layout::nanoGroup);
        for (uint index = 0; index < groups.length(); ++index)
            aiTerrainMgr.AddFactoryZone(zones[index], groups[index]);
        aiTerrainMgr.SetFactoryFront(Layout::LabFacing());
    }

    int Pack(int group, CCircuitDef@ definition, CCircuitUnit@ worker)
    {
        if (group <= 0) return -1;
        const int index = groups.find(group);
        const int zone = index >= 0 ? zones[index] : aiTerrainMgr.GetGroupZone(group);
        const int slot = aiTerrainMgr.PackNearGroup(zone, definition, group,
            Layout::LabFacing(), worker.GetPos(ai.frame), 0.0f, Layout::MinNanoDist(definition), 0);
        if (slot >= 0 && !aiTerrainMgr.CanReachAt(worker, aiTerrainMgr.GetReservationPos(slot), worker.circuitDef.GetBuildDistance())) {
            aiTerrainMgr.ReleaseReservation(slot);
            return -1;
        }
        if (slot >= 0 && index >= 0) {
            projects[index] = slot;
            aiTerrainMgr.SetLayoutInt(ROOT + ".project" + index, slot);
        }
        return slot;
    }

    // The cramped lab may move onto a shelf away from the home mex centre.
    // Keep the rush locality limit around actual support sites as well as home.
    bool LocalWorker(const AIFloat3& in position, float radius)
    {
        const float limit = radius * radius;
        if (MapHelpers::SqDist(position, Layout::HomeCentre()) <= limit) return true;
        if (Layout::labSlot >= 0) {
            const AIFloat3 lab = aiTerrainMgr.GetReservationPos(Layout::labSlot);
            if (lab.x >= 0.0f && MapHelpers::SqDist(position, lab) <= limit) return true;
        }
        for (uint index = 0; index < seeds.length(); ++index) {
            const AIFloat3 seed = aiTerrainMgr.GetReservationPos(seeds[index]);
            if (seed.x >= 0.0f && MapHelpers::SqDist(position, seed) <= limit) return true;
        }
        return false;
    }

    AIFloat3 SearchOrigin()
    {
        if (Layout::labSlot >= 0) {
            const AIFloat3 lab = aiTerrainMgr.GetReservationPos(Layout::labSlot);
            if (lab.x >= 0.0f) return lab;
        }
        return Layout::HomeCentre();
    }

    // Square spiral visits every grid point, including pockets between spokes.
    AIFloat3 SearchOffset(int index)
    {
        if (index <= 0) return AIFloat3(0.0f, 0.0f, 0.0f);
        const int ring = int(ceil((sqrt(float(index + 1)) - 1.0f) * 0.5f));
        const int edge = ring * 2;
        const int offset = index - (edge - 1) * (edge - 1);
        const int side = offset / edge, along = offset % edge;
        if (side == 0) return AIFloat3(float(ring), 0.0f, float(-ring + along));
        if (side == 1) return AIFloat3(float(ring - along), 0.0f, float(ring));
        if (side == 2) return AIFloat3(float(-ring), 0.0f, float(ring - along));
        return AIFloat3(float(-ring + along), 0.0f, float(-ring));
    }

    // At most 128 footprint probes and eight economy packing searches per ask.
    // Failure waits 60 seconds then resumes, so repeated asks do not scan the
    // same blocked prefix forever. Only capacity growth searches terrain.
    // Native owns claims, loss recovery and saved IDs; Clear/Adopt owns arrays.
    // A one-turret bank commits only if the requested economy footprint fits too.
    bool ModulesOn() { return Global::RoleSettings::Tech::CompactEcoModuleColumns > 0 && Global::RoleSettings::Tech::CompactEcoModuleRows > 0; }
    int ModuleTurrets() { return Global::RoleSettings::Tech::CompactEcoModuleColumns * Global::RoleSettings::Tech::CompactEcoModuleRows; }
    bool IsModule(int group) { return ModulesOn() && aiTerrainMgr.GetGroupCount(group, false) * 4 >= ModuleTurrets() * 3; }

    // owner 2026-11-01 (16+ turrets in reach of every AFUS and converter): a
    // bank is a block of CompactEcoModuleColumns x Rows turrets, laid at once,
    // with CompactEcoModuleHaloElmos of packing ground reserved around it. The
    // nearest site whose block clears LayoutBoxMinScore and whose ground
    // around it is at least half usable wins. At most CompactEcoModuleBudget
    // sites scored per ask; a failed ask waits CompactEcoRetrySeconds.
    // Round 2 (played: Coastlines Dry, one module then "no 4x4 turret module
    // fits within 831 of (869, 3328)" while open ground lay east of the first
    // module, and 55k E/s overflowed): the spiral runs around every module
    // already laid first, then around the lab, each up to the budget, with
    // the full halo; then again with CompactEcoModuleTightHaloElmos.
    int GrowModule(CCircuitUnit@ worker, CCircuitDef@ requested, int &out buildingSlot)
    {
        buildingSlot = -1;
        if (!HasPad() && PlanPad(worker)) {
            buildingSlot = requested is null ? aiTerrainMgr.NextReachableSlot(worker, Layout::nano, zones[groups.length() - 1], groups[groups.length() - 1], 8)
                : PadBay(requested, worker);
            if (buildingSlot >= 0) return groups[groups.length() - 1];
        }
        if (!ModulesOn() || moduleBanks >= Global::RoleSettings::Tech::CompactEcoModuleBanks || ai.frame < moduleRetryFrame) return 0;
        array<AIFloat3> origins;
        for (int index = int(groups.length()) - 1; index >= 0 && origins.length() < 3; --index) {   // the three newest modules
            if (!IsModule(groups[index])) continue;
            const AIFloat3 seed = aiTerrainMgr.GetReservationPos(seeds[index]);
            if (seed.x >= 0.0f) origins.insertLast(seed);
        }
        origins.insertLast(SearchOrigin());
        const int direction = Layout::LabFacing();
        const int savedFacing = Layout::facing;
        Layout::facing = direction;   // the box helpers measure along Layout::facing
        array<float> halos = { Global::RoleSettings::Tech::CompactEcoModuleHaloElmos };
        if (Global::RoleSettings::Tech::CompactEcoModuleTightHaloElmos > 0.0f
            && Global::RoleSettings::Tech::CompactEcoModuleTightHaloElmos < halos[0])
            halos.insertLast(Global::RoleSettings::Tech::CompactEcoModuleTightHaloElmos);
        int found = 0;
        for (uint h = 0; h < halos.length() && found == 0; ++h)
            for (uint o = 0; o < origins.length() && found == 0; ++o)
                found = TryModule(worker, requested, origins[o], halos[h], direction, buildingSlot);
        Layout::facing = savedFacing;
        if (found == 0) {
            moduleRetryFrame = ai.frame + int(Global::RoleSettings::Tech::CompactEcoRetrySeconds) * SECOND;
            const int count = AiMin((Global::RoleSettings::Tech::CompactEcoSearchRings * 2 + 1) * (Global::RoleSettings::Tech::CompactEcoSearchRings * 2 + 1),
                Global::RoleSettings::Tech::CompactEcoModuleBudget);
            GenericHelpers::LogUtil("[Layout][Compact] no " + Global::RoleSettings::Tech::CompactEcoModuleColumns + "x" + Global::RoleSettings::Tech::CompactEcoModuleRows
                + " turret module fits within " + int(Global::RoleSettings::Tech::CompactEcoModuleStep * sqrt(float(count)) * 0.5f) + " of "
                + origins.length() + " origin(s); single banks meanwhile", 1);
        }
        return found;
    }

    int TryModule(CCircuitUnit@ worker, CCircuitDef@ requested, const AIFloat3 &in origin, float halo, int direction, int &out buildingSlot)
    {
        const int cols = Global::RoleSettings::Tech::CompactEcoModuleColumns, rows = Global::RoleSettings::Tech::CompactEcoModuleRows;
        const int acrossCells = cols * Layout::Across(Layout::nano, direction);
        const int depthCells = rows * Layout::Along(Layout::nano, direction);
        const float halfAcross = float(acrossCells) * SQUARE_SIZE, halfDepth = float(depthCells) * SQUARE_SIZE;
        const AIFloat3 forward = Layout::Fwd(direction);
        const int diameter = Global::RoleSettings::Tech::CompactEcoSearchRings * 2 + 1;
        const int count = AiMin(diameter * diameter, Global::RoleSettings::Tech::CompactEcoModuleBudget);
        const float margin = AiMax(halfAcross, halfDepth);
        for (int index = 0; index < count; ++index) {
            const AIFloat3 centre = origin + SearchOffset(index) * Global::RoleSettings::Tech::CompactEcoModuleStep;
            if (centre.x < margin || centre.z < margin || centre.x >= AiTerrainWidth() - margin || centre.z >= AiTerrainHeight() - margin) continue;
            if (!aiTerrainMgr.CanReachAt(worker, centre, worker.circuitDef.GetBuildDistance())) continue;
            const float score = Layout::BoxScore(centre, acrossCells, depthCells);
            if (score < Global::RoleSettings::Tech::LayoutBoxMinScore) continue;
            const float ground = aiTerrainMgr.FlatFraction(centre, direction, halfAcross + halo, halfDepth + halo, Global::RoleSettings::Tech::LayoutBoxMaxSlope)
                * aiTerrainMgr.BuildableFraction(Layout::nano, centre, halfAcross + halo, halfDepth + halo, direction);
            if (ground < 0.5f) continue;
            const int zone = aiTerrainMgr.ReserveZone(centre, direction, halfAcross + halo, halfDepth + halo, false);
            if (zone <= 0) continue;
            const int group = aiTerrainMgr.LayBand(zone, Layout::nano, centre + forward * halfDepth, direction, cols, rows, 0, false, true, false, 0);
            if (group <= 0 || aiTerrainMgr.GetGroupCount(group, false) * 4 < ModuleTurrets() * 3) {
                if (group > 0) aiTerrainMgr.ReleaseGroup(group);
                aiTerrainMgr.ReleaseZone(zone);
                continue;
            }
            const int slot = (requested is null) ? aiTerrainMgr.NextReachableSlot(worker, Layout::nano, zone, group, 8) : Pack(group, requested, worker);
            const int seed = (requested is null && slot >= 0) ? slot : aiTerrainMgr.NextSlotAny(group, centre);
            aiTerrainMgr.SetLayoutInt(ROOT + ".group" + groups.length(), group);
            aiTerrainMgr.SetLayoutInt(ROOT + ".seed" + groups.length(), seed);
            aiTerrainMgr.SetLayoutInt(ROOT + ".project" + groups.length(), slot);
            groups.insertLast(group); zones.insertLast(zone); seeds.insertLast(seed); projects.insertLast(slot);
            expansionRetry.insertLast(0);
            aiTerrainMgr.SetLayoutInt(ROOT + ".count", int(groups.length()));
            ++moduleBanks;
            aiTerrainMgr.SetLayoutInt(ROOT + ".module_banks", moduleBanks);
            RegisterFactories();
            buildingSlot = slot;
            GenericHelpers::LogUtil("[Layout][Compact] cluster=" + groups.length() + " group=" + group + " zone=" + zone
                + " module of " + aiTerrainMgr.GetGroupCount(group, false) + " turrets, block ground " + int(score * 100.0f) + "%, around it "
                + int(ground * 100.0f) + "% (halo " + int(halo) + ") at (" + int(centre.x) + ", " + int(centre.z) + ")", 1);
            return group;
        }
        return 0;
    }

    int Grow(CCircuitUnit@ worker, CCircuitDef@ requested, int &out buildingSlot)
    {
        buildingSlot = -1;
        if (Layout::nano is null || worker is null || worker.circuitDef is null
            || groups.length() >= uint(Global::RoleSettings::Tech::CompactEcoMaxClusters)) return 0;
        {
            const int module = GrowModule(worker, requested, buildingSlot);
            if (module > 0) return module;
        }
        if (ai.frame - failedSearchFrame < int(Global::RoleSettings::Tech::CompactEcoRetrySeconds) * SECOND) return 0;
        const int direction = Layout::LabFacing();
        const AIFloat3 forward = Layout::Fwd(direction);
        const AIFloat3 origin = SearchOrigin();
        if (MapHelpers::SqDist(origin, searchOrigin) > 1.0f) {
            searchOrigin = origin; searchCursor = 0;
        }
        const float halfWidth = float(Layout::Across(Layout::nano, direction)) * SQUARE_SIZE;
        const float halfDepth = float(Layout::Along(Layout::nano, direction)) * SQUARE_SIZE;
        const float margin = AiMax(halfWidth, halfDepth);
        const int diameter = Global::RoleSettings::Tech::CompactEcoSearchRings * 2 + 1;
        const int count = diameter * diameter;
        if (count <= 0) return 0;
        int packingAttempts = 0;
        for (int tried = 0; tried < AiMin(count, Global::RoleSettings::Tech::CompactEcoSearchBudget); ++tried) {
            const AIFloat3 centre = origin + SearchOffset(searchCursor) * Global::RoleSettings::Tech::CompactEcoSearchStep;
            searchCursor = (searchCursor + 1) % count;
            if (centre.x < margin || centre.z < margin || centre.x >= AiTerrainWidth() - margin || centre.z >= AiTerrainHeight() - margin) continue;
            if (!aiTerrainMgr.CanReachAt(worker, centre, worker.circuitDef.GetBuildDistance())) continue;
            if (!aiTerrainMgr.CanReserveBuilding(Layout::nano, centre, direction)) continue;
            const int zone = aiTerrainMgr.ReserveZone(centre, direction, halfWidth, halfDepth, false);
            if (zone <= 0) continue;
            const int group = aiTerrainMgr.LayBand(zone, Layout::nano, centre + forward * halfDepth,
                direction, 1, 1, 0, true, true, false, 0);
            const bool supported = group > 0 && aiTerrainMgr.GetGroupCount(group, false) == 1
                && aiTerrainMgr.GetGroupActivationState(group) == 0;
            int slot = -1;
            if (supported) {
                if (requested is null) slot = aiTerrainMgr.NextReachableSlot(worker, Layout::nano, zone, group, 1);
                else { ++packingAttempts; slot = Pack(group, requested, worker); }
            }
            if (slot < 0) {
                if (group > 0) aiTerrainMgr.ReleaseGroup(group);
                aiTerrainMgr.ReleaseZone(zone);
                if (packingAttempts >= Global::RoleSettings::Tech::CompactEcoPackingAttempts) break;
                continue;
            }
            aiTerrainMgr.SetLayoutInt(ROOT + ".group" + groups.length(), group);
            const int seed = requested is null ? slot : aiTerrainMgr.NextSlotAny(group, centre);
            aiTerrainMgr.SetLayoutInt(ROOT + ".seed" + groups.length(), seed);
            aiTerrainMgr.SetLayoutInt(ROOT + ".project" + groups.length(), slot);
            groups.insertLast(group); zones.insertLast(zone); seeds.insertLast(seed); projects.insertLast(slot);
            expansionRetry.insertLast(0);
            aiTerrainMgr.SetLayoutInt(ROOT + ".count", int(groups.length()));
            RegisterFactories();
            buildingSlot = slot;
            searchCursor = 0;
            GenericHelpers::LogUtil("[Layout][Compact] cluster=" + groups.length() + " group=" + group
                + " zone=" + zone + " turrets=1 adaptive at (" + int(centre.x) + ", " + int(centre.z) + ")", 1);
            return group;
        }
        failedSearchFrame = ai.frame;
        GenericHelpers::LogUtil("[Layout][Compact] no reachable supported site; bounded retry pending", 1);
        return 0;
    }

    int Extend(CCircuitUnit@ worker, uint index)
    {
        const int group = groups[index];
        const int direction = Layout::LabFacing();
        const float spacing = float(AiMax(Layout::Across(Layout::nano, direction), Layout::Along(Layout::nano, direction))
            + Global::RoleSettings::Tech::CompactEcoGapCells) * 2.0f * SQUARE_SIZE;
        const int slot = aiTerrainMgr.PackNearGroup(zones[index], Layout::nano, group, direction,
            aiTerrainMgr.GetReservationPos(seeds[index]), Global::RoleSettings::Tech::CompactEcoTurretSpread, spacing, group);
        if (slot >= 0 && aiTerrainMgr.CanReachAt(worker, aiTerrainMgr.GetReservationPos(slot), worker.circuitDef.GetBuildDistance())) return slot;
        if (slot >= 0) aiTerrainMgr.ReleaseReservation(slot);
        expansionRetry[index] = ai.frame + int(Global::RoleSettings::Tech::CompactEcoRetrySeconds) * SECOND;
        return -1;
    }

    IUnitTask@ Order(int slot, Task::BuildType type, Task::Priority priority, CCircuitDef@ definition, int timeout, bool fresh)
    {
        if (slot < 0) return null;
        IUnitTask@ task = aiBuilderMgr.Enqueue(TaskB::Common(type, priority, definition,
            aiTerrainMgr.GetReservationPos(slot), 0.0f, true, timeout));
        if (task is null) { if (fresh) aiTerrainMgr.ReleaseReservation(slot); return null; }
        if (!AiPinReservation(task, slot)) { aiBuilderMgr.AbortTask(task); return null; }
        if (type == Task::BuildType::NANO) TurretAim::Ordered(slot);
        return task;
    }

    IUnitTask@ NanoTask(CCircuitUnit@ worker, Task::Priority priority)
    {
        int slot = -1;
        // Try the cramped lab's support first, but its old two-slot template
        // can be unbuildable on this map. It must not prevent independent
        // economy banks. An unusable pocket cannot veto other patches either.
        if (Layout::nanoGroup > 0)
            slot = aiTerrainMgr.NextReachableSlot(worker, Layout::nano, aiTerrainMgr.GetGroupZone(Layout::nanoGroup), Layout::nanoGroup, 8);
        for (uint index = 0; slot < 0 && index < groups.length(); ++index) {
            slot = aiTerrainMgr.NextReachableSlot(worker, Layout::nano, zones[index], groups[index], 8);
        }
        // O(C) group checks, at most eight bounded native packing searches.
        // Failed extensions cool down independently; a full bank costs no probe.
        int attempts = 0;
        for (uint index = 0; slot < 0 && index < groups.length(); ++index) {
            if (ai.frame < expansionRetry[index] || aiTerrainMgr.GetGroupCount(groups[index], false)
                >= Global::RoleSettings::Tech::CompactEcoColumns * Global::RoleSettings::Tech::CompactEcoRows) continue;
            if (++attempts > Global::RoleSettings::Tech::CompactEcoPackingAttempts) break;
            slot = Extend(worker, index);
        }
        if (slot < 0) Grow(worker, null, slot);
        return Order(slot, Task::BuildType::NANO, priority, Layout::nano, 120 * SECOND, false);
    }

    IUnitTask@ Place(Task::BuildType type, Task::Priority priority, CCircuitDef@ definition, int timeout, CCircuitUnit@ worker)
    {
        if (worker is null || worker.circuitDef is null || !worker.circuitDef.CanBuild(definition)) return null;
        const int bay = PadBay(definition, worker);
        if (bay >= 0) return Order(bay, type, priority, definition, timeout, false);
        int slot = -1;
        // owner 2026-11-01: the turret modules' ground first (16+ in reach)
        for (uint index = 0; slot < 0 && index < groups.length(); ++index) if (IsModule(groups[index])) slot = Pack(groups[index], definition, worker);
        // a module that fits is grown before a structure goes beside a lone turret
        if (slot < 0 && ModulesOn()) GrowModule(worker, definition, slot);
        if (slot < 0) slot = Pack(Layout::nanoGroup, definition, worker);
        for (uint index = 0; slot < 0 && index < groups.length(); ++index) if (!IsModule(groups[index])) slot = Pack(groups[index], definition, worker);
        if (slot < 0) Grow(worker, definition, slot);
        // Small banks hold individual reactors/converters. Every footprint is
        // still within native-verified turret reach; no long set or loose spiral.
        return Order(slot, type, priority, definition, timeout, true);
    }

    // The air plants: no planned box means Layout::OrderFactory has no site and
    // the old spiral searched the start, where the first lab stands (played:
    // Coastlines Dry, armap aborted 10-13 times from min 18 to 45, no air
    // constructor, so nothing ordered a third advanced fusion). A bank's
    // ground, as for the reactors.
    IUnitTask@ OrderFactory(CCircuitDef@ definition, CCircuitUnit@ worker, int timeout)
    {
        if (!Active() || definition is null || worker is null || worker.circuitDef is null || !worker.circuitDef.CanBuild(definition)) return null;
        int slot = Pack(Layout::nanoGroup, definition, worker);
        for (uint index = 0; slot < 0 && index < groups.length(); ++index) slot = Pack(groups[index], definition, worker);
        if (slot < 0) return null;
        const AIFloat3 p = aiTerrainMgr.GetReservationPos(slot);
        IUnitTask@ task = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::NOW, definition, p, null, 0.0f, false, true, timeout));
        if (task is null) { aiTerrainMgr.ReleaseReservation(slot); return null; }
        if (!AiPinReservation(task, slot)) { aiBuilderMgr.AbortTask(task); return null; }
        GenericHelpers::LogUtil("[Layout][Compact] " + definition.GetName() + " on a bank's ground at (" + int(p.x) + ", " + int(p.z) + ")", 1);
        return task;
    }

    IUnitTask@ SupportTask(CCircuitUnit@ worker)
    {
        if (!Active() || Layout::nano is null || !worker.circuitDef.CanBuild(Layout::nano)
            || !Layout::nano.IsAvailable(ai.frame) || aiEconomyMgr.metal.current < Layout::nano.costM
            || Layout::TurretsCapped()) return null;
        // Stable seed/project IDs avoid per-worker global reservation/unit scans:
        // O(C log R) once seeded, C <= 24 banks and R native reservations. A
        // missing seed may resolve another built member with one O(R) scan.
        // Claims/frames are live; native loss recovery owns destruction,
        // Clear/Adopt owns lifetime.
        // Further turrets still use ordinary income/power policy. No growth here.
        for (uint index = 0; index < groups.length(); ++index) {
            const int group = groups[index];
            const int seedState = aiTerrainMgr.GetReservationState(seeds[index]);
            const int projectState = aiTerrainMgr.GetReservationState(projects[index]);
            if ((seedState >= 1 && seedState <= 3) || projectState < 1 || projectState > 3) continue;
            // Ordinary turret growth may have started a different member first.
            const int built = aiTerrainMgr.NextBuilt(group, worker.GetPos(ai.frame));
            if (built >= 0) {
                seeds[index] = built;
                aiTerrainMgr.SetLayoutInt(ROOT + ".seed" + index, built);
                continue;
            }
            const int slot = aiTerrainMgr.NextReachableSlot(worker, Layout::nano, zones[index], group, 8);
            if (slot < 0) continue;
            IUnitTask@ task = Order(slot, Task::BuildType::NANO, Task::Priority::HIGH, Layout::nano, 120 * SECOND, false);
            if (task !is null) {
                seeds[index] = slot;
                aiTerrainMgr.SetLayoutInt(ROOT + ".seed" + index, slot);
            }
            return task;
        }
        return null;
    }
}
