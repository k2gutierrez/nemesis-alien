// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {NemesisAlien} from "../../src/robinhood/NemesisAlien.sol";
import {MockERC20} from "../../src/mocks/InventoryMocks.sol";

/**
 * @title MintControlsTest
 * @notice The owner's mint levers: the global mintPaused switch and the per-wallet caps on the
 *         paid mints.
 */
contract MintControlsTest is BaseTest {
    MockERC20 internal ape;
    uint256 internal constant APE_PRICE = 1 ether;
    uint256 internal constant ETH_PRICE = 0.01 ether;

    function setUp() public override {
        super.setUp();
        ape = new MockERC20();

        vm.startPrank(owner);
        alien.setApeMint(address(ape), APE_PRICE, owner);
        alien.setEthMint(ETH_PRICE, owner);
        alien.setWhitelistMintOpen(true);
        alien.addWhitelist(_one(alice));
        alien.setWhitelistMintCap(2);
        alien.setOpenMint(true);
        alien.setOpenMintCap(2);
        alien.setMintPaused(true);
        vm.stopPrank();

        ape.mint(alice, 10 ether);
        vm.prank(alice);
        ape.approve(address(alien), type(uint256).max);
        vm.deal(alice, 1 ether);
    }

    function _one(address a) internal pure returns (address[] memory arr) {
        arr = new address[](1);
        arr[0] = a;
    }

    function _closedAttestation() internal view returns (NemesisAlien.Attestation memory) {
        return NemesisAlien.Attestation({
            to: alice,
            tokenIds: new uint256[](0),
            nonce: bytes32(uint256(1)),
            expiry: uint64(block.timestamp + 1),
            signature: ""
        });
    }

    // ---------------------------------------------------------------------
    // Global pause
    // ---------------------------------------------------------------------

    function test_PauseBlocksEveryMintPath() public {
        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MintPaused.selector);
        alien.batchMint(alice, 1); // openMint path

        vm.prank(minter);
        vm.expectRevert(NemesisAlien.MintPaused.selector);
        alien.batchMint(alice, 1); // minter path

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MintPaused.selector);
        alien.mintWhitelist(1);

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MintPaused.selector);
        alien.mintWithApe(1);

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MintPaused.selector);
        alien.mintWithEth{value: ETH_PRICE}(1);

        vm.prank(alice);
        vm.expectRevert(NemesisAlien.MintPaused.selector);
        alien.batchMintWithAttestation(_closedAttestation());

        assertEq(alien.totalMinted(), 0);
    }

    function test_UnpauseRestoresMinting() public {
        vm.prank(owner);
        alien.setMintPaused(false);

        vm.prank(alice);
        alien.mintWithEth{value: ETH_PRICE}(1);

        assertEq(alien.totalMinted(), 1);
        assertEq(alien.ownerOf(1), alice);
    }

    function test_OnlyOwnerSetsMintPaused() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.setMintPaused(false);
    }

    // ---------------------------------------------------------------------
    // Per-wallet caps on the paid mints
    // ---------------------------------------------------------------------

    function test_ApeMintCapCountsPerWallet() public {
        vm.startPrank(owner);
        alien.setMintPaused(false);
        alien.setApeMintCap(2);
        vm.stopPrank();

        vm.prank(alice);
        alien.mintWithApe(2);
        assertEq(alien.apeMinted(alice), 2);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.ApeMintCapExceeded.selector, alice, 2));
        alien.mintWithApe(1);

        // the cap is per wallet: bob has his own allowance
        ape.mint(bob, 5 ether);
        vm.prank(bob);
        ape.approve(address(alien), type(uint256).max);
        vm.prank(bob);
        alien.mintWithApe(2);
        assertEq(alien.apeMinted(bob), 2);
    }

    function test_ApeMintCapZeroIsUnlimited() public {
        vm.prank(owner);
        alien.setMintPaused(false);
        // apeMintCap defaults to 0 = unlimited
        vm.prank(alice);
        alien.mintWithApe(3);
        assertEq(alien.totalMinted(), 3);
    }

    function test_EthMintCapCountsPerWallet() public {
        vm.startPrank(owner);
        alien.setMintPaused(false);
        alien.setEthMintCap(1);
        vm.stopPrank();

        vm.prank(alice);
        alien.mintWithEth{value: ETH_PRICE}(1);
        assertEq(alien.ethMinted(alice), 1);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.EthMintCapExceeded.selector, alice, 1));
        alien.mintWithEth{value: ETH_PRICE}(1);
    }

    function test_FailedMintDoesNotConsumeTheCap() public {
        vm.startPrank(owner);
        alien.setMintPaused(false);
        alien.setEthMintCap(1);
        vm.stopPrank();

        // wrong value reverts; the ethMinted increment is rolled back with the transaction
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.WrongValue.selector, ETH_PRICE, ETH_PRICE - 1));
        alien.mintWithEth{value: ETH_PRICE - 1}(1);
        assertEq(alien.ethMinted(alice), 0);

        vm.prank(alice);
        alien.mintWithEth{value: ETH_PRICE}(1);
        assertEq(alien.ethMinted(alice), 1);
    }

    function test_OnlyOwnerSetsPaidMintCaps() public {
        vm.prank(alice);
        vm.expectRevert();
        alien.setApeMintCap(1);

        vm.prank(alice);
        vm.expectRevert();
        alien.setEthMintCap(1);
    }
}

/**
 * @title EmptyWhitelistTest
 * @notice Opening the whitelist phase with no addresses on the list lets nobody in.
 */
contract EmptyWhitelistTest is BaseTest {
    function setUp() public override {
        super.setUp();
        vm.prank(owner);
        alien.setWhitelistMintOpen(true); // open, but nobody was added
    }

    function test_EmptyWhitelistLetsNobodyMint() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.NotWhitelisted.selector, alice));
        alien.mintWhitelist(1);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.NotWhitelisted.selector, bob));
        alien.mintWhitelist(1);

        assertEq(alien.totalMinted(), 0);
    }
}
