// TECH heavy LRPC block (owner, 2026-11-02): six long range plasma cannons
// (Basilica armbrtha, Basilisk corint, Olympus leglrpc; names from units.json) in a tight cluster
// within reach of the frontmost enemy heavy defences. Policy:
// systems/construction/lrpc_block.as. experimental_balanced/main.as rolls it.
namespace Global {
namespace LrpcBlock {
    // Off by default; experimental_balanced/main.as sets it from its roll
    // (StrategyWeights::Tech_LRPC_BLOCK, 60%). TECH only.
    bool Enabled = false;
    // Owner 2026-11-11: with the lolcannons on, every TECH builds the block once its
    // AfterLolCannons-th lolcannon stands (the roll and MetalIncomeGate do not apply),
    // anchored on an enemy start no lolcannon was sited against (the one nearest our
    // base); 0 keeps the roll and the heavy-defence anchor
    int AfterLolCannons = 0;           // owner 2026-12-06: was 2 (the block never came: few TECH get a 2nd lolcannon)
    // Owner 2026-12-06: with the lolcannons on, every TECH (no roll) builds the block once its
    // AfterGantries-th gantry stands and MetalIncomeGate holds: after the first gantry (live
    // 11-26..12-06: 13-23 min at 178-417 metal/s) and before the lolcannon program (its gate
    // 600 metal/s, 23-28 min); the heavy-defence anchor below. 0: the roll decides, as before.
    int AfterGantries = 1;
    // Owner 2026-12-14: with the lolcannons on, TECH builds a further block once lolcannon
    // BeforeLolCannon-1's program (cannon, storages, cover) has ended, and lolcannon BeforeLolCannon
    // is not placed until that block stands (or gave up once, or BeforeLolCannonHoldSeconds pass
    // from the program's end). A block still going up then finishes first; the next one is the
    // further block. Same layout, crew and gate as the first; it keeps SiteAvoidRadius from every
    // block that stands. 0 off; 2 = between the first and the second lolcannon.
    int BeforeLolCannon = 2;
    int BeforeLolCannonHoldSeconds = 2400;
    // Owner 2026-12-17: once the first block stands, TECH builds a second block while at least one of its
    // gantries stands (checked before the second program begins; it finishes if the gantries die later).
    // Same gate, anchor rules, layout, safety checks and crew as the first; its site is at least
    // max(SecondMinElmos, half the map's wide side) from the first block, or, when no site that far
    // exists, at least the smaller of the two. The wide side is the map dimension each team's start
    // positions are spread across most (within the team, not the gap between the teams). Anchors are tried in the usual order (enemy
    // heavy defences nearest home, then other armed structures, then enemy starts), at most
    // SecondAnchors of them per search. Every later block (the one before lolcannon 2) keeps the same
    // distance from the first block. false: no second block from the gantry rule.
    bool SecondWhileGantry = true;
    float SecondMinElmos = 2000.0f;
    int SecondAnchors = 8;
    // Owner 2026-12-28: after the first two blocks (and the first lolcannon, or its search given up), TECH builds this
    // many more in the place of a third gantry (SitePriority::ThirdGantryHold waits for them too), under the same rules as
    // the first two, each ForwardMargin elmos closer to the nearest enemy start than both of those (ForwardCloserTo
    // 1; -1: closer to our own base; 0: no such rule). With no such site for ForwardRelaxSeconds, closer than the
    // further back of the two will do. ForwardBlocks 0: off.
    int ForwardBlocks = 2;
    int ForwardCloserTo = 1;
    float ForwardMargin = 200.0f;
    int ForwardRelaxSeconds = 120;
    // the gate: our 10 s minimum metal income (Economy::GetMinMetalIncomeLast10s)
    float MetalIncomeGate = 500.0f;    // owner 2026-12-06: between the first gantry and the lolcannon gate (600)
    float MinEnergyIncome = 0.0f;      // none asked; each shot costs 5000-6000 energy
    // the block: Guns cannons, GunCols across x GunRows along, GunGap elmos apart
    int Guns = 6;
    int GunCols = 3;
    int GunRows = 2;
    float GunGap = 16.0f;
    int GunsAtOnce = 3;                // cannon orders in flight at once; the rest of the crew helps
    // the site: every cannon between RangeFar and RangeNear of its own range from
    // the anchor (the frontmost known enemy heavy defence), the candidate nearest
    // our base first, facing the anchor
    float RangeFar = 0.8f;
    float RangeNear = 0.5f;
    float SiteRingStep = 150.0f;
    int SiteAngles = 48;
    int SiteProbes = 80;               // candidates tried, nearest our base first
    float SiteMinScore = 0.6f;         // flat x buildable over the block (TECH's layout measure)
    float SiteAvoidRadius = 500.0f;    // a site given up is not tried again this near
    // Owner 2026-12-15 (All That Glitters 12-15: the first site sat among 25 enemy Lazarus; site 2 lost
    // 17 air constructors): candidates must pass SiteSafety (our side, no live fight, a safe flight;
    // settings/shared/site_safety.as). With none in RangeNear..RangeFar the rings grow SiteBackStep
    // further from the anchor per level, up to SiteBackLevels (past the anchor's reach if need be).
    float SiteBackStep = 400.0f;
    int SiteBackLevels = 3;
    // A site whose cannons could not be ordered, or that stayed unsafe SiteSafety::HoldMaxSeconds before
    // anything stood, moves one step back (no further from home than it): at most MaxSiteMoves per block.
    int MaxSiteMoves = 3;
    // Blocked candidates (our own T1 eco and porc behind the porc line) are cleared as for the lolcannon
    // (LolCannonClear rules and kinds), when no free site is found or the first free one stands
    // ClearPreferElmos further from home: at most ClearMaxRounds rounds per block.
    bool ClearSites = true;
    int ClearProbes = 16;
    int ClearMaxRounds = 2;
    float ClearPreferElmos = 500.0f;
    // the anchor: an enemy structure, armed against the ground, not a super weapon,
    // of at least HeavyMinMetal metal (Pulsar 3500, Bulwark 3000, Bastion 4200,
    // Rattlesnake/Ambusher 2500, Perdition 1250), in sight or a ghost (last seen,
    // its spot not seen empty since); the one nearest our base
    float HeavyMinMetal = 1200.0f;
    // no heavy defence known this long after the gate opened: the nearest known
    // enemy armed structure of any cost, else the nearest enemy start
    int FallbackSeconds = 300;
    // meanwhile the allied AIR (TECH itself with no AIR) scouts the nearest enemy start
    int ScoutSeconds = 180;
    int ScoutT1 = 6;
    int ScoutRadar = 2;
    float ScoutSpread = 800.0f;
    // the construction turret block beside the cannons (cols x rows + spare rows)
    int Turrets = 6;
    int TurretCols = 2;
    int TurretRows = 3;
    int TurretSpareRows = 1;
    int MinTurrets = 4;                // a site must hold this many turret slots
    int TurretsBeforeGuns = 4;         // the cannons are ordered once this many turrets stand ...
    int TurretWaitSeconds = 120;       // ... or this long after the program starts
    // the crew: this share of our T1 and T2 constructors (ground and air, not
    // commanders, not the lolcannon's crews), nearest the site first, re-counted
    // every CrewOrderSeconds while the program runs
    float CrewShare = 0.75f;
    int CrewMinGunners = 2;          // owner 2026-12-27: of them at least this many T2 constructors (only they build the cannons), over the share if need be
    // owner 2026-12-27 (Cells: 60 T1 air constructors parked round the finished turrets, no T2 constructor in the crew)
    // owner 2026-12-31: the cannons are started primarily by T2 air constructors ("usually safest and quickest"), this
    // many assigned to each block: our free ones first, the T2 air plant makes the rest right after TECH's two eco
    // roles (D-108). T2 land constructors are the backup. 0: off (the quickest T2 constructor of either kind).
    int AirGunners = 2;
    int AirGunnerOrders = 8;         // at most this many made per block, replacements for the lost included
    // TECH with an LRPC program and no T2 air plant orders one from this 10 s minimum metal income (the block's gate is
    // 500), and one T1 air constructor stays on it; 0 = off. 14 of 83 blocks (16-AI games 12-31) started with no plant:
    // TECH's plan had it after an advanced fusion every builder was helping, 6 to 25 minutes after it was due.
    float AirPlantMetalIncome = 300.0f;
    int AirGunnerLateSeconds = 90;   // an order that ended this long ago with no constructor out of the plant is asked again
    int CrewLendEta = 40;            // turrets up, no cannon begun and no T2 constructor within this many seconds (or the site held as unsafe): the T1 crew works elsewhere till then; 0: off
    bool RouseCrew = true;           // crew members waiting at the block get new work the same second instead of at native's next ask
    int TakeOverSeconds = 15;        // a T2 constructor whose own cannon frame stands starts a cannon whose builder is this much farther off; 0: off
    int CrewTraceSeconds = 0;        // diagnostics: the crew's tasks logged this often; 0: off
    int SlotRetrySeconds = 10;       // a turret or cover slot whose order ended with nothing standing is ordered again this long after it
    int TurretMisses = 6;            // such orders before a turret slot is given up
    int CrewOrderSeconds = 20;
    // the cover once the cannons stand (as the lolcannon's): Shields of the side's
    // shield just ahead of the block, HeavyPorc of its heavy porc PorcAhead further
    // towards the anchor, PorcSpread apart, Flak T2 flak behind
    int Shields = 2;
    int HeavyPorc = 2;
    int Flak = 1;
    int Jammers = 1;                   // owner 2026-12-08: T2 jammer (Veil / Shroud / Erebus) behind the block, beside the flak
    float ShieldSpread = 320.0f;
    float PorcAhead = 200.0f;
    float PorcSpread = 480.0f;
    float CountRadius = 700.0f;        // our structures this near the block count, wherever they went up
    // owner 2026-12-07 (Tartar Steppe: 2 of 6 cannons stood, then 25 min with no order): a cannon spot
    // whose order shows no frame after SlotTimeoutSeconds, or that no safe builder can take for that long,
    // counts a miss; after SlotMisses misses the cannon moves to the nearest free spot round the block
    // (closest first, out to ResiteRadius, still RangeNear..RangeFar from the anchor), at most
    // MaxResites times per cannon. ResiteRadius stays inside CountRadius so the cannon still counts.
    int SlotTimeoutSeconds = 90;
    int SlotMisses = 2;
    int MaxResites = 3;
    float ResiteRadius = 560.0f;
    float ResiteStep = 48.0f;
    // the whole program gives up after this long (the crew released, the site
    // avoided, a new try after RetrySeconds)
    int GiveUpSeconds = 1800;
    int RetrySeconds = 600;
    int NextRetrySeconds = 90;       // ... owner 2026-12-28: this long for every block the third gantry waits for
}
}
