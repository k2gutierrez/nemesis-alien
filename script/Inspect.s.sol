// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface IERC20Like {
    function balanceOf(address who) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface IVaultLike {
    function reserve() external view returns (uint256);
}

interface IAlienLike {
    function totalMinted() external view returns (uint256);
    function energy(uint256 alienId) external view returns (uint256);
}

/**
 * @title Inspect
 * @notice One screen with everything you need before touching a live deployment: addresses,
 *         balances, reserve and supply. Read only.
 *
 *        forge script script/Inspect.s.sol
 */
contract Inspect is Deployment {
    function run() external {
        Config memory c = load();
        address who = vm.envOr("OWNER", c.deployer);

        vm.createSelectFork(c.ape.rpc);
        console2.log("=== apechain", c.ape.chainId, "===");
        console2.log("  control", c.ape.control);
        console2.log("  vault  ", c.ape.vault);
        console2.log("  ore    ", c.ape.ore);
        console2.log("  vrng   ", c.ape.vrng);
        console2.log("  APE of", who);
        console2.log("        ", who.balance);
        console2.log("  ORE of", IERC20Like(c.ape.ore).balanceOf(who));
        console2.log("  vault reserve", IVaultLike(c.ape.vault).reserve());

        vm.createSelectFork(c.rob.rpc);
        console2.log("");
        console2.log("=== robinhood", c.rob.chainId, "===");
        console2.log("  alien   ", c.rob.alien);
        console2.log("  data    ", c.rob.data);
        console2.log("  receiver", c.rob.receiver);
        console2.log("  minted  ", IAlienLike(c.rob.alien).totalMinted());
        console2.log("  ETH of", who);
        console2.log("        ", who.balance);
    }
}
