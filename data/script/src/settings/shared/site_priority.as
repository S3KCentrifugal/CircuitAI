// Site priority (owner, 2026-12-18; systems/construction/site_priority.as): for TECH, once
// MinGantries of our gantries stand and the 10 s minimum metal income holds MinMetalIncome,
// clearing a lolcannon site (until our first lolcannon stands) and the second LRPC block's site
// (until it stands) takes the ground of any gantry cluster that has not started yet; while it
// searches or clears, no new gantry cluster is planned over that ground (the keep-out list).
namespace Global { namespace SitePriority {
    bool Enabled = true;
    int MinGantries = 2;                  // our own gantries finished and alive
    float MinMetalIncome = 600.0f;        // 10 s minimum metal income (Economy::GetMinMetalIncomeLast10s)
    bool Lolcannon = true;                // the lolcannon program, until one of ours stands
    bool LrpcSecond = true;               // the LRPC block program from block 2 on, until the last wanted one stands
    int MaxYieldsPerSearch = 1;           // unstarted gantry clusters yielded by one site search
    int MaxYieldsPerProgram = 3;          // ... and in all, per beneficiary until it stands
    int KeepOutMax = 8;                   // yielded rectangles gantry planning steps around
    int KeepOutLingerSeconds = 60;        // the keep-out list empties this long after the gate went off
    // an allied Fusion Reactor (an "lc." request of round FusionRound+) is given only while its owner's
    // 10 s minimum energy income less its output stays this far above that AI's lolcannon
    // MinEnergyIncome gate (owner 2026-12-18; our own fusions in our own rounds have no such guard)
    float FusionEnergyMargin = 500.0f;
    // Owner 2026-12-27 (Nuclear Winter Bar: TECH held ground for a third gantry at 24:35, 2 s after its first
    // gantry's cluster opened, before any LRPC block or lolcannon had searched): the LRPC blocks (two, or one
    // with LrpcBlock::SecondWhileGantry off) and the first lolcannon come before the third gantry. Until they
    // stand no ground is held for a third gantry and none is ordered or prebuilt.
    bool ThirdGantryHold = true;
    int ThirdGantryAfter = 2;             // gantries (standing, ordered, or planned ground) allowed meanwhile
    // a block or lolcannon that found no site for this long with its own income gate open (or with the third
    // gantry otherwise due) stops holding; it holds again if a site turns up before the third gantry starts
    int ThirdGantrySearchSeconds = 300;
    // ... and in all the third gantry waits at most this long past its own income gate (0: no limit)
    int ThirdGantryMaxHoldSeconds = 2400;   // owner 2026-12-28: was 1200; two more LRPC blocks come before it now
} }
