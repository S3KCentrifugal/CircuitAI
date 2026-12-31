#include "air_operations.as"
#include "air_steady_waves.as"
#include "../../helpers/spatial/air_home.as"

// AIR's immediate reserve: shared tasks and target identities, no per-frame orders.
namespace AirBaseResponse {
    array<CRouteTask@> groups(4);
    array<int> targets(4, -1);
    array<AIFloat3> aims(4);
    dictionary members;
    dictionary waiting;
    CRouteTask@ reserve;
    AIFloat3 assembly;
    int waitingSince = -1;
    float groundCost = 0, aaCost = 0;
    int updated = -100000, lastSeen = -100000;
    bool contact = false, bomberContact = false, spottersReady = false;
    // Late-game load, item 1 of util/PerfOptions.h
    int bomberCount = 0;                  // bombers on the support target
    float bomberDamage = 0, bomberNeed = 0;
    array<float> freeBombs(2, -1.0f);     // this tick, all / beyond the wave reserve; counted when first needed
    int bomberSeen = -100000, bomberLast = -100000;  // target last in sight; a target last chosen
    bool Steady() { return Global::RoleSettings::Air::BomberSupportEnabled && AiPerfItem(1); }
    bool BombersEnough() {
        return Steady() && AirMath::BomberSupportEnough(bomberCount, bomberDamage, bomberNeed,
            Global::RoleSettings::Air::BomberSupportMinBombers);
    }
    bool WorthBombing(float cost, const AIFloat3 &in p) {
        const float minimum = Global::RoleSettings::Air::BomberSupportMinMetal;
        if (cost >= minimum) return true;
        const float radius = Global::RoleSettings::Air::BomberSupportGroupRadius;
        float sum = 0;
        for (int i = 0; i < aiBattle.GetGroundContactCount() && sum < minimum; ++i)
            if (MapHelpers::SqDist(p, aiBattle.GetGroundContactPos(i)) <= radius*radius) sum += aiBattle.GetGroundContactCost(i);
        return sum >= minimum;
    }
    bool OwnBase(const AIFloat3 &in p) {
        return AirMath::BaseContact(MapHelpers::SqDist(p, Global::Map::StartPos), Global::RoleSettings::Air::BaseResponseRadius);
    }
    // Held bombers kept for the next wave: raiders in an ally's base took every one (Pawn Retreat, All That
    // Glitters: no wave at all). An attack on this AI's own base still gets them.
    int WaveReserve(const AIFloat3 &in p) {
        return AirSteady::Enabled() && AirEconomy::t2 > 0 && !OwnBase(p) ? Global::RoleSettings::Air::SteadyWaveReserve : 0;
    }
    // Bombs of every bomber the support could take now, on it or at home beyond the reserve.
    float FreeBombs(int reserve) {
        array<Id>@ ids = ai.GetOwnedUnitIds();
        float sum = 0;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!Free(u) || Kind(u.circuitDef) != 1) continue;
            if (reserve > 0 && AirWaves::heldBombers.exists("" + ids[i])) { --reserve; continue; }
            sum += aiBattle.BombLoad(u.circuitDef);
        }
        return sum;
    }
    // Owner 2026-12-31: bombers sent in ones and twos at targets they could not kill left none
    // for the waves (Scylla: 25 bombers, no wave). A target needs enough free bombs for one kill.
    bool CanKill(int contactIndex) {
        if (!AirSteady::Enabled() || AirEconomy::t2 == 0) return true;
        const int reserve = WaveReserve(aiBattle.GetGroundContactPos(contactIndex));
        const uint k = reserve > 0 ? 1 : 0;
        if (freeBombs[k] < 0) freeBombs[k] = FreeBombs(reserve);
        return freeBombs[k] >= AirMath::BomberSupportDamage(aiBattle.GetGroundContactHealth(contactIndex), 1.0f,
            Global::RoleSettings::Air::StrikePassFraction);
    }
    int JoinNearestBombers(array<Id>@ ids) {
        if (BombersEnough()) return 0;
        array<CCircuitUnit@> bombers;
        array<float> distances;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || members.exists("" + ids[i]) || !Free(u) || Kind(u.circuitDef) != 1) continue;
            bombers.insertLast(u); distances.insertLast(MapHelpers::SqDist(u.GetPos(ai.frame), aims[1]));
        }
        int joined = 0;
        while (bombers.length() > 0 && !BombersEnough()) {
            uint near = 0;
            for (uint i = 1; i < bombers.length(); ++i) if (distances[i] < distances[near]) near = i;
            CCircuitUnit@ u = bombers[near];
            bombers.removeAt(near); distances.removeAt(near);
            IUnitTask@ task = TaskFor(u);
            if (task is null) continue;
            if (aiMilitaryMgr.TransferUnit(u, task)) ++joined;
            else { members.delete("" + u.id); Invariants::Violation("INV-140", "" + u.id, "base response transfer failed"); }
        }
        return joined;
    }
    // The support target changed to a smaller one: the bombers farthest from it go home.
    void ReleaseSurplusBombers() {
        CRouteTask@ group = groups[1];
        const float limit = bomberNeed * Global::RoleSettings::Air::BomberSupportReleaseFactor;
        if (group is null || group.IsDead() || bomberNeed <= 0 || bomberDamage <= limit) return;
        array<string>@ keys = members.getKeys();
        array<CCircuitUnit@> bombers;
        array<float> distances;
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (u is null || u.task !is group) continue;
            bombers.insertLast(u); distances.insertLast(MapHelpers::SqDist(u.GetPos(ai.frame), aims[1]));
        }
        int released = 0;
        while (bombers.length() > 0) {
            uint far = 0;
            for (uint i = 1; i < bombers.length(); ++i) if (distances[i] > distances[far]) far = i;
            CCircuitUnit@ u = bombers[far];
            bombers.removeAt(far); distances.removeAt(far);
            const float load = aiBattle.BombLoad(u.circuitDef);
            if (bomberCount <= Global::RoleSettings::Air::BomberSupportMinBombers || bomberDamage - load < limit) break;
            members.delete("" + u.id);
            IUnitTask@ home = AirWaves::MakeTask(u);
            if (home is null || !aiMilitaryMgr.TransferUnit(u, home)) { members.set("" + u.id, 1); break; }
            --bomberCount; bomberDamage -= load; ++released;
        }
        if (released > 0) GenericHelpers::LogUtil("[AIR][BomberSupport] released=" + released + " kept=" + bomberCount, 1);
    }
    bool Active() { return AirEconomy::Active() && Global::RoleSettings::Air::BaseResponseEnabled; }
    bool Emergency() { return Active() && contact; }
    bool InBase(const AIFloat3 &in p) {
        // The outer radius of a frontline ally can cross into enemy territory.
        // Keep cliff/edge intrusions on our side without claiming enemy bases.
        if (!AirHome::Friendly(p)) return false;
        // D-368: while the first advanced plant's cost is being banked, only this AI's own
        // base is a contact; the allies' bases are their fronts' business until then
        // (played: 50 Shadows and 46 EMP bats for allied bases at +10 metal, no plant at 26 min)
        if (AirEconomy::t2 == 0 && !AirEconomy::ProductionFunded())
            return AirMath::BaseContact(MapHelpers::SqDist(p, Global::Map::StartPos), Global::RoleSettings::Air::BaseResponseRadius);
        for (uint i = 0; i < WallHelpers::starts.length(); ++i)
            if (AirMath::BaseContact(MapHelpers::SqDist(p, WallHelpers::starts[i]), Global::RoleSettings::Air::BaseResponseRadius)) return true;
        return false;
    }
    bool Free(CCircuitUnit@ u) {
        if (u is null || u.GetBuildProgress() < 1.0f || !u.circuitDef.IsAbleToFly()
            || u.circuitDef.GetBuildSpeed() > 0 || Team::Ferry::IsFerryTransport(u.circuitDef)
            || u.id == Team::Ferry::buildingId || AirOperations::Committed(u.id) || AirScoutSweep::Flying(u.id)
            || u.GetRulesParam("carrier_host_unit_id", -1) >= 0) return false;
        IUnitTask@ task = u.task;
        if (task is null) return true;
        if (task.GetType() == int(Task::Type::PLAYER) || task.GetType() == int(Task::Type::RETREAT)
            || task.IsExternalControlled()) return false;
        IFighterTask@ fight = cast<IFighterTask>(task);
        if (fight !is null && fight.GetFightType() == int(Task::FightType::FERRY)) return false;
        CAirWaveTask@ wave = cast<CAirWaveTask>(task);
        return wave is null || wave.IsDead(); // offensive commitments are never recalled
    }
    int Kind(const CCircuitDef@ d) {
        // Pure fighters cannot damage a ground incursion. Leave them on the
        // interceptor wall and available for bomber-wave ownership (D-277).
        if (AirScreen::IsFighter(d)) return -1;
        if (!d.HasSurfToLand()) return -1;
        // A nuclear missile is not a weapon for our own base (AirLiches).
        if (Global::RoleSettings::Air::LichesEnabled && AirLiches::IsLiche(d)) return -1;
        if (d.GetTargetMinCost() > 0) return 3; // JSON-opted fortress, separate from cheap gunships
        return (AirWaves::IsWaveBomber(d) || (Global::RoleSettings::Air::BomberSupportEnabled
            && Global::RoleSettings::Air::BomberSupportDefinitions.find(d.GetName()) >= 0)) ? 1 : 0;
    }
    bool Heavy(const CCircuitDef@ d) {
        // Same authoritative gantry-exclusive roster as the offensive wave policy.
        return d !is null && AirOperations::groundHeavyDefs.find(d.GetName()) >= 0;
    }
    void Forget(int id) {
        const string key = "" + id;
        AirRaids::held.delete(key); AirRaids::joining.delete(key);
        AirWaves::heldBombers.delete(key); AirWaves::heldFighters.delete(key);
        AirProduction::home.delete(key); AirScreen::Removed(id);
    }
    IUnitTask@ TaskFor(CCircuitUnit@ u) {
        if (!Active() || !Free(u)) return null;
        const int kind = Kind(u.circuitDef);
        if (kind == 1 ? !bomberContact : !contact) return null;
        if (kind < 0 || groups[kind] is null || groups[kind].IsDead()) return null;
        if (kind == 1 && !members.exists("" + u.id) && BombersEnough()) return null;
        if (kind == 1 && !members.exists("" + u.id) && AirWaves::IsWaveBomber(u.circuitDef)
            && int(AirWaves::heldBombers.getSize()) <= WaveReserve(aims[1])) return null;
        // Let the existing interceptor controller answer simultaneous aircraft.
        if (kind == 2 && AirScreen::IntrusionCost() > 0) return null;
        if (kind == 0 && !members.exists("" + u.id)) {
            if (reserve is null || reserve.IsDead()) {
                // Bounded allied-start candidates; no unit-by-unit world scan.
                // Prefer the least exposed friendly assembly site, then home.
                assembly = Global::Map::StartPos;
                float risk = aiBattle.AirThreat(assembly);
                for (uint i = 0; i < WallHelpers::starts.length(); ++i) {
                    const AIFloat3 p = WallHelpers::starts[i];
                    if (!AirHome::Friendly(p)) continue;
                    const float candidate = aiBattle.AirThreat(p);
                    if (candidate < risk) { risk = candidate; assembly = p; }
                }
                @reserve = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
                if (reserve is null) return null;
                reserve.SetAirControl(true); reserve.SetHoldPosition(true);
                reserve.SetTraversal(true, 96.0f, false);
                reserve.SetLanes(12, 96.0f, 1.0f);
                array<AIFloat3> route = {AirScreen::Clamp(assembly + AIFloat3(0,0,64)), AirScreen::Clamp(assembly)};
                reserve.SetRoute(route);
            }
            if (waitingSince < 0 && u.circuitDef.GetName() != "corbw") waitingSince = ai.frame;
            waiting.set("" + u.id, true);
            u.SetIdleMode(0); u.SetFireState(2); Forget(u.id);
            return reserve;
        }
        u.SetIdleMode(0); u.SetFireState(2);
        if (kind == 1 && !members.exists("" + u.id)) { ++bomberCount; bomberDamage += aiBattle.BombLoad(u.circuitDef); }
        members.set("" + u.id, kind);
        Forget(u.id);
        return groups[kind];
    }
    void ClearGroup(int kind) {
        CRouteTask@ old = groups[kind];
        @groups[kind] = null; targets[kind] = -1;
        if (kind == 1) { bomberCount = 0; bomberDamage = 0; bomberNeed = 0; }
        if (old !is null && !old.IsDead()) old.Abort();
    }
    void Reset() {
        contact = false; bomberContact = false; spottersReady = false;
        aiBattle.ClearAirSpotterDefs();
        for (int i = 0; i < 4; ++i) ClearGroup(i);
        members.deleteAll(); updated = -100000; lastSeen = -100000;
        ClearReserve(); groundCost = 0; aaCost = 0;
    }
    void ClearReserve() {
        CRouteTask@ old = reserve; @reserve = null;
        waiting.deleteAll(); waitingSince = -1;
        if (old !is null && !old.IsDead()) old.Abort();
    }
    int Required(float aircraftCost) {
        return AirMath::DefenceWave(groundCost, aaCost, aircraftCost,
            Global::RoleSettings::Air::BaseResponseGroundRatio, Global::RoleSettings::Air::BaseResponseAaRatio,
            Global::RoleSettings::Air::BaseResponseMinWave, Global::RoleSettings::Air::BaseResponseMaxWave);
    }
    void ReleaseReserve() {
        array<string>@ keys = waiting.getKeys();
        array<string> assembled;
        float cost = 0;
        int damageUnits = 0, assembledDamage = 0;
        const float radius = AiMax(64.0f, Global::RoleSettings::Air::BaseResponseAssemblyRadius);
        for (uint i = 0; i < keys.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (!Free(u) || reserve is null || u.task !is reserve) { waiting.delete(keys[i]); continue; }
            // EMP support joins the release but cannot satisfy its lethal
            // strength requirement. Otherwise a Shuriken-only cohort can
            // repeatedly stun a foothold without ever destroying it.
            const bool damage = u.circuitDef.GetName() != "corbw";
            if (damage) { cost += u.circuitDef.costM; ++damageUnits; }
            if (MapHelpers::SqDist(u.GetPos(ai.frame), assembly) <= radius*radius) {
                assembled.insertLast(keys[i]);
                if (damage) ++assembledDamage;
            }
        }
        if (waiting.isEmpty()) { waitingSince = -1; return; }
        if (!contact || groups[0] is null || groups[0].IsDead()) return;
        if (damageUnits == 0) { waitingSince = -1; return; }
        const int wanted = Required(cost / float(damageUnits));
        const int age = ai.frame - waitingSince;
        const int deadline = AiMax(1, Global::RoleSettings::Air::BaseResponseMaxWaitSeconds)*SECOND;
        if (!AirMath::DefenceRelease(damageUnits, assembledDamage, wanted, age, deadline)) return;
        // Full releases use assembled units. The deadline explicitly also
        // releases late arrivals: production/path stalls must not wait forever.
        @keys = age >= deadline ? waiting.getKeys() : @assembled;
        keys.sortAsc(); int joined = 0;
        const int limit = AiMax(wanted, Global::RoleSettings::Air::BaseResponseMaxWave);
        for (uint i = 0; i < keys.length() && joined < limit; ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(keys[i]));
            if (!Free(u)) continue;
            if (!aiMilitaryMgr.TransferUnit(u, groups[0])) continue;
            waiting.delete(keys[i]); members.set(keys[i], 0); ++joined;
        }
        if (joined == 0) Invariants::Violation("INV-165", "gunship cohort", "eligible defense release transferred no aircraft");
        else GenericHelpers::LogUtil("[AIR][BaseResponse] wave=" + joined + " wanted=" + wanted
            + " aaMetal=" + aaCost + " groundMetal=" + groundCost + " age=" + age/SECOND
                + " lethal=" + damageUnits + " reason=" + (age >= deadline ? "deadline" : "assembled"), 1);
        // A partial transfer/remainder keeps its oldest waiting deadline.
        if (waiting.isEmpty()) waitingSince = -1;
    }
    void Tick() {
        if (AiPerfEnabled) AiPerfBeginLabel("air-base-response");
        TickNow();
        if (AiPerfEnabled) AiPerfEndLabel();
    }
    void TickNow() {
        if (!Active() || ai.frame-updated < SECOND) return;
        updated = ai.frame;
        AirHome::Refresh(); AirOperations::InitHeavyRoster();
        if (!spottersReady) {
            aiBattle.ClearAirSpotterDefs();
            for (uint i = 0; i < Global::RoleSettings::Air::BomberSupportSpotters.length(); ++i)
                aiBattle.AddAirSpotterDef(ai.GetCircuitDef(Global::RoleSettings::Air::BomberSupportSpotters[i]));
            spottersReady = true;
        }
        bool bomberBase = false;
        array<int> selected(3, -1);
        array<float> scores(3, -1.0f);
        bool selectedGunshipPriority = false;
        bool sawGunshipPriority = false;
        const bool steady = Steady();
        int held = -1; bool heldBase = false; float heldCost = 0;
        freeBombs[0] = -1.0f; freeBombs[1] = -1.0f;
        const int contacts = aiBattle.GetGroundContactCount();
        for (int i = 0; i < contacts; ++i) {
            const AIFloat3 p = aiBattle.GetGroundContactPos(i);
            const bool inBase = InBase(p);
            const CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
            if (d is null) continue;
            const int id = aiBattle.GetGroundContactId(i);
            if (steady && id == targets[1]) {
                held = i; heldBase = inBase; heldCost = d.costM;
                if (aiBattle.IsGroundContactInLos(i)) bomberSeen = ai.frame;
            }
            // Base defense wins over front support. Within that tier, cost is
            // authoritative (no incumbent bonus). One contact pass per second,
            // only improving candidates need the bounded spotter/threat query.
            if (Global::RoleSettings::Air::BomberSupportEnabled && aiBattle.IsGroundContactInLos(i)
                && AirMath::PreferBomberSupport(inBase, d.costM, bomberBase, scores[1])
                && (!steady || WorthBombing(d.costM, p))
                && CanKill(i)
                && (inBase || aiBattle.InAirSpotterSight(p))
                && aiBattle.AirThreatAlong(Global::Map::StartPos, p, Global::RoleSettings::Air::StrikeCorridorPadding)
                    <= Global::RoleSettings::Air::BomberSupportMaxThreat) {
                selected[1] = i; scores[1] = d.costM; bomberBase = inBase;
            }
            if (!inBase) continue;
            // Reuse the existing shared contact pass, not a per-aircraft enemy
            // query. No persistent cache: current observed definitions are read
            // once per response tick. O(C) selection, unchanged one-second cadence.
            const bool gunshipPriority = AirMath::DefensiveGunshipPriority(
                Global::RoleSettings::Air::BaseResponsePrioritizeAntiAir,
                d.HasSurfToAir(), d.IsRoleAny(Unit::Role::AA.mask), d.IsMobile(), d.costM,
                Global::RoleSettings::Air::BaseResponseLightStaticAntiAirMaximumMetal);
            sawGunshipPriority = sawGunshipPriority || gunshipPriority;
            const float score = (d.HasSurfToLand() || d.HasSurfToAir() ? 100000.0f : 0.0f)
                + (d.GetBuildSpeed() > 0 ? 50000.0f : 0.0f) + d.costM;
            for (int k = 0; k < 3; ++k) {
                if (k == 1 && Global::RoleSettings::Air::BomberSupportEnabled) continue;
                if (!AirMath::DefensiveBomberTarget(k == 1, d.IsMobile(), Heavy(d))) continue;
                // Stable targets avoid churning orders as a formation moves.
                // Fortress guns must not be held on a cheap raider by the
                // ordinary gunship group's 25k retention bonus. Value/AA and a
                // proportional 15% hysteresis permit immediate heavy response.
                const float rank = k == 2
                    ? d.costM * (d.IsRoleAny(Unit::Role::AA.mask | Unit::Role::COMM.mask) ? 2.0f : 1.0f)
                        * (targets[3] == id ? 1.15f : 1.0f)
                    : score + (targets[k] == id ? 25000.0f : 0.0f);
                const bool prefer = k == 0
                    ? AirMath::PreferDefensiveGunshipTarget(gunshipPriority, rank, selectedGunshipPriority, scores[k])
                    : rank > scores[k];
                if (prefer) {
                    scores[k] = rank; selected[k] = i;
                    if (k == 0) selectedGunshipPriority = gunshipPriority;
                }
            }
        }
        if (sawGunshipPriority && !selectedGunshipPriority)
            Invariants::Violation("INV-192", "gunship-defense", "observed priority AA lost to a lower target tier");
        const bool previous = contact;
        contact = selected[0] >= 0;
        const int hold = Global::RoleSettings::Air::BomberSupportHoldSeconds*SECOND;
        if (steady) {
            if (held >= 0 && groups[1] !is null && !groups[1].IsDead() && ai.frame - bomberSeen <= hold
                && (selected[1] < 0 || AirMath::KeepBomberSupport(heldBase, heldCost, bomberBase, scores[1],
                    Global::RoleSettings::Air::BomberSupportSwitchFactor))
                && aiBattle.AirThreatAlong(Global::Map::StartPos, aiBattle.GetGroundContactPos(held),
                    Global::RoleSettings::Air::StrikeCorridorPadding) <= Global::RoleSettings::Air::BomberSupportMaxThreat) {
                selected[1] = held; scores[1] = heldCost; bomberBase = heldBase;
            }
            if (selected[1] >= 0) bomberLast = ai.frame;
        } else if (Global::RoleSettings::Air::BomberSupportEnabled && contact && !bomberBase) selected[1] = -1;
        bomberContact = selected[1] >= 0;
        const bool bombersWait = steady && !bomberContact && groups[1] !is null && ai.frame - bomberLast <= hold;
        if (contact) lastSeen = ai.frame;
        // owner 2026-11-12: the nearest FRONTs send fast defense to the same spot
        AirEmergencyDefense::Announce(contact, contact ? aiBattle.GetGroundContactPos(selected[0]) : AIFloat3(-1.0f, 0.0f, -1.0f));
        if (contact != previous) {
            GenericHelpers::LogUtil("[AIR][BaseResponse] contact=" + contact, 1);
            // owner 2026-11-03: the due scout package flies what is built now, owes the rest
            if (contact) AirScoutSweep::EmergencyStarted(); else AirScoutSweep::EmergencyEnded();
        }
        if (!contact && !bomberContact && !bombersWait && ai.frame-lastSeen >= AiMax(1, Global::RoleSettings::Air::BaseResponseSearchSeconds)*SECOND) {
            for (int k = 0; k < 4; ++k) ClearGroup(k);
            members.deleteAll(); ClearReserve(); return;
        }
        // Front bomber support must not keep an expired base-defense search
        // alive. Each controller releases its own tasks independently.
        const bool searchExpired = !contact && ai.frame-lastSeen >= AiMax(1,
            Global::RoleSettings::Air::BaseResponseSearchSeconds)*SECOND;
        if (searchExpired) { ClearGroup(0); ClearGroup(3); ClearReserve(); }
        groundCost = 0; aaCost = 0;
        if (selected[0] >= 0) {
            const AIFloat3 incident = aiBattle.GetGroundContactPos(selected[0]);
            const float radius = AiMax(1.0f, Global::RoleSettings::Air::BaseResponseThreatRadius);
            // O(contacts), once per response tick, never O(aircraft*contacts).
            // AA just outside the incident still counts when its range covers it.
            for (int i = 0; i < contacts; ++i) {
                const CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetGroundContactDefId(i));
                if (d is null) continue;
                const float sq = MapHelpers::SqDist(incident, aiBattle.GetGroundContactPos(i));
                if (sq <= radius*radius) groundCost += d.costM;
                const float reach = AiMax(radius, d.GetMaxRange());
                if (d.HasSurfToAir() && sq <= reach*reach) aaCost += d.costM;
            }
            for (int i = 0; i < aiBattle.GetAirContactCount(); ++i)
                if (aiBattle.IsAirContactArmed(i) && MapHelpers::SqDist(incident, aiBattle.GetAirContactPos(i)) <= radius*radius)
                    aaCost += aiBattle.GetAirContactCost(i);
            // The shared naval snapshot excludes dry ground contacts, so
            // coastal AA can be added once without double-counting shore flak.
            const int naval = aiBattle.GetNavalForceCount();
            for (int i = 0; i < naval; ++i) {
                if ((aiBattle.GetNavalForceFlags(i) & 9) != 0) continue; // friendly or factory
                const CCircuitDef@ d = ai.GetCircuitDef(aiBattle.GetNavalForceDefId(i));
                if (d is null || !d.HasSurfToAir()) continue;
                const float reach = AiMax(radius, d.GetMaxRange());
                if (MapHelpers::SqDist(incident, aiBattle.GetNavalForcePos(i)) <= reach*reach) aaCost += d.costM;
            }
        }
        bool bomberChanged = false;
        for (int k = 0; k < 4; ++k) {
            if (k == 2) { ClearGroup(k); continue; } // legacy ground-escort slot
            if (k != 1 && searchExpired) continue;
            const int index = selected[k == 2 ? 0 : (k == 3 ? 2 : k)];
            const int next = index < 0 ? -1 : aiBattle.GetGroundContactId(index);
            if (index >= 0) aims[k] = aiBattle.GetGroundContactPos(index);
            if (k == 1 && index < 0) { if (!bombersWait) ClearGroup(k); continue; }
            if (k == 1 && steady) bomberNeed = AirMath::BomberSupportDamage(aiBattle.GetGroundContactHealth(index),
                Global::RoleSettings::Air::BomberSupportDamageMargin, Global::RoleSettings::Air::StrikePassFraction);
            if (groups[k] is null || groups[k].IsDead()) {
                if (index < 0) continue;
                @groups[k] = cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
                if (groups[k] is null) continue;
                groups[k].SetAirControl(true); groups[k].SetTraversal(true, 192.0f, true);
                if (k == 0) groups[k].SetLanes(12, 96.0f, 1.0f);
                groups[k].SetPatrol(true); // retry an empty queue without landing
                targets[k] = -2;
            }
            if (next != targets[k]) {
                if (k == 1) bomberChanged = true;
                // Two points preserve lateral spacing while searching after
                // contact loss. Visible targets use native direct attack;
                // the staging cohort prevents single-file reinforcements.
                const AIFloat3 near = AirScreen::Clamp(aims[k] + (Global::Map::StartPos-aims[k])*0.1f);
                array<AIFloat3> route = {near, AirScreen::Clamp(aims[k])};
                groups[k].SetAirTarget(k == 2 ? -1 : next); groups[k].SetRoute(route);
                targets[k] = next;
                GenericHelpers::LogUtil("[AIR][BaseResponse] group=" + k + " target=" + next, 1);
                if (k == 1) GenericHelpers::LogUtil("[AIR][BomberSupport] target=" + next
                    + " metal=" + scores[1] + " bombers=" + bomberCount + " need=" + int(bomberNeed) + " reason=" + (bomberBase ? "base" : "gunship-sight"), 1);
            }
        }
        array<string>@ enrolled = members.getKeys();
        bomberCount = 0; bomberDamage = 0;
        for (uint i = 0; i < enrolled.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(parseInt(enrolled[i])); int k = -1;
            if (!members.get(enrolled[i], k) || k < 0 || k >= 4 || u is null || u.task !is groups[k]) members.delete(enrolled[i]);
            else if (!Free(u)) Invariants::Violation("INV-140", enrolled[i], "protected aircraft acquired by base response");
            else if (Kind(u.circuitDef) != k) Invariants::Violation("INV-156", enrolled[i], "base defense target policy differs from aircraft group");
            if (k == 1 && members.exists(enrolled[i])) { ++bomberCount; bomberDamage += aiBattle.BombLoad(u.circuitDef); }
        }
        if (steady && bomberContact && bomberChanged) ReleaseSurplusBombers();
        if (!contact && !bomberContact) return;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int joined = 0;
        // A limited number of bombers goes: the nearest ones.
        if (steady && bomberContact) joined += JoinNearestBombers(ids);
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (members.exists("" + ids[i]) || waiting.exists("" + ids[i]) || !Free(u)) continue;
            IUnitTask@ task = TaskFor(u);
            if (task is null) continue;
            if (aiMilitaryMgr.TransferUnit(u, task)) ++joined;
            else { members.delete("" + ids[i]); Invariants::Violation("INV-140", ""+ids[i], "base response transfer failed"); }
        }
        if (joined > 0) GenericHelpers::LogUtil("[AIR][BaseResponse] dispatched=" + joined + " total=" + members.getSize(), 1);
        ReleaseReserve();
    }
    const array<string> lethal = {"armkam", "armbrawl", "corape", "legmos", "legstronghold", "corshad"};
    AirInventory::Group lethalInventory;
    bool lethalConfigured = false;
    int ProductionTarget() {
        CCircuitDef@ best = ai.GetCircuitDef(GunshipName(Global::AISettings::Side, AirEconomy::t2 > 0));
        const int target = AiMax(Global::RoleSettings::Air::BaseResponseGunships, Required(best is null ? 250.0f : best.costM));
        // D-368: the minimum wave only while the first plant's cost is being banked
        if (AirEconomy::t2 == 0 && !AirEconomy::ProductionFunded()) return AiMin(target, Global::RoleSettings::Air::BaseResponseMinWave);
        return target;
    }
    int Deficit() {
        int ready = 0, frames = 0, pending = 0;
        if (!lethalConfigured) { lethalInventory.Configure(lethal); lethalConfigured = true; }
        array<Id>@ ids = lethalInventory.Read();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || lethal.find(u.circuitDef.GetName()) < 0) continue;
            if (u.GetBuildProgress() < 1.0f) ++frames;
            else if (Free(u)) ++ready;
        }
        for (uint i = 0; i < lethal.length(); ++i) {
            CCircuitDef@ d = ai.GetCircuitDef(lethal[i]);
            if (d !is null) pending += aiFactoryMgr.GetPendingRecruitCount(d);
        }
        return AirMath::DefenceDeficit(ProductionTarget(), ready, frames, pending);
    }
    string GunshipName(const string &in side, bool advanced) {
        return side == "armada" ? (advanced ? "armbrawl" : "armkam")
            : side == "cortex" ? (advanced ? "corape" : "corshad") : (advanced ? "legstronghold" : "legmos");
    }
    IUnitTask@ Produce(CCircuitUnit@ plant) {
        if (!Emergency()) return null;
        const string side = UnitHelpers::GetSideForUnitName(plant.circuitDef.GetName());
        const bool advanced = UnitHelpers::IsT2AircraftPlant(plant.circuitDef.GetName());
        if (!advanced && !UnitHelpers::IsT1AircraftPlant(plant.circuitDef.GetName())) return null;
        // Never substitute an EMP-only army for damage. A small support group
        // follows damage production at Cortex T1 and assembles with the cohort.
        string name = GunshipName(side, advanced);
        const int missing = Deficit();
        const int damageProjected = ProductionTarget() - missing;
        if (!advanced && side == "cortex" && damageProjected > 0) {
            const int support = AiMin(Global::RoleSettings::Air::BaseResponseEmpSupport,
                1+damageProjected/3);
            IUnitTask@ supportTask = AirProduction::Recruit(plant, "corbw", support, "base.emp", Task::Priority::HIGH);
            if (supportTask !is null) return supportTask;
        }
        if (missing > 0) {
            CCircuitDef@ def = ai.GetCircuitDef(name);
            IUnitTask@ task = AirProduction::Recruit(plant, name, AirProduction::Projected(def)+1,
                "base.defence", Task::Priority::HIGH);
            if (task !is null) return task;
        }
        if (!advanced && side == "cortex")
            return AirProduction::Recruit(plant, "corbw", Global::RoleSettings::Air::BaseResponseEmpSupport,
                "base.emp", Task::Priority::HIGH);
        return null;
    }
}
