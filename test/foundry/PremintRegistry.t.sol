// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {PremintRegistry} from "../../contracts/apechain/PremintRegistry.sol";
import {IGEM} from "../../contracts/interfaces/IGEM.sol";
import {MockGEM} from "../../contracts/mocks/CrossChainMocks.sol";

/**
 * @title PremintRegistryTest
 * @notice ApeChain half of the premint: burn GEM -> an address joins the list the owner mirrors
 *         to Robinhood's NemesisAlien whitelist.
 */
contract PremintRegistryTest is Test {
    MockGEM internal gem;
    PremintRegistry internal registry;

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal sink = makeAddr("sink");

    uint256 internal constant FEE = 1000 ether;

    function setUp() public {
        gem = new MockGEM();
        registry = new PremintRegistry(IGEM(address(gem)), sink, FEE, owner);
    }

    function _fund(address who, uint256 amount) internal {
        gem.mint(who, amount);
        vm.prank(who);
        gem.approve(address(registry), amount);
    }

    function _open() internal {
        vm.prank(owner);
        registry.setOpen(true);
    }

    function test_RegistrationIsClosedByDefault() public {
        vm.prank(alice);
        vm.expectRevert(PremintRegistry.RegistrationClosed.selector);
        registry.register();
    }

    function test_RegisterBurnsAndLists() public {
        _open();
        _fund(alice, FEE);

        vm.prank(alice);
        registry.register();

        assertTrue(registry.isMember(alice));
        assertEq(registry.memberCount(), 1);
        assertEq(registry.memberAt(0), alice);
        assertEq(gem.balanceOf(sink), FEE);
        assertEq(gem.balanceOf(alice), 0);
    }

    function test_AlreadyRegisteredReverts() public {
        _open();
        _fund(alice, 2 * FEE);

        vm.prank(alice);
        registry.register();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PremintRegistry.AlreadyRegistered.selector, alice));
        registry.register();
    }

    function test_InsufficientBalance() public {
        _open();
        _fund(alice, FEE - 1);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(PremintRegistry.InsufficientBalance.selector, FEE - 1, FEE));
        registry.register();
    }

    function test_OnlyOwnerSetsThePrice() public {
        vm.prank(alice);
        vm.expectRevert();
        registry.setBurnAmount(1);

        vm.prank(owner);
        registry.setBurnAmount(50 ether);
        assertEq(registry.burnAmount(), 50 ether);
    }

    function test_ZeroBurnAmountReverts() public {
        vm.prank(owner);
        vm.expectRevert(PremintRegistry.ZeroAmount.selector);
        registry.setBurnAmount(0);
    }

    function test_RemoveWithSwapAndPop() public {
        _open();
        _fund(alice, FEE);
        _fund(bob, FEE);

        vm.prank(alice);
        registry.register();
        vm.prank(bob);
        registry.register();

        vm.prank(owner);
        registry.remove(alice);

        assertFalse(registry.isMember(alice));
        assertEq(registry.memberCount(), 1);
        assertEq(registry.memberAt(0), bob);
    }

    function test_RemovedAddressCanRegisterAgain() public {
        _open();
        _fund(alice, 2 * FEE);

        vm.prank(alice);
        registry.register();
        vm.prank(owner);
        registry.remove(alice);
        vm.prank(alice);
        registry.register();

        assertTrue(registry.isMember(alice));
        assertEq(gem.balanceOf(sink), 2 * FEE);
    }

    function test_MembersPage() public {
        _open();
        address carol = makeAddr("carol");
        _fund(alice, FEE);
        _fund(bob, FEE);
        _fund(carol, FEE);
        vm.prank(alice);
        registry.register();
        vm.prank(bob);
        registry.register();
        vm.prank(carol);
        registry.register();

        address[] memory page = registry.membersFrom(1, 1);
        assertEq(page.length, 1);
        assertEq(page[0], bob);
        assertEq(registry.membersFrom(2, 10).length, 1);
        assertEq(registry.membersFrom(5, 10).length, 0);
        assertEq(registry.members().length, 3);
    }

    function test_ConstructorRejectsZeroSink() public {
        vm.expectRevert(PremintRegistry.ZeroAddress.selector);
        new PremintRegistry(IGEM(address(gem)), address(0), FEE, owner);
    }

    function test_OpenIsOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        registry.setOpen(true);
    }
}
