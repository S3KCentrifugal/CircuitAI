// Lane siege response (owner 2026-12-24; systems/combat/lane_siege.as).
// Unit names checked against BAR's language/en/units.json: armbeamer Beamer, corhllt Twin Guard, legdtr Dragon's Jaw;
// armguard Gauntlet, corpun Agitator, legcluster Amputator.
namespace Global { namespace LaneSiege {
    bool Enabled = true;             // the forward turret and the gun behind it
    bool Hold = true;                // the army stays out of the fort's reach until the attackers come out past it
    // ---- what counts as a fort: a Commander Intercept (dives too) or Brush Guard has triggered, and the attackers
    // build structures of any kind there (light turrets, anti-air, construction turrets, ...), finished or not ----
    float TriggerRadius = 1200.0f;   // a structure this near the called site belongs to that push
    int TriggerSeconds = 90;         // a call counts this long after it was last heard or ran
    float StaticMinMetal = 30.0f;    // no walls
    array<string> NotAlone = { "armmex", "cormex", "legmex", "legmext15", "armmoho", "cormoho", "legmoho" };   // unarmed metal extractors: part of a fort, but no reason for a gun on their own
    float FortMinShare = 0.52f;      // d(enemy start) / (d(our start) + d(enemy start)) of its deepest structure: over half way to us
    float FortRadius = 900.0f;       // structures this near the deepest one belong to the same fort
    float PushWeight = 300.0f;       // the gun's reach over the push itself (the called site) counts like this much structure metal
    float TurretMinDist = 500.0f;    // turret and gun this far from the deepest structure even when nothing there is armed
    float CommanderRadius = 1000.0f;
    int CommanderSeconds = 60;
    float PorcMaxRange = 1800.0f;
    int FortMax = 6;
    int ScanSeconds = 2;
    // ---- the answer: one per fort, from the most impacted lane (nearest FRONT by land route), else the next lane ----
    array<string> Turrets = { "armbeamer", "corhllt", "legdtr" };        // Beamer, Twin Guard, Dragon's Jaw
    array<string> Guns = { "armguard", "corpun", "legcluster" };         // Gauntlet, Agitator, Amputator
    array<string> Standing = { "armguard", "corpun", "legcluster", "armamb", "cortoast", "legacluster" };   // a gun of ours that already answers
    int StartSeconds = 180;          // not before this game time
    float MinMetalIncome = 8.0f;     // 10 s minimum
    int NextLaneSeconds = 40;        // the next lane answers a fort nobody has answered for this long
    int Lanes = 2;                   // lanes that may answer (either front)
    float TurretMargin = 70.0f;      // the turret stands this far outside every known enemy gun's true reach
    float SetBack = 90.0f;           // more margin per frame they shot down or site their units came to (at most 3)
    float SiteRadius = 160.0f;       // the building stands this close to the chosen site, or the order fails and another site is chosen
    float GunMargin = 130.0f;        // the gun this far
    float UnitMargin = 80.0f;        // both this far outside the reach of enemy armed units seen now
    float GunBehind = 130.0f;        // the gun this far behind the turret at least ...
    float GunBehindMax = 640.0f;     // ... and at most
    float SideMax = 420.0f;          // sideways search off the fort -> home line
    float SearchDepth = 900.0f;      // how far back from the first safe spot the turret may stand
    float RangeShare = 0.98f;        // of the gun's true (height-aware) range
    float TurretCover = 320.0f;      // one of our turrets this near the turret site is the turret
    float Shake = 40.0f;             // native looks this far round the site for room
    float BuilderReach = 4500.0f;
    int OrderSeconds = 240;
    int FrameSeconds = 75;           // no frame by then (a long walk gets up to 110): another builder or site
    int HoldOffSeconds = 15;         // after a failed order
    bool CommanderHelps = true;      // our commander repairs the frame when it is this near and not fighting
    float CommanderReach = 1800.0f;
    float CommanderMinHealth = 0.45f;
    int Helpers = 1;                 // more T1 constructors on the gun's frame
    float HelperReach = 2500.0f;
    int SaveMaxSeconds = 100;        // while the gun is a frame and the bank is under SaveBank, labs start no new fighters, at most this long
    float SaveBank = 200.0f;
    // ---- the army ----
    float HoldMargin = 50.0f;        // + one second of the unit's own speed
    float HoldScan = 1900.0f;        // units this near a fort's deepest gun are looked at
    float HoldExemptCost = 1400.0f;  // heavies go where their own rules send them
    int HoldUntilMinute = 20;        // the army hold and the gun guard end here
    float BreakRatio = 2.5f;         // our army at the fort this many times its porc x PorcWeight + units + commander: attack
    float PorcWeight = 1.5f;
    float CommanderWeight = 2000.0f;
    int BreakSeconds = 25;
    bool HoldLaunch = true;          // Intercept / Brush Guard also wait at their rally while the enemy stays under his fort
    float BeyondMetal = 400.0f;      // Intercept / Brush Guard launch at enemies out past the fort's reach: at least this much ...
    float BeyondShare = 0.35f;       // ... and this share of the enemy units there
    float GuardShare = 0.8f;         // lane reserve: this share of our army guards the new gun (0.30 otherwise)
    float GuardPull = 2600.0f;       // free fighters this near the gun join the guard
    int GoneSeconds = 25;            // fort gone this long: the guard goes back to normal
    int LogSeconds = 30;
} }
