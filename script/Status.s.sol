// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface IEndpointCfg {
    function getConfig(address oapp, address lib, uint32 eid, uint32 configType)
        external
        view
        returns (bytes memory);
    function getSendLibrary(address sender, uint32 dstEid) external view returns (address);
}

interface IControlQuote {
    function quote(uint8 activationId) external view returns (uint256 price, uint256 nativeFee);
}

/// @dev Mirrors LayerZero's ULN config, so the quorum is printed instead of guessed.
struct UlnConfig {
    uint64 confirmations;
    uint8 requiredDVNCount;
    uint8 optionalDVNCount;
    uint8 optionalDVNThreshold;
    address[] requiredDVNs;
    address[] optionalDVNs;
}

/**
 * @title Status
 * @notice Prints the LayerZero configuration actually in force in both directions, plus what one
 *         message costs. Read only, safe to run any time.
 *
 * @dev The DVN set is the most confusing part of a live lane: it is per OApp, per direction, per
 *      library, and each endpoint answers with a different shape.
 *
 *        forge script script/Status.s.sol
 */
contract Status is Deployment {
    function run() external {
        Config memory c = load();
        string memory only = vm.envOr("CHAIN", string("all"));

        if (keccak256(bytes(only)) != keccak256(bytes("robinhood"))) {
            vm.createSelectFork(c.ape.rpc);
            console2.log("");
            console2.log("=== apechain", c.ape.chainId);
            console2.log("    dst eid", c.rob.eid);
            _oapp(c.ape.endpoint, c.ape.control, c.rob.eid);
            (uint256 price, uint256 fee) = IControlQuote(c.ape.control).quote(6);
            console2.log("  feed price", price);
            console2.log("  bridge fee", fee);
        }

        if (keccak256(bytes(only)) != keccak256(bytes("apechain"))) {
            vm.createSelectFork(c.rob.rpc);
            console2.log("");
            console2.log("=== robinhood", c.rob.chainId);
            console2.log("    dst eid", c.ape.eid);
            _oapp(c.rob.endpoint, c.rob.receiver, c.ape.eid);
        }
    }

    function _oapp(address endpoint, address oapp, uint32 dstEid) internal view {
        address sendLib = IEndpointCfg(endpoint).getSendLibrary(oapp, dstEid);
        console2.log("  oapp   ", oapp);
        console2.log("  sendLib", sendLib);
        if (sendLib == address(0)) {
            console2.log("  NO SEND LIBRARY CONFIGURED");
            return;
        }
        _executor(endpoint, oapp, sendLib, dstEid);
        _quorum(endpoint, oapp, sendLib, dstEid);
    }

    function _executor(address endpoint, address oapp, address lib, uint32 eid) internal view {
        bytes memory raw = IEndpointCfg(endpoint).getConfig(oapp, lib, eid, 1);
        if (raw.length < 64) {
            console2.log("  executor NOT SET");
            return;
        }
        (uint32 maxSize, address exec) = abi.decode(raw, (uint32, address));
        console2.log("  maxSize ", maxSize);
        console2.log("  executor", exec);
    }

    function _quorum(address endpoint, address oapp, address lib, uint32 eid) internal view {
        bytes memory raw = IEndpointCfg(endpoint).getConfig(oapp, lib, eid, 2);
        if (raw.length < 32) {
            console2.log("  dvns NOT SET");
            return;
        }
        UlnConfig memory cfg = abi.decode(raw, (UlnConfig));
        console2.log("  confirmations", cfg.confirmations);
        console2.log("  requiredDVNs ", cfg.requiredDVNCount);
        for (uint256 i = 0; i < cfg.requiredDVNs.length; i++) {
            console2.log("   dvn", cfg.requiredDVNs[i]);
        }
    }
}
