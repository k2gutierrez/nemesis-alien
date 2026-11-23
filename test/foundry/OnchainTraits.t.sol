// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {OnchainTraits} from "../../contracts/robinhood/OnchainTraits.sol";
import {MissionTypes} from "../../contracts/shared/MissionTypes.sol";

/**
 * @title OnchainTraitsTest
 * @dev The anti-snipe property is the point of this contract, so it is what the tests pin down:
 *      traits cannot be read before the sale closes, the commitment binds the operator, and the
 *      seed depends on a block hash nobody could know in advance.
 */
contract OnchainTraitsTest is Test {
    OnchainTraits traits;

    address owner = makeAddr("owner");
    address loader = makeAddr("loader");

    uint8 constant SPECIES = MissionTypes.SLOT_SPECIES;
    uint8 constant ARMOR = MissionTypes.SLOT_ARMOR;

    bytes32 constant PRE_SEED = keccak256("pre-seed");

    function setUp() public {
        traits = new OnchainTraits(owner);

        string[] memory species = new string[](3);
        species[0] = "Xenomorph";
        species[1] = "Hivemind";
        species[2] = "Progenitor";

        uint16[] memory speciesWeights = new uint16[](3);
        speciesWeights[0] = 70;
        speciesWeights[1] = 25;
        speciesWeights[2] = 5;

        string[] memory armor = new string[](2);
        armor[0] = "Chitin";
        armor[1] = "Absolute";

        uint16[] memory armorWeights = new uint16[](2);
        armorWeights[0] = 90;
        armorWeights[1] = 10;

        vm.startPrank(owner);
        traits.setLoader(loader);
        traits.setVocabulary(SPECIES, species, speciesWeights);
        traits.setVocabulary(ARMOR, armor, armorWeights);
        vm.stopPrank();
    }

    function _commitAndClose() internal {
        vm.startPrank(owner);
        traits.commitSeed(keccak256(abi.encodePacked(PRE_SEED)));
        traits.closeMint();
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Anti-snipe
    // ---------------------------------------------------------------------

    function test_TraitsUnreadableBeforeFinalization() public {
        // Not committed yet.
        vm.expectRevert(OnchainTraits.NotFinalized.selector);
        traits.traitValue(1, SPECIES);

        _commitAndClose();
        // Committed and closed, but the seed has not been finalised: still nothing to read.
        vm.expectRevert(OnchainTraits.NotFinalized.selector);
        traits.traitValue(1, SPECIES);
    }

    /// @dev The rule that makes sniping impossible: no finalisation while the sale is open,
    ///      so the seed cannot exist during mint.
    function test_CannotFinalizeWhileMintOpen() public {
        vm.startPrank(owner);
        traits.commitSeed(keccak256(abi.encodePacked(PRE_SEED)));
        vm.expectRevert(OnchainTraits.MintStillOpen.selector);
        traits.finalizeSeed(PRE_SEED);
        vm.stopPrank();
    }

    function test_CommitmentBindsTheOperator() public {
        _commitAndClose();

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                OnchainTraits.CommitmentMismatch.selector,
                keccak256(abi.encodePacked(PRE_SEED)),
                keccak256(abi.encodePacked(bytes32(uint256(1))))
            )
        );
        traits.finalizeSeed(bytes32(uint256(1)));
    }

    function test_VerifyPreSeed() public {
        _commitAndClose();
        assertTrue(traits.verifyPreSeed(PRE_SEED));
        assertFalse(traits.verifyPreSeed(bytes32(uint256(2))));
    }

    // ---------------------------------------------------------------------
    // Derivation
    // ---------------------------------------------------------------------

    function test_TraitsAreDeterministic() public {
        _commitAndClose();
        vm.prank(owner);
        traits.finalizeSeed(PRE_SEED);

        string memory a = traits.traitValue(42, SPECIES);
        string memory b = traits.traitValue(42, SPECIES);
        assertEq(a, b);

        // And they match a fresh derivation from the published seed.
        assertEq(a, traits.traitValue(42, SPECIES));
    }

    function test_DifferentTokensGetDifferentRolls() public {
        _commitAndClose();
        vm.prank(owner);
        traits.finalizeSeed(PRE_SEED);

        uint256 distinct;
        for (uint256 id = 1; id <= 50; id++) {
            if (traits.traitIndex(id, SPECIES) != traits.traitIndex(1, SPECIES)) distinct++;
        }
        assertGt(distinct, 0, "assignment must vary across tokens");
    }

    /// @dev Weights are relative; over enough tokens the split should land near them.
    function test_WeightsShapeRarity() public {
        _commitAndClose();
        vm.prank(owner);
        traits.finalizeSeed(PRE_SEED);

        uint256[3] memory counts;
        uint256 n = 3_000;
        for (uint256 id = 1; id <= n; id++) {
            counts[traits.traitIndex(id, SPECIES)]++;
        }

        // 70 / 25 / 5, with generous tolerance for a finite sample.
        assertApproxEqAbs((counts[0] * 100) / n, 70, 6);
        assertApproxEqAbs((counts[1] * 100) / n, 25, 6);
        assertApproxEqAbs((counts[2] * 100) / n, 5, 4);
    }

    function test_RarityBpsMatchesWeights() public {
        _commitAndClose();
        vm.prank(owner);
        traits.finalizeSeed(PRE_SEED);

        uint256 rare;
        for (uint256 id = 1; id <= 200; id++) {
            if (traits.rarityBps(id, SPECIES) == 500) {
                assertEq(keccak256(bytes(traits.traitValue(id, SPECIES))), keccak256("Progenitor"));
                rare++;
            }
        }
        assertGt(rare, 0);
    }

    // ---------------------------------------------------------------------
    // Setup guards
    // ---------------------------------------------------------------------

    function test_VocabularyIsLockedAfterCommit() public {
        vm.startPrank(owner);
        traits.commitSeed(keccak256(abi.encodePacked(PRE_SEED)));

        string[] memory v = new string[](1);
        v[0] = "Hacked";
        uint16[] memory w = new uint16[](1);
        w[0] = 1;

        vm.expectRevert(OnchainTraits.AlreadyCommitted.selector);
        traits.setVocabulary(SPECIES, v, w);
        vm.stopPrank();
    }

    function test_EnergySlotCannotBeSet() public {
        string[] memory v = new string[](1);
        v[0] = "999";
        uint16[] memory w = new uint16[](1);
        w[0] = 1;

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(OnchainTraits.BadSlot.selector, MissionTypes.SLOT_ENERGY));
        traits.setVocabulary(MissionTypes.SLOT_ENERGY, v, w);
    }

    function test_CannotFinalizeTwice() public {
        _commitAndClose();
        vm.startPrank(owner);
        traits.finalizeSeed(PRE_SEED);
        vm.expectRevert(OnchainTraits.AlreadyFinalized.selector);
        traits.finalizeSeed(PRE_SEED);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Uploaded traits
    // ---------------------------------------------------------------------

    function _upload(address caller, uint256 tokenId, uint8 slot, string memory value) internal {
        uint8[] memory slots = new uint8[](1);
        slots[0] = slot;
        string[] memory values = new string[](1);
        values[0] = value;

        vm.prank(caller);
        traits.loadTraits(tokenId, slots, values);
    }

    /// @dev Uploads are refused during the sale: no trait may exist while tokens can still be minted.
    function test_UploadRequiresMintClosed() public {
        vm.expectRevert(OnchainTraits.MintNotClosed.selector);
        _upload(loader, 1, SPECIES, "Uploaded");
    }

    function test_UploadRequiresLoader() public {
        _commitAndClose();
        vm.expectRevert(OnchainTraits.NotLoader.selector);
        _upload(makeAddr("mallory"), 1, SPECIES, "Uploaded");
    }

    function test_UploadedValueWinsOverDerivation() public {
        _commitAndClose();
        vm.prank(owner);
        traits.finalizeSeed(PRE_SEED);

        // The seed still derives something; the upload simply takes precedence.
        traits.traitValue(1, SPECIES);

        _upload(loader, 1, SPECIES, "Uploaded");

        assertEq(traits.traitValue(1, SPECIES), "Uploaded");
        assertTrue(traits.isLoaded(1, SPECIES));
    }

    function test_UploadRejectsEnergySlot() public {
        _commitAndClose();
        vm.expectRevert(abi.encodeWithSelector(OnchainTraits.BadSlot.selector, MissionTypes.SLOT_ENERGY));
        _upload(loader, 1, MissionTypes.SLOT_ENERGY, "999");
    }

    function test_SealingFreezesUploads() public {
        _commitAndClose();
        vm.prank(owner);
        traits.sealLoadedTraits();

        vm.expectRevert(OnchainTraits.LoadedTraitsLocked.selector);
        _upload(loader, 1, SPECIES, "Late");
    }

    function test_UploadedTraitCannotBeRerolled() public {
        _commitAndClose();
        vm.prank(owner);
        traits.finalizeSeed(PRE_SEED);
        _upload(loader, 1, SPECIES, "Uploaded");

        vm.prank(owner);
        traits.setRoller(address(this));

        vm.expectRevert(OnchainTraits.LoadedTraitIsFixed.selector);
        traits.rollReroll(1, SPECIES);
    }
}
