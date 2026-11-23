// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;
import {Test} from "forge-std/Test.sol";
import {MockGEM} from "../../contracts/mocks/CrossChainMocks.sol";
contract ZeroSinkTest is Test {
    function test_TransferToZeroReverts() public {
        MockGEM gem = new MockGEM();
        gem.mint(address(this), 1 ether);
        vm.expectRevert();
        gem.transfer(address(0), 1 ether);
    }
    function test_TransferToDeadWorks() public {
        MockGEM gem = new MockGEM();
        gem.mint(address(this), 1 ether);
        assertTrue(gem.transfer(address(0xdEaD), 1 ether));
        assertEq(gem.balanceOf(address(0xdEaD)), 1 ether);
    }
}
