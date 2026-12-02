// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, Vm} from "forge-std/Test.sol";
import {ApeChainVRNGAdapter} from "../../contracts/apechain/ApeChainVRNGAdapter.sol";

interface IAdapterLike {
    function requestRandomNumberWithTraceId(uint256 traceId) external returns (uint256);
}

interface IProvider {
    struct Pending {
        bytes32 commitment;
        address requester;
        uint64 requestBlock;
        uint32 callbackGasLimit;
        address callbackContract;
        bool commitReveal;
        bool fulfilled;
        uint64 effectiveSeq;
        uint128 feeCharged;
        bytes32 userRandomness;
    }

    function getFee(address consumer) external view returns (uint256);
    function getPendingRequest(bytes32 requestId) external view returns (Pending memory);
}

contract ForkConsumer {
    function ask(address adapter, uint256 traceId) external returns (uint256) {
        return IAdapterLike(adapter).requestRandomNumberWithTraceId(traceId);
    }
}

/**
 * @title VrngForkTest
 * @notice Checks the adapter against ApeChain's live provider, on a fork.
 *
 * @dev This is the part unit tests cannot cover: that the real contract accepts the call, charges
 *      the fee it advertises, and records the adapter as the party to call back. Runs only when
 *      APE_RPC is set, so the normal suite stays offline.
 *
 *      It does NOT pass: ApeChain is an Arbitrum Orbit chain and the provider reads ArbSys, which
 *      Foundry only emulates on chains it recognises as Arbitrum. Stubbing 0x64 is not enough.
 *      The integration was therefore verified against the live chain instead — four requests
 *      served, fee charged, callbacks delivered — and this test is kept as the reproduction.
 *
 *        APE_RPC=https://apechain.calderachain.xyz/http \
 *          forge test --match-contract VrngForkTest -vv
 */
contract VrngForkTest is Test {
    address constant PROVIDER = 0xB9B0d73104BE5e286142258204AA497435a97415;

    function test_RealProviderAcceptsTheRequestAndRemembersTheAdapter() public {
        string memory rpc = vm.envOr("APE_RPC", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);

        // ApeChain is an Arbitrum Orbit chain and the provider reads ArbSys. Foundry does not treat
        // this fork as Arbitrum, so the precompile is stubbed: it returns 1 for any call.
        vm.etch(address(0x64), hex"600160005260206000f3");

        ForkConsumer consumer = new ForkConsumer();
        ApeChainVRNGAdapter adapter = new ApeChainVRNGAdapter(PROVIDER, address(this));
        adapter.setConsumer(address(consumer));

        uint256 fee = adapter.fee();
        assertGt(fee, 0, "provider charges a fee");
        vm.deal(address(adapter), fee);

        vm.recordLogs();
        uint256 localId = consumer.ask(address(adapter), 42);
        assertEq(localId, 1, "local id starts at one");

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 providerId;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("RollRequested(uint256,bytes32,uint256)")) {
                providerId = logs[i].topics[2];
            }
        }
        assertTrue(providerId != bytes32(0), "the adapter must emit the provider id");

        IProvider.Pending memory p = IProvider(PROVIDER).getPendingRequest(providerId);
        assertEq(p.requester, address(adapter), "the provider charges the adapter");
        assertEq(p.callbackContract, address(adapter), "the callback must come back here");
        assertFalse(p.fulfilled, "not fulfilled yet");
        assertEq(p.feeCharged, fee, "the fee quoted is the fee charged");
    }
}
