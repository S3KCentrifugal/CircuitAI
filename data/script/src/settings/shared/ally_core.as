// The core of an ally's base that the lolcannon (Ragnarok armvulc, Calamity corbuzz, Starfall legstarfall)
// and 6-LRPC block (Basilica armbrtha, Basilisk corint, Olympus leglrpc) site searches stay out of
// (owner, 2026-12-26). Policy: systems/construction/ally_core.as.
namespace Global {
namespace AllyCore {
    // A site centre within Radius elmos of an allied factory (any allied structure that builds units,
    // AI or human) is refused, unless one of our own factories is as near as the native zone reaches.
    // The native ally zone these searches used before is a square about 1,920
    // elmos wide round each such factory; it still applies everywhere else. Ground an ally builds on,
    // plans or keeps as a factory exit is refused by the footprint tests whatever this is.
    // 0: no core. Below 0: the native ally zone again.
    float Radius = 400.0f;
}
}
