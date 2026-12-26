// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";

/**
 * @title WhitelistTest
 * @notice The Robinhood side of the premint: an owner-managed address[] list and its free mint.
 *         The ApeChain burn-GEM registry that feeds the list is a later piece.
 */
contract WhitelistTest is BaseTest {
    function _open(address[] memory accounts) internal {
        vm.startPrank(owner);
        alien.addWhitelist(accounts);
        alien.setWhitelistMintOpen(true);
        alien.setWhitelistMintCap(2);
        vm.stopPrank();
    }

    function _one(address a) internal pure returns (address[] memory a_) {
        a_ = new address[](1);
        a_[0] = a;
    }

    function test_OnlyOwnerManagesTheList() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.addWhitelist(_one(alice));

        vm.prank(alice);
        vm.expectRevert();
        alien.setWhitelistMintOpen(true);
    }

    function test_WhitelistedAddressMints() public {
        _open(_one(alice));

        vm.prank(alice);
        alien.mintWhitelist(2);

        assertEq(alien.totalMinted(), 2);
        assertEq(alien.ownerOf(1), alice);
        assertEq(alien.whitelistMinted(alice), 2);
    }

    function test_NonWhitelistedCannotMint() public {
        _open(_one(alice));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.NotWhitelisted.selector, bob));
        alien.mintWhitelist(1);
    }

    function test_ClosedWhitelistMintReverts() public {
        vm.startPrank(owner);
        alien.addWhitelist(_one(alice));
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.WhitelistMintClosed.selector);
        alien.mintWhitelist(1);
    }

    function test_PerAddressCap() public {
        _open(_one(alice));

        vm.prank(alice);
        alien.mintWhitelist(1);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.WhitelistCapExceeded.selector, alice, 2));
        alien.mintWhitelist(2);
    }

    function test_RemoveFromWhitelist() public {
        _open(_one(alice));

        vm.prank(owner);
        alien.removeWhitelist(_one(alice));

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.NotWhitelisted.selector, alice));
        alien.mintWhitelist(1);
    }

    function test_ZeroAddressIsRejected() public {
        address[] memory a = new address[](1);
        vm.prank(owner);
        vm.expectRevert(NemesisAlien.ZeroAddress.selector);
        alien.addWhitelist(a);
    }

    function test_WhitelistMintRespectsSupply() public {
        _open(_one(alice));

        vm.startPrank(minter);
        for (uint256 i = 0; i < 99; i++) alien.batchMint(bob, 50); // 4950
        alien.batchMint(bob, 49); // 4999
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MaxSupplyExceeded.selector);
        alien.mintWhitelist(2);
    }

    function test_WhitelistMintUsesNoFreeOpenAllowance() public {
        _open(_one(alice));

        vm.prank(alice);
        alien.mintWhitelist(2);

        assertEq(alien.openMinted(alice), 0, "the open-mint allowance is separate");
    }
}

// Appended: batch shape used by the ApeChain -> Robinhood sync.
contract WhitelistBatchTest is BaseTest {
    function test_AddWhitelistBatch() public {
        address[] memory a = new address[](2);
        a[0] = alice;
        a[1] = bob;
        vm.prank(owner);
        alien.addWhitelist(a);
        assertTrue(alien.whitelisted(alice));
        assertTrue(alien.whitelisted(bob));
    }

    function test_RemoveWhitelistBatch() public {
        address[] memory a = new address[](2);
        a[0] = alice;
        a[1] = bob;
        vm.startPrank(owner);
        alien.addWhitelist(a);
        alien.removeWhitelist(a);
        vm.stopPrank();
        assertFalse(alien.whitelisted(alice));
        assertFalse(alien.whitelisted(bob));
    }
}
