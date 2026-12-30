// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {NemesisAlien} from "../robinhood/NemesisAlien.sol";
import {IAlienData} from "../interfaces/IAlienData.sol";

/**
 * @title LocalMissionSimulator
 * @notice LOCAL DEVELOPMENT ONLY. Never deploy this to a live network.
 *
 * @dev `NemesisAlien` gates every trait mutation behind `onlyMissionReceiver`, so on a local chain
 *      there is no way to drive a reveal: the real `MissionReceiver` only acts on messages that
 *      arrive from LayerZero, and the ApeChain side that would send them does not exist yet.
 *
 *      This contract is set as the Alien's `missionReceiver` in local deployments. It has no
 *      authorisation at all — anyone can call anything — which is exactly what makes it usable
 *      from a script or a test, and exactly why it must never reach a deployed collection.
 *
 *      To go back to the real transport, call `setMissionReceiver(address(missionReceiver))` on
 *      the Alien; nothing else depends on this contract.
 */
contract LocalMissionSimulator {
    NemesisAlien public immutable ALIEN;

    error NotAlien();

    constructor(address alien) {
        ALIEN = NemesisAlien(alien);
    }

    /// @notice Credit reactor energy as if a GEM burn had arrived from ApeChain.
    function credit(uint256 alienId, uint8 categoryId, uint256 amount) external {
        ALIEN.creditBurn(alienId, categoryId, amount);
    }

    /// @notice Permanently reveal a trait.
    function reveal(uint256 alienId, uint8 slot, string calldata value, bytes32 salt, bytes32[] calldata proof)
        external
    {
        ALIEN.revealTrait(alienId, slot, value, salt, proof);
    }

    /// @notice Temporarily expose a trait (Breach).
    function expose(
        uint256 alienId,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof,
        uint64 until
    ) external {
        ALIEN.exposeTrait(alienId, slot, value, salt, proof, until);
    }

    /// @notice Append an authored trait (Extract DNA).
    function graft(uint256 alienId, string calldata traitType, string calldata value) external {
        ALIEN.graftTrait(alienId, traitType, value);
    }

    /// @notice Reroll a revealed slot.
    function reroll(uint256 alienId, uint8 slot, string calldata value, bytes32 salt, bytes32[] calldata proof)
        external
    {
        ALIEN.rerollTrait(alienId, slot, value, salt, proof);
    }

    /// @notice Read back what the Alien now renders, for quick local sanity checks.
    function traitsOf(uint256 alienId) external view returns (string memory) {
        return IAlienData(address(ALIEN.alienData())).getTraits(alienId, ALIEN.energy(alienId));
    }
}
