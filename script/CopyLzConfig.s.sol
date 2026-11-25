// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

struct SetConfigParam {
    uint32 eid;
    uint32 configType;
    bytes config;
}

interface IMessageLibManagerCfg {
    function getConfig(address oapp, address lib, uint32 eid, uint32 configType)
        external
        view
        returns (bytes memory);
    function setConfig(address oapp, address lib, SetConfigParam[] calldata params) external;
}

/**
 * @title CopyLzConfig
 * @notice Copies the LayerZero executor and ULN configuration from a live OApp to ours.
 *
 * @dev LayerZero requires every OApp to declare its DVN set and executor per pathway. That step is
 *      not part of `forge script` deployment, and without it `quote()` reverts with
 *      "Please set your OApp's DVNs and/or Executor".
 *
 *      Rather than inventing addresses, this reads the config of an OApp that already operates the
 *      same pathway — for ApeChain <-> Robinhood that is the ApeCoin OFT — and applies it verbatim.
 *      The delegate (the owner) must be the caller.
 */
contract CopyLzConfig is Script {
    function run() external {
        address endpoint = vm.envAddress("LZ_ENDPOINT");
        address refOapp = vm.envAddress("REF_OAPP");
        address oapp = vm.envAddress("OAPP");
        address lib = vm.envAddress("LIB");
        uint32 eid = uint32(vm.envUint("EID"));
        bool wantExecutor = vm.envOr("COPY_EXECUTOR", true);
        bool wantUln = vm.envOr("COPY_ULN", true);

        IMessageLibManagerCfg mgr = IMessageLibManagerCfg(endpoint);

        uint256 count = (wantExecutor ? 1 : 0) + (wantUln ? 1 : 0);
        SetConfigParam[] memory params = new SetConfigParam[](count);
        uint256 i;

        if (wantExecutor) {
            params[i++] = SetConfigParam(eid, 1, mgr.getConfig(refOapp, lib, eid, 1));
        }
        if (wantUln) {
            params[i++] = SetConfigParam(eid, 2, mgr.getConfig(refOapp, lib, eid, 2));
        }

        console2.log("endpoint ", endpoint);
        console2.log("reference", refOapp);
        console2.log("oapp     ", oapp);
        console2.log("lib      ", lib);
        console2.log("eid      ", eid);
        console2.log("configs  ", count);

        vm.startBroadcast();
        mgr.setConfig(oapp, lib, params);
        vm.stopBroadcast();

        console2.log("done");
    }
}
