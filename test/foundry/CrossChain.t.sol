// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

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
 * @title CrossChainTest
 * @dev Both ends of the lane in one EVM, wired through `MockLZRouter`. The router delivers
 *      synchronously, so a single test walks the real path:
 *
 *          burn GEM -> MissionOrder -> credit energy on Robinhood
 *          burn Alien -> RedemptionOrder -> release GEM on ApeChain
 *
 *      What this does NOT cover: real DVN attestation, real executor gas accounting, and the
 *      asynchrony of actual LayerZero delivery. Those are infrastructure properties; everything
 *      the contracts themselves decide is covered here.
 */
contract CrossChainTest is Test {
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
    address burnSink = makeAddr("burnSink");

    uint8 constant ACT_FEED = MissionTypes.ACT_FEED;
    uint8 constant ACT_IDENTIFY = MissionTypes.ACT_IDENTIFY;

    function setUp() public {
        router = new MockCCIPRouter();
        gem = new MockGEM();
        pnine = new MockPNINE();
        vrng = new MockVRNG();

        vault = new RedemptionVault(address(gem), owner);

        data = new AlienData(owner);
        renderer = new AlienRenderer(address(data), "Alien Nemesis");

        // ERC-6551 is not exercised here, so the registry addresses only need to be non-zero.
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
        alien.setMinter(owner, true);
        data.setMutator(address(alien));

        receiver.setApechainControl(address(control));
        receiver.setDefaultRoute(MissionReceiver.Route.CCIP);
        receiver.setCcipEnabled(true);
        control.setRobinhoodReceiver(address(receiver));
        control.setDefaultRoute(MissionControl.Route.CCIP);
        control.setCcipEnabled(true);
        vault.setMissionControl(address(control));

        control.setParams(ACT_FEED, 1_000 ether, true);
        control.setParams(ACT_IDENTIFY, 100_000 ether, true);
        vm.stopPrank();

        vm.prank(owner);
        alien.batchMint(alice, 2); // Aliens #1 and #2

        pnine.mint(alice, 1);
        gem.mint(alice, 1_000_000 ether);

        vm.prank(alice);
        gem.approve(address(control), type(uint256).max);
    }

    // ---------------------------------------------------------------------
    // ApeChain -> Robinhood, no entropy
    // ---------------------------------------------------------------------

    function test_ActivationBurnsGemAndCreditsEnergy() public {
        uint256 supplyBefore = gem.totalSupply();

        vm.prank(alice);
        control.activate(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk);

        // GEM leaves the payer and lands on the sink. Supply does NOT drop: the token has no burn.
        assertEq(gem.balanceOf(burnSink), 1_000 ether, "payment must reach the sink");
        assertEq(gem.totalSupply(), supplyBefore, "supply is frozen, this is not a burn");
        assertEq(gem.balanceOf(alice), 999_000 ether);

        // And the Alien on the other chain moved.
        assertEq(alien.energy(1), 1);
        assertEq(router.sentCount(), 1);
    }

    function test_ActivationRejectsNonHolder() public {
        vm.prank(alice);
        pnine.transferFrom(alice, makeAddr("mallory"), 1);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MissionControl.NotProtagonistOwner.selector, 1, alice));
        control.activate(ACT_FEED, 1, 1, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk);
    }

    // ---------------------------------------------------------------------
    // ApeChain -> Robinhood, with entropy
    // ---------------------------------------------------------------------

    function test_EntropyPathIsThreeSteps() public {
        vm.prank(alice);
        uint256 requestId = control.requestActivation(ACT_IDENTIFY, 1, 1, MissionTypes.CAT_BODY, 0, MissionTypes.ParamTiming.PreAsk);

        // Nothing crossed yet: the callback has not fired.
        assertEq(alien.energy(1), 0);
        assertEq(router.sentCount(), 0);

        vrng.fulfill(requestId, 1234);
        control.dispatch(requestId);

        assertEq(alien.energy(1), 100);
        assertTrue(alien.categoryUnlocked(1, MissionTypes.CAT_BODY));
        assertEq(router.sentCount(), 1);
    }

    function test_DispatchBeforeEntropyReverts() public {
        vm.prank(alice);
        uint256 requestId = control.requestActivation(ACT_IDENTIFY, 1, 1, MissionTypes.CAT_BODY, 0, MissionTypes.ParamTiming.PreAsk);

        vm.expectRevert(
            abi.encodeWithSelector(MissionControl.NotReady.selector, requestId, MissionControl.Status.AwaitingEntropy)
        );
        control.dispatch(requestId);
    }

    function test_DispatchTwiceReverts() public {
        vm.prank(alice);
        uint256 requestId = control.requestActivation(ACT_IDENTIFY, 1, 1, MissionTypes.CAT_BODY, 0, MissionTypes.ParamTiming.PreAsk);
        vrng.fulfill(requestId, 7);
        control.dispatch(requestId);

        vm.expectRevert(
            abi.encodeWithSelector(MissionControl.NotReady.selector, requestId, MissionControl.Status.Sent)
        );
        control.dispatch(requestId);
    }

    function test_CallbackOnUnknownRequestIsIgnored() public {
        // Must not revert: by the time a stray callback lands, the GEM is already gone.
        vm.prank(address(vrng));
        control.randomNumberCallback(999, 1);
    }

    // ---------------------------------------------------------------------
    // Robinhood -> ApeChain
    // ---------------------------------------------------------------------

    function test_RedemptionReleasesGemFromVault() public {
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
        router.deliver(address(control), ROBINHOOD_SELECTOR, address(receiver), payload);

        assertEq(gem.balanceOf(alice), before + 500 ether);
        assertEq(vault.reserve(), 9_500 ether);
        assertEq(vault.totalReleased(), 500 ether);
    }

    function test_RedemptionRejectsWrongSchema() public {
        bytes memory payload = MissionTypes.encodeRedemption(
            MissionTypes.RedemptionOrder({
                schemaVersion: 99,
                redemptionAmount: 1 ether,
                alienId: 1,
                redeemer: alice,
                srcNonce: 1
            })
        );

        vm.expectRevert(abi.encodeWithSelector(MissionControl.SchemaMismatch.selector, 99));
        router.deliver(address(control), ROBINHOOD_SELECTOR, address(receiver), payload);
    }

    function test_RedemptionRevertsWhenVaultIsEmpty() public {
        bytes memory payload = MissionTypes.encodeRedemption(
            MissionTypes.RedemptionOrder({
                schemaVersion: MissionTypes.SCHEMA_VERSION,
                redemptionAmount: 1 ether,
                alienId: 1,
                redeemer: alice,
                srcNonce: 1
            })
        );

        vm.expectRevert(abi.encodeWithSelector(RedemptionVault.InsufficientReserve.selector, 0, 1 ether));
        router.deliver(address(control), ROBINHOOD_SELECTOR, address(receiver), payload);
    }

    function test_OnlyMissionControlReleases() public {
        vm.prank(alice);
        vm.expectRevert(RedemptionVault.NotMissionControl.selector);
        vault.release(alice, 1 ether);
    }
}
