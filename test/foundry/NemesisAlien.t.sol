// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";
import {AlienData} from "../../contracts/robinhood/AlienData.sol";
import {MissionReceiver} from "../../contracts/robinhood/MissionReceiver.sol";
import {NemesisInventory} from "../../contracts/robinhood/NemesisInventory.sol";
import {MockERC20} from "../../contracts/mocks/InventoryMocks.sol";
import {MissionTypes} from "../../contracts/shared/MissionTypes.sol";
import {IAlienData} from "../../contracts/interfaces/IAlienData.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

/// @notice Core collection behaviour: minting, the reactor, sealed reveals, redemption.
contract NemesisAlienTest is BaseTest {
    using Strings for uint256;

    // ---------------------------------------------------------------------
    // Minting
    // ---------------------------------------------------------------------

    function test_MintSequentialIds() public {
        _mint(3, alice);
        assertEq(alien.ownerOf(1), alice);
        assertEq(alien.ownerOf(3), alice);
        assertEq(alien.totalMinted(), 3);
    }

    function test_MintRejectsNonMinter() public {
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.OnlyMinter.selector);
        alien.batchMint(alice, 1);
    }

    function test_MintRejectsBatchAboveCap() public {
        vm.prank(minter);
        vm.expectRevert(NemesisAlien.BatchTooLarge.selector);
        alien.batchMint(alice, 51);
    }

    function test_MintRespectsMaxSupply() public {
        // A batch cap of 50 always trips first on a 5,000 supply, so cap a fresh collection at 10.
        NemesisAlien small = new NemesisAlien(
            owner, 10, royaltyReceiver, 500, address(validator), REGISTRY, ACCOUNT_PROXY, ACCOUNT_IMPL, bytes32(0)
        );
        vm.prank(owner);
        small.setMinter(minter, true);

        vm.prank(minter);
        small.batchMint(alice, 10);

        vm.prank(minter);
        vm.expectRevert(NemesisAlien.MaxSupplyExceeded.selector);
        small.batchMint(alice, 1);
    }

    // ---------------------------------------------------------------------
    // Reactor
    // ---------------------------------------------------------------------

    function test_EnergyIsOnePerThousandGem() public {
        _credit(1, MissionTypes.CAT_NONE, 3_500 ether);
        assertEq(alien.energy(1), 3);
        assertEq(alien.stage(1), 0);
    }

    function test_StageLadder() public {
        _credit(1, MissionTypes.CAT_NONE, 100_000 ether);
        assertEq(alien.stage(1), 1); // Awakened
        _credit(1, MissionTypes.CAT_NONE, 400_000 ether);
        assertEq(alien.stage(1), 1);
        _credit(1, MissionTypes.CAT_NONE, 500_000 ether);
        assertEq(alien.stage(1), 2); // Evolved
    }

    function test_CategoryUnlocksOnlyAtThreshold() public {
        _credit(1, MissionTypes.CAT_BIOLOGY, 99_999 ether);
        assertFalse(alien.categoryUnlocked(1, MissionTypes.CAT_BIOLOGY));

        _credit(1, MissionTypes.CAT_BIOLOGY, 1 ether);
        assertTrue(alien.categoryUnlocked(1, MissionTypes.CAT_BIOLOGY));
        // Unlocking one category must not unlock a neighbour.
        assertFalse(alien.categoryUnlocked(1, MissionTypes.CAT_WEAPONRY));
    }

    function test_CreditBurnOnlyReceiver() public {
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.OnlyMissionReceiver.selector);
        alien.creditBurn(1, MissionTypes.CAT_NONE, 1 ether);
    }

    // ---------------------------------------------------------------------
    // Sealed reveals
    // ---------------------------------------------------------------------

    function test_RevealProvesAgainstTheRoot() public {
        _credit(1, MissionTypes.CAT_BIOLOGY, 100_000 ether);

        vm.prank(address(receiver));
        alien.revealTrait(1, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        assertEq(uint8(data.slotState(1, MissionTypes.SLOT_SPECIES)), uint8(IAlienData.SlotState.Revealed));
        assertEq(data.slotValue(1, MissionTypes.SLOT_SPECIES), V_SPECIES);
    }

    function test_RevealRejectsFabricatedValue() public {
        _credit(1, MissionTypes.CAT_BIOLOGY, 100_000 ether);

        vm.prank(address(receiver));
        vm.expectRevert(NemesisAlien.InvalidProof.selector);
        alien.revealTrait(1, MissionTypes.SLOT_SPECIES, "Hivemind", SALT_SPECIES, proofFor(l0));
    }

    function test_RevealRejectsProofForAnotherAlien() public {
        _credit(1, MissionTypes.CAT_BIOLOGY, 100_000 ether);

        bytes32 foreign = leafOf(2, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES);
        vm.prank(address(receiver));
        vm.expectRevert(NemesisAlien.InvalidProof.selector);
        alien.revealTrait(1, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(foreign));
    }

    /// @dev The commitment has to predate the sale, so a root cannot be committed after minting.
    function test_RootCannotBeCommittedAfterMint() public {
        _mint(1, alice);

        vm.prank(owner);
        vm.expectRevert(NemesisAlien.MintAlreadyStarted.selector);
        alien.commitTraitRoot(keccak256("late"));
    }

    function test_RevealBlockedWhileCategoryLocked() public {
        vm.prank(address(receiver));
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.CategoryLocked.selector, MissionTypes.CAT_BIOLOGY));
        alien.revealTrait(1, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));
    }

    function test_RevealTwiceReverts() public {
        _credit(1, MissionTypes.CAT_BIOLOGY, 100_000 ether);

        vm.startPrank(address(receiver));
        alien.revealTrait(1, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));
        vm.expectRevert(abi.encodeWithSelector(AlienData.SlotNotSealed.selector, MissionTypes.SLOT_SPECIES));
        alien.revealTrait(1, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));
        vm.stopPrank();
    }

    function test_BreachBypassesCategoryGateAndLapses() public {
        // No category unlock: Breach is supposed to work anyway.
        vm.prank(address(receiver));
        alien.exposeTrait(
            1, MissionTypes.SLOT_ARMOR, V_ARMOR, SALT_ARMOR, proofFor(l1), uint64(block.timestamp) + 7 days
        );

        assertEq(uint8(data.slotState(1, MissionTypes.SLOT_ARMOR)), uint8(IAlienData.SlotState.Exposed));

        vm.warp(block.timestamp + 7 days);
        assertEq(uint8(data.slotState(1, MissionTypes.SLOT_ARMOR)), uint8(IAlienData.SlotState.Sealed));
    }

    function test_EnergySlotIsNeverWritable() public {
        // AlienData is the last line of defence: slot 1 is derived from the reactor, never written.
        vm.prank(address(alien));
        vm.expectRevert(AlienData.EnergySlotIsDerived.selector);
        data.revealTrait(1, MissionTypes.SLOT_ENERGY, "999");
    }

    // ---------------------------------------------------------------------
    // tokenURI
    // ---------------------------------------------------------------------

    function test_TokenUriIsBase64JsonWithSvg() public {
        _mint(1, alice);
        vm.startPrank(owner);
        data.storePixelData(1, _pixels());
        data.lockArt();
        vm.stopPrank();

        string memory uri = alien.tokenURI(1);
        assertTrue(_startsWith(uri, "data:application/json;base64,"));

        string memory json = string(Base64.decode(_after(uri, "data:application/json;base64,")));
        assertTrue(_contains(json, '"name":"Nemesis #1"'));
        assertTrue(_contains(json, "data:image/svg+xml;base64,"));
        assertTrue(_contains(json, '"trait_type":"Status","value":"Dormant"'));
    }

    function test_TokenUriRevertsForMissingToken() public {
        vm.expectRevert();
        alien.tokenURI(42);
    }

    // ---------------------------------------------------------------------
    // Royalty enforcement
    // ---------------------------------------------------------------------

    function test_TransferValidatorBlocksUnlistedOperator() public {
        _mint(1, alice);

        vm.prank(alice);
        alien.approve(bob, 1);

        // bob is not allowlisted and is not the owner -> blocked
        vm.prank(bob);
        vm.expectRevert();
        alien.transferFrom(alice, bob, 1);

        validator.setAllowedOperator(bob, true);
        vm.prank(bob);
        alien.transferFrom(alice, bob, 1);
        assertEq(alien.ownerOf(1), bob);
    }

    function test_OwnerCanAlwaysMoveOwnToken() public {
        _mint(1, alice);
        vm.prank(alice);
        alien.transferFrom(alice, bob, 1);
        assertEq(alien.ownerOf(1), bob);
    }

    // ---------------------------------------------------------------------
    // Redemption
    // ---------------------------------------------------------------------

    function test_RedeemBurnsAndDispatches() public {
        _mint(1, alice);
        endpoint.setNativeFee(0.01 ether);
        vm.deal(alice, 1 ether);

        vm.prank(alice);
        alien.redeem{value: 0.01 ether}(1, _noAssets(), "");

        assertEq(alien.totalMinted(), 1);
        vm.expectRevert();
        alien.ownerOf(1); // burned

        assertEq(endpoint.sentCount(), 1);
        assertEq(alien.redemptionNonce(alice), 1);
    }

    function test_RedeemRevertsWithoutDispatcher() public {
        _mint(1, alice);
        vm.prank(owner);
        alien.setRedemptionDispatcher(address(0));

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.RedemptionTransportUnset.selector);
        alien.redeem(1, _noAssets(), "");
    }

    function test_RedeemRevertsOnStrandedNative() public {
        _mint(1, alice);
        address inv = alien.inventoryOf(1);
        vm.deal(inv, 1 ether);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("InventoryNotEmpty(address,uint256)")), address(0), 0));
        alien.redeem(1, _noAssets(), "");
    }

    /**
     * @notice FINDING: the "nothing was ever deployed, so nothing can be held" shortcut in
     *         `_assertInventoryEmpty` skips every declared-token check when the account has no
     *         code and no native balance. ERC-20 balances live in the token contract, so they
     *         survive that shortcut -- even when the holder explicitly declares them.
     */
    function test_RedeemStrandsErc20SentToUndeployedInventory() public {
        _mint(1, alice);
        address inv = alien.inventoryOf(1);

        MockERC20 token = new MockERC20();
        token.mint(inv, 1_000 ether); // sent before the account is ever deployed

        assertEq(inv.code.length, 0);
        assertEq(token.balanceOf(inv), 1_000 ether);

        vm.prank(alice);
        // Declaring the asset does NOT save it: the guard returns before looking at `declared`.
        alien.redeem(1, _oneErc20(address(token)), "");

        assertEq(token.balanceOf(inv), 1_000 ether); // still there, now unreachable forever
        assertEq(alien.totalMinted(), 1);
    }

    /// @dev Guard working as intended once the account actually exists.
    function test_RedeemRevertsOnDeclaredErc20WhenAccountDeployed() public {
        _mint(1, alice);
        address inv = alien.inventoryOf(1);
        alien.createInventory(1);

        MockERC20 token = new MockERC20();
        token.mint(inv, 1_000 ether);

        vm.prank(alice);
        vm.expectRevert();
        alien.redeem(1, _oneErc20(address(token)), "");
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _pixels() internal pure returns (bytes memory p) {
        p = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < p.length; i++) {
            p[i] = 0x0b; // background
        }
        p[0] = 0xff;
        p[1] = 0x00;
        p[2] = 0x00;
    }

    function _noAssets() internal pure returns (NemesisInventory.Asset[] memory a) {
        a = new NemesisInventory.Asset[](0);
    }

    function _oneErc20(address token) internal pure returns (NemesisInventory.Asset[] memory a) {
        a = new NemesisInventory.Asset[](1);
        a[0] = NemesisInventory.Asset({
            kind: NemesisInventory.AssetKind.ERC20,
            token: token,
            id: 0,
            amount: 0
        });
    }

    function _startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(s);
        bytes memory b = bytes(prefix);
        if (a.length < b.length) return false;
        for (uint256 i = 0; i < b.length; i++) {
            if (a[i] != b[i]) return false;
        }
        return true;
    }

    function _after(string memory s, string memory marker) internal pure returns (string memory) {
        bytes memory a = bytes(s);
        bytes memory m = bytes(marker);
        uint256 start = 0;
        for (uint256 i = 0; i + m.length <= a.length; i++) {
            bool hit = true;
            for (uint256 j = 0; j < m.length; j++) {
                if (a[i + j] != m[j]) {
                    hit = false;
                    break;
                }
            }
            if (hit) {
                start = i + m.length;
                break;
            }
        }
        bytes memory out = new bytes(a.length - start);
        for (uint256 i = 0; i < out.length; i++) {
            out[i] = a[start + i];
        }
        return string(out);
    }

    function _contains(string memory haystack, string memory needle) internal pure returns (bool) {
        bytes memory a = bytes(haystack);
        bytes memory n = bytes(needle);
        if (n.length == 0 || a.length < n.length) return false;
        for (uint256 i = 0; i + n.length <= a.length; i++) {
            bool hit = true;
            for (uint256 j = 0; j < n.length; j++) {
                if (a[i + j] != n[j]) {
                    hit = false;
                    break;
                }
            }
            if (hit) return true;
        }
        return false;
    }

    // ---------------------------------------------------------------------
    // Tunable economics
    // ---------------------------------------------------------------------

    function test_EconomicsDefaultToTheOriginalValues() public view {
        assertEq(alien.gemPerEnergy(), 1_000 ether);
        assertEq(alien.energyAwakened(), 100);
        assertEq(alien.energyEvolved(), 1_000);
        assertEq(alien.categoryUnlockThreshold(), 100_000 ether);
    }

    /// @dev A test build can make one Feed visible: 1 GEM per energy, aura at 3.
    function test_CheapEconomicsMakeStagesReachable() public {
        vm.prank(owner);
        alien.setEconomics(1 ether, 3, 10, 10 ether);

        _mint(1, alice);

        vm.prank(address(receiver));
        alien.creditBurn(1, MissionTypes.CAT_NONE, 3 ether);

        assertEq(alien.energy(1), 3, "3 GEM = 3 energy");
        assertEq(alien.stage(1), 1, "Awakened");
    }

    function test_OnlyOwnerCanRetuneEconomics() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.setEconomics(1 ether, 1, 2, 1 ether);
    }

    function test_ThresholdsMustBeOrdered() public {
        vm.prank(owner);
        vm.expectRevert(NemesisAlien.BadThresholds.selector);
        alien.setEconomics(1 ether, 10, 3, 1 ether);
    }

    function test_CollectionCanBeRenamed() public {
        vm.prank(owner);
        alien.setCollectionName("Spore", "SPR");
        assertEq(alien.name(), "Spore");
        assertEq(alien.symbol(), "SPR");
    }

    // ---------------------------------------------------------------------
    // Open mint
    // ---------------------------------------------------------------------

    function test_OpenMintIsClosedByDefault() public {
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.OnlyMinter.selector);
        alien.batchMint(alice, 1);
    }

    function test_OpenMintLetsAnyoneMintUpToTheCap() public {
        vm.prank(owner);
        alien.setOpenMint(true);

        vm.prank(alice);
        alien.batchMint(alice, 1);
        assertEq(alien.balanceOf(alice), 1);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.OpenMintCapExceeded.selector, alice, 1));
        alien.batchMint(alice, 1);
    }

    /// @dev The minter can still mint freely while open mint is on: the cap only binds strangers.
    function test_MinterIgnoresTheOpenMintCap() public {
        vm.prank(owner);
        alien.setOpenMint(true);

        vm.prank(minter);
        alien.batchMint(alice, 3);
        assertEq(alien.balanceOf(alice), 3);
    }

}
