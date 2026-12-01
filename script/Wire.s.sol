// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

struct SetConfigParam {
    uint32 eid;
    uint32 configType;
    bytes config;
}

interface IPeerable {
    function setPeer(uint32 eid, bytes32 peer) external;
    function peers(uint32 eid) external view returns (bytes32);
}

interface IMessageLibManager {
    function getConfig(address oapp, address lib, uint32 eid, uint32 configType)
        external
        view
        returns (bytes memory);
    function setConfig(address oapp, address lib, SetConfigParam[] calldata params) external;
    function getSendLibrary(address sender, uint32 dstEid) external view returns (address);
    function getReceiveLibrary(address receiver, uint32 srcEid) external view returns (address, bool);
}

/**
 * @title Wire
 * @notice Wires the whole LayerZero lane in one run: peers in both directions, and the executor and
 *         DVN configuration on both sides.
 *
 * @dev The configuration is copied from an OApp that already operates this exact pathway (the
 *      ApeCoin OFT), because a DVN must accept the destination EID and there is no way to know that
 *      without asking one that works. Inventing addresses is what produced DVN_EidNotSupported.
 *
 *      Reaching this from the wrong library is the other classic: a side has TWO, one for sending
 *      and one for receiving, and configuring only one leaves the way back dead.
 *
 *        make wire
 */
contract Wire is Deployment {
    // ApeCoin OFT: the reference that already runs ApeChain <-> Robinhood.
    address internal constant REF_APECHAIN = 0xe4103e80c967f58591a1d7cA443ed7E392FeD862;
    address internal constant REF_ROBINHOOD = 0x8f86a15EC17cb3369d8b3E666dAdBC11daA82b79;

    function run() external {
        Config memory c = load();
        bool peersOnly = vm.envOr("PEERS_ONLY", false);

        // --- ApeChain: peer, then the send-side executor + DVNs toward Robinhood ---
        vm.createSelectFork(c.ape.rpc);
        console2.log("=== apechain ===");
        vm.startBroadcast();
        IPeerable(c.ape.control).setPeer(c.rob.eid, bytes32(uint256(uint160(c.rob.receiver))));
        if (!peersOnly) _copyConfig(c.ape.endpoint, c.ape.control, REF_APECHAIN, c.rob.eid, true);
        vm.stopBroadcast();

        // --- Robinhood: peer, then send AND receive config toward ApeChain ---
        vm.createSelectFork(c.rob.rpc);
        console2.log("=== robinhood ===");
        vm.startBroadcast();
        IPeerable(c.rob.receiver).setPeer(c.ape.eid, bytes32(uint256(uint160(c.ape.control))));
        if (!peersOnly) {
            _copyConfig(c.rob.endpoint, c.rob.receiver, REF_ROBINHOOD, c.ape.eid, true);
            _copyConfig(c.rob.endpoint, c.rob.receiver, REF_ROBINHOOD, c.ape.eid, false);
        }
        vm.stopBroadcast();

        console2.log("wired");
    }

    /// @param sending true configures the library this OApp SENDS through, false the one it receives.
    function _copyConfig(address endpoint, address oapp, address ref, uint32 eid, bool sending) internal {
        IMessageLibManager mgr = IMessageLibManager(endpoint);
        address lib = sending ? mgr.getSendLibrary(oapp, eid) : _receiveLib(endpoint, oapp, eid);
        if (lib == address(0)) {
            console2.log("  no library for eid", eid);
            return;
        }

        // Type 1 (executor) only exists on the send library. Asking the endpoint to store it on the
        // receive one rejects it with LZ_ULN_InvalidConfigType(1).
        uint256 count = sending ? 2 : 1;
        SetConfigParam[] memory params = new SetConfigParam[](count);
        uint256 k;
        if (sending) params[k++] = SetConfigParam(eid, 1, mgr.getConfig(ref, lib, eid, 1));
        params[k] = SetConfigParam(eid, 2, mgr.getConfig(ref, lib, eid, 2));

        mgr.setConfig(oapp, lib, params);
        console2.log(sending ? "  send config copied" : "  receive config copied", lib);
    }

    function _receiveLib(address endpoint, address oapp, uint32 eid) internal view returns (address lib) {
        (lib,) = IMessageLibManager(endpoint).getReceiveLibrary(oapp, eid);
    }
}
