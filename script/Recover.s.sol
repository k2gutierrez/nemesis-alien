// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {MissionTypes} from "../contracts/shared/MissionTypes.sol";
import {Origin} from "@layerzerolabs/lz-evm-protocol-v2/contracts/interfaces/ILayerZeroEndpointV2.sol";

interface IEndpointRecover {
    function inboundPayloadHash(address receiver, uint32 srcEid, bytes32 sender, uint64 nonce)
        external
        view
        returns (bytes32);
    function inboundNonce(address receiver, uint32 srcEid, bytes32 sender)
        external
        view
        returns (uint64);
    function skip(address oapp, uint32 srcEid, bytes32 sender, uint64 nonce) external;
    function lzReceive(
        Origin calldata origin,
        address receiver,
        bytes32 guid,
        bytes calldata message,
        bytes calldata extraData
    ) external payable;
}

/**
 * @title Recover
 * @notice Delivers a verified message that is stuck behind nonces that will never verify.
 *
 * @dev LayerZero executes strictly in nonce order: a message sent while the lane had a bad DVN set
 *      leaves a hole, and everything behind it waits forever. The executor's simulation reverts
 *      with LZ_InvalidNonce and it simply stops trying, without reporting anything.
 *
 *      The message is rebuilt from the order fields, and the script refuses to send unless its hash
 *      matches what the endpoint stored, so a wrong guess costs nothing.
 *
 *        make recover ALIEN_ID=13 SRC_NONCE=4 NONCE=3
 */
contract Recover is Deployment {
    function run() external {
        Config memory c = load();
        vm.createSelectFork(c.rob.rpc);

        IEndpointRecover ep = IEndpointRecover(c.rob.endpoint);
        bytes32 sender = bytes32(uint256(uint160(c.ape.control)));

        MissionTypes.MissionOrder memory o = MissionTypes.MissionOrder({
            schemaVersion: MissionTypes.SCHEMA_VERSION,
            activationId: uint8(vm.envUint("ACTIVATION_ID")),
            alienId: vm.envUint("ALIEN_ID"),
            protagonistId: vm.envOr("PROTAGONIST_ID", uint256(0)),
            burner: vm.envAddress("BURNER"),
            amount: vm.envUint("AMOUNT"),
            categoryId: uint8(vm.envOr("CATEGORY_ID", uint256(0))),
            slot: uint8(vm.envOr("SLOT", uint256(0))),
            timing: MissionTypes.ParamTiming(vm.envOr("TIMING", uint256(0))),
            randomness: vm.envOr("RANDOMNESS", uint256(0)),
            srcNonce: uint64(vm.envUint("SRC_NONCE"))
        });

        bytes memory message = MissionTypes.encodeMission(o);
        bytes32 guid = _guid(uint64(vm.envUint("NONCE")), c.ape.eid, c.ape.control, c.rob.eid, c.rob.receiver);

        bytes32 want = ep.inboundPayloadHash(c.rob.receiver, c.ape.eid, sender, uint64(vm.envUint("NONCE")));
        bytes32 got = keccak256(abi.encodePacked(guid, message));
        console2.log("guid");
        console2.logBytes32(guid);
        console2.log("stored");
        console2.logBytes32(want);
        console2.log("built");
        console2.logBytes32(got);
        require(want == got, "message does not match the verified payload");

        uint64 nonce = uint64(vm.envUint("NONCE"));
        uint64 inbound = ep.inboundNonce(c.rob.receiver, c.ape.eid, sender);
        console2.log("inbound nonce", inbound);
        console2.log("delivering nonce", nonce);

        vm.startBroadcast();
        for (uint64 n = inbound + 1; n < nonce; n++) {
            bytes32 h = ep.inboundPayloadHash(c.rob.receiver, c.ape.eid, sender, n);
            require(h == bytes32(0), "an earlier nonce IS verified -- refusing to skip it");
            console2.log("skipping nonce", n);
            ep.skip(c.rob.receiver, c.ape.eid, sender, n);
        }
        ep.lzReceive(
            Origin({srcEid: c.ape.eid, sender: sender, nonce: nonce}),
            c.rob.receiver,
            guid,
            message,
            ""
        );
        vm.stopBroadcast();
        console2.log("delivered");
    }

    function _guid(uint64 nonce, uint32 srcEid, address sender, uint32 dstEid, address receiver)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(
            abi.encodePacked(nonce, srcEid, bytes32(uint256(uint160(sender))), dstEid, bytes32(uint256(uint160(receiver))))
        );
    }
}
