// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { MissionTypes } from "../shared/MissionTypes.sol";

/**
 * @title IAlienData
 * @notice Storage + rendering source for one Alien: 24x24 RGB pixels and ten trait slots.
 * @dev Descended from ProjectNineData (ApeChain), with traits promoted from a flat array to
 *      addressable slots so an activation can target one.
 */
interface IAlienData {
    /// @notice Lifecycle of a single trait slot.
    /// @dev Sealed  - committed in the merkle root, value unknown on chain.
    ///      Revealed- permanently public.
    ///      Exposed - temporarily public via Breach; reverts to hidden after `until`.
    enum SlotState {
        Sealed,
        Revealed,
        Exposed
    }

    struct TraitSlot {
        SlotState state;
        uint64 exposedUntil; // meaningful only while state == Exposed
        string value;
    }

    struct GraftedTrait {
        string traitType;
        string value;
    }

    // ---- reads ----
    function getPixelData(uint256 alienId) external view returns (bytes memory);

    /// @param stage 0 Dormant, 1 Awakened, 2 Evolved. Drives the visual aura, not the pixels.
    function getSVG(uint256 alienId, uint8 stage) external view returns (string memory);

    /// @notice JSON attributes array. Includes revealed slots, live Exposed slots, grafted
    ///         traits, and the derived Energy trait. Excludes anything still Sealed.
    function getTraits(uint256 alienId, uint256 energy) external view returns (string memory);

    function slotState(uint256 alienId, uint8 slot) external view returns (SlotState);

    function revealedCount(uint256 alienId) external view returns (uint256);

    // ---- writes (mutator only) ----
    function revealTrait(uint256 alienId, uint8 slot, string calldata value) external;

    function exposeTrait(uint256 alienId, uint8 slot, string calldata value, uint64 until) external;

    function graftTrait(uint256 alienId, string calldata traitType, string calldata value) external;

    function rerollTrait(uint256 alienId, uint8 slot, string calldata value) external;
}
