// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";
import {MockERC20} from "../../contracts/mocks/InventoryMocks.sol";

/**
 * @title ApeMintTest
 * @notice The ERC-20 paid mint: ApeCoin on Robinhood buys Aliens straight from the collection.
 */
contract ApeMintTest is BaseTest {
    MockERC20 internal ape;
    uint256 internal constant PRICE = 5 ether;

    function setUp() public override {
        super.setUp();
        ape = new MockERC20();
        vm.prank(owner);
        alien.setApeMint(address(ape), PRICE, owner);
    }

    function _fund(address who, uint256 amount) internal {
        ape.mint(who, amount);
        vm.prank(who);
        ape.approve(address(alien), amount);
    }

    function test_MintWithApeMintsAndPays() public {
        _fund(alice, 15 ether);

        vm.prank(alice);
        alien.mintWithApe(3);

        assertEq(alien.totalMinted(), 3);
        assertEq(alien.ownerOf(1), alice);
        assertEq(ape.balanceOf(owner), 15 ether);
    }

    function test_MintWithApeNeedsApproval() public {
        ape.mint(alice, 5 ether);
        vm.prank(alice);
        vm.expectRevert();
        alien.mintWithApe(1);
    }

    function test_MintWithApeClosedWhenPriceIsZero() public {
        _fund(alice, 5 ether);
        vm.prank(owner);
        alien.setApeMint(address(ape), 0, owner);

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.ApeMintClosed.selector);
        alien.mintWithApe(1);
    }

    function test_MintWithApeRespectsBatchLimit() public {
        _fund(alice, 1000 ether);
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.BatchTooLarge.selector);
        alien.mintWithApe(51);
    }

    function test_MintWithApeRespectsSupply() public {
        _fund(alice, 1000 ether);
        vm.startPrank(minter);
        for (uint256 i = 0; i < 99; i++) alien.batchMint(bob, 50); // 4950
        alien.batchMint(bob, 49); // 4999
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MaxSupplyExceeded.selector);
        alien.mintWithApe(2);
    }

    function test_MintWithApeIsIndependentOfFreeOpenMint() public {
        // openMint is false by default: the paid path still works and uses no free allowance.
        _fund(alice, 5 ether);
        vm.prank(alice);
        alien.mintWithApe(1);
        assertEq(alien.openMinted(alice), 0);
        assertEq(alien.ownerOf(1), alice);
    }

    function test_OnlyOwnerConfiguresApeMint() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.setApeMint(address(ape), 1, alice);
    }

    function test_MintWithApeRejectsZeroQty() public {
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.EmptyBatch.selector);
        alien.mintWithApe(0);
    }
}

contract EthMintTest is BaseTest {
    uint256 internal constant ETH_PRICE = 0.01 ether;

    function setUp() public override {
        super.setUp();
        vm.prank(owner);
        alien.setEthMint(ETH_PRICE, owner);
    }

    function test_MintWithEthMintsAndPays() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        alien.mintWithEth{value: 3 * ETH_PRICE}(3);

        assertEq(alien.totalMinted(), 3);
        assertEq(alien.ownerOf(1), alice);
        assertEq(owner.balance, 3 * ETH_PRICE);
    }

    function test_MintWithEthNeedsExactValue() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.WrongValue.selector, ETH_PRICE, ETH_PRICE - 1));
        alien.mintWithEth{value: ETH_PRICE - 1}(1);
    }

    function test_MintWithEthClosedWhenPriceIsZero() public {
        vm.prank(owner);
        alien.setEthMint(0, owner);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.EthMintClosed.selector);
        alien.mintWithEth{value: ETH_PRICE}(1);
    }

    function test_MintWithEthRespectsSupplyAndBatch() public {
        vm.deal(alice, 100 ether);
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.BatchTooLarge.selector);
        alien.mintWithEth{value: 51 * ETH_PRICE}(51);
    }

    function test_OnlyOwnerConfiguresEthMint() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.setEthMint(1, alice);
    }
}
