// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC6551Executable} from "erc6551/interfaces/IERC6551Executable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";
import {NemesisAlien} from "./NemesisAlien.sol";
import {NemesisInventory} from "./NemesisInventory.sol";

/**
 * @title NemesisRedeemer
 * @notice Empties an Alien's ERC-6551 inventory and burns it for GEM in a single transaction.
 *
 * @dev WHY THIS CONTRACT EXISTS, AND WHY IT CANNOT BE PART OF THE COLLECTION
 *
 *      The obvious implementation — have NemesisAlien sweep the account itself during `redeem` —
 *      does not work. ERC-6551 authorises the *NFT owner* as the account's signer, and the
 *      collection contract is not the owner. `NemesisAlien` calling `account.execute(...)` reverts
 *      with NotAuthorized.
 *
 *      Tokenbound's AccountV3 provides the way out: `setPermissions(callers, permissions)` lets the
 *      root owner delegate execution rights to another address. So the flow is:
 *
 *        1. Owner calls `account.setPermissions([redeemer], [true])`   (once per account)
 *        2. Owner calls `sweepAndRedeem(...)`                          (assets out, then burn)
 *
 *      Those two can be batched into one signature through the trusted ERC-2771 forwarder that
 *      AccountV3 is deployed with (`0xcA1167915584462449EE5b4Ea51c37fE81eCDCCD` on Robinhood
 *      Chain — Tokenbound's own Multicall3 fork, NOT the standard Multicall3 at 0xcA11bde0...),
 *      which preserves the owner as the recovered sender.
 *
 *      Permissions are keyed by root owner inside AccountV3, so they evaporate automatically when
 *      the Alien changes hands. A buyer never inherits the seller's grant.
 *
 *      This contract holds nothing and has no privileged state. If it is ever replaced, holders
 *      simply grant permission to the new one; `NemesisAlien.redeem` remains usable directly.
 */
contract NemesisRedeemer {
    NemesisAlien public immutable ALIEN;

    error NotAlienOwner(uint256 alienId, address caller);
    error NothingToSweep(uint256 index);

    constructor(address alien_) {
        ALIEN = NemesisAlien(alien_);
    }

    /**
     * @notice Sweep every declared asset out of the Alien's inventory, then burn it for GEM.
     *
     * @param alienId   The Alien to empty and redeem.
     * @param items     Assets to move out. For ERC20/ERC1155 an `amount` of zero means the full
     *                  balance, which is what avoids leaving dust that would trip the guard.
     * @param lzOptions LayerZero execution options, forwarded to `NemesisAlien.redeem`.
     *
     * @dev Requires `msg.sender` to be the Alien's owner AND to have granted this contract
     *      permission on the account beforehand. Assets are sent to `msg.sender`.
     *
     *      The same `items` array is passed on to `redeem` as the declared set, so anything swept
     *      here is also verified as gone before the burn. A sweep that silently failed to move
     *      something cannot slip past.
     */
    function sweepAndRedeem(uint256 alienId, NemesisInventory.Asset[] calldata items, bytes calldata lzOptions)
        external
        payable
    {
        address owner_ = ALIEN.ownerOf(alienId);
        if (msg.sender != owner_) revert NotAlienOwner(alienId, msg.sender);

        address account = ALIEN.createInventory(alienId);

        for (uint256 i = 0; i < items.length; i++) {
            _sweep(account, owner_, items[i], i);
        }

        ALIEN.redeem{value: msg.value}(alienId, items, lzOptions);
    }

    /// @dev One asset, moved out of `account` and into `to` via the account's own executor.
    function _sweep(address account, address to, NemesisInventory.Asset calldata item, uint256 index) private {
        if (item.kind == NemesisInventory.AssetKind.NATIVE) {
            uint256 balance = account.balance;
            if (balance == 0) return;
            IERC6551Executable(account).execute(to, balance, "", 0);
            return;
        }

        if (item.kind == NemesisInventory.AssetKind.ERC20) {
            uint256 amount = item.amount;
            if (amount == 0) amount = IERC20(item.token).balanceOf(account);
            if (amount == 0) return;
            IERC6551Executable(account).execute(
                item.token, 0, abi.encodeCall(IERC20.transfer, (to, amount)), 0
            );
            return;
        }

        if (item.kind == NemesisInventory.AssetKind.ERC721) {
            if (IERC721(item.token).ownerOf(item.id) != account) return;
            IERC6551Executable(account).execute(
                item.token,
                0,
                abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", account, to, item.id),
                0
            );
            return;
        }

        if (item.kind == NemesisInventory.AssetKind.ERC1155) {
            uint256 amount = item.amount;
            if (amount == 0) amount = IERC1155(item.token).balanceOf(account, item.id);
            if (amount == 0) return;
            IERC6551Executable(account).execute(
                item.token,
                0,
                abi.encodeCall(IERC1155.safeTransferFrom, (account, to, item.id, amount, "")),
                0
            );
            return;
        }

        revert NothingToSweep(index);
    }
}
