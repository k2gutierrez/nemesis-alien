// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {MissionReceiver} from "../../contracts/robinhood/MissionReceiver.sol";
import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";
import {MissionTypes} from "../../contracts/shared/MissionTypes.sol";
import {IAlienData} from "../../contracts/interfaces/IAlienData.sol";

/// @notice The LayerZero lane: inbound credit, activation opening, and settlement.
contract MissionReceiverTest is BaseTest {
    function setUp() public override {
        super.setUp();
        endpoint.setNativeFee(0);
        // delivery now requires the burner to own the Alien, so the fixture needs one
        _mint(1, alice);
    }

    // ---------------------------------------------------------------------
    // Inbound
    // ---------------------------------------------------------------------

    function test_LzReceiveCreditsEnergyAndOpensActivation() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_SPECIES,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );

        bytes32 guid = _deliver(o);

        assertEq(alien.energy(1), 100);
        assertTrue(alien.categoryUnlocked(1, MissionTypes.CAT_BIOLOGY));

        MissionReceiver.Activation memory a = _activation(guid);
        assertEq(uint8(a.status), uint8(MissionReceiver.Status.Pending));
        assertEq(a.activationId, MissionTypes.ACT_IDENTIFY);
        assertEq(a.slot, MissionTypes.SLOT_SPECIES); // PreAsk fixed it at receipt
        assertEq(a.burner, alice);
    }

    function test_LzReceiveRejectsWrongPeer() public {
        MissionTypes.MissionOrder memory o =
            _order(MissionTypes.ACT_FEED, 1, alice, 1_000 ether, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, 0, 1);

        vm.expectRevert();
        endpoint.deliver(
            address(receiver),
            APECHAIN_EID,
            address(0xBAD),
            1,
            keccak256("g"),
            MissionTypes.encodeMission(o)
        );
    }

    function test_FeedCreditsButOpensNothing() public {
        MissionTypes.MissionOrder memory o =
            _order(MissionTypes.ACT_FEED, 1, alice, 5_000 ether, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, 0, 1);

        bytes32 guid = _deliver(o);

        assertEq(alien.energy(1), 5);
        assertEq(uint8(_activation(guid).status), uint8(MissionReceiver.Status.None));
    }

    function test_UnknownActivationCreditsWithoutReverting() public {
        MissionTypes.MissionOrder memory o =
            _order(99, 1, alice, 2_000 ether, MissionTypes.CAT_NONE, 0, MissionTypes.ParamTiming.PreAsk, 0, 1);

        bytes32 guid = _deliver(o);
        assertEq(alien.energy(1), 2);
        assertEq(uint8(_activation(guid).status), uint8(MissionReceiver.Status.None));
    }

    /**
     * @notice FINDING: `bondedTo` is documented as a "permanent bond", but nothing stops a later
     *         First Contact from overwriting an existing one. It is last-write-wins.
     */
    function test_FirstContactIsLastWriteWins() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_FIRST_CONTACT,
            1,
            alice,
            10_000 ether,
            MissionTypes.CAT_NONE,
            0,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        _deliver(o);
        assertEq(receiver.bondedTo(1), alice);

        // only the owner can activate, so the bond moves by transferring the Alien itself
        vm.prank(alice);
        alien.transferFrom(alice, bob, 1);
        o.burner = bob;
        _deliver(o);
        assertEq(receiver.bondedTo(1), bob, "bond was overwritten");
    }

    // ---------------------------------------------------------------------
    // Settlement
    // ---------------------------------------------------------------------

    function test_SettleIdentifyIsPermissionlessWhenSlotWasFixed() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_SPECIES,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        // A bystander settles: allowed, because the GEM is already burned and the proof is public.
        vm.prank(bob);
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        assertEq(uint8(data.slotState(1, MissionTypes.SLOT_SPECIES)), uint8(IAlienData.SlotState.Revealed));
        assertEq(uint8(_activation(guid).status), uint8(MissionReceiver.Status.Settled));
    }

    function test_PostSolveOnlyBurnerChoosesSlot() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_ENERGY, // sentinel: defer the choice
            MissionTypes.ParamTiming.PostSolve,
            0,
            1
        );
        bytes32 guid = _deliver(o);
        assertEq(_activation(guid).slot, MissionTypes.SLOT_ENERGY);

        vm.prank(bob);
        vm.expectRevert(MissionReceiver.OnlyBurnerMayChoose.selector);
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        vm.prank(alice);
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        assertEq(uint8(data.slotState(1, MissionTypes.SLOT_SPECIES)), uint8(IAlienData.SlotState.Revealed));
    }

    function test_PostSolveRejectsSlotOutsidePaidCategory() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_ENERGY,
            MissionTypes.ParamTiming.PostSolve,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                MissionReceiver.SlotOutsideCategory.selector, MissionTypes.SLOT_ARMOR, MissionTypes.CAT_BIOLOGY
            )
        );
        receiver.settleIdentify(guid, MissionTypes.SLOT_ARMOR, V_ARMOR, SALT_ARMOR, proofFor(l1));
    }

    function test_FixedSlotCannotBeRedirected() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_SPECIES,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.SlotIsFixed.selector, MissionTypes.SLOT_SPECIES));
        receiver.settleIdentify(guid, MissionTypes.SLOT_MUTATION, V_MUTATION, SALT_MUTATION, proofFor(l3));
    }

    function test_SettleTwiceReverts() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_SPECIES,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.NotPending.selector, guid));
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));
    }

    /// @dev A settlement that reverts must leave the activation resettable. With derived values
    ///      there is no proof to get wrong, so the realistic failure is a locked category.
    function test_FailedSettlementLeavesActivationPendingForRetry() public {
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            1_000 ether, // not enough to unlock BIOLOGY
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_SPECIES,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.CategoryLocked.selector, MissionTypes.CAT_BIOLOGY));
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        // The failed attempt rolled back to Pending.
        assertEq(uint8(_activation(guid).status), uint8(MissionReceiver.Status.Pending));

        _credit(1, MissionTypes.CAT_BIOLOGY, 100_000 ether);
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));
        assertEq(uint8(_activation(guid).status), uint8(MissionReceiver.Status.Settled));
    }

    function test_ExtractionGoesThroughGrafterOnly() public {
        address grafter = makeAddr("grafter");
        vm.prank(owner);
        receiver.setGrafter(grafter);

        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_EXTRACT_DNA,
            1,
            alice,
            750 ether,
            MissionTypes.CAT_BIOLOGY,
            0,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        vm.prank(bob);
        vm.expectRevert(MissionReceiver.OnlyGrafter.selector);
        receiver.settleExtraction(guid, "Gene", "Spliced");

        vm.prank(grafter);
        receiver.settleExtraction(guid, "Gene", "Spliced");

        assertEq(data.graftedTraits(1).length, 1);
    }

    // ---------------------------------------------------------------------
    // Outbound
    // ---------------------------------------------------------------------

    function test_DispatchRedemptionOnlyAlien() public {
        MissionTypes.RedemptionOrder memory order = MissionTypes.RedemptionOrder({
            schemaVersion: MissionTypes.SCHEMA_VERSION,
            redemptionAmount: 0,
            alienId: 1,
            redeemer: alice,
            srcNonce: 1
        });

        vm.prank(alice);
        vm.expectRevert(MissionReceiver.OnlyAlien.selector);
        receiver.dispatchRedemption(order, "");
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _activation(bytes32 guid) internal view returns (MissionReceiver.Activation memory a) {
        (
            a.status,
            a.activationId,
            a.categoryId,
            a.slot,
            a.timing,
            a.burner,
            a.alienId,
            a.randomness
        ) = receiver.activations(guid);
    }

    /// @dev The burner must own the Alien. ApeChain cannot check it; this is the only guard.
    function test_DeliveryRejectsANonOwner() public {
        MissionTypes.MissionOrder memory o = MissionTypes.MissionOrder({
            schemaVersion: 1,
            activationId: MissionTypes.ACT_FEED,
            alienId: 1,
            protagonistId: 0,
            burner: bob,
            amount: 1_000 ether,
            categoryId: MissionTypes.CAT_NONE,
            slot: 0,
            timing: MissionTypes.ParamTiming.PreAsk,
            randomness: 0,
            srcNonce: 1
        });

        vm.expectRevert(abi.encodeWithSelector(MissionReceiver.NotAlienOwner.selector, 1, bob));
        _deliver(o);
    }

    function test_OwnerCanStillDeliver() public {
        MissionTypes.MissionOrder memory o = MissionTypes.MissionOrder({
            schemaVersion: 1,
            activationId: MissionTypes.ACT_FEED,
            alienId: 1,
            protagonistId: 0,
            burner: alice,
            amount: 1_000 ether,
            categoryId: MissionTypes.CAT_NONE,
            slot: 0,
            timing: MissionTypes.ParamTiming.PreAsk,
            randomness: 0,
            srcNonce: 1
        });
        _deliver(o);
        assertEq(alien.energy(1), 1, "energy credited to the owner");
    }
}
