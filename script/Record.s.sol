// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

/**
 * @title Record
 * @notice Writes the deployment file from what a broadcast actually deployed.
 *
 * @dev The deploy scripts used to save from inside `run()`. That runs during simulation too, so a
 *      dry run — or a run that failed before broadcasting — overwrote the file with addresses that
 *      were never deployed. This reads the broadcast artifact Foundry writes instead, so the file
 *      can only describe transactions that were sent.
 *
 *        forge script script/Record.s.sol --rpc-url https://apechain.calderachain.xyz/http
 */
contract Record is Deployment {
    function run() external {
        Config memory c;
        if (vm.exists(_path())) c = loadUnchecked();

        uint256 chainId = block.chainid;
        string memory path =
            string.concat("broadcast/", vm.envString("RECORD_SCRIPT"), "/", vm.toString(chainId), "/run-latest.json");
        require(vm.exists(path), string.concat("no broadcast artifact at ", path));

        string memory art = vm.readFile(path);

        bool sawAlien;
        bool sawControl;
        uint256 count;

        // `.transactions` is an array, so walk indices until one is missing.
        for (uint256 i = 0; i < 128; i++) {
            string memory base = string.concat(".transactions[", vm.toString(i), "]");
            if (!vm.keyExistsJson(art, base)) break;
            string memory name = vm.parseJsonString(art, string.concat(base, ".contractName"));
            if (bytes(name).length == 0) continue;

            string memory addr = vm.parseJsonString(art, string.concat(base, ".contractAddress"));
            if (bytes(addr).length == 0) continue;
            address a = vm.parseAddress(addr);
            count++;

            bytes32 n = keccak256(bytes(name));
            if (n == keccak256("ApeChainVRNGAdapter")) c.ape.vrng = a;
            else if (n == keccak256("RedemptionVault")) c.ape.vault = a;
            else if (n == keccak256("MissionControl")) {
                c.ape.control = a;
                sawControl = true;
            } else if (n == keccak256("NemesisAlien")) {
                c.rob.alien = a;
                sawAlien = true;
            } else if (n == keccak256("AlienData")) c.rob.data = a;
            else if (n == keccak256("AlienRenderer")) c.rob.renderer = a;
            else if (n == keccak256("MissionReceiver")) c.rob.receiver = a;
            else if (n == keccak256("NemesisRedeemer")) c.rob.redeemer = a;
            else if (n == keccak256("MockERC721CValidator")) c.rob.validator = a;
        }

        console2.log("recorded from", path);
        console2.log("  deployments found", count);

        if (sawControl) {
            c.ape.chainId = chainId;
            c.ape.selector = uint64(vm.envOr("APE_SELECTOR", uint256(14894068710063348487)));
            c.ape.router = vm.envAddress("CCIP_ROUTER");
            c.ape.ore = c.ape.ore == address(0) ? vm.envAddress("GEM_ADDRESS") : c.ape.ore;
            c.ape.sink = vm.envOr("BURN_SINK", address(0x000000000000000000000000000000000000dEaD));
            c.ape.rpc = vm.envOr("APE_RPC", c.ape.rpc);
            c.ape.vrngNative = vm.envOr("NATIVE_VRNG", c.ape.vrngNative);
            c.ape.vrngKind = c.ape.vrngNative == address(0) ? "mock" : "native";
        }
        if (sawAlien) {
            c.rob.chainId = chainId;
            c.rob.selector = uint64(vm.envOr("RH_SELECTOR", uint256(6180753054346818345)));
            c.rob.router = vm.envOr("RH_CCIP_ROUTER", vm.envAddress("CCIP_ROUTER"));
            c.rob.rpc = vm.envOr("RH_RPC", c.rob.rpc);
        }
        c.deployer = vm.envOr("SENDER", c.deployer);

        save(c);

        // Prove the file describes contracts that exist, on the chain that just wrote it.
        require(c.ape.control.code.length > 0, "control has no code -- was this a simulation?");
        console2.log("  control", c.ape.control, "ok");
    }
}
