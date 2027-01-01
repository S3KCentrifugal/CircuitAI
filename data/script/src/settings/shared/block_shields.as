// More plasma shields for a lolcannon (TECH, FRONT) or a TECH 6-LRPC block whose shields are being overwhelmed
// (owner 2026-12-31). Keeper armgate, Overseer corgate, Soteria legdeflector: names from units.json.
// Policy: systems/construction/block_shields.as.
namespace Global {
namespace BlockShields {
    bool On = true;
    int Maximum = 8;                  // shields at one block at most, its first two included
    // "Rapidly depleted": the charge of the block's shields together fell by this share of their full charge within
    // DropSeconds, their recharge included.
    float DropShare = 0.35f;
    int DropSeconds = 20;
    // "Overwhelmed", while hits were taken in the last DropSeconds: the charge of them all together at or below this
    // share, one of them destroyed, or one of them knocked down to nothing with all together at or below DownPool (the
    // one nearest the guns takes every shell first: with the rest nearly full the others still hold).
    float LowShare = 0.30f;
    float DownShare = 0.01f;
    float DownPool = 0.60f;
    int SettleSeconds = 20;           // after a shield finishes, its effect is watched this long before the next is decided
    int CalmSeconds = 60;             // an order with no frame is dropped once no hit was taken for this long and ...
    float CalmShare = 0.90f;          // ... the charge is back at this share
    // Power: a shield uses energy only while it recharges. The next one waits until the energy left over covers its
    // recharge, or the bank covers PowerBankSeconds of recharge for all of the block's shields and the new one.
    int PowerBankSeconds = 30;
    int PowerRetrySeconds = 10;
    int StarvedSeconds = 10;          // charge short and not rising this long while the energy bank is empty: starved, so no shield is asked for
    float StarvedBelow = 0.95f;
    // Ground: one rectangle of touching footprints, as the construction turret rows, every shield within Reach of each
    // of the block's cannons (a shield covers 550). None free: tried again after GroundRetrySeconds.
    float Reach = 420.0f;
    float GunReach = 480.0f;          // the same for the cannons of an LRPC block, which stand up to 200 from its middle
    int GroundRetrySeconds = 60;
    int SlotMisses = 3;               // orders that ended with no frame before a spot is given up
    int StartSeconds = 60;            // an order with no frame this long after its first constructor could be there is dropped
    int Crew = 3;                     // T2 constructors on one shield; the block's construction turrets join by themselves
    float CrewDistance = 6000.0f;
    int CrewLosses = 3;               // this many of them killed within CrewLossSeconds: no further crew for as long
    int CrewLossSeconds = 90;
    int TraceSeconds = 0;             // diagnostics: every block's charge logged this often; 0: off
}
}
