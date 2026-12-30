// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    MessagingParams,
    MessagingReceipt,
    MessagingFee,
    Origin
} from "@layerzerolabs/lz-evm-protocol-v2/contracts/interfaces/ILayerZeroEndpointV2.sol";

interface ILzReceiver {
    function lzReceive(
        Origin calldata origin,
        bytes32 guid,
        bytes calldata message,
        address executor,
        bytes calldata extraData
    ) external payable;
}

/**
 * @notice The four endpoint functions an OApp actually touches, and nothing else.
 * @dev LayerZero ships no EndpointV2 test double in the packages this repo depends on, and the
 *      real one drags in the whole message-library stack. OAppCore only ever reaches the endpoint
 *      through an `ILayerZeroEndpointV2` cast, so matching selectors is sufficient — this contract
 *      deliberately does not claim to implement the full interface.
 *
 *      `deliver` is the inbound half: calling it makes THIS contract the msg.sender on the OApp's
 *      `lzReceive`, which is exactly the check OAppReceiver enforces. Never deployed to a live
 *      network.
 */
contract MockLZEndpoint {
    uint256 public nativeFee = 0.01 ether;
    uint64 public sendNonce;

    address public lastDelegate;

    struct Sent {
        uint32 dstEid;
        bytes32 receiver;
        bytes message;
        bytes options;
        uint256 value;
        address refundAddress;
    }

    Sent[] public sent;

    function sentCount() external view returns (uint256) {
        return sent.length;
    }

    function lastSent() external view returns (Sent memory) {
        return sent[sent.length - 1];
    }

    function setNativeFee(uint256 fee) external {
        nativeFee = fee;
    }

    // ---- ILayerZeroEndpointV2 surface ----

    function setDelegate(address delegate) external {
        lastDelegate = delegate;
    }

    function lzToken() external pure returns (address) {
        return address(0);
    }

    function quote(MessagingParams calldata, address) external view returns (MessagingFee memory) {
        return MessagingFee({ nativeFee: nativeFee, lzTokenFee: 0 });
    }

    function send(
        MessagingParams calldata params,
        address refundAddress
    ) external payable returns (MessagingReceipt memory receipt) {
        require(msg.value >= nativeFee, "MockLZEndpoint: fee");

        sent.push(
            Sent({
                dstEid: params.dstEid,
                receiver: params.receiver,
                message: params.message,
                options: params.options,
                value: msg.value,
                refundAddress: refundAddress
            })
        );

        // The real endpoint refunds the surplus to the refund address; mirror that so tests can
        // assert an over-quoted redemption costs the holder nothing.
        uint256 excess = msg.value - nativeFee;
        if (excess != 0) {
            (bool ok, ) = refundAddress.call{ value: excess }("");
            require(ok, "MockLZEndpoint: refund");
        }

        receipt = MessagingReceipt({
            guid: keccak256(abi.encode(params.dstEid, params.receiver, sendNonce)),
            nonce: ++sendNonce,
            fee: MessagingFee({ nativeFee: nativeFee, lzTokenFee: 0 })
        });
    }

    // ---- inbound driver ----

    function deliver(
        address oapp,
        uint32 srcEid,
        address srcSender,
        uint64 nonce,
        bytes32 guid,
        bytes calldata message
    ) external payable {
        ILzReceiver(oapp).lzReceive{ value: msg.value }(
            Origin({ srcEid: srcEid, sender: bytes32(uint256(uint160(srcSender))), nonce: nonce }),
            guid,
            message,
            address(this),
            ""
        );
    }
}
