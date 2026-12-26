// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {PremintRegistry} from "../contracts/apechain/PremintRegistry.sol";
import {NemesisAlien} from "../contracts/robinhood/NemesisAlien.sol";

/**
 * @title SyncWhitelist
 * @notice Copies the ApeChain PremintRegistry's address list into Robinhood's NemesisAlien
 *         whitelist. No LayerZero message: one chain holds the list, the other receives the
 *         addresses in an owner transaction.
 *
 * @dev Add-only and idempotent. It skips addresses already whitelisted, so a re-run only sends
 *      the new ones. Removing an address is a separate owner call (`removeWhitelist`): the
 *      ApeChain list cannot know who the owner decided to drop on Robinhood.
 *
 *        make sync-whitelist SYNC_BATCH=200
 */
contract SyncWhitelist is Deployment {
    function run() external {
        Config memory c = load();
        require(c.ape.registry != address(0), "deployment.json: missing apechain.registry");

        uint256 batch = vm.envOr("SYNC_BATCH", uint256(200));
        require(batch > 0 && batch <= 500, "SYNC_BATCH must be 1..500");

        // --- ApeChain: the source list ---
        vm.createSelectFork(c.ape.rpc);
        PremintRegistry registry = PremintRegistry(c.ape.registry);
        uint256 n = registry.memberCount();
        address[] memory members = new address[](n);
        for (uint256 i; i < n; ++i) members[i] = registry.memberAt(i);

        // --- Robinhood: keep only the addresses that are not whitelisted yet ---
        vm.createSelectFork(c.rob.rpc);
        NemesisAlien alien = NemesisAlien(c.rob.alien);
        address[] memory todo = new address[](n);
        uint256 m;
        for (uint256 i; i < n; ++i) {
            if (!alien.whitelisted(members[i])) todo[m++] = members[i];
        }

        console2.log("registry members   ", n);
        console2.log("already whitelisted", n - m);
        console2.log("to add             ", m);

        if (m == 0) {
            console2.log("nothing to do");
            return;
        }

        vm.startBroadcast();
        for (uint256 start; start < m; start += batch) {
            uint256 end = start + batch;
            if (end > m) end = m;
            address[] memory chunk = new address[](end - start);
            for (uint256 j = start; j < end; ++j) chunk[j - start] = todo[j];
            alien.addWhitelist(chunk);
            console2.log("added batch of", chunk.length);
        }
        vm.stopBroadcast();
        console2.log("whitelist synced");
    }
}
