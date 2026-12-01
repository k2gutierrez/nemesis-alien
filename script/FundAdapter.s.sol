// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface IFundable {
    function fund() external payable;
    function fee() external view returns (uint256);
}

/**
 * @title FundAdapter
 * @notice Puts APE on the vRNG adapter, which pays the provider per roll.
 *
 * @dev `requestActivation` is not payable — the LayerZero fee is only known at dispatch — so the
 *      roll fee cannot come from the caller and has to sit on the adapter beforehand.
 *
 *        make fund-adapter AMOUNT=2ether
 */
contract FundAdapter is Deployment {
    function run() external {
        Config memory c = load();
        require(keccak256(bytes(c.ape.vrngKind)) == keccak256("native"), "the adapter is not wired");
        vm.createSelectFork(c.ape.rpc);

        uint256 amount = vm.envUint("AMOUNT");
        IFundable adapter = IFundable(c.ape.vrng);
        uint256 perRoll = adapter.fee();

        console2.log("adapter", c.ape.vrng);
        console2.log("per roll", perRoll);
        console2.log("funding", amount);
        console2.log("rolls covered", perRoll == 0 ? 0 : amount / perRoll);

        vm.startBroadcast();
        adapter.fund{ value: amount }();
        vm.stopBroadcast();
        console2.log("funded");
    }
}
