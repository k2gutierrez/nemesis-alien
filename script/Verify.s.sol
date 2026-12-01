// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface IPeer {
    function peers(uint32 eid) external view returns (bytes32);
}

interface IAlienWiring {
    function missionReceiver() external view returns (address);
    function redemptionDispatcher() external view returns (address);
    function alienData() external view returns (address);
    function traitRoot() external view returns (bytes32);
}

/**
 * @title Verify
 * @notice Checks that the deployment is what it claims to be: code at every address, peers set on
 *         both sides, and the collection wired to the contracts it must talk to.
 *
 * @dev Read only. Each chain is inspected on its own fork, so a single run covers both. This exists
 *      because a broadcast can fail halfway while the deployment file still looks complete, and
 *      because a wrong-but-valid address (the simulator instead of the receiver) leaves no trace
 *      until a message is lost.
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

        bytes32 apex = IPeer(c.ape.control).peers(c.rob.eid);
        if (apex != _b32(c.rob.receiver)) {
            console2.log("  peer apechain -> robinhood NOT SET");
            failed = true;
        } else {
            console2.log("  peer apechain -> robinhood ok");
        }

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

    function _wiring(Config memory c) internal view returns (bool) {
        bool bad;

        // the call every delivery depends on: the collection must accept the real receiver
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

        bytes32 robPeer = IPeer(c.rob.receiver).peers(c.ape.eid);
        if (robPeer != _b32(c.ape.control)) {
            console2.log("  peer robinhood -> apechain NOT SET");
            bad = true;
        } else {
            console2.log("  peer robinhood -> apechain ok");
        }

        return bad;
    }

    function _b32(address a) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(a)));
    }
}
