// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title ITransferValidator
 * @notice The one function Nemesis needs from a Limit Break style transfer validator.
 *
 * @dev Deliberately minimal. The full @limitbreak/creator-token-standards package bundles
 *      OpenZeppelin 4.8.3, and pulling it in alongside this project's OZ 5.x would put two
 *      OpenZeppelin versions in a single compilation unit. On-chain compatibility depends only
 *      on the selector, not on inheriting Limit Break's base class.
 *
 *      Verified against the live validator on Robinhood Chain (4663) at
 *      0xA000027A9B2802E1ddf7000061001e5c005A0000 — 15,463 bytes of runtime code containing:
 *
 *        0xcaee23ea  validateTransfer(address,address,address,uint256)          <- used here
 *        0x317e3e8d  setTransferSecurityLevelOfCollection(address,uint8,...)
 *        0xb8dcc68f  createList(string)
 *        0xa1cc5cc1  addAccountsToWhitelist(uint120,address[])
 *        0xbf7bfd7e  applyListToCollection(address,uint120)
 *
 *      That deployment does NOT expose setTokenTypeOfCollection(address,uint16), so it is a
 *      custom build rather than stock v5. Nemesis never calls that function, so this is moot —
 *      but do not assume other stock-v5 admin functions are present without checking first.
 */
interface ITransferValidator {
    /// @notice Reverts if the collection's policy forbids this transfer.
    function validateTransfer(address caller, address from, address to, uint256 tokenId) external view;
}

/**
 * @notice The configuration surface of the validator.
 * @dev These are called BY the collection, not by an EOA: the validator keys its per-collection
 *      settings on `msg.sender`, so only the token contract can set its own policy. That is why
 *      `NemesisAlien` exposes thin owner-gated passthroughs below.
 *
 *      Signatures must be confirmed against the validator actually deployed before relying on
 *      them: the deployment on Robinhood Chain is a custom build (see the note above), and its
 *      admin ABI is not guaranteed to match stock v5. If it differs, only this interface changes.
 */
interface ITransferValidatorAdmin {
    /// @param disableAuthorizationMode  true stops authorizers from bypassing the policy.
    /// @param disableWildcardOperators  true stops authorizers from using the wildcard operator.
    /// @param enableAccountFreezingMode  true lets the collection freeze specific accounts.
    function setTransferSecurityLevelOfCollection(
        address collection,
        uint8 level,
        bool disableAuthorizationMode,
        bool disableWildcardOperators,
        bool enableAccountFreezingMode
    ) external;

    function applyListToCollection(address collection, uint120 listId) external;
}

/// @notice Limit Break's ICreatorToken — the full discovery interface, byte for byte.
/// @dev `getTransferValidationFunction` lets a marketplace simulate the transfer validation call
///      without a transaction; `setTransferValidator` is the owner hook.
interface ICreatorToken {
    event TransferValidatorUpdated(address oldValidator, address newValidator);

    function getTransferValidator() external view returns (address);

    function setTransferValidator(address validator) external;

    function getTransferValidationFunction()
        external
        view
        returns (bytes4 functionSignature, bool isViewFunction);
}

/// @notice ICreatorTokenLegacy — the same interface without `getTransferValidationFunction`.
/// @dev ERC-721C also advertises this id. Kept here so `supportsInterface` can report both.
interface ICreatorTokenLegacy {
    event TransferValidatorUpdated(address oldValidator, address newValidator);

    function getTransferValidator() external view returns (address);

    function setTransferValidator(address validator) external;
}
