// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

struct SetConfigParam {
    uint32 eid;
    uint32 configType;
    bytes config;
}

/// @dev Mirrors LayerZero's UlnConfig. Building the struct here — instead of hand-encoding bytes —
///      guarantees the layout the ULN expects.
struct UlnConfig {
    uint64 confirmations;
    uint8 requiredDVNCount;
    uint8 optionalDVNCount;
    uint8 optionalDVNThreshold;
    address[] requiredDVNs;
    address[] optionalDVNs;
}

interface IMessageLibManagerSet {
    function setConfig(address oapp, address lib, SetConfigParam[] calldata params) external;
}

/// @notice Applies a DVN quorum to an OApp. Cheaper quorums mean cheaper messages.
contract SetLzUln is Script {
    function run() external {
        address endpoint = vm.envAddress("LZ_ENDPOINT");
        address oapp = vm.envAddress("OAPP");
        address lib = vm.envAddress("LIB");
        uint32 eid = uint32(vm.envUint("EID"));
        address dvn = vm.envAddress("DVN");
        uint64 confirmations = uint64(vm.envOr("CONFIRMATIONS", uint256(20)));

        address[] memory required = new address[](1);
        required[0] = dvn;
        address[] memory optional = new address[](0);

        UlnConfig memory cfg = UlnConfig({
            confirmations: confirmations,
            requiredDVNCount: 1,
            optionalDVNCount: 0,
            optionalDVNThreshold: 0,
            requiredDVNs: required,
            optionalDVNs: optional
        });

        SetConfigParam[] memory params = new SetConfigParam[](1);
        params[0] = SetConfigParam(eid, 2, abi.encode(cfg));

        console2.log("oapp ", oapp);
        console2.log("lib  ", lib);
        console2.log("eid  ", eid);
        console2.log("dvn  ", dvn);
        console2.log("conf ", confirmations);

        vm.startBroadcast();
        IMessageLibManagerSet(endpoint).setConfig(oapp, lib, params);
        vm.stopBroadcast();
        console2.log("uln applied");
    }
}
