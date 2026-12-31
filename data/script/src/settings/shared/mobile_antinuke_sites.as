// TECH mobile antinukes for its LRPC blocks and lolcannons (owner, 2026-12-31;
// systems/combat/mobile_antinuke_sites.as). Trade and order timings: settings/shared/mobile_antinuke.as.
namespace Global { namespace MobileAntiNukeSites {
        bool Enabled = true;
        // One per enemy silo, the count the static antinukes follow (SiloAntiNukes::Silos: scouted or inferred
        // from launches), at least 1 once a silo, a launch or an interception was seen.
        int Max = 6;
        // Its T2 lab keeps to constructors until this many T2 constructors stand.
        int MinT2Constructors = 2;

        // Sites: each finished lolcannon of ours; each group of finished LRPCs of ours (LrpcGap from one to the
        // next) once LrpcMin stand. A group stays a site until its last cannon is gone.
        array<string> LolCannons = {"armvulc", "corbuzz", "legstarfall"};
        array<string> Lrpcs = {"armbrtha", "corint", "leglrpc"};
        int LrpcMin = 3;
        float LrpcGap = 300.0f;
        float SameSite = 500.0f;         // a group whose centre moved less than this is the same site

        // Parking: a ring round the site, the side away from the enemy first, every cannon within
        // MobileAntiNuke::CoverShare of the interceptor's coverage, off reserved ground.
        float RingMin = 350.0f;
        float RingMax = 900.0f;
        float RingStep = 110.0f;
        float HomeRingMin = 500.0f;      // no site yet: round our start
        float HomeRingMax = 1160.0f;
        float PadHalf = 40.0f;           // clear ground wanted round the parking spot
        float Spacing = 180.0f;          // from the other mobile antinukes' spots
        int RecheckSeconds = 30;         // is the spot still safe and free?
} }
