// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {PremintRegistry} from "../contracts/apechain/PremintRegistry.sol";
import {IGEM} from "../contracts/interfaces/IGEM.sol";

/**
 * @title DeployPremintRegistry
 * @notice Deploys the ApeChain premint registry: burn GEM -> address list -> owner mirrors it
 *         on Robinhood with NemesisAlien.addWhitelist(address[]).
 *
 * @dev Starts closed unless OPEN_REGISTRY=true. `BURN_AMOUNT` is the GEM (wei) a user sends to
 *      the immutable burn sink to join.
 *
 *        make deploy-premint BURN_AMOUNT=1000ether
 */
contract DeployPremintRegistry is Deployment {
    function run() external {
        Config memory c = load();
        address deployer = vm.envAddress("SENDER");
        uint256 amount = vm.envUint("BURN_AMOUNT");

        vm.createSelectFork(c.ape.rpc);
        vm.startBroadcast();

        PremintRegistry registry = new PremintRegistry(IGEM(c.ape.ore), c.ape.sink, amount, deployer);
        if (vm.envOr("OPEN_REGISTRY", false)) registry.setOpen(true);

        vm.stopBroadcast();

        c.ape.registry = address(registry);
        save(c);

        console2.log("PremintRegistry", address(registry));
        console2.log("GEM            ", c.ape.ore);
        console2.log("sink           ", c.ape.sink);
        console2.log("burnAmount     ", amount);
    }
}
