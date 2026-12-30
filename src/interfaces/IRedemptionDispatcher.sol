// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { MissionTypes } from "../shared/MissionTypes.sol";

/**
 * @title IRedemptionDispatcher
 * @notice Outbound transport for the Robinhood -> ApeChain lane.
 * @dev NemesisAlien burns the token and hands the order here; the LayerZero OApp implements this.
 *      Kept as a separate module for the same reason the renderer is: the collection should not
 *      have to be redeployed to change how a message reaches ApeChain.
 */
interface IRedemptionDispatcher {
    function dispatchRedemption(
        MissionTypes.RedemptionOrder calldata order,
        bytes calldata lzOptions
    ) external payable;
}
