// Fort launchers (owner 2026-12-27; systems/combat/fort_launchers.as): rocket artillery against an entrenched position.
// Unit names checked against BAR's language/en/units.json: armguard Gauntlet, corpun Agitator, legcluster Amputator,
// armamb Rattlesnake, cortoast Persecutor, legacluster Eviscerator; corhrk Arbiter, corvroc Negotiator,
// armmerl Ambassador, legavroc Boreas, leghrk Thanatos.
namespace Global { namespace FortLaunchers {
    bool Enabled = true;
    array<string> StaticArtillery = { "armguard", "corpun", "legcluster", "armamb", "cortoast", "legacluster" };
    // Asked in this order: each T2 factory builds the first it can (Advanced Bot Lab: Arbiter / Thanatos,
    // Advanced Vehicle Plant: Negotiator / Ambassador / Boreas; Armada's bot lab has none).
    array<string> Launchers = { "corvroc", "armmerl", "legavroc", "corhrk", "leghrk" };
    int MaxLaunchers = 3;            // one per static artillery piece of the position, at least 1, at most this many
    float PorcMaxRange = 1800.0f;    // no LRPC
    float PositionRadius = 1000.0f;  // static artillery this near each other is one position
    float SquadRadius = 1800.0f;     // our Commander Intercept / Dive / Brush Guard called, standing or fighting this near it challenges it
    int StickySeconds = 300;         // a challenge counts this long after the squad ended or died
    bool OwnLane = true;             // static artillery in our own lane counts without a squad (LanePorcArty's lane width)
    float DutyRadius = 1000.0f;      // the launchers' targets: static artillery and anti-ground porc this near the position
    int GoneSeconds = 20;            // no static artillery known there this long: the launchers are released
    int ScanSeconds = 2;
    float MinMetalIncome = 10.0f;    // 10 s minimum
    int RetrySeconds = 10;
    int TicketGraceSeconds = 10;     // an order that ended without its unit is dropped after this
    float ArriveRadius = 5000.0f;    // a free launcher of ours this near the position is taken for it before one is built
    int SquadWaitSeconds = 60;       // a squad called under those guns waits this long for the first launcher while one is on order
    bool WaitForEscort = true;       // the launchers go together with an escort of their own, never without
    int HoldSeconds = 150;           // from the first launcher out they wait this long for the ones still on order
    int ReturnSeconds = 45;          // launchers that came back for want of company wait at least this long
    int MinEscorts = 3;              // tanks or bots in that escort, more only with more launchers
    int EscortGatherSeconds = 110;   // the escort launches with what it has after this, but not below LaunchEscorts
    int LaunchEscorts = 2;
    int MaxLosses = 4;               // launchers lost in LossWindowSeconds with no gun killed: no new ones
    int LossWindowSeconds = 300;
    int LogSeconds = 30;
} }
