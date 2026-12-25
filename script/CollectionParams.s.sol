// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

interface IMissionControlParams {
    function setParams(uint8 activationId, uint256 price, bool enabled) external;
}

/**
 * @title CollectionParams
 * @notice Prices every activation for the collection build in a single broadcast.
 *
 * @dev One script instead of six `cast send` calls: one password prompt, six transactions, and an
 *      abort in the middle rolls nothing back but at least fails loudly.
 *
 *        make spore-params MAINNET=1
 */
contract CollectionParams is Script {
    function run() external {
        address control = vm.envAddress("CONTROL");
        IMissionControlParams mc = IMissionControlParams(control);

        // 1 Identify, 2 Extract DNA, 3 Breach, 4 First Contact, 5 Mutation, 6 Feed
        uint256[6] memory prices = [
            uint256(1 ether),
            1 ether,
            2 ether,
            1 ether,
            1 ether,
            1 ether
        ];

        console2.log("control", control);

        vm.startBroadcast();
        for (uint8 id = 1; id <= 6; id++) {
            mc.setParams(id, prices[id - 1], true);
            console2.log("  activation priced", id, prices[id - 1]);
        }
        vm.stopBroadcast();

        console2.log("all six activations priced");
    }
}
