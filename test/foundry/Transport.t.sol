// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {MissionControl} from "../../src/apechain/MissionControl.sol";
import {RedemptionVault} from "../../src/apechain/RedemptionVault.sol";
import {MissionReceiver} from "../../src/robinhood/MissionReceiver.sol";
import {NemesisAlien} from "../../src/robinhood/NemesisAlien.sol";
import {AlienData} from "../../src/robinhood/AlienData.sol";
import {AlienRenderer} from "../../src/robinhood/AlienRenderer.sol";
import {MockCCIPRouter} from "../../src/mocks/MockCCIPRouter.sol";
import {MockGEM, MockPNINE, MockVRNG} from "../../src/mocks/CrossChainMocks.sol";
import {MissionTypes} from "../../src/shared/MissionTypes.sol";

/**
 * @title TransportTest
 * @notice The two routes after the CCIP migration.
 *
 *   - CCIP path: only the router (and the configured selector+sender) can call it.
 *   - Relayer path: only the relayer, only when enabled, rate limited.
 *   - One core: the message id is the payload hash, so the same payload cannot be delivered twice
 *     whichever route it arrives through.
 *   - Fees: CCIP exact getFee; relayer exact relayFee to feeTreasury.
 */
contract TransportTest is Test {
    uint64 constant APECHAIN_SELECTOR = 14894068710063348487;
    uint64 constant ROBINHOOD_SELECTOR = 6180753054346818345;

    MockCCIPRouter router;
    MockGEM gem;
    MockPNINE pnine;
    MockVRNG vrng;
    RedemptionVault vault;

    AlienData data;
    AlienRenderer renderer;
    NemesisAlien alien;
    MissionReceiver receiver;
    MissionControl control;

    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address relayer = makeAddr("relayer");
    address treasury = makeAddr("treasury");
    address burnSink = makeAddr("burnSink");

    uint8 constant ACT_FEED = MissionTypes.ACT_FEED;

    function setUp() public {
        router = new MockCCIPRouter();
        gem = new MockGEM();
        pnine = new MockPNINE();
        vrng = new MockVRNG();
        vault = new RedemptionVault(address(gem), owner);

        data = new AlienData(owner);
        renderer = new AlienRenderer(address(data), "Alien Nemesis");
        alien = new NemesisAlien(
            owner, 5_000, owner, 500, address(0), address(0x1000), address(0x2000), address(0x3000), bytes32(0)
        );

        receiver = new MissionReceiver(address(router), owner, address(alien), APECHAIN_SELECTOR, address(0));
        control = new MissionControl(
            address(router),
            owner,
            ROBINHOOD_SELECTOR,
            address(receiver),
            address(gem),
            address(pnine),
            address(vrng),
            address(vault),
            burnSink
        );

        router.register(APECHAIN_SELECTOR, address(control));
        router.register(ROBINHOOD_SELECTOR, address(receiver));

        vm.startPrank(owner);
        alien.setAlienData(address(data));
        alien.setRenderer(address(renderer));
        alien.setMissionReceiver(address(receiver));
        alien.setRedemptionDispatcher(address(receiver));
        alien.setMinter(owner, true);
        data.setMutator(address(alien));

        receiver.setApechainControl(address(control));
        receiver.setDefaultRoute(MissionReceiver.Route.CCIP);
        receiver.setCcipEnabled(true);
        receiver.setRelayer(relayer);
        receiver.setRelayerEnabled(true);

        control.setRobinhoodReceiver(address(receiver));
        control.setDefaultRoute(MissionControl.Route.CCIP);
        control.setCcipEnabled(true);
        control.setRelayer(relayer);
        control.setRelayerEnabled(true);

        vault.setMissionControl(address(control));
        control.setParams(ACT_FEED, 1_000 ether, true);
        control.setParams(MissionTypes.ACT_IDENTIFY, 100_000 ether, true);
        vm.stopPrank();

        vm.prank(owner);
        alien.batchMint(alice, 2); // Aliens #1, #2
        pnine.mint(alice, 1);
        gem.mint(alice, 1_000_000 ether);
        vm.prank(alice);
        gem.approve(address(control), type(uint256).max);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    /// @dev A Feed mission order. `nonce` changes the payload, hence the message id.
    function _feedOrder(uint64 nonce) internal view returns (MissionTypes.MissionOrder memory) {
        return MissionTypes.MissionOrder({
            schemaVersion: MissionTypes.SCHEMA_VERSION,
            activationId: ACT_FEED,
            alienId: 1,
            protagonistId: 1,
            burner: alice,
            amount: 1_000 ether,
            categoryId: MissionTypes.CAT_NONE,
            slot: 0,
            timing: MissionTypes.ParamTiming.PreAsk,
            randomness: 0,
            srcNonce: nonce
        });
    }

    function _feedPayload(uint64 nonce) internal view returns (bytes memory) {
        return MissionTypes.encodeMission(_feedOrder(nonce));
    }

    // ---------------------------------------------------------------------
    // Relayer route
    // ---------------------------------------------------------------------

    function test_RelayerDeliversMission() public {
        bytes memory payload = _feedPayload(1);
        bytes32 messageId = MissionTypes.missionMessageId(payload);

        vm.prank(relayer);
        receiver.deliverMission(payload);

        assertEq(alien.energy(1), 1);
        assertTrue(receiver.processed(messageId));
    }

    function test_RelayerMustBeTheRelayer() public {
        vm.prank(alice);
        vm.expectRevert(MissionReceiver.NotRelayer.selector);
        receiver.deliverMission(_feedPayload(1));
    }

    function test_RelayerRouteDisabled() public {
        vm.prank(owner);
        receiver.setRelayerEnabled(false);

        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.RouteDisabled.selector, MissionReceiver.Route.RELAYER));
        receiver.deliverMission(_feedPayload(1));
    }

    function test_RelayerDeliveryReplayReverts() public {
        bytes memory payload = _feedPayload(1);
        bytes32 messageId = MissionTypes.missionMessageId(payload);

        vm.prank(relayer);
        receiver.deliverMission(payload);

        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.AlreadyProcessed.selector, messageId));
        receiver.deliverMission(payload);

        assertEq(alien.energy(1), 1, "energy credited once");
    }

    function test_FeedReplayIsBlockedToo() public {
        // Feed writes no activations record; processed[messageId] is what guards it.
        bytes memory payload = _feedPayload(7);
        vm.prank(relayer);
        receiver.deliverMission(payload);

        vm.prank(relayer);
        vm.expectRevert(
            abi.encodeWithSelector(MissionReceiver.AlreadyProcessed.selector, MissionTypes.missionMessageId(payload))
        );
        receiver.deliverMission(payload);

        assertEq(alien.energy(1), 1);
    }

    function test_RelayerDeliveryRateLimited() public {
        vm.prank(owner);
        receiver.setDeliveryLimit(1 hours, 2);

        vm.prank(relayer);
        receiver.deliverMission(_feedPayload(1));
        vm.prank(relayer);
        receiver.deliverMission(_feedPayload(2));

        vm.prank(relayer);
        vm.expectRevert(MissionReceiver.RateLimited.selector);
        receiver.deliverMission(_feedPayload(3));
    }

    function test_RelayerFeeIsCharged() public {
        vm.startPrank(owner);
        control.setRelayFee(0.01 ether);
        control.setFeeTreasury(treasury);
        vm.stopPrank();

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        bytes32 messageId =
            control.activate{value: 0.01 ether}(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, MissionControl.Route.RELAYER);

        assertEq(treasury.balance, 0.01 ether);
        assertEq(router.sentCount(), 0, "relayer route must not call the CCIP router");
        assertTrue(messageId != bytes32(0));
    }

    function test_RelayerFeeWrongValueReverts() public {
        vm.prank(owner);
        control.setRelayFee(0.01 ether);

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MissionControl.WrongFee.selector, 0.01 ether, 0));
        control.activate(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, MissionControl.Route.RELAYER);
    }

    // ---------------------------------------------------------------------
    // CCIP route
    // ---------------------------------------------------------------------

    function test_CcipRejectsWrongSourceSelector() public {
        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.BadCcipSource.selector, uint64(999), address(control)));
        router.deliver(address(receiver), 999, address(control), _feedPayload(1));
    }

    function test_CcipRejectsWrongSender() public {
        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.BadCcipSource.selector, APECHAIN_SELECTOR, address(0xBAD)));
        router.deliver(address(receiver), APECHAIN_SELECTOR, address(0xBAD), _feedPayload(1));
    }

    function test_CcipRouteDisabled() public {
        vm.prank(owner);
        control.setCcipEnabled(false);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MissionControl.RouteDisabled.selector, MissionControl.Route.CCIP));
        control.activate(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, MissionControl.Route.CCIP);
    }

    function test_CcipFeeExactAndQuote() public {
        router.setFee(0.02 ether);
        (uint256 gemPrice, uint256 quoted) = control.quote(ACT_FEED, MissionControl.Route.CCIP);
        assertEq(gemPrice, 1_000 ether);
        assertEq(quoted, 0.02 ether);

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MissionControl.WrongFee.selector, 0.02 ether, 0));
        control.activate(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, MissionControl.Route.CCIP);

        vm.prank(alice);
        control.activate{value: 0.02 ether}(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, MissionControl.Route.CCIP);

        assertEq(router.sentCount(), 1);
        assertEq(alien.energy(1), 1, "CCIP delivered synchronously through the mock");
    }

    function test_QuoteRelayerIsFlatFee() public {
        vm.prank(owner);
        control.setRelayFee(0.01 ether);

        (uint256 gemPrice, uint256 quoted) = control.quote(ACT_FEED, MissionControl.Route.RELAYER);
        assertEq(gemPrice, 1_000 ether);
        assertEq(quoted, 0.01 ether);
    }

    function test_SamePayloadRejectedAcrossRoutes() public {
        bytes memory payload = _feedPayload(1);
        bytes32 messageId = MissionTypes.missionMessageId(payload);

        vm.prank(relayer);
        receiver.deliverMission(payload);

        // same payload, now through CCIP
        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.AlreadyProcessed.selector, messageId));
        router.deliver(address(receiver), APECHAIN_SELECTOR, address(control), payload);
    }

    // ---------------------------------------------------------------------
    // Routing selection
    // ---------------------------------------------------------------------

    function test_DefaultRouteUsedByLegacySignature() public {
        vm.prank(owner);
        control.setDefaultRoute(MissionControl.Route.RELAYER);

        vm.prank(alice);
        control.activate(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk);

        assertEq(router.sentCount(), 0, "legacy entrypoint follows defaultRoute (relayer)");
    }

    function test_SettersOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        control.setRelayerEnabled(false);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        receiver.setCcipEnabled(false);
    }

    // ---------------------------------------------------------------------
    // Inbound redemption through the relayer
    // ---------------------------------------------------------------------

    function test_RelayerDeliversRedemption() public {
        gem.mint(address(this), 10_000 ether);
        gem.approve(address(vault), type(uint256).max);
        vault.fund(10_000 ether);

        bytes memory payload = MissionTypes.encodeRedemption(
            MissionTypes.RedemptionOrder({
                schemaVersion: MissionTypes.SCHEMA_VERSION,
                redemptionAmount: 500 ether,
                alienId: 1,
                redeemer: alice,
                srcNonce: 1
            })
        );

        uint256 before = gem.balanceOf(alice);
        vm.prank(relayer);
        control.deliverRedemption(payload);
        assertEq(gem.balanceOf(alice), before + 500 ether);
    }
}
