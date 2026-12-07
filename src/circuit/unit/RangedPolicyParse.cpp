#include "unit/RangedPolicyParse.h"

#include <unordered_set>
#include "control/kernel/GroupLayout.h"

#include <algorithm>
#include <cmath>

namespace circuit::ranged_policy {

namespace {
// Owner 2026-10-17/19 poke bounds, moved here with the parser (D-430).
constexpr float POKE_MIN_IN_RANGE = 0.f;
constexpr float POKE_MAX_IN_RANGE = .99f;
constexpr float POKE_MIN_PRESS_RANGE = .5f;
constexpr float POKE_MIN_OUT_RANGE = 1.f;
constexpr float POKE_MAX_OUT_RANGE = 1.5f;
constexpr float POKE_MIN_METAL_RATIO = 1.f;
constexpr float POKE_MAX_METAL_RATIO = 10.f;
constexpr float POKE_MIN_HEALTH = 0.f;
constexpr float POKE_MAX_HEALTH = 1.f;
constexpr float POKE_MIN_PAUSE_SECONDS = 0.f;
constexpr float POKE_MAX_PAUSE_SECONDS = 60.f;

template <auto M> float& Field(RangedPolicy& p) { return p.*M; }

// Every numeric lever with the legacy parser's range. Order is the legacy
// parse order, so a reader can diff this table against the old code.
const std::vector<NumericKey> kNumeric{
    {"range_fraction", Field<&RangedPolicy::rangeFraction>, .5f, .99f},
    {"spacing", Field<&RangedPolicy::spacing>, 16.f, 1024.f},
    {"safety_margin", Field<&RangedPolicy::safetyMargin>, 0.f, 512.f},
    {"range_hysteresis", Field<&RangedPolicy::hysteresis>, 8.f, 256.f},
    {"reaction_seconds", Field<&RangedPolicy::reactionSeconds>, .1f, 5.f},
    {"target_hysteresis", Field<&RangedPolicy::targetHysteresis>, 1.f, 3.f},
    {"move_min_seconds", Field<&RangedPolicy::moveMinSeconds>, 0.f, 3.f},
    {"target_min_seconds", Field<&RangedPolicy::targetMinSeconds>, 0.f, 3.f},
    {"target_switch_ratio", Field<&RangedPolicy::targetSwitchRatio>, 1.f, 5.f},
    {"sensor_offset", Field<&RangedPolicy::sensorOffset>, 32.f, 512.f},
    {"cloak_reserve_seconds", Field<&RangedPolicy::cloakReserve>, 0.f, 30.f},
    {"repaired_target_penalty", Field<&RangedPolicy::repairedTargetPenalty>, .01f, 1.f},
    {"splash_weight", Field<&RangedPolicy::splashWeight>, 0.f, 3.f},
    {"spam_max_cost", Field<&RangedPolicy::spamMaxCost>, 0.f, 2000.f},
    {"commander_priority", Field<&RangedPolicy::commanderPriority>, 1.f, 100.f},
    {"cohort_size", Field<&RangedPolicy::cohortSize>, 1.f, float(group_layout::MAX_GROUP_SIZE)},  // D-501: was 12
    {"cohort_radius", Field<&RangedPolicy::cohortRadius>, 128.f, 1600.f},
    {"regroup_seconds", Field<&RangedPolicy::regroupSeconds>, 0.f, 20.f},
    {"rush_ratio", Field<&RangedPolicy::rushRatio>, 1.f, 5.f},
    {"catch_seconds", Field<&RangedPolicy::catchSeconds>, 0.f, 15.f},
    {"engagement_seconds", Field<&RangedPolicy::engagementSeconds>, 0.f, 30.f},
    {"sustained_rush_ratio", Field<&RangedPolicy::sustainedRushRatio>, 1.f, 10.f},
    {"sustained_rush_radius", Field<&RangedPolicy::sustainedRushRadius>, 128.f, 1600.f},
    {"sustained_rush_min_front", Field<&RangedPolicy::sustainedRushMinFront>, 1.f, 256.f},
    {"sustained_rush_remaining", Field<&RangedPolicy::sustainedRushRemaining>, .01f, 1.f},
    {"sustained_rush_cooldown", Field<&RangedPolicy::sustainedRushCooldown>, 1.f, 120.f},
    {"sustained_rush_range", Field<&RangedPolicy::sustainedRushRange>, .25f, 1.f},
    {"advantage_enter", Field<&RangedPolicy::advantageEnter>, 1.f, 5.f},
    {"advantage_exit", Field<&RangedPolicy::advantageExit>, 1.f, 5.f},
    {"loss_fraction", Field<&RangedPolicy::lossFraction>, 0.f, .9f},
    {"static_loss_fraction", Field<&RangedPolicy::staticLossFraction>, 0.f, .9f},
    {"support_loss_fraction", Field<&RangedPolicy::supportLossFraction>, 0.f, .9f},
    {"static_support_loss_fraction", Field<&RangedPolicy::staticSupportLossFraction>, 0.f, .9f},  // D-499
    {"pair_seek_radius", Field<&RangedPolicy::pairSeekRadius>, 0.f, 6000.f},  // D-499
    {"row_width", Field<&RangedPolicy::rowWidth>, 0.f, 2000.f},  // D-501
    {"row_depth", Field<&RangedPolicy::rowDepth>, 0.f, 512.f},  // D-501
    {"direct_slots", Field<&RangedPolicy::directSlots>, 0.f, 1.f},  // D-501
    {"screen_retreat_delay", Field<&RangedPolicy::screenRetreatDelay>, 0.f, 5.f},  // D-502
    {"retreat_behind_support", Field<&RangedPolicy::retreatBehindSupport>, 0.f, 1.f},  // D-502
    {"support_members", Field<&RangedPolicy::supportMembers>, 0.f, 1.f},  // D-503
    {"slot_hold_distance", Field<&RangedPolicy::slotHoldDistance>, 0.f, 512.f},  // D-503
    {"jammer_hold", Field<&RangedPolicy::jammerHold>, 0.f, 1.f},  // D-505
    {"siege_standoff", Field<&RangedPolicy::siegeStandoff>, 0.f, 1.f},  // D-507
    {"sustained_rush_static_weight", Field<&RangedPolicy::sustainedRushStaticWeight>, 1.f, 10.f},  // D-507
    {"rush_kite", Field<&RangedPolicy::rushKite>, 0.f, 1.f},  // D-510
    {"rush_range_margin", Field<&RangedPolicy::rushRangeMargin>, 0.f, 400.f},  // D-510
    {"rush_closing_speed", Field<&RangedPolicy::rushClosingSpeed>, 0.f, 200.f},  // D-510
    {"rush_detect_radius", Field<&RangedPolicy::rushDetectRadius>, 0.f, 3000.f},  // D-510
    {"rush_min_count", Field<&RangedPolicy::rushMinCount>, 1.f, 32.f},  // D-510
    {"rush_value_share", Field<&RangedPolicy::rushValueShare>, 0.f, 10.f},  // D-510
    {"rush_hold_seconds", Field<&RangedPolicy::rushHoldSeconds>, 0.f, 30.f},  // D-510
    {"rush_help_slack", Field<&RangedPolicy::rushHelpSlack>, 0.f, 5.f},  // D-510
    {"retreat_to_help", Field<&RangedPolicy::retreatToHelp>, 0.f, 1.f},  // D-510
    {"help_radius", Field<&RangedPolicy::helpRadius>, 0.f, 8000.f},  // D-510
    {"help_ratio", Field<&RangedPolicy::helpRatio>, 0.f, 10.f},  // D-510
    {"help_static_weight", Field<&RangedPolicy::helpStaticWeight>, 1.f, 10.f},  // D-510
    {"help_cone", Field<&RangedPolicy::helpCone>, 0.f, 90.f},  // D-510
    {"help_lane_step", Field<&RangedPolicy::helpLaneStep>, 0.f, 4000.f},  // D-510
    {"escape_help_weight", Field<&RangedPolicy::escapeHelpWeight>, 0.f, 1.f},  // D-510
    {"momentum_press", Field<&RangedPolicy::momentumPress>, 0.f, 1.f},  // D-512
    {"momentum_caution", Field<&RangedPolicy::momentumCaution>, 0.f, 4.f},  // D-512
    {"momentum_push", Field<&RangedPolicy::momentumPush>, 0.f, 1.f},  // D-512
    {"momentum_fall_back", Field<&RangedPolicy::momentumFallBack>, 0.f, 1.f},  // D-512
    {"push_step", Field<&RangedPolicy::pushStep>, 0.f, 4000.f},  // D-512
    {"fall_back_distance", Field<&RangedPolicy::fallBackDistance>, 0.f, 3000.f},  // D-512
    {"rush_hold_loss", Field<&RangedPolicy::rushHoldLoss>, 0.f, 1.f},  // D-513
    {"rush_gather", Field<&RangedPolicy::rushGather>, 0.f, 2000.f},  // D-513
    {"intent_gain", Field<&RangedPolicy::intentGain>, 0.f, .5f},
    {"evasion_limit", Field<&RangedPolicy::evasionLimit>, 0.f, 10.f},
    {"poke_in", Field<&RangedPolicy::pokeIn>, POKE_MIN_IN_RANGE, POKE_MAX_IN_RANGE},
    {"poke_in_dominant", Field<&RangedPolicy::pokeInDominant>, POKE_MIN_PRESS_RANGE, POKE_MAX_IN_RANGE},
    {"poke_out", Field<&RangedPolicy::pokeOut>, POKE_MIN_OUT_RANGE, POKE_MAX_OUT_RANGE},
    {"poke_ratio", Field<&RangedPolicy::pokeRatio>, POKE_MIN_METAL_RATIO, POKE_MAX_METAL_RATIO},
    {"poke_health", Field<&RangedPolicy::pokeHealth>, POKE_MIN_HEALTH, POKE_MAX_HEALTH},
    {"poke_press_health", Field<&RangedPolicy::pokePressHealth>, POKE_MIN_HEALTH, POKE_MAX_HEALTH},
    {"poke_pause_seconds", Field<&RangedPolicy::pokePauseSeconds>, POKE_MIN_PAUSE_SECONDS, POKE_MAX_PAUSE_SECONDS},
    {"press_static", Field<&RangedPolicy::pressStatic>, 0.f, 3.f},
    {"assist_radius", Field<&RangedPolicy::assistRadius>, 0.f, 6000.f},
    {"assist_margin", Field<&RangedPolicy::assistMargin>, 0.f, 600.f},
    // D-433
    {"splash_veto_health", Field<&RangedPolicy::splashVetoHealth>, 0.f, 20.f},
    {"threat_weight", Field<&RangedPolicy::threatWeight>, 0.f, 5.f},
    {"retreat_health", Field<&RangedPolicy::retreatHealth>, 0.f, .9f},
    {"retreat_veteran_bonus", Field<&RangedPolicy::retreatVeteranBonus>, 0.f, .5f},
    {"repair_health", Field<&RangedPolicy::repairHealth>, 0.f, 1.f},
    {"repair_radius", Field<&RangedPolicy::repairRadius>, 0.f, 3000.f},
    {"repair_cooldown_seconds", Field<&RangedPolicy::repairCooldownSeconds>, 0.f, 300.f},
    {"height_weight", Field<&RangedPolicy::heightWeight>, 0.f, 10.f},
    {"ramp_height", Field<&RangedPolicy::rampHeight>, 0.f, 500.f},
    {"ramp_penalty", Field<&RangedPolicy::rampPenalty>, 0.f, 3.f},
    // pending-all (SMRTBARb) levers, ported into the shared parser for the integration branch.
    {"move_floor_seconds", Field<&RangedPolicy::moveFloorSeconds>, 0.f, 3.f},
    {"spam_fire_idle_seconds", Field<&RangedPolicy::spamFireIdleSeconds>, 0.f, 120.f},
    {"unknown_static_reach", Field<&RangedPolicy::unknownStaticReach>, 0.f, 3000.f},
    {"shun_seconds", Field<&RangedPolicy::shunSeconds>, 0.f, 600.f},
    {"outrange_assault_radius", Field<&RangedPolicy::outrangeAssaultRadius>, 200.f, 3000.f},  // owner 2026-12-04
    {"outrange_assault_ratio", Field<&RangedPolicy::outrangeAssaultRatio>, 0.f, 10.f},
    {"home_hold_radius", Field<&RangedPolicy::homeHoldRadius>, 0.f, 4000.f},
    {"blind_hit_seconds", Field<&RangedPolicy::blindHitSeconds>, 0.f, 60.f},
    {"assault_max_wait", Field<&RangedPolicy::assaultMaxWait>, 0.f, 600.f},
    {"spam_dot_speed", Field<&RangedPolicy::spamDotSpeed>, 0.f, 200.f},
    {"structures_over_slow", Field<&RangedPolicy::structuresOverSlow>, 0.f, 200.f},  // owner 2026-11-15
    {"ghost_porc_range", Field<&RangedPolicy::ghostPorcRange>, 0.f, ranged_policy_defaults::GHOST_PORC_MAX_RANGE},
    {"static_margin", Field<&RangedPolicy::staticMargin>, 0.f, 512.f},
    {"direct_move_radius", Field<&RangedPolicy::directMoveRadius>, 0.f, 1024.f},
    {"kite_min_tech", Field<&RangedPolicy::kiteMinTech>, 0.f, 4.f},  // owner 2026-11-18 (Astraeus 2)
    {"commander_reach_margin", Field<&RangedPolicy::commanderReachMargin>, 0.f, 512.f},  // owner 2026-11-23 (Centurion)
    {"march_heavy_army", Field<&RangedPolicy::marchHeavyArmy>, 0.f, 100000.f},  // owner 2026-11-24 (Centurion)
    {"march_army_radius", Field<&RangedPolicy::marchArmyRadius>, 100.f, 3000.f},
};

struct BoolKey { const char* name; bool RangedPolicy::* member; };
const BoolKey kBooleans[]{
    {"cloak_on_reload", &RangedPolicy::cloakOnReload},
    {"allow_mobile", &RangedPolicy::allowMobile},
    {"allow_static", &RangedPolicy::allowStatic},
    {"prefer_heavy", &RangedPolicy::preferHeavy},
    {"prefer_screen", &RangedPolicy::preferScreen},
    {"allow_radar", &RangedPolicy::allowRadar},
    {"advance_unknown_radar", &RangedPolicy::advanceUnknownRadar},
    {"low_trajectory", &RangedPolicy::lowTrajectory},
    {"hold_fireline", &RangedPolicy::holdFireline},
    {"stage_when_blocked", &RangedPolicy::stageWhenBlocked},
    {"fire_at_will", &RangedPolicy::fireAtWill},
    {"fire_in_range", &RangedPolicy::fireInRange},
    {"commander_focus", &RangedPolicy::commanderFocus},
    {"coordinated", &RangedPolicy::coordinated},
    {"sustained_rush", &RangedPolicy::sustainedRush},
    {"support_allies", &RangedPolicy::supportAllies},
    {"assist_screen", &RangedPolicy::assistScreen},
    {"overkill_skip", &RangedPolicy::overkillSkip},  // D-433
    // pending-all (SMRTBARb) levers
    {"screen_poke", &RangedPolicy::screenPoke},  // owner 2026-11-24
    {"outrange_assault", &RangedPolicy::outrangeAssault},  // owner 2026-12-04
    {"always_fire_at_will", &RangedPolicy::alwaysFireAtWill},
    {"spam_no_hazard", &RangedPolicy::spamNoHazard},  // owner 2026-11-23
    {"commander_no_retreat", &RangedPolicy::commanderNoRetreat},
    {"cohort_ghost_porc", &RangedPolicy::cohortGhostPorc},
    {"static_exact_reach", &RangedPolicy::staticExactReach},
    {"kite_ignore_fast_dots", &RangedPolicy::kiteIgnoreFastDots},
    {"spam_radar_dots", &RangedPolicy::spamRadarDots},
    {"commander_first", &RangedPolicy::commanderFirst},  // owner 2026-11-24
    {"join_calls", &RangedPolicy::joinCalls},  // owner 2026-11-24 23:38Z
};
const char* const kOtherKeys[]{"target_mode", "spam_units", "avoid_categories", "formation",
    // pending-all (SMRTBARb): integer levers and unit lists, parsed in Parse below
    "ghost_volleys", "ghost_volleys_heavy", "shun_refusals", "max_waypoints", "assault_min_group",
    "porc_hazards", "heavy_porc", "ghost_heavy", "top_targets", "porc_first"};
}

const std::vector<NumericKey>& NumericKeys() { return kNumeric; }

bool Parse(const Json::Value& settings, RangedPolicy& policy, const Resolver& resolver,
           const std::vector<std::string>& skip, std::vector<std::string>& problems)
{
    return Parse(settings, policy, resolver, skip, {}, problems);
}

bool Parse(const Json::Value& settings, RangedPolicy& policy, const Resolver& resolver,
           const std::vector<std::string>& skip, const std::vector<std::string>& forbidden,
           std::vector<std::string>& problems)
{
    if (!settings.isObject()) { problems.push_back("ranged policy is not an object"); return false; }
    bool valid = true;
    const auto fail = [&](const std::string& why) { valid = false; problems.push_back(why); };
    // D-432: a job's parser owns its levers; another job's key rejects the block.
    for (const std::string& key : settings.getMemberNames()) {
        if (std::find(forbidden.begin(), forbidden.end(), key) != forbidden.end())
            fail("'" + key + "' belongs to another job's controller");
    }

    const auto modeValue = settings.get("target_mode", "skirmish");
    if (!modeValue.isString()) fail("target_mode is not a string");
    const std::string mode = modeValue.isString() ? modeValue.asString() : "";
    if (mode == "precision") policy.mode = RangedPolicy::Mode::PRECISION;
    else if (mode == "bombardment") policy.mode = RangedPolicy::Mode::BOMBARDMENT;
    else if (mode == "carrier") policy.mode = RangedPolicy::Mode::CARRIER;
    else if (mode == "skirmish") policy.mode = RangedPolicy::Mode::SKIRMISH;
    else if (modeValue.isString()) fail("target_mode '" + mode + "' is unknown");

    // Validate at load, not in each shooter update. Reject malformed policies
    // explicitly instead of letting NaNs disable safety checks (legacy rule).
    for (const auto& key : kNumeric) {
        const auto& setting = settings[key.name];
        if (setting.isNull()) continue;
        if (!setting.isNumeric()) { fail(std::string(key.name) + " is not a number"); continue; }
        const float candidate = setting.asFloat();
        if (!std::isfinite(candidate) || candidate < key.low || candidate > key.high) {
            fail(std::string(key.name) + " is outside [" + std::to_string(key.low) + ", " + std::to_string(key.high) + "]");
            continue;
        }
        key.access(policy) = candidate;
    }
    for (const auto& key : kBooleans) {
        const auto& setting = settings[key.name];
        if (setting.isNull()) continue;
        if (!setting.isBool()) { fail(std::string(key.name) + " is not a boolean"); continue; }
        policy.*key.member = setting.asBool();
    }
    {
        // Owner 2026-10-27: an explicit spam roster. A name this game does
        // not have is reported and skipped, not a malformed policy.
        const auto& spam = settings["spam_units"];
        if (!spam.isNull() && !spam.isArray()) fail("spam_units is not an array");
        else for (const auto& name : spam) {
            if (!name.isString()) { fail("spam_units holds a non-string"); continue; }
            const int id = resolver.defId ? resolver.defId(name.asString()) : -1;
            if (id < 0) problems.push_back("spam_units has unknown unit '" + name.asString() + "'");
            else policy.spamDefs.insert(id);
        }
    }
    {
        // pending-all (SMRTBARb) integer levers: same ranges as its inline parser.
        const auto intKey = [&](const char* key, int& value, int low, int high, bool clamp) {
            const auto& setting = settings[key];
            if (setting.isNull()) return;
            if (!setting.isNumeric()) { fail(std::string(key) + " is not a number"); return; }
            const float candidate = setting.asFloat();
            if (!std::isfinite(candidate)) { fail(std::string(key) + " is not finite"); return; }
            if (clamp) { value = std::max(low, std::min(high, int(candidate))); return; }
            if (candidate < low || candidate > high) { fail(std::string(key) + " is out of range"); return; }
            value = int(candidate);
        };
        intKey("ghost_volleys", policy.ghostVolleys, 0, 10, true);
        intKey("ghost_volleys_heavy", policy.ghostVolleysHeavy, 0, 10, true);
        intKey("shun_refusals", policy.shunRefusals, 1, 10, false);
        intKey("max_waypoints", policy.maxWaypoints, 0, 32, false);
        intKey("assault_min_group", policy.assaultMinGroup, 1, 20, true);
        // Unit lists (owner 2026-11-23/24). An unknown name is reported, never invalidates.
        // The caller merges the profile's ranged_defaults (porc_hazards, top_targets) first.
        const auto unitList = [&](const char* key, std::unordered_set<int>& out, bool report) {
            const auto& list = settings[key];
            if (list.isNull()) return false;
            if (!list.isArray()) { fail(std::string(key) + " is not an array"); return false; }
            for (const auto& name : list) {
                if (!name.isString()) { fail(std::string(key) + " holds a non-string"); continue; }
                const int id = resolver.defId ? resolver.defId(name.asString()) : -1;
                if (id < 0) { if (report) problems.push_back(std::string(key) + " has unknown unit '" + name.asString() + "'"); }
                else out.insert(id);
            }
            return true;
        };
        if (unitList("porc_hazards", policy.porcHazardDefs, true)) policy.porcHazardList = true;
        unitList("heavy_porc", policy.heavyPorcDefs, true);
        unitList("ghost_heavy", policy.ghostHeavyDefs, true);
        unitList("top_targets", policy.topTargetDefs, false);
        unitList("porc_first", policy.porcFirstDefs, true);
    }
    if (policy.commanderReachMargin >= 0.f && policy.coordinated) fail("commander_reach_margin cannot be coordinated");
    if (policy.marchHeavyArmy > 0.f && policy.coordinated) fail("march_heavy_army cannot be coordinated");
    if ((policy.kiteMinTech > 0.f || policy.kiteIgnoreFastDots) && policy.coordinated) fail("kite levers cannot be coordinated");
    // Fireline holding is an individual forward-arc doctrine. Reject
    // unsupported cohort ownership instead of silently allowing retreats.
    if (policy.holdFireline && policy.coordinated) fail("hold_fireline cannot be coordinated");
    // D-294: resolve category names once at load. A malformed value or a
    // non-empty name the engine does not know disables the policy.
    const auto& avoid = settings["avoid_categories"];
    if (!avoid.isNull()) {
        if (!avoid.isString()) fail("avoid_categories is not a string");
        else if (!avoid.asString().empty()) {
            policy.avoidCategory = resolver.categoryFlag ? resolver.categoryFlag(avoid.asString()) : 0;
            if (policy.avoidCategory == 0) fail("avoid_categories '" + avoid.asString() + "' is unknown");
        }
    }
    // The cohort controller has its own static admission (assault list).
    if (policy.pressStatic > 0.f && policy.coordinated) fail("press_static cannot be coordinated");
    // D-295: assist is an individual-controller lever; a coordinated cohort
    // already has support_allies. Reject the combination.
    if (policy.assistRadius > 0.f && policy.coordinated) fail("assist_radius cannot be coordinated");
    const auto& formation = settings["formation"];
    if (!formation.isNull()) {
        if (!formation.isObject() || !formation["family"].isString() || !formation["position"].isString()) {
            fail("formation needs string family and position");
        } else {
            policy.formationFamily = formation["family"].asString();
            const auto position = formation["position"].asString();
            if (position == "front") policy.formationPosition = RangedPolicy::FormationPosition::FRONT;
            else if (position == "rear") policy.formationPosition = RangedPolicy::FormationPosition::REAR;
            else fail("formation position '" + position + "' is unknown");
            if (policy.formationFamily.empty() || !policy.coordinated) fail("formation needs a family and coordinated");
            const auto readFormationNumber = [&](const char* name, float& value, float minimum, float maximum) {
                const auto& setting = formation[name];
                if (setting.isNull()) return;
                if (!setting.isNumeric()) { fail(std::string("formation.") + name + " is not a number"); return; }
                const float candidate = setting.asFloat();
                if (!std::isfinite(candidate) || candidate < minimum || candidate > maximum) fail(std::string("formation.") + name + " is out of range");
                else value = candidate;
            };
            readFormationNumber("separation_minimum", policy.formationSeparationMinimum, 16.f, 512.f);
            readFormationNumber("separation_maximum", policy.formationSeparationMaximum, 16.f, 1024.f);
            readFormationNumber("withdrawal_lead_seconds", policy.withdrawalLeadSeconds, 0.f, 5.f);
            if (policy.formationSeparationMinimum > policy.formationSeparationMaximum) fail("formation separation minimum exceeds maximum");
        }
    }
    if (policy.sustainedRush && (!policy.coordinated || policy.engagementSeconds <= 0.f
        || policy.formationPosition == RangedPolicy::FormationPosition::NONE)) fail("sustained_rush needs coordinated, engagement_seconds and a formation");
    if (policy.advantageExit > policy.advantageEnter) fail("advantage_exit exceeds advantage_enter");

    // Unknown keys are reported (the controller framework's rule) but, as in
    // the legacy parser, never invalidate the block.
    for (const std::string& key : settings.getMemberNames()) {
        if (std::find(skip.begin(), skip.end(), key) != skip.end()) continue;
        bool known = std::any_of(kNumeric.begin(), kNumeric.end(), [&](const NumericKey& k) { return key == k.name; })
            || std::any_of(std::begin(kBooleans), std::end(kBooleans), [&](const BoolKey& k) { return key == k.name; })
            || std::any_of(std::begin(kOtherKeys), std::end(kOtherKeys), [&](const char* k) { return key == k; });
        if (!known) problems.push_back("unknown key '" + key + "'");
    }
    return valid;
}

} // namespace circuit::ranged_policy
