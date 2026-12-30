// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IGEM} from "../interfaces/IGEM.sol";

/**
 * @title PremintRegistry
 * @notice ApeChain side of the premint: burn GEM here and your address joins the list the owner
 *         mirrors to Robinhood with `NemesisAlien.addWhitelist(address[])`.
 *
 * @dev There is no cross-chain message, on purpose. This contract owns the list; reading it is a
 *      view call and adding it to the collection is an owner transaction on the other chain. One
 *      chain decides who is in, the other only checks the list.
 *
 *      GEM cannot burn (see IGEM): "burning" is a transfer to an immutable sink, exactly as
 *      MissionControl does. The sink is immutable so the owner can never redirect a payment.
 *
 *      The list is appended in registration order. `memberAt` / `membersFrom` let a sync script
 *      read it in pages instead of pulling the whole array in one eth_call.
 */
contract PremintRegistry is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IGEM;

    IGEM public immutable GEM;
    address public immutable BURN_SINK;

    /// @notice GEM sent to the sink to get on the list.
    uint256 public burnAmount;

    /// @notice Registration switch. Closed by default.
    bool public open;

    address[] private _members;
    mapping(address => bool) public isMember;

    event Registered(address indexed account, uint256 amount);
    event Removed(address indexed account);
    event BurnAmountSet(uint256 amount);
    event OpenSet(bool open);

    error RegistrationClosed();
    error AlreadyRegistered(address account);
    error NotRegistered(address account);
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientBalance(uint256 have, uint256 need);

    constructor(IGEM gem, address burnSink, uint256 burnAmount_, address owner_) Ownable(owner_) {
        if (address(gem) == address(0) || burnSink == address(0)) revert ZeroAddress();
        GEM = gem;
        BURN_SINK = burnSink;
        burnAmount = burnAmount_;
        emit BurnAmountSet(burnAmount_);
    }

    // ---------------------------------------------------------------------
    // Owner
    // ---------------------------------------------------------------------

    /// @notice Price of entry, in GEM. Does not touch addresses already on the list.
    function setBurnAmount(uint256 amount) external onlyOwner {
        if (amount == 0) revert ZeroAmount();
        burnAmount = amount;
        emit BurnAmountSet(amount);
    }

    function setOpen(bool open_) external onlyOwner {
        open = open_;
        emit OpenSet(open_);
    }

    /// @notice Take an address off the list. Swap and pop, so order is not preserved.
    function remove(address account) external onlyOwner {
        if (!isMember[account]) revert NotRegistered(account);
        isMember[account] = false;

        uint256 n = _members.length;
        for (uint256 i = 0; i < n; ++i) {
            if (_members[i] == account) {
                _members[i] = _members[n - 1];
                _members.pop();
                break;
            }
        }
        emit Removed(account);
    }

    // ---------------------------------------------------------------------
    // User
    // ---------------------------------------------------------------------

    /**
     * @notice Burn GEM and join the premint list.
     * @dev One entry per address. The GEM goes to the immutable sink; the account is written
     *      before the transfer, and the function is non-reentrant.
     */
    function register() external nonReentrant {
        if (!open) revert RegistrationClosed();
        if (isMember[msg.sender]) revert AlreadyRegistered(msg.sender);

        uint256 amount = burnAmount;
        uint256 balance = GEM.balanceOf(msg.sender);
        if (balance < amount) revert InsufficientBalance(balance, amount);

        isMember[msg.sender] = true;
        _members.push(msg.sender);

        GEM.safeTransferFrom(msg.sender, BURN_SINK, amount);
        emit Registered(msg.sender, amount);
    }

    // ---------------------------------------------------------------------
    // Reads — the sync to Robinhood reads these
    // ---------------------------------------------------------------------

    function memberCount() external view returns (uint256) {
        return _members.length;
    }

    function members() external view returns (address[] memory) {
        return _members;
    }

    function memberAt(uint256 index) external view returns (address) {
        return _members[index];
    }

    /// @notice A page of the list, for a sync script that does not want one huge eth_call.
    function membersFrom(uint256 from, uint256 count) external view returns (address[] memory page) {
        uint256 n = _members.length;
        if (from >= n) return new address[](0);
        uint256 end = from + count;
        if (end > n) end = n;
        page = new address[](end - from);
        for (uint256 i = from; i < end; ++i) page[i - from] = _members[i];
    }
}
