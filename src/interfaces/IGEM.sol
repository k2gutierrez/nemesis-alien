// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title IGEM
 * @notice The ApeChain ERC-20 destroyed to activate Aliens.
 *
 * @dev THE DEPLOYED TOKEN CANNOT BURN.
 *
 *      Gem.sol on ApeChain (0x11719053d22962420b38235626b4a6809a4859d7) is a plain
 *      `ERC20, Ownable` with a fixed supply minted in the constructor. It exposes no `burn`, no
 *      `burnFrom`, and it is not a proxy, so it never will. Verified against the runtime bytecode:
 *      neither selector 0x42966c68 nor 0x79cc6790 is present.
 *
 *      "Destroying" GEM therefore means sending it to a sink address that nobody can spend from.
 *      `totalSupply` does NOT go down; the supply is frozen at 1e27 forever. Any narrative that
 *      says "burned" or "supply decreases" is wrong for this token, and the contracts track the
 *      locked amount themselves instead of reading it from supply.
 *
 *      The sink must be immutable in the consuming contract: if it were owner-settable, the owner
 *      could redirect every payment to themselves.
 */
interface IGEM is IERC20 {}
