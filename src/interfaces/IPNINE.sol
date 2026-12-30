// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/**
 * @title IPNINE
 * @notice The ApeChain collection whose holder is allowed to pay for an activation.
 *
 * @dev `MissionControl` checks `ownerOf(protagonistId) == msg.sender` at burn time. That check is
 *      the only place it happens: `MissionReceiver` on Robinhood ignores `protagonistId` entirely.
 */
interface IPNINE is IERC721 {}
