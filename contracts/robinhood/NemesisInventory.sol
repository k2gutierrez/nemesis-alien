// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC6551Registry} from "erc6551/interfaces/IERC6551Registry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";

/**
 * @title NemesisInventory
 * @notice Gives every Alien an ERC-6551 token bound account that acts as its inventory — a
 *         "backpack" whose contents transfer with the NFT, because the account's owner is derived
 *         from `ownerOf(tokenId)` rather than stored.
 *
 * @dev Custody only. Nothing here reads back into traits, energy, or the onchain SVG; the renderer
 *      is deliberately unaware that inventories exist.
 *
 *      Two properties of ERC-6551 drive every design choice in this file:
 *
 *      1. The account address is a pure CREATE2 derivation. It is knowable before the account is
 *         deployed and before the token is even minted, so deployment can be lazy (see
 *         `createInventory`) without costing anyone the ability to reference the address.
 *
 *      2. The account's owner is `ownerOf(tokenId)`. After a burn that call reverts, the account has
 *         no owner forever, and everything inside it is stranded beyond recovery. Since Aliens are
 *         burnable for GEM redemption, `_assertInventoryEmpty` is the guard that stands between a
 *         redemption and permanent asset loss. It is not optional.
 */
abstract contract NemesisInventory {
    // ---------------------------------------------------------------------
    // Asset descriptor
    // ---------------------------------------------------------------------

    enum AssetKind {
        NATIVE,
        ERC20,
        ERC721,
        ERC1155
    }

    /**
     * @param kind   Which of the four transfer shapes to use.
     * @param token  Token contract. Ignored when `kind == NATIVE`.
     * @param id     Token id. Meaningful for ERC721 / ERC1155 only.
     * @param amount Quantity. Ignored for NATIVE and ERC721; zero means "the whole balance" for
     *               ERC20 and ERC1155, which is what a sweep almost always wants.
     */
    struct Asset {
        AssetKind kind;
        address token;
        uint256 id;
        uint256 amount;
    }

    // ---------------------------------------------------------------------
    // Immutables
    // ---------------------------------------------------------------------

    /// @notice Canonical ERC-6551 registry. Same address on every chain that has one.
    IERC6551Registry public immutable REGISTRY;

    /// @notice Passed to the registry as `implementation`. For Tokenbound this is the AccountProxy,
    ///         not the account logic — the proxy is what gets cloned, then pointed at ACCOUNT_IMPL.
    address public immutable ACCOUNT_PROXY;

    /// @notice The account logic a freshly created proxy is initialised to.
    address public immutable ACCOUNT_IMPL;

    /// @notice Registry salt. Keep at zero so third-party tooling derives the same address we do.
    bytes32 public immutable ACCOUNT_SALT;

    // ---------------------------------------------------------------------
    // Events & errors
    // ---------------------------------------------------------------------

    event InventoryDeployed(uint256 indexed tokenId, address account);

    /// @dev Thrown when a redemption would strand assets. `token` is zero for native currency.
    error InventoryNotEmpty(address token, uint256 id);
    error InvalidInventoryConfig();

    constructor(address registry_, address accountProxy_, address accountImpl_, bytes32 salt_) {
        if (registry_ == address(0) || accountProxy_ == address(0) || accountImpl_ == address(0)) {
            revert InvalidInventoryConfig();
        }
        REGISTRY = IERC6551Registry(registry_);
        ACCOUNT_PROXY = accountProxy_;
        ACCOUNT_IMPL = accountImpl_;
        ACCOUNT_SALT = salt_;
    }

    // ---------------------------------------------------------------------
    // Address derivation
    // ---------------------------------------------------------------------

    /**
     * @notice The inventory address for an Alien, deployed or not.
     * @dev Pure CREATE2 derivation — safe to call for an unminted id, which is what the frontend
     *      relies on to show a backpack before the account has ever been touched.
     */
    function inventoryOf(uint256 tokenId) public view returns (address) {
        return REGISTRY.account(ACCOUNT_PROXY, ACCOUNT_SALT, block.chainid, address(this), tokenId);
    }

    /// @notice True once the inventory account actually has code on chain.
    function inventoryExists(uint256 tokenId) public view returns (bool) {
        return inventoryOf(tokenId).code.length != 0;
    }

    // ---------------------------------------------------------------------
    // Deployment
    // ---------------------------------------------------------------------

    /**
     * @notice Deploy and initialise an Alien's inventory account. Idempotent.
     *
     * @dev Deliberately permissionless. The address is deterministic and authority over the account
     *      is derived from `ownerOf`, so a third party calling this gains nothing — they only pay
     *      the gas. That also lets a marketplace or indexer materialise accounts on a holder's
     *      behalf.
     *
     *      Creation is lazy rather than at mint time: most holders never use the backpack, and
     *      charging every mint for a proxy deployment to serve a minority is the wrong trade when
     *      `inventoryOf` works regardless.
     */
    function createInventory(uint256 tokenId) public returns (address account) {
        account = REGISTRY.createAccount(ACCOUNT_PROXY, ACCOUNT_SALT, block.chainid, address(this), tokenId);

        // The registry returns an existing account without redeploying, so `account` may already be
        // initialised — and AccountProxy.initialize reverts with AlreadyInitialized in that case.
        // Initialise only when needed, so this function stays idempotent.
        if (!_isInitialized(account)) {
            AccountProxyLike(account).initialize(ACCOUNT_IMPL);
            emit InventoryDeployed(tokenId, account);
        }
    }

    /**
     * @dev Whether an account proxy has been pointed at its implementation yet.
     *
     *      There is no opcode to read another contract's storage and AccountProxy exposes no getter
     *      for the ERC-1967 slot, so this probes behaviourally instead. The subtlety worth knowing:
     *      an uninitialised proxy does NOT revert on an unknown call. Its fallback delegatecalls to
     *      `address(0)`, and DELEGATECALL to a codeless account succeeds with empty returndata. So
     *      success alone proves nothing — the returndata length is the real signal. An initialised
     *      account answers `token()` with three words.
     */
    function _isInitialized(address account) internal view returns (bool) {
        (bool ok, bytes memory ret) = account.staticcall(abi.encodeWithSignature("token()"));
        return ok && ret.length >= 96;
    }

    // ---------------------------------------------------------------------
    // The redemption guard
    // ---------------------------------------------------------------------

    /**
     * @notice Reverts unless the Alien's inventory is empty of everything the caller declared.
     *
     * @dev Called immediately before `_burn` in the redemption path. Burning an Alien orphans its
     *      account permanently, so this is the last point at which asset loss is preventable.
     *
     *      `declared` is caller-supplied and therefore cannot be exhaustive — an airdrop the holder
     *      has never heard of will not be checked. That residual case is unrecoverable by
     *      construction of ERC-6551 and is documented rather than papered over. The native-balance
     *      check below is unconditional because it costs nothing and catches the most common
     *      accident.
     */
    function _assertInventoryEmpty(uint256 tokenId, Asset[] calldata declared) internal view {
        address account = inventoryOf(tokenId);

        // Nothing was ever deployed, so nothing can be held.
        if (account.code.length == 0 && account.balance == 0) return;

        if (account.balance != 0) revert InventoryNotEmpty(address(0), 0);

        for (uint256 i = 0; i < declared.length; i++) {
            Asset calldata a = declared[i];

            if (a.kind == AssetKind.ERC20) {
                if (IERC20(a.token).balanceOf(account) != 0) revert InventoryNotEmpty(a.token, 0);
            } else if (a.kind == AssetKind.ERC721) {
                // ownerOf reverts for a burned id; a missing token is trivially not held here.
                try IERC721(a.token).ownerOf(a.id) returns (address holder) {
                    if (holder == account) revert InventoryNotEmpty(a.token, a.id);
                } catch {}
            } else if (a.kind == AssetKind.ERC1155) {
                if (IERC1155(a.token).balanceOf(account, a.id) != 0) revert InventoryNotEmpty(a.token, a.id);
            }
            // NATIVE needs no per-entry check — the balance assertion above already covers it.
        }
    }
}

/// @dev Minimal view of Tokenbound's AccountProxy. Declared locally so this repo does not have to
///      compile the Tokenbound sources, which target OpenZeppelin v4 while Nemesis is on v5.
interface AccountProxyLike {
    function initialize(address implementation) external;
}
