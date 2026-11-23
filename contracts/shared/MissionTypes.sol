// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title MissionTypes
 * @notice The wire format shared by both chains. ApeChain encodes, Robinhood Chain decodes.
 *
 * This is the first thing built and the last thing changed: both sides are compiled against it,
 * and a mismatch means silently misdecoded messages carrying irreversibly-burned GEM.
 */
library MissionTypes {
    // ---------------------------------------------------------------------
    // Activations
    // ---------------------------------------------------------------------

    uint8 internal constant ACT_IDENTIFY = 1; // 250 GEM   — reveal one hidden trait
    uint8 internal constant ACT_EXTRACT_DNA = 2; // 750 GEM   — graft a mutable trait
    uint8 internal constant ACT_BREACH = 3; // 2,500 GEM — temporarily expose an ultra-rare trait
    uint8 internal constant ACT_FIRST_CONTACT = 4; // 10,000 GEM — permanent bond
    uint8 internal constant ACT_MUTATION = 5; // tunable   — reroll a revealed slot
    uint8 internal constant ACT_FEED = 6; // >=1,000   — reactor energy only

    // ---------------------------------------------------------------------
    // Trait slots
    // ---------------------------------------------------------------------

    uint8 internal constant SLOT_SPECIES = 0; // 🧬
    uint8 internal constant SLOT_ENERGY = 1; // ⚡ derived from the reactor, never sealed
    uint8 internal constant SLOT_ARMOR = 2; // 🛡
    uint8 internal constant SLOT_VISION = 3; // 👁
    uint8 internal constant SLOT_INTELLIGENCE = 4; // 🧠
    uint8 internal constant SLOT_AGGRESSION = 5; // ☠
    uint8 internal constant SLOT_MUTATION = 6; // 🌀
    uint8 internal constant SLOT_DIMENSION = 7; // 🌌
    uint8 internal constant SLOT_ELEMENT = 8; // 🔥
    uint8 internal constant SLOT_WEAKNESS = 9; // 🩸
    uint8 internal constant SLOT_COUNT = 10;

    // ---------------------------------------------------------------------
    // Scan categories — the coordination layer
    // ---------------------------------------------------------------------

    uint8 internal constant CAT_NONE = 0;
    uint8 internal constant CAT_BIOLOGY = 1;
    uint8 internal constant CAT_WEAPONRY = 2;
    uint8 internal constant CAT_ORIGIN = 3;
    uint8 internal constant CAT_WEAKNESS = 4;
    uint8 internal constant CAT_COUNT = 5;

    /// @notice GEM that must accumulate in one category on one Alien before its slots open.
    uint256 internal constant CATEGORY_UNLOCK_THRESHOLD = 100_000 ether;

    /// @notice GEM per point of reactor Energy.
    uint256 internal constant GEM_PER_ENERGY = 1_000 ether;

    // Reactor ladder.
    uint256 internal constant ENERGY_AWAKENED = 100;
    uint256 internal constant ENERGY_TRAIT_UNLOCK = 500;
    uint256 internal constant ENERGY_EVOLVED = 1_000;

    /// @notice How long a Breach keeps an ultra-rare trait visible.
    uint64 internal constant BREACH_WINDOW = 7 days;

    // ---------------------------------------------------------------------
    // Parameter timing — the "hidden activations" mechanic
    // ---------------------------------------------------------------------

    /// @notice PreAsk  — the player commits their target before entropy resolves (blind gamble).
    ///         PostSolve — the player sees the roll, then chooses where to apply it (tactical).
    enum ParamTiming {
        PreAsk,
        PostSolve
    }

    // ---------------------------------------------------------------------
    // The message
    // ---------------------------------------------------------------------

    /// @notice Wire schema. Bumped whenever a struct changes shape.
    /// @dev Carried in every message and checked on receipt: a deployment where the two chains
    ///      disagree reverts loudly instead of misdecoding a payload that already burned GEM.
    uint8 internal constant SCHEMA_VERSION = 1;

    /**
     * @notice One activation, authorised by an irreversible GEM burn on ApeChain.
     * @param activationId  Which activation ran (ACT_* above).
     * @param alienId       Target Alien on Robinhood Chain.
     * @param protagonistId ApeChain PNINE token whose owner paid. Ownership was verified at burn time.
     * @param burner        The address that burned. Receives any Robinhood-side payout.
     * @param amount        GEM destroyed, in wei. Feeds the unified energy counter.
     * @param categoryId    Scan category this burn counts toward (CAT_* above).
     * @param slot          Target trait slot. Meaningful only when timing == PreAsk.
     * @param timing        Whether `slot` is binding or chosen later.
     * @param randomness    vRNG output from the ApeChain solving tx. Zero when the activation needs none.
     * @param srcNonce      Monotonic per-burner nonce. Ordering aid; replay protection is the LZ guid.
     * @param schemaVersion Wire schema, must equal SCHEMA_VERSION on the receiving side.
     */
    struct MissionOrder {
        uint8 schemaVersion;
        uint8 activationId;
        uint256 alienId;
        uint256 protagonistId;
        address burner;
        uint256 amount;
        uint8 categoryId;
        uint8 slot;
        ParamTiming timing;
        uint256 randomness;
        uint64 srcNonce;
    }

    /**
     * @notice Robinhood -> ApeChain: an Alien was burned, release its GEM redemption.
     * @dev The reverse lane (eid 30416 -> 30312). The amount travels in the message because the
     *      policy that computes it (energy tiers) lives on Robinhood; ApeChain only pays it out.
     */
    struct RedemptionOrder {
        uint8 schemaVersion;
        uint256 redemptionAmount;
        uint256 alienId;
        address redeemer;
        uint64 srcNonce;
    }

    // ---------------------------------------------------------------------
    // Codec
    // ---------------------------------------------------------------------
    //
    // abi.encode (not encodePacked): every field is fixed-width and self-describing, so the
    // decoder cannot be confused by field-boundary ambiguity. The payload is ~320 bytes, which
    // is cheap enough on an Orbit chain that packing would be a false economy against the risk.

    function encodeMission(MissionOrder memory o) internal pure returns (bytes memory) {
        return abi.encode(o);
    }

    function decodeMission(bytes calldata data) internal pure returns (MissionOrder memory) {
        return abi.decode(data, (MissionOrder));
    }

    function encodeRedemption(RedemptionOrder memory o) internal pure returns (bytes memory) {
        return abi.encode(o);
    }

    function decodeRedemption(bytes calldata data) internal pure returns (RedemptionOrder memory) {
        return abi.decode(data, (RedemptionOrder));
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    /// @notice Reactor energy for a given cumulative burn.
    function energyOf(uint256 totalBurned) internal pure returns (uint256) {
        return totalBurned / GEM_PER_ENERGY;
    }

    /// @notice True when this activation must wait on vRNG before it can be sent.
    function needsEntropy(uint8 activationId) internal pure returns (bool) {
        return
            activationId == ACT_IDENTIFY ||
            activationId == ACT_EXTRACT_DNA ||
            activationId == ACT_BREACH ||
            activationId == ACT_MUTATION;
    }

    /// @notice Which slots a scan category gates.
    /// @dev SLOT_ENERGY is deliberately absent — it is derived from the reactor, never revealed.
    function slotsForCategory(uint8 categoryId) internal pure returns (uint8[] memory slots) {
        if (categoryId == CAT_BIOLOGY) {
            slots = new uint8[](3);
            slots[0] = SLOT_SPECIES;
            slots[1] = SLOT_MUTATION;
            slots[2] = SLOT_INTELLIGENCE;
        } else if (categoryId == CAT_WEAPONRY) {
            slots = new uint8[](2);
            slots[0] = SLOT_ARMOR;
            slots[1] = SLOT_AGGRESSION;
        } else if (categoryId == CAT_ORIGIN) {
            slots = new uint8[](3);
            slots[0] = SLOT_DIMENSION;
            slots[1] = SLOT_ELEMENT;
            slots[2] = SLOT_VISION;
        } else if (categoryId == CAT_WEAKNESS) {
            slots = new uint8[](1);
            slots[0] = SLOT_WEAKNESS;
        } else {
            slots = new uint8[](0);
        }
    }

    /// @notice The category a slot belongs to, or CAT_NONE for derived slots.
    function categoryForSlot(uint8 slot) internal pure returns (uint8) {
        if (slot == SLOT_SPECIES || slot == SLOT_MUTATION || slot == SLOT_INTELLIGENCE) return CAT_BIOLOGY;
        if (slot == SLOT_ARMOR || slot == SLOT_AGGRESSION) return CAT_WEAPONRY;
        if (slot == SLOT_DIMENSION || slot == SLOT_ELEMENT || slot == SLOT_VISION) return CAT_ORIGIN;
        if (slot == SLOT_WEAKNESS) return CAT_WEAKNESS;
        return CAT_NONE; // SLOT_ENERGY
    }

    /// @notice Human-readable trait_type for the metadata JSON.
    function slotName(uint8 slot) internal pure returns (string memory) {
        if (slot == SLOT_SPECIES) return "Species";
        if (slot == SLOT_ENERGY) return "Energy";
        if (slot == SLOT_ARMOR) return "Armor";
        if (slot == SLOT_VISION) return "Vision";
        if (slot == SLOT_INTELLIGENCE) return "Intelligence";
        if (slot == SLOT_AGGRESSION) return "Aggression";
        if (slot == SLOT_MUTATION) return "Mutation";
        if (slot == SLOT_DIMENSION) return "Dimension";
        if (slot == SLOT_ELEMENT) return "Element";
        if (slot == SLOT_WEAKNESS) return "Weakness";
        return "Unknown";
    }

    function categoryName(uint8 categoryId) internal pure returns (string memory) {
        if (categoryId == CAT_BIOLOGY) return "BIOLOGY";
        if (categoryId == CAT_WEAPONRY) return "WEAPONRY";
        if (categoryId == CAT_ORIGIN) return "ORIGIN";
        if (categoryId == CAT_WEAKNESS) return "WEAKNESS";
        return "NONE";
    }
}
