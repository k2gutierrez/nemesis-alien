// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ITransferValidator} from "../interfaces/ITransferValidator.sol";

/**
 * @title MockERC721CValidator
 * @notice Local stand-in for the Limit Break / ERC-721-C transfer validator.
 *
 * @dev WHAT THIS MODELS
 *
 *      The real validator (v5, `CreatorTokenTransferValidator.sol`) maps each security level to a
 *      caller constraint and a receiver constraint:
 *
 *        level 0  recommended      caller: operator whitelist, owner carve-out
 *        level 1  no constraints   caller: none
 *        level 2  blacklist        caller: operator blacklist
 *        level 3  whitelist        caller: operator whitelist, owner carve-out
 *        level 4  whitelist strict caller: operator whitelist, owner carve-out disabled
 *        level 5  no-code receiver caller: whitelist + receiver must have no code
 *        level 6  EOA receiver     caller: whitelist + receiver must be an EOA
 *        level 7  strict + no code caller: whitelist strict + receiver no code
 *        level 8  strict + EOA     caller: whitelist strict + receiver EOA
 *        level 9  soulbound        non-transferable
 *
 *      Max level is 9; anything above reverts in the real contract too.
 *
 * @dev WHAT THIS DOES NOT MODEL
 *
 *      The real validator also consults the collection's approval state and supports Permit-C,
 *      code-hash lists, authorizer mode and account freezing. None of that is reproduced here. Two
 *      divergences matter when reading the tests:
 *
 *        - Level 0 is treated as "no policy applied" and lets everything through. The real level 0
 *          applies the operator whitelist, with approved operators still passing.
 *        - Callers are never treated as "approved", so a whitelist level blocks every non-owner
 *          caller unless it is on the list.
 *
 *      The point of the mock is to prove the wiring: address(0) disables, a level is stored, a list
 *      is applied, and the collection can configure itself. It is not a replacement for testing
 *      against the deployed validator.
 */
contract MockERC721CValidator is ITransferValidator {
    struct Policy {
        uint8 level;
        bool disableAuthorizationMode;
        bool disableWildcardOperators;
        bool enableAccountFreezingMode;
    }

    mapping(address => Policy) internal _policyOf;

    mapping(address => uint120) public collectionList;
    mapping(uint120 => mapping(address => bool)) public whitelist;
    mapping(uint120 => mapping(address => bool)) public blacklist;

    uint120 public listCount;

    event TransferSecurityLevelSet(address indexed collection, uint8 level);
    event ListCreated(uint120 indexed listId, string name);
    event AccountsAdded(uint120 indexed listId, address[] accounts);
    event ListApplied(address indexed collection, uint120 listId);

    error TransferNotAllowed(address caller);
    error OperatorBlacklisted(address caller);
    error ReceiverMustHaveNoCode(address to);
    error TokenIsSoulbound();
    error InvalidLevel(uint8 level);

    uint8 public constant MAX_LEVEL = 9;

    // ---------------------------------------------------------------------
    // Configuration — called by the collection itself
    // ---------------------------------------------------------------------

    function setTransferSecurityLevelOfCollection(
        address collection,
        uint8 level,
        bool disableAuthorizationMode,
        bool disableWildcardOperators,
        bool enableAccountFreezingMode
    ) external {
        if (level > MAX_LEVEL) revert InvalidLevel(level);
        _policyOf[collection] = Policy({
            level: level,
            disableAuthorizationMode: disableAuthorizationMode,
            disableWildcardOperators: disableWildcardOperators,
            enableAccountFreezingMode: enableAccountFreezingMode
        });
        emit TransferSecurityLevelSet(collection, level);
    }

    function createList(string calldata name) external returns (uint120 listId) {
        listId = ++listCount;
        emit ListCreated(listId, name);
    }

    function addAccountsToWhitelist(uint120 listId, address[] calldata accounts) external {
        for (uint256 i = 0; i < accounts.length; i++) {
            whitelist[listId][accounts[i]] = true;
        }
        emit AccountsAdded(listId, accounts);
    }

    function addAccountsToBlacklist(uint120 listId, address[] calldata accounts) external {
        for (uint256 i = 0; i < accounts.length; i++) {
            blacklist[listId][accounts[i]] = true;
        }
    }

    function applyListToCollection(address collection, uint120 listId) external {
        collectionList[collection] = listId;
        emit ListApplied(collection, listId);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    function securityLevelOfCollection(address collection) external view returns (uint8) {
        return _policyOf[collection].level;
    }

    function policyOf(address collection) external view returns (Policy memory) {
        return _policyOf[collection];
    }

    // ---------------------------------------------------------------------
    // The check the token contract calls
    // ---------------------------------------------------------------------

    function validateTransfer(address caller, address from, address to, uint256 tokenId) external view {
        Policy memory p = _policyOf[msg.sender];
        uint8 level = p.level;

        // 0 (local simplification) and 1 apply no constraint.
        if (level == 0 || level == 1) return;

        if (level == 9) revert TokenIsSoulbound();

        uint120 listId = collectionList[msg.sender];

        if (level == 2) {
            if (blacklist[listId][caller]) revert OperatorBlacklisted(caller);
            return;
        }

        // Receiver constraints start at level 5.
        if (level >= 5 && to.code.length > 0) revert ReceiverMustHaveNoCode(to);

        // Owner moving their own token is always fine except under the strict whitelist levels.
        bool strict = (level == 4 || level == 7 || level == 8);
        if (caller == from && !strict) return;

        if (!whitelist[listId][caller]) revert TransferNotAllowed(caller);

        tokenId;
    }
}
