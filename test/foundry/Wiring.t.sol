// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";
import {LocalMissionSimulator} from "../../contracts/mocks/LocalMissionSimulator.sol";

/**
 * @notice The collection talks to other contracts by address. A valid contract at the wrong
 *         address is silent: it takes the call and does nothing useful. These tests pin the
 *         identity check on the two setters that matter.
 */
contract WiringTest is BaseTest {
    function test_RejectsSimulatorAsReceiver() public {
        LocalMissionSimulator sim = new LocalMissionSimulator(address(alien));
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.WrongMissionReceiver.selector, address(sim)));
        alien.setMissionReceiver(address(sim));
    }

    function test_RejectsSimulatorAsDispatcher() public {
        LocalMissionSimulator sim = new LocalMissionSimulator(address(alien));
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(NemesisAlien.WrongRedemptionDispatcher.selector, address(sim)));
        alien.setRedemptionDispatcher(address(sim));
    }

    function test_RejectsEOA() public {
        address eoa = makeAddr("someone");
        vm.startPrank(owner);
        vm.expectRevert(NemesisAlien.ZeroAddress.selector);
        alien.setMissionReceiver(eoa);
        vm.expectRevert(NemesisAlien.ZeroAddress.selector);
        alien.setRedemptionDispatcher(eoa);
        vm.stopPrank();
    }

    function test_AcceptsTheRealReceiver() public {
        vm.startPrank(owner);
        alien.setMissionReceiver(address(receiver));
        alien.setRedemptionDispatcher(address(receiver));
        vm.stopPrank();

        assertEq(alien.missionReceiver(), address(receiver));
        assertEq(address(alien.redemptionDispatcher()), address(receiver));
    }
}
