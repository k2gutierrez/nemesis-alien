// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ApeChainVRNGAdapter} from "../../contracts/apechain/ApeChainVRNGAdapter.sol";

/// @dev Stands in for the native provider: same two calls, same callback shape.
contract MockNativeVRNG {
    uint256 public fee = 0.1 ether;
    uint256 public counter;
    mapping(bytes32 => address) public consumerOf;

    function getFee(address) external view returns (uint256) {
        return fee;
    }

    function requestRandomness(bytes32) external payable returns (bytes32 id) {
        require(msg.value >= fee, "fee");
        id = keccak256(abi.encode(++counter, msg.sender));
        consumerOf[id] = msg.sender;
    }

    function fulfill(bytes32 id, bytes32 randomness) external {
        (bool ok,) = consumerOf[id].call(
            abi.encodeWithSignature("fulfillRandomness(bytes32,bytes32)", id, randomness)
        );
        require(ok, "callback");
    }
}

interface IAdapter {
    function requestRandomNumberWithTraceId(uint256 traceId) external returns (uint256);
}

/// @dev Minimal consumer: records what the adapter forwards.
contract ConsumerStub {
    uint256 public lastId;
    uint256 public lastValue;
    uint256 public calls;

    function request(address adapter, uint256 traceId) external returns (uint256) {
        return IAdapter(adapter).requestRandomNumberWithTraceId(traceId);
    }

    function randomNumberCallback(uint256 id, uint256 value) external {
        lastId = id;
        lastValue = value;
        calls++;
    }
}

contract VrngAdapterTest is Test {
    MockNativeVRNG nativeVrng;
    ApeChainVRNGAdapter adapter;
    ConsumerStub consumer;

    address owner = makeAddr("owner");

    function setUp() public {
        nativeVrng = new MockNativeVRNG();
        adapter = new ApeChainVRNGAdapter(address(nativeVrng), owner);

        consumer = new ConsumerStub();
        vm.prank(owner);
        adapter.setConsumer(address(consumer));

        vm.deal(address(this), 10 ether);
        adapter.fund{value: 1 ether}();
    }

    function test_RequestPaysTheProviderAndReturnsASequentialId() public {
        uint256 id = consumer.request(address(adapter), 42);
        assertEq(id, 1, "first id");
        assertEq(address(adapter).balance, 1 ether - nativeVrng.fee(), "fee paid by the adapter");

        uint256 second = consumer.request(address(adapter), 43);
        assertEq(second, 2, "sequential");
    }

    function test_CallbackReachesTheConsumerWithTheMappedId() public {
        consumer.request(address(adapter), 42);

        bytes32 providerId = keccak256(abi.encode(uint256(1), address(adapter)));
        nativeVrng.fulfill(providerId, bytes32(uint256(12345)));

        assertEq(consumer.calls(), 1, "callback once");
        assertEq(consumer.lastId(), 1, "local id, not the provider id");
        assertEq(consumer.lastValue(), 12345, "randomness forwarded");
    }

    function test_OnlyTheConsumerMayAsk() public {
        vm.expectRevert(ApeChainVRNGAdapter.NotConsumer.selector);
        adapter.requestRandomNumberWithTraceId(1);
    }

    function test_OnlyTheProviderMayFulfil() public {
        vm.expectRevert(ApeChainVRNGAdapter.NotProvider.selector);
        adapter.fulfillRandomness(bytes32(uint256(1)), bytes32(uint256(2)));
    }

    function test_UnknownProviderIdIsIgnored() public {
        vm.prank(address(nativeVrng));
        adapter.fulfillRandomness(bytes32(uint256(999)), bytes32(uint256(1)));
        assertEq(consumer.calls(), 0, "nothing forwarded");
    }

    function test_ConsumerCannotBeReplaced() public {
        vm.prank(owner);
        vm.expectRevert(ApeChainVRNGAdapter.ConsumerAlreadySet.selector);
        adapter.setConsumer(address(0xBEEF));
    }
}
