// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title IRedemptionVault
 * @notice Holds the GEM reserve that pays out burned Aliens, and releases it on instruction from
 *         the ApeChain `MissionControl`.
 */
interface IRedemptionVault {
    function release(address to, uint256 amount) external;

    function reserve() external view returns (uint256);
}
