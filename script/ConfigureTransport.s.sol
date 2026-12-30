// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface ITransportSide {
    function setDefaultRoute(uint8 route) external;
    function setCcipEnabled(bool enabled) external;
    function setRelayerEnabled(bool enabled) external;
    function setRelayer(address relayer) external;
    function setRelayFee(uint256 fee) external;
    function setFeeTreasury(address treasury) external;
    function setDeliveryLimit(uint64 window, uint32 maxDeliveries) external;
}

interface ITransportControl is ITransportSide {
    function setRobinhoodReceiver(address receiver) external;
}

interface ITransportReceiver is ITransportSide {
    function setApechainControl(address control) external;
}

/**
 * @title ConfigureTransport
 * @notice The post-deploy wiring for the CCIP / relayer transport. Replaces the LayerZero `Wire`:
 *         CCIP has no peers or DVN config to copy — what it needs is the counterpart address and
 *         chain selector (the selector is an immutable constructor arg) plus the route flags.
 *
 *         Both chains are forked in one run:
 *           ApeChain  control.setRobinhoodReceiver(robinhood.receiver)
 *           Robinhood receiver.setApechainControl(apechain.control)
 *           both      setDefaultRoute / setCcipEnabled / relayer / relayFee / treasury / cap
 *
 *      Env (all optional, defaults in brackets):
 *        DEFAULT_ROUTE   0 relayer | 1 CCIP   [1]
 *        CCIP_ENABLED                       [true]
 *        RELAYER_ENABLED                    [false]
 *        RELAYER          address           [0 -> skip]
 *        RELAY_FEE        wei               [0]
 *        FEE_TREASURY     address           [0 -> skip]
 *        DELIVERY_WINDOW  seconds           [3600]
 *        DELIVERY_MAX     messages per window [0 = unlimited]
 *
 *        make transport
 */
contract ConfigureTransport is Deployment {
    struct Settings {
        uint8 route;
        bool ccipOn;
        bool relayerOn;
        address relayer;
        uint256 relayFee;
        address treasury;
        uint64 window;
        uint32 maxDeliveries;
    }

    function run() external {
        Config memory c = load();
        Settings memory s = _settings();

        vm.createSelectFork(c.ape.rpc);
        _ape(c, s);

        vm.createSelectFork(c.rob.rpc);
        _rob(c, s);

        console2.log("transport configured");
        console2.log("  defaultRoute (0 relayer, 1 ccip)", uint256(s.route));
        console2.log("  ccipEnabled", s.ccipOn);
        console2.log("  relayerEnabled", s.relayerOn);
    }

    function _settings() internal view returns (Settings memory s) {
        s.route = uint8(vm.envOr("DEFAULT_ROUTE", uint256(1)));
        s.ccipOn = vm.envOr("CCIP_ENABLED", true);
        s.relayerOn = vm.envOr("RELAYER_ENABLED", false);
        s.relayer = vm.envOr("RELAYER", address(0));
        s.relayFee = vm.envOr("RELAY_FEE", uint256(0));
        s.treasury = vm.envOr("FEE_TREASURY", address(0));
        s.window = uint64(vm.envOr("DELIVERY_WINDOW", uint256(1 hours)));
        s.maxDeliveries = uint32(vm.envOr("DELIVERY_MAX", uint256(0)));
    }

    function _ape(Config memory c, Settings memory s) internal {
        vm.startBroadcast();
        ITransportControl control = ITransportControl(c.ape.control);
        control.setRobinhoodReceiver(c.rob.receiver);
        _common(ITransportSide(address(control)), s);
        vm.stopBroadcast();
    }

    function _rob(Config memory c, Settings memory s) internal {
        vm.startBroadcast();
        ITransportReceiver receiver = ITransportReceiver(c.rob.receiver);
        receiver.setApechainControl(c.ape.control);
        _common(ITransportSide(address(receiver)), s);
        vm.stopBroadcast();
    }

    function _common(ITransportSide side, Settings memory s) internal {
        side.setDefaultRoute(s.route);
        side.setCcipEnabled(s.ccipOn);
        side.setRelayerEnabled(s.relayerOn);
        if (s.relayer != address(0)) side.setRelayer(s.relayer);
        if (s.relayFee != 0) side.setRelayFee(s.relayFee);
        if (s.treasury != address(0)) side.setFeeTreasury(s.treasury);
        side.setDeliveryLimit(s.window, s.maxDeliveries);
    }
}
