// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";

interface ICCIPReceiverLike {
    function ccipReceive(Client.Any2EVMMessage calldata message) external;
}

/**
 * @title MockCCIPRouter
 * @notice A local stand-in for a Chainlink CCIP Router, used by the Foundry tests and by the anvil
 *         deploy. It exposes the two functions our contracts call, `getFee` and `ccipSend`, and
 *         delivers synchronously to the receiver's `ccipReceive`.
 *
 * @dev One router stands in for both chains by remembering which selector each app belongs to
 *      (`register`). In `ccipSend` the source selector is that of the calling app (MissionControl
 *      on ApeChain, MissionReceiver on Robinhood), so the receiver's
 *      `sourceChainSelector == expectedSelector` check is exercised exactly as with the real router.
 *
 *      `deliver(...)` is the test hook: inject a message as if it came from an arbitrary selector
 *      and sender (used to prove the auth checks).
 */
contract MockCCIPRouter {
    struct Sent {
        uint64 srcSelector;
        uint64 dstSelector;
        bytes32 messageId;
        bytes data;
        address sender;
        address receiver;
    }

    Sent[] public sent;

    uint256 public fee; // native wei, flat for every message in the mock
    uint64 public nonce;

    mapping(address => uint64) public selectorOf;
    mapping(uint64 => address) public appOnSelector;

    event MockCcipSend(
        uint64 indexed srcSelector, uint64 indexed dstSelector, bytes32 messageId, address indexed receiver
    );

    function register(uint64 selector, address app) external {
        selectorOf[app] = selector;
        appOnSelector[selector] = app;
    }

    function setFee(uint256 fee_) external {
        fee = fee_;
    }

    function sentCount() external view returns (uint256) {
        return sent.length;
    }

    function sentAt(uint256 i) external view returns (Sent memory) {
        return sent[i];
    }

    function getFee(uint64, Client.EVM2AnyMessage memory) external view returns (uint256) {
        return fee;
    }

    function ccipSend(
        uint64 destinationChainSelector,
        Client.EVM2AnyMessage calldata message
    ) external payable returns (bytes32 messageId) {
        require(msg.value == fee, "MockCCIPRouter: wrong fee");

        uint64 srcSelector = selectorOf[msg.sender];
        require(srcSelector != 0, "MockCCIPRouter: unregistered sender");

        address receiver = abi.decode(message.receiver, (address));
        require(receiver != address(0), "MockCCIPRouter: no receiver");

        messageId = keccak256(abi.encode(srcSelector, destinationChainSelector, ++nonce, msg.sender, message.data));
        sent.push(
            Sent({
                srcSelector: srcSelector,
                dstSelector: destinationChainSelector,
                messageId: messageId,
                data: message.data,
                sender: msg.sender,
                receiver: receiver
            })
        );
        emit MockCcipSend(srcSelector, destinationChainSelector, messageId, receiver);

        // Deliver synchronously (same EVM): the real router does this later, on the destination.
        _deliver(receiver, srcSelector, msg.sender, messageId, message.data);
    }

    /// @notice Test hook: inject a message as if it arrived from (sourceSelector, sender).
    function deliver(
        address receiver,
        uint64 sourceSelector,
        address sender,
        bytes calldata data
    ) external returns (bytes32 messageId) {
        messageId = keccak256(abi.encode(sourceSelector, block.chainid, ++nonce, sender, data));
        _deliver(receiver, sourceSelector, sender, messageId, data);
    }

    function _deliver(
        address receiver,
        uint64 sourceSelector,
        address sender,
        bytes32 messageId,
        bytes memory data
    ) internal {
        Client.Any2EVMMessage memory m = Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: sourceSelector,
            sender: abi.encode(sender),
            data: data,
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
        ICCIPReceiverLike(receiver).ccipReceive(m);
    }
}

/// @notice Minimal destination for the reverse-direction tests: accepts a CCIP message and counts it.
contract MockCCIPReceiverSink {
    uint256 public received;

    function ccipReceive(Client.Any2EVMMessage calldata) external {
        received += 1;
    }
}
