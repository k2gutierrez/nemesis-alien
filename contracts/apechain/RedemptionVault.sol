// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/**
 * @title RedemptionVault
 * @notice ApeChain reserve that pays GEM out when an Alien is burned on Robinhood.
 *
 * @dev Kept separate from `MissionControl` on purpose: the contract that receives cross-chain
 *      messages should not also custody the balance sheet. `release` is restricted to the
 *      controller, so a compromised or misconfigured control contract can only drain what the
 *      owner has actually funded -- it cannot mint.
 *
 *      The reserve must be funded before the collection launches. If it runs dry, a redemption
 *      message will revert on arrival, and LayerZero will hold it for retry, but the redeemer gets
 *      nothing until it is topped up.
 */
contract RedemptionVault is Ownable2Step {
    using SafeERC20 for IERC20;

    IERC20 public immutable GEM;

    /// @notice The only address allowed to call `release`.
    address public missionControl;

    /// @notice Lifetime total paid out, for reconciliation against the NFT side.
    uint256 public totalReleased;

    event Funded(address indexed from, uint256 amount);
    event Released(address indexed to, uint256 amount);
    event MissionControlUpdated(address indexed oldController, address indexed newController);

    error NotMissionControl();
    error InsufficientReserve(uint256 available, uint256 required);
    error ZeroAddress();
    error InsufficientGem(uint256 userBalance);

    constructor(address gem_, address initialOwner) Ownable(initialOwner) {
        if (gem_ == address(0)) revert ZeroAddress();
        GEM = IERC20(gem_);
    }

    function setMissionControl(address newController) external onlyOwner {
        if (newController == address(0)) revert ZeroAddress();
        emit MissionControlUpdated(missionControl, newController);
        missionControl = newController;
    }

    /// @notice Pull `amount` of GEM from the caller into the reserve.
    function fund(uint256 amount) external {
        uint256 userBalance = GEM.balanceOf(msg.sender);
        if (userBalance < amount) revert InsufficientGem(userBalance);
        emit Funded(msg.sender, amount);
        GEM.safeTransferFrom(msg.sender, address(this), amount);
    }

    /// @notice Pay a burned Alien's redemption. Called only by the ApeChain MissionControl.
    function release(address to, uint256 amount) external {
        if (msg.sender != missionControl) revert NotMissionControl();
        if (reserve() < amount) revert InsufficientReserve(reserve(), amount);

        totalReleased += amount;
        emit Released(to, amount);
        GEM.safeTransfer(to, amount);
    }

    /// @notice GEM currently available to pay redemptions.
    function reserve() public view returns (uint256) {
        return GEM.balanceOf(address(this));
    }
}
