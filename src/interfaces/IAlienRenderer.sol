// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title IAlienRenderer
 * @notice Swappable tokenURI builder. Kept behind an interface so evolution stages can ship
 *         without migrating state, then frozen for good via NemesisAlien.sealRenderer().
 */
interface IAlienRenderer {
    function tokenURI(uint256 alienId, uint256 energy, uint8 stage) external view returns (string memory);
}
