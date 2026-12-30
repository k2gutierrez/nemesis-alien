// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { ITransferValidator } from "../interfaces/ITransferValidator.sol";

/**
 * @notice Stand-in for the Limit Break validator, with the same selector the live one exposes:
 *         0xcaee23ea validateTransfer(address,address,address,uint256).
 * @dev Models the operator allowlist that decides whether an AMM pool can trade the collection.
 */
contract MockTransferValidator is ITransferValidator {
    mapping(address => bool) public allowedOperator;
    bool public blockAll;

    error OperatorNotAllowed(address operator);

    function setAllowedOperator(address operator, bool allowed) external {
        allowedOperator[operator] = allowed;
    }

    function setBlockAll(bool value) external {
        blockAll = value;
    }

    function validateTransfer(address caller, address from, address to, uint256) external view {
        if (blockAll) revert OperatorNotAllowed(caller);
        // An EOA moving its own token is always fine; anything acting on behalf of an owner
        // must be allowlisted. This is the rule an AMM pool contract runs into.
        if (caller != from && !allowedOperator[caller]) revert OperatorNotAllowed(caller);
        to; // silence unused
    }
}
