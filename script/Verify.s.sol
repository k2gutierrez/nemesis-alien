// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface ICCIPView {
    function getRouter() external view returns (address);
}

interface IControlView is ICCIPView {
    function robinhoodReceiver() external view returns (address);
    function ROBINHOOD_CHAIN_SELECTOR() external view returns (uint64);
    function ccipEnabled() external view returns (bool);
    function relayerEnabled() external view returns (bool);
    function relayer() external view returns (address);
    function defaultRoute() external view returns (uint8);
}

interface IReceiverView is ICCIPView {
    function apechainControl() external view returns (address);
    function APECHAIN_CHAIN_SELECTOR() external view returns (uint64);
    function ccipEnabled() external view returns (bool);
    function relayerEnabled() external view returns (bool);
    function relayer() external view returns (address);
    function defaultRoute() external view returns (uint8);
}

interface IAlienWiring {
    function missionReceiver() external view returns (address);
    function redemptionDispatcher() external view returns (address);
    function alienData() external view returns (address);
    function traitRoot() external view returns (bytes32);
}

/**
 * @title Verify
 * @notice Checks that the deployment is what it claims to be: code at every address, the CCIP
 *         counterparties and chain selectors on both sides, and the collection wired to the
 *         contracts it must talk to.
 *
 * @dev Read only. Each chain is inspected on its own fork, so a single run covers both.
 *      The LayerZero peer checks are gone: with CCIP, authorisation is (source chain selector,
 *      sender address), stored on each contract as robinhoodReceiver / apechainControl.
 *
 *        forge script script/Verify.s.sol
 */
contract Verify is Deployment {
    function run() external {
        Config memory c = load();
        bool failed;

        console2.log("=== apechain", c.ape.chainId, "===");
        vm.createSelectFork(c.ape.rpc);
        failed = _code("control", c.ape.control) || failed;
        failed = _code("vault", c.ape.vault) || failed;
        failed = _code("ore", c.ape.ore) || failed;
        failed = _code("vrng", c.ape.vrng) || failed;

        if (c.ape.router != address(0)) {
            failed = _eq("control router", IControlView(c.ape.control).getRouter(), c.ape.router) || failed;
        }
        failed = _eq("control robinhoodReceiver", IControlView(c.ape.control).robinhoodReceiver(), c.rob.receiver) || failed;
        failed = _eq("control RH selector", IControlView(c.ape.control).ROBINHOOD_CHAIN_SELECTOR(), uint64(c.rob.selector)) || failed;
        console2.log("  control ccipEnabled", IControlView(c.ape.control).ccipEnabled());
        console2.log("  control relayerEnabled", IControlView(c.ape.control).relayerEnabled());
        console2.log("  control defaultRoute (0 relayer, 1 ccip)", uint256(IControlView(c.ape.control).defaultRoute()));

        console2.log("");
        console2.log("=== robinhood", c.rob.chainId, "===");
        vm.createSelectFork(c.rob.rpc);
        failed = _code("alien", c.rob.alien) || failed;
        failed = _code("data", c.rob.data) || failed;
        failed = _code("receiver", c.rob.receiver) || failed;
        failed = _code("renderer", c.rob.renderer) || failed;

        failed = _wiring(c) || failed;

        if (failed) revert("deployment is incomplete -- see the lines above");
        console2.log("");
        console2.log("ALL GOOD");
    }

    function _code(string memory label, address a) internal view returns (bool) {
        if (a == address(0)) {
            console2.log(string.concat("  ", label), "MISSING in deployment.json");
            return true;
        }
        uint256 size = a.code.length;
        console2.log(string.concat("  ", label), a, size > 0 ? "ok" : "NO CODE");
        return size == 0;
    }

    function _eq(string memory label, address got, address want) internal pure returns (bool) {
        if (got != want) {
            console2.log(string.concat("  ", label), "MISMATCH");
            return true;
        }
        console2.log(string.concat("  ", label), "ok");
        return false;
    }

    function _eq(string memory label, uint64 got, uint64 want) internal pure returns (bool) {
        if (got != want) {
            console2.log(string.concat("  ", label), "MISMATCH");
            return true;
        }
        console2.log(string.concat("  ", label), "ok");
        return false;
    }

    function _wiring(Config memory c) internal view returns (bool) {
        bool bad;

        address mr = IAlienWiring(c.rob.alien).missionReceiver();
        if (mr != c.rob.receiver) {
            console2.log("  missionReceiver WRONG", mr);
            bad = true;
        } else {
            console2.log("  missionReceiver ok");
        }

        address dsp = IAlienWiring(c.rob.alien).redemptionDispatcher();
        if (dsp != c.rob.receiver) {
            console2.log("  redemptionDispatcher WRONG", dsp);
            bad = true;
        } else {
            console2.log("  redemptionDispatcher ok");
        }

        if (IAlienWiring(c.rob.alien).alienData() != c.rob.data) {
            console2.log("  alienData WRONG");
            bad = true;
        } else {
            console2.log("  alienData ok");
        }

        if (IAlienWiring(c.rob.alien).traitRoot() != c.rob.traitRoot) {
            console2.log("  traitRoot MISMATCH");
            bad = true;
        } else {
            console2.log("  traitRoot ok");
        }

        if (c.rob.router != address(0)) {
            bad = _eq("receiver router", IReceiverView(c.rob.receiver).getRouter(), c.rob.router) || bad;
        }
        bad = _eq("receiver apechainControl", IReceiverView(c.rob.receiver).apechainControl(), c.ape.control) || bad;
        bad = _eq("receiver APE selector", IReceiverView(c.rob.receiver).APECHAIN_CHAIN_SELECTOR(), uint64(c.ape.selector)) || bad;
        console2.log("  receiver ccipEnabled", IReceiverView(c.rob.receiver).ccipEnabled());
        console2.log("  receiver relayerEnabled", IReceiverView(c.rob.receiver).relayerEnabled());
        console2.log("  receiver defaultRoute (0 relayer, 1 ccip)", uint256(IReceiverView(c.rob.receiver).defaultRoute()));

        return bad;
    }
}
