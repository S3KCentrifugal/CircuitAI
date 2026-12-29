// Delivered heavy lane group (owner 2026-12-18; systems/combat/heavy_lane_group.as).
// A TECH T2 heavy rush unit given to a FRONT (Mammoth corsumo, Fatboy armfboy, Incinerator leginc;
// checked against language/en/units.json 2026-12-18) joins that FRONT's one lane battlegroup, one
// at a time as each is dropped off. Its only goal: attack-move down the nearest lane. No other
// controller of the FRONT may take it.
namespace Global { namespace HeavyLaneGroup {
    bool Enabled = true;
    float StepElmos = 480.0f;        // each attack-move goes this far down the lane ...
    float ArriveRadius = 160.0f;     // ... and the next one is sent once the unit is this close to the last
    float LaneEndPush = 1.0f;        // 1: after the lane's end, attack-move on to the nearest enemy start
    // Owner 2026-12-29 (Baryon Tar Lake: Incinerators walked backwards): forward only.
    bool HoldPosition = true;        // engine hold position: an attack-move never chases a target off its line and walks back
    float JoinLegWeight = 1.5f;      // joining a lane, an elmo beside it counts this much against an elmo along it (joins ahead)
    float MaxDetour = 1.25f;         // a FRONT lane this much longer than the straight land route is not used: the route is
    int PendingSeconds = 90;         // an announced unit that never arrives is forgotten after this long
    int ReclaimLogSeconds = 20;      // at most one "taken by" log per member per this long
} }
