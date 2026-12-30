// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice The trait source the collection reads from. Values are derived from a committed seed.
interface IOnchainTraits {
    function traitValue(uint256 tokenId, uint8 slot) external view returns (string memory);

    function traitIndex(uint256 tokenId, uint8 slot) external view returns (uint256);

    /// @notice Consume a reroll and return the new value. Never returns the current one.
    function rollReroll(uint256 tokenId, uint8 slot) external returns (string memory);
}
