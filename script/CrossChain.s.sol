// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {MissionTypes} from "../contracts/shared/MissionTypes.sol";

interface IOre {
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

interface IControl {
    function quote(uint8 activationId) external view returns (uint256 price, uint256 nativeFee);
    function activate(uint8 activationId, uint256 alienId, uint256 protagonistId, uint8 categoryId, uint8 slot, MissionTypes.ParamTiming timing)
        external
        payable
        returns (bytes32);
}

interface IEndpointNonce {
    function outboundNonce(address sender, uint32 dstEid, bytes32 receiver)
        external
        view
        returns (uint64);
}

/**
 * @title CrossChain
 * @notice Sends one Feed from ApeChain and prints the guid it will have on the other side.
 *
 * @dev The guid is computed, not parsed out of the logs: the endpoint derives it from the outbound
 *      nonce, so reading the nonce first is enough. That removes the receipt scraping the shell
 *      version needed.
 *
 *        make crosschain ALIEN_ID=13
 */
contract CrossChain is Deployment {
    function run() external {
        Config memory c = load();
        console2.log("broadcasting to", c.ape.rpc);
        vm.createSelectFork(c.ape.rpc);

        uint256 alienId = vm.envUint("ALIEN_ID");
        uint8 category = uint8(vm.envOr("CATEGORY_ID", uint256(0)));
        uint8 slot = uint8(vm.envOr("SLOT", uint256(0)));

        IControl control = IControl(c.ape.control);
        IOre ore = IOre(c.ape.ore);

        (uint256 price, uint256 fee) = control.quote(6);
        uint256 balance = ore.balanceOf(msg.sender);
        require(balance >= price, "not enough ORE for the activation");
        require(msg.sender.balance >= fee, "not enough APE for the bridge fee");

        uint64 nonce = IEndpointNonce(c.ape.endpoint).outboundNonce(
            c.ape.control, c.rob.eid, bytes32(uint256(uint160(c.rob.receiver)))
        ) + 1;

        bytes32 guid = keccak256(
            abi.encodePacked(
                nonce, c.ape.eid, bytes32(uint256(uint160(c.ape.control))), c.rob.eid, bytes32(uint256(uint160(c.rob.receiver)))
            )
        );

        console2.log("feed price", price);
        console2.log("bridge fee", fee);
        console2.log("next nonce", nonce);
        console2.log("guid");
        console2.logBytes32(guid);

        vm.startBroadcast();
        if (ore.allowance(msg.sender, c.ape.control) < price) {
            console2.log("approving ORE");
            ore.approve(c.ape.control, type(uint256).max);
        }
        bytes32 sent = control.activate{value: fee}(6, alienId, 0, category, slot, MissionTypes.ParamTiming.PreAsk);
        vm.stopBroadcast();

        require(sent == guid, "guid mismatch -- the computed one is wrong");
        console2.log("sent. watch it at");
        console2.log("https://scan.layerzero.network/message/");
        console2.logBytes32(sent);
    }
}
