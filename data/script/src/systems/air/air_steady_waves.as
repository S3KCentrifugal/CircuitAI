// AIR role: steady T2 bomber waves (owner 2026-12-31).
#include "../../global.as"
#include "../../helpers/math/air_math.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../manager/economy.as"
#include "air_operations.as"
#include "air_screen.as"

/******************************************************************************

Owner 2026-12-31: "bomber production remains at a high clip, despite most of the
resources going into economy-increasing structures ... a consistent amount of
bomber waves ... with a slow increase in them as the economy takes off ... bomber
waves take at least 75% of fighters with them". Ten 55-minute games before this:
no wave in the first 8 minutes after the T2 air plant, 9 of 20 AIR seats never
launched one, the others kept hundreds of bombers parked.

  production  Every order of a T2 air plant adds the bomber share (tenths) to that
              plant's ledger and every bomber order takes ten off; a plant that
              owes a bomber opens a bomber batch. The old turn table (BomberTurn)
              was written for single orders: with batches of five it is only read
              at slots 0 and 5, where a share of 6 or 8 per ten never lands.
              Ahead of the standing fighters once HomeFighterFloor are at home.
  income      Bombers from SteadyBomberMetal of sustained income, not the 30 metal
              and ~1,700 energy of AirEconomy::MassBombers. The economy rules read
              MassBombers and AirEconomy::StrikeOrders too, so those stay as they are.
  launch      One offensive wave per WaveInterval() whether or not the last one
              still flies, made of WaveShare of the held bombers.
  escort      WaveFighterShare of the fighters at home, built ones first.
  guard       With advanced fusions standing, Guard() fighters are wanted at home:
              the plants build them ahead of bombers up to half of it, and a due
              wave waits for the rest, WaveGuardHoldSeconds at most. Played (Supreme
              Isthmus, Scylla 01-01): one bomber wave on a base whose fighters had
              just left with a wave set off 16 to 20 packed advanced fusions.

Cost: a few layout ints and float compares per plant order; one count over the
fighter types per launch.
******************************************************************************/
namespace AirSteady {
    bool paced = false;        // the open bomber batch was due, not funded: the rest of it does not wait either
    int batchFrame = -100000;  // last bomber batch opened by any plant of this AI
    int share = 0; // bomber orders per ten, as last computed for a plant order

    bool Enabled() { return Global::RoleSettings::Air::SteadyWaves && Global::RoleSettings::Air::ExperimentalBuild; }

    bool Income()
    {
        CCircuitDef@ bomber = ai.GetCircuitDef(UnitHelpers::GetT2WaveBomberForSide(Global::AISettings::Side));
        return bomber !is null && bomber.costM > 0.0f && AirMath::SustainedProduction(Economy::IncomeWindowReady(),
            Economy::GetMinMetalIncomeLast10s(), Economy::GetMinEnergyIncomeLast10s(),
            Global::RoleSettings::Air::SteadyBomberMetal, bomber.costE / bomber.costM, 30.0f);
    }

    // strikeOrders: the old home/enemy air split, which may only raise the share.
    void SetShare(int strikeOrders) { share = AiMin(9, AiMax(strikeOrders, Global::RoleSettings::Air::SteadyBomberOrders)); }
    string Key(int plantId) { return "air.steady.owed." + plantId; }
    bool Owed(int plantId) { return aiTerrainMgr.GetLayoutInt(Key(plantId), 1) > 0; }
    void Ordered(int plantId, bool bomber)
    {
        aiTerrainMgr.SetLayoutInt(Key(plantId), AirMath::StrikeLedger(aiTerrainMgr.GetLayoutInt(Key(plantId), 1), share, bomber));
    }

    // A seat whose economy takes the whole income still opens one bomber batch per BatchFloor.
    // Slower while AirEconomy::SavingForFirstFusion: that saving rule stays ahead.
    bool BatchDue()
    {
        const int seconds = AirEconomy::SavingForFirstFusion() ? Global::RoleSettings::Air::SteadyBatchSavingSeconds
            : Global::RoleSettings::Air::SteadyBatchSeconds;
        return seconds > 0 && ai.frame - batchFrame >= seconds * SECOND;
    }
    void Opening(bool due) { paced = due; batchFrame = ai.frame; }

    // Fighters wanted at home once there are packed reactors to lose: 0 without an advanced fusion.
    int Guard()
    {
        return Enabled() ? AirMath::HomeGuard(AirEconomy::CompletedAfus(), Global::RoleSettings::Air::WaveGuardPerAfus,
            Global::RoleSettings::Air::WaveGuardMax) : 0;
    }

    int WaveInterval()
    {
        return AirMath::WaveInterval(AirEconomy::metal, Global::RoleSettings::Air::WaveIntervalSeconds,
            Global::RoleSettings::Air::WaveIntervalMinSeconds, Global::RoleSettings::Air::WaveIntervalLowMetal,
            Global::RoleSettings::Air::WaveIntervalHighMetal);
    }

    // Bombers the next offensive wave is planned with.
    int WaveSize(int held)
    {
        return AiMin(Global::RoleSettings::Air::StrikeWaveCap, AirMath::SteadyWaveSize(held,
            Global::RoleSettings::Air::StrikeFirstSize, Global::RoleSettings::Air::WaveShare));
    }

    // All finished fighters of this AI, whatever they are doing. Fighter types only.
    int AliveFighters()
    {
        int count = 0;
        AirScreen::LoadFighters();
        array<Id> ids;
        for (uint t = 0; t < AirScreen::fighterTypes.length(); ++t) {
            if (AirScreen::fighterTypes[t].count <= 0) continue;
            ai.GetOwnedUnitIdsForDef(AirScreen::fighterTypes[t], ids);
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u !is null && u.GetBuildProgress() >= 1.0f) ++count;
            }
        }
        return count;
    }
}
