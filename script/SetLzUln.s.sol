// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

struct SetConfigParam {
    uint32 eid;
    uint32 configType;
    bytes config;
}

interface IMessageLibManagerSet {
    function setConfig(address oapp, address lib, SetConfigParam[] calldata params) external;
}

/// @notice Applies a hand-built ULN config (DVN set) to an OApp. Used to pick a cheaper DVN quorum.
contract SetLzUln is Script {
    function run() external {
        address endpoint = vm.envAddress("LZ_ENDPOINT");
        address oapp = vm.envAddress("OAPP");
        address lib = vm.envAddress("LIB");
        uint32 eid = uint32(vm.envUint("EID"));
        bytes memory config = vm.envBytes("ULN_CONFIG");

        SetConfigParam[] memory params = new SetConfigParam[](1);
        params[0] = SetConfigParam(eid, 2, config);

        console2.log("oapp ", oapp);
        console2.log("lib  ", lib);
        console2.log("eid  ", eid);

        vm.startBroadcast();
        IMessageLibManagerSet(endpoint).setConfig(oapp, lib, params);
        vm.stopBroadcast();
        console2.log("uln applied");
    }
}
