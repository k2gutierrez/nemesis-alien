// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {ApeChainVRNGAdapter} from "../contracts/apechain/ApeChainVRNGAdapter.sol";

import {MissionControl} from "../contracts/apechain/MissionControl.sol";
import {RedemptionVault} from "../contracts/apechain/RedemptionVault.sol";
import {MissionTypes} from "../contracts/shared/MissionTypes.sol";

/**
 * @title DeployApechain
 * @notice Deploys the ApeChain half: the GEM reserve and the control contract that burns GEM,
 *         checks PNINE ownership and emits missions.
 *
 * @dev GEM and PNINE are constructor immutables. A wrong address cannot be patched afterwards --
 *      the only fix is redeploying -- so the constructor rejects any argument with no code, and this
 *      script reads every address from the environment rather than hardcoding anything.
 *
 *      Required environment:
 *        ACCOUNT               foundry keystore account, passed with --account
 *        LAYERZERO_ENDPOINT    EndpointV2 on ApeChain
 *        ROBINHOOD_EID         Robinhood Chain endpoint id (uint32, NOT the chainId)
 *        GEM_ADDRESS           the ERC-20 that gets burned
 *        PNINE_ADDRESS         the ERC-721 that gates activation
 *        VRNG_ADDRESS          Proof of Play vRNG consumer entry point
 *
 *      Optional:
 *        OWNER                 owner of both contracts (defaults to the deployer)
 *
 *      Run:
 *        forge script script/DeployApechain.s.sol --rpc-url $RPC --broadcast
 */
contract DeployApechain is Deployment {
    function run() external {
        // Seeded by the Makefile / deploy script from `cast wallet address --account $ACCOUNT`.
        // Reading msg.sender here would return Foundry's default sender, not the keystore account.
        address deployer = vm.envAddress("SENDER");

        address endpoint = vm.envAddress("LAYERZERO_ENDPOINT");
        uint32 robinhoodEid = uint32(vm.envUint("ROBINHOOD_EID"));
        // The ore token is usually already deployed and recorded; only a first run has to pass it.
        address gem = vm.envOr("GEM_ADDRESS", address(0));
        if (gem == address(0) && vm.exists(_path())) {
            gem = load().ape.ore;
        }
        require(gem != address(0), "pass GEM_ADDRESS, or record apechain.ore in the deployment file");
        address pnine = vm.envAddress("PNINE_ADDRESS");
        address vrng = vm.envAddress("VRNG_ADDRESS");
        // Set NATIVE_VRNG to deploy the adapter in front of ApeChain's provider. The control keeps
        // talking to IVRNG; the adapter hides the different request/callback shape and the fee.
        address nativeVrng = vm.envOr("NATIVE_VRNG", address(0));
        // GEM has no burn function, so payments are locked in this address forever.
        address burnSink = vm.envAddress("BURN_SINK");
        address owner = vm.envOr("OWNER", deployer);

        vm.startBroadcast();
        ApeChainVRNGAdapter adapter;
        if (nativeVrng != address(0)) {
            adapter = new ApeChainVRNGAdapter(nativeVrng, owner);
            vrng = address(adapter);
        }

        RedemptionVault vault = new RedemptionVault(gem, owner);
        MissionControl control =
            new MissionControl(endpoint, owner, robinhoodEid, gem, pnine, vrng, address(vault), burnSink);

        // The vault trusts exactly one controller.
        vault.setMissionControl(address(control));

        if (address(adapter) != address(0)) {
            adapter.setConsumer(address(control));
            uint256 fundAmount = vm.envOr("ADAPTER_FUND", uint256(0));
            if (fundAmount > 0) adapter.fund{ value: fundAmount }();
        }

        // Prices taken from the constants documented in MissionTypes. Mutation is described there
        // as "tunable" and Feed as ">= 1,000", so both use a working default that the owner can
        // change later with setParams.
        if (owner == deployer) {
            control.setParams(MissionTypes.ACT_IDENTIFY, 250 ether, true);
            control.setParams(MissionTypes.ACT_EXTRACT_DNA, 750 ether, true);
            control.setParams(MissionTypes.ACT_BREACH, 2_500 ether, true);
            control.setParams(MissionTypes.ACT_FIRST_CONTACT, 10_000 ether, true);
            control.setParams(MissionTypes.ACT_MUTATION, 1_000 ether, true);
            control.setParams(MissionTypes.ACT_FEED, 1_000 ether, true);
        }

        vm.stopBroadcast();

        console2.log("");
        console2.log("=== ApeChain deployment ===");
        console2.log("deployer        ", deployer);
        console2.log("owner           ", owner);
        console2.log("endpoint        ", endpoint);
        console2.log("robinhood eid   ", robinhoodEid);
        console2.log("GEM             ", gem);
        console2.log("PNINE           ", pnine);
        console2.log("vRNG            ", vrng);
        console2.log("BURN_SINK       ", burnSink);
        console2.log("");
        console2.log("RedemptionVault ", address(vault));
        console2.log("MissionControl  ", address(control));
        console2.log("");

        if (owner != deployer) {
            console2.log("OWNER is not the deployer: these still have to be called by the owner.");
            console2.log("  vault.setMissionControl(<MissionControl>)");
            console2.log("  control.setParams(<activationId>, <price>, true)   for each activation");
        }

        _save(vault, control, gem, burnSink, vrng);

        console2.log("Still to do after this:");
        console2.log("  0. fund the burn sink only if it is a contract that must forward the GEM");
        console2.log("  1. fund the vault: approve + vault.fund(amount)");
        console2.log("  2. control.setRobinhoodPeer(<MissionReceiver on Robinhood>)");
        console2.log("  3. on Robinhood: receiver.setApechainPeer(<MissionControl>)");
        console2.log("  4. configure DVN/ULN for the 30312 <-> 30416 path");
        console2.log("  5. register this contract as a vRNG consumer");

        console2.log("");
        console2.log("wrote deployments/apechain.env for the web app");
    }

    /// @dev Machine-readable output so the shell orchestrator can build web/.env.local.
    /// @dev The ApeChain half is written into the one deployment file the rest of the scripts read.
    ///      The Robinhood half is kept as-is: it was written by the collection deploy, or it is
    ///      still zero if this is the first half being deployed.
    function _save(RedemptionVault vault, MissionControl control, address gem, address burnSink, address vrng) internal {
        Config memory c;
        if (vm.exists(_path())) c = load();

        c.deployer = vm.envAddress("SENDER");
        c.ape.chainId = block.chainid;
        c.ape.eid = uint32(vm.envUint("APE_EID"));
        c.ape.endpoint = vm.envAddress("LAYERZERO_ENDPOINT");
        c.ape.control = address(control);
        c.ape.vault = address(vault);
        c.ape.ore = gem;
        c.ape.vrng = vrng;
        c.ape.vrngNative = vm.envOr("NATIVE_VRNG", address(0));
        c.ape.vrngKind = c.ape.vrngNative == address(0) ? "mock" : "native";
        c.ape.sink = burnSink;
        c.ape.rpc = vm.envOr("APE_RPC", string(""));

        save(c);
    }
}
