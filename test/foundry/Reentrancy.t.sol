// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {MissionControl} from "../../src/apechain/MissionControl.sol";
import {RedemptionVault} from "../../src/apechain/RedemptionVault.sol";
import {MockCCIPRouter} from "../../src/mocks/MockCCIPRouter.sol";
import {MockVRNG} from "../../src/mocks/CrossChainMocks.sol";
import {MissionTypes} from "../../src/shared/MissionTypes.sol";

/**
 * @dev A token that fights back: while handing over the payment it calls the controller again,
 *      exactly the way a malicious or upgraded token could.
 */
contract ReentrantToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    address public target;
    bytes public attackData;
    bool public armed;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function arm(address t, bytes calldata data) external {
        target = t;
        attackData = data;
        armed = true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (armed) {
            armed = false;
            (bool ok, bytes memory back) = target.call(attackData);
            if (!ok) {
                assembly {
                    revert(add(back, 0x20), mload(back))
                }
            }
        }
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/**
 * @title ReentrancyTest
 * @notice Proves the guard on the controller actually stops a token from calling back into it.
 */
contract ReentrancyTest is Test {
    uint64 constant ROBINHOOD_SELECTOR = 6180753054346818345;

    MockCCIPRouter router;
    MockVRNG vrng;
    ReentrantToken token;
    RedemptionVault vault;
    MissionControl control;

    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address burnSink = makeAddr("burnSink");

    function setUp() public {
        router = new MockCCIPRouter();
        vrng = new MockVRNG();
        token = new ReentrantToken();
        vault = new RedemptionVault(address(token), owner);

        control = new MissionControl(
            address(router),
            owner,
            ROBINHOOD_SELECTOR,
            address(0), // receiver filled later; these tests never send
            address(token),
            address(0), // no PNINE gate
            address(vrng),
            address(vault),
            burnSink
        );

        vm.startPrank(owner);
        vault.setMissionControl(address(control));
        control.setParams(MissionTypes.ACT_IDENTIFY, 1 ether, true);
        vm.stopPrank();

        token.mint(alice, 100 ether);
        vm.prank(alice);
        token.approve(address(control), type(uint256).max);
    }

    /// @dev The whole point: the payment is the external call, and re-entering from it is refused.
    function test_ReenteringThroughTheTokenIsBlocked() public {
        bytes memory reentry = abi.encodeWithSelector(
            MissionControl.requestActivation.selector,
            MissionTypes.ACT_IDENTIFY,
            uint256(1),
            uint256(0),
            uint8(0),
            uint8(0),
            MissionTypes.ParamTiming.PreAsk
        );
        token.arm(address(control), reentry);

        vm.prank(alice);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        control.requestActivation(MissionTypes.ACT_IDENTIFY, 1, 0, 0, 0, MissionTypes.ParamTiming.PreAsk);
    }

    /// @dev And the guard does not get in the way of a normal call.
    function test_NormalRequestStillWorks() public {
        vm.prank(alice);
        uint256 id = control.requestActivation(MissionTypes.ACT_IDENTIFY, 1, 0, 0, 0, MissionTypes.ParamTiming.PreAsk);
        assertGt(id, 0, "request id");

        (MissionControl.Status status,,,,,,,,,) = control.pendingByRequest(id);
        assertEq(uint8(status), uint8(MissionControl.Status.AwaitingEntropy), "pending");
        assertEq(token.balanceOf(burnSink), 1 ether, "burned");
    }
}
