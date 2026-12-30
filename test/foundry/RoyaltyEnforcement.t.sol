// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {NemesisAlien} from "../../src/robinhood/NemesisAlien.sol";
import {AlienData} from "../../src/robinhood/AlienData.sol";
import {AlienRenderer} from "../../src/robinhood/AlienRenderer.sol";
import {MockERC721CValidator} from "../../src/mocks/MockERC721CValidator.sol";
import {ICreatorToken, ICreatorTokenLegacy} from "../../src/interfaces/ITransferValidator.sol";

/**
 * @title RoyaltyEnforcementTest
 * @dev Exercises the ERC-721-C surface the way a marketplace hits it.
 *
 *      Level numbers are the real ones (0..9, max 9). See MockERC721CValidator for the table and
 *      for the two places where the mock deliberately diverges from the deployed validator.
 */
contract RoyaltyEnforcementTest is Test {
    NemesisAlien internal alien;
    AlienData internal data;
    AlienRenderer internal renderer;
    MockERC721CValidator internal validator;

    address internal owner = makeAddr("owner");
    address internal minter = makeAddr("minter");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal marketplace = makeAddr("marketplace");

    function setUp() public {
        data = new AlienData(owner);
        renderer = new AlienRenderer(address(data), "Alien Nemesis");
        validator = new MockERC721CValidator();

        // Registry / proxy / impl only need to be non-zero here: these tests never touch ERC-6551.
        alien = new NemesisAlien(
            owner,
            1_000,
            owner,
            500,
            address(validator),
            address(0x1000),
            address(0x2000),
            address(0x3000),
            bytes32(0)
        );

        vm.startPrank(owner);
        alien.setAlienData(address(data));
        alien.setRenderer(address(renderer));
        alien.setMinter(minter, true);
        vm.stopPrank();

        vm.prank(minter);
        alien.batchMint(alice, 3);
    }

    // ---------------------------------------------------------------------
    // Discovery
    // ---------------------------------------------------------------------

    function test_MarketplaceCanDiscoverValidator() public view {
        assertEq(alien.getTransferValidator(), address(validator));
    }

    function test_DeclaresCreatorTokenInterface() public view {
        assertTrue(alien.supportsInterface(type(ICreatorToken).interfaceId));
        assertTrue(alien.supportsInterface(type(ICreatorTokenLegacy).interfaceId));
        // the ids Limit Break's ERC721C advertises (computed, pinned here)
        assertEq(type(ICreatorToken).interfaceId, bytes4(0xad0d7f6c));
        assertEq(type(ICreatorTokenLegacy).interfaceId, bytes4(0xa07d229a));
        assertFalse(alien.supportsInterface(bytes4(0xffffffff)));
    }

    function test_GetTransferValidationFunction() public view {
        (bytes4 sig, bool isView) = alien.getTransferValidationFunction();
        assertEq(sig, bytes4(0xcaee23ea)); // validateTransfer(address,address,address,uint256)
        assertTrue(isView);
    }

    function test_RoyaltyInfoIsErc2981() public view {
        (address receiver, uint256 amount) = alien.royaltyInfo(1, 1 ether);
        assertEq(receiver, owner);
        assertEq(amount, 0.05 ether); // 500 bps
    }

    // ---------------------------------------------------------------------
    // Levels
    // ---------------------------------------------------------------------

    /// @dev Level 0 is the storage default. In this mock it applies no policy (the deployed
    ///      validator applies the operator whitelist here, with approved operators still passing).
    function test_DefaultLevelAllowsTransfers() public {
        assertEq(validator.securityLevelOfCollection(address(alien)), 0);

        vm.prank(alice);
        alien.approve(marketplace, 1);
        vm.prank(marketplace);
        alien.transferFrom(alice, bob, 1);

        assertEq(alien.ownerOf(1), bob);
    }

    /// @dev Level 1 is the explicitly permissive level.
    function test_LevelOneAllowsTransfers() public {
        _setLevel(1);

        vm.prank(alice);
        alien.approve(marketplace, 2);
        vm.prank(marketplace);
        alien.transferFrom(alice, bob, 2);

        assertEq(alien.ownerOf(2), bob);
    }

    /// @dev Level 3: operator whitelist with the owner carve-out intact.
    function test_LevelThreeBlocksUnlistedOperator() public {
        _setLevel(3);

        vm.prank(alice);
        alien.approve(marketplace, 3);

        vm.prank(marketplace);
        vm.expectRevert(abi.encodeWithSelector(MockERC721CValidator.TransferNotAllowed.selector, marketplace));
        alien.transferFrom(alice, bob, 3);
    }

    function test_LevelThreeAllowsListedOperator() public {
        uint120 listId = _createList(marketplace);
        _setLevel(3);
        _applyList(listId);

        vm.prank(alice);
        alien.approve(marketplace, 3);
        vm.prank(marketplace);
        alien.transferFrom(alice, bob, 3);

        assertEq(alien.ownerOf(3), bob);
    }

    function test_LevelThreeStillLetsOwnerMove() public {
        _setLevel(3);

        vm.prank(alice);
        alien.transferFrom(alice, bob, 1);
        assertEq(alien.ownerOf(1), bob);
    }

    /// @dev Level 2 is a blacklist: unlisted callers pass, listed ones do not.
    function test_LevelTwoBlacklistsOperator() public {
        uint120 listId = validator.createList("Blocked");
        address[] memory accounts = new address[](1);
        accounts[0] = marketplace;
        validator.addAccountsToBlacklist(listId, accounts);

        _setLevel(2);
        _applyList(listId);

        vm.prank(alice);
        alien.approve(marketplace, 3);

        vm.prank(marketplace);
        vm.expectRevert(abi.encodeWithSelector(MockERC721CValidator.OperatorBlacklisted.selector, marketplace));
        alien.transferFrom(alice, bob, 3);
    }

    /// @dev Level 9 is soulbound: no transfer can succeed, not even by the owner.
    function test_LevelNineIsSoulbound() public {
        _setLevel(9);

        vm.prank(alice);
        vm.expectRevert(MockERC721CValidator.TokenIsSoulbound.selector);
        alien.transferFrom(alice, bob, 1);
    }

    /// @dev Levels 5..8 constrain the receiver: no contract may hold the token.
    function test_LevelFiveRejectsContractReceiver() public {
        uint120 listId = _createList(marketplace);
        _setLevel(5);
        _applyList(listId);

        vm.prank(alice);
        alien.approve(marketplace, 3);

        vm.prank(marketplace);
        vm.expectRevert(abi.encodeWithSelector(MockERC721CValidator.ReceiverMustHaveNoCode.selector, address(validator)));
        alien.transferFrom(alice, address(validator), 3);
    }

    function test_LevelAboveNineReverts() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.InvalidSecurityLevel.selector, 10));
        alien.setTransferSecurityLevel(10);
    }

    // ---------------------------------------------------------------------
    // The collection configuring itself
    // ---------------------------------------------------------------------

    function test_CollectionSetsItsOwnSecurityLevel() public {
        _setLevel(3);
        assertEq(validator.securityLevelOfCollection(address(alien)), 3);

        vm.prank(alice);
        alien.approve(marketplace, 3);
        vm.prank(marketplace);
        vm.expectRevert(abi.encodeWithSelector(MockERC721CValidator.TransferNotAllowed.selector, marketplace));
        alien.transferFrom(alice, bob, 3);
    }

    function test_CollectionAppliesItsOwnList() public {
        uint120 listId = _createList(marketplace);
        _setLevel(3);
        _applyList(listId);

        assertEq(validator.collectionList(address(alien)), listId);

        vm.prank(alice);
        alien.approve(marketplace, 3);
        vm.prank(marketplace);
        alien.transferFrom(alice, bob, 3);
        assertEq(alien.ownerOf(3), bob);
    }

    function test_ConfiguringRequiresAValidator() public {
        vm.startPrank(owner);
        alien.setTransferValidator(address(0));
        vm.expectRevert(NemesisAlien.ValidatorUnset.selector);
        alien.setTransferSecurityLevel(3);
        vm.stopPrank();
    }

    function test_OnlyOwnerConfigures() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.setTransferSecurityLevel(3);
    }

    /// @dev `address(0)` is a supported state: no validator, every transfer passes.
    function test_ZeroValidatorAllowsEverything() public {
        vm.prank(owner);
        alien.setTransferValidator(address(0));
        assertEq(alien.getTransferValidator(), address(0));

        vm.prank(alice);
        alien.approve(marketplace, 1);
        vm.prank(marketplace);
        alien.transferFrom(alice, bob, 1);
        assertEq(alien.ownerOf(1), bob);
    }

    // ---------------------------------------------------------------------
    // Mints bypass the validator
    // ---------------------------------------------------------------------

    function test_MintSkipsValidator() public {
        _setLevel(3);

        vm.prank(minter);
        alien.batchMint(bob, 2); // caller is the minter, not the recipient
        assertEq(alien.ownerOf(4), bob);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _setLevel(uint8 level) internal {
        vm.prank(owner);
        alien.setTransferSecurityLevel(level);
    }

    function _createList(address account) internal returns (uint120 listId) {
        listId = validator.createList("Nemesis Marketplaces");
        address[] memory accounts = new address[](1);
        accounts[0] = account;
        validator.addAccountsToWhitelist(listId, accounts);
    }

    function _applyList(uint120 listId) internal {
        vm.prank(owner);
        alien.applyOperatorList(listId);
    }
}
