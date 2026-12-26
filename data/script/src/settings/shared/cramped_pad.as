// Cramped eco pad (owner 2026-12-25, Coastlines Dry; systems/construction/cramped_pad.as). Maps opt in with
// MapConfig.CrampedEcoPad. AIR and TECH search their normal pad first; when it finds none, or one with too few
// advanced fusion bays or too far from the start, they take this small one instead.
namespace Global { namespace CrampedPad {
    bool Enabled = true;
    bool SkipNormal = false;         // test switch: go straight to the fallback pad
    int MinAfus = 8;                 // advanced fusions the pad must hold (after the ordinary fusions' bays)
    int AirFusions = 4;              // ordinary fusions AIR keeps on it when there are bays to spare
    int TechFusions = 1;
    int MinRows = 4;                 // turret block: 4 columns by this many rows ...
    int MaxRows = 6;                 // ... up to this many; native keeps a block with up to 20% of its turrets blocked
    int Converters = 24;             // advanced converter bays (best effort)
    float MaxDistance = 1200.0f;     // pad centre to our start
    float MinDistance = 320.0f;      // leave the opening's ground round the start alone
    float SearchRadius = 128.0f;     // native anchor grid round each scored origin
    float NeighbourClearance = 192.0f;
    float Step = 128.0f;             // origin grid
    float ScoreHalf = 288.0f;        // the scored square's half side
    float MinScore = 0.25f;          // share of that square an advanced fusion can stand on
    float DistanceWeight = 0.35f;    // score lost at MaxDistance from the start
    float ForwardWeight = 0.6f;      // more loss toward the enemy: back of the map first
    float AllyGroundShare = 0.5f;    // score kept by ground nearer to an ally's start than to ours
    int Tries = 10;                  // native plans per search
    int RetrySeconds = 15;
    int GiveUpSeconds = 150;         // then the role's old placement
    int LostPadLimit = 2;            // AIR: pads given up a game because allies took their ground before the first reactor
    float AirPlantDistance = 800.0f; // AIR: the T2 air plant at most this far from the pad centre
    int AirPlantMinTurrets = 10;     // AIR: turret sites the plant's ground must hold (T2HalfSupport builds 10 first)
    float AirPlantSeparation = 192.0f; // AIR: from an advanced fusion, instead of EcoFactorySeparation (384)
    float SlopeLimit = 14.0f;        // a bay this much higher or lower than a site it touches is not level
    float LevelScoreShare = 0.85f;   // a leveller pad must keep this share of the best site's score
    float ReachElmos = 128.0f;       // TECH: a constructor must get this close to the pad centre
    float LabRadius = 640.0f;        // TECH: the T2 bot lab within this of the pad centre
    int LabMinTurrets = 6;           // TECH: pad turrets that must reach the T2 bot lab
}}
