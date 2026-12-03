// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface IOreFund {
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

interface IVaultFund {
    function fund(uint256 amount) external;
    function reserve() external view returns (uint256);
}

/**
 * @title FundVault
 * @notice Puts ORE in the redemption vault, so a burned specimen can actually be paid out.
 *
 * @dev A redemption is a message: the token burns on Robinhood and the vault releases here. If the
 *      reserve is short, the release reverts and the message fails on delivery — the token is gone
 *      and the payout waits for a retry. Fund it before testing, not after.
 *
 *        make vault-fund VAULT_ORE=1000ether
 */
contract FundVault is Deployment {
    function run() external {
        Config memory c = load();
        vm.createSelectFork(c.ape.rpc);

        uint256 amount = vm.envUint("VAULT_ORE");
        IOreFund ore = IOreFund(c.ape.ore);
        IVaultFund vault = IVaultFund(c.ape.vault);

        uint256 balance = ore.balanceOf(msg.sender);
        require(balance >= amount, "not enough ORE to fund the vault");

        console2.log("vault   ", c.ape.vault);
        console2.log("reserve ", vault.reserve());
        console2.log("funding ", amount);

        vm.startBroadcast();
        if (ore.allowance(msg.sender, c.ape.vault) < amount) {
            console2.log("approving");
            ore.approve(c.ape.vault, type(uint256).max);
        }
        vault.fund(amount);
        vm.stopBroadcast();

        console2.log("reserve now", vault.reserve());
    }
}
