// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

/**
 * @title Deployment
 * @notice One file describes the whole deployment. Every script reads it, the deploy scripts write
 *         it, and nothing else needs to be passed around by hand.
 *
 * @dev The file is `deployments/deployment.json`. It replaced a pile of `.env` fragments that the
 *      Makefile had to grep, which is how a stale testnet address ended up being used against a
 *      mainnet RPC.
 *
 *      {
 *        "apechain":   { "chainId": 33139, "eid": 30312, "endpoint": …, "control": …,
 *                        "vault": …, "ore": …, "vrng": …, "sink": … },
 *        "robinhood":  { "chainId": 4663,  "eid": 30416, "endpoint": …, "alien": …,
 *                        "data": …, "renderer": …, "receiver": …, "redeemer": …,
 *                        "validator": …, "traitRoot": … }
 *      }
 */
abstract contract Deployment is Script {
    struct ApeChain {
        uint256 chainId;
        uint64 selector;   // CCIP chain selector
        address router;    // CCIP router
        address control;
        address vault;
        address ore;
        address vrng;      // what MissionControl calls: a mock, or the adapter
        address vrngNative;// the provider behind the adapter, zero for a mock
        string vrngKind;   // "mock" or "native"
        address sink;
        address registry;  // premint: burn GEM here -> address[] to mirror on Robinhood
        string rpc;
    }

    struct Robinhood {
        uint256 chainId;
        uint64 selector;   // CCIP chain selector
        address router;    // CCIP router
        address alien;
        address data;
        address renderer;
        address receiver;
        address redeemer;
        address validator;
        bytes32 traitRoot;
        string rpc;
        address wardrobe;    // dynamic layers (0 until deployed)
        address rendererV2;  // renderer that paints them
        address apeToken;    // ERC-20 used by the paid mint (ApeCoin on Robinhood)
    }

    struct Config {
        address deployer;
        ApeChain ape;
        Robinhood rob;
    }

    /// @dev Overridable so a local rehearsal can use its own file:
    ///      DEPLOYMENT_FILE=deployments/local.json make verify
    string internal constant DEFAULT_PATH = "deployments/deployment.json";

    function _path() internal view returns (string memory) {
        return vm.envOr("DEPLOYMENT_FILE", DEFAULT_PATH);
    }

    /// @dev Reverts with a readable message instead of a zero address, which is how mistakes used to
    ///      reach a `cast call` and come back as "does not have any code".
    function _require(bool ok, string memory what) internal pure {
        if (!ok) revert(string.concat("deployment.json: missing ", what));
    }

    /// @dev Tolerant read: used while building the file, when some addresses are still zero.
    function loadUnchecked() internal view returns (Config memory c) {
        string memory j = vm.readFile(_path());
        return _read(j);
    }

    function load() internal view returns (Config memory c) {
        c = loadUnchecked();
        _require(c.ape.control != address(0), "apechain.control");
        _require(c.ape.vault != address(0), "apechain.vault");
        _require(c.ape.ore != address(0), "apechain.ore");
        _require(c.rob.alien != address(0), "robinhood.alien");
        _require(c.rob.receiver != address(0), "robinhood.receiver");
    }

    function _read(string memory j) internal view returns (Config memory c) {

        c.deployer = vm.parseJsonAddress(j, ".deployer");
        c.ape.chainId = vm.parseJsonUint(j, ".apechain.chainId");
        c.ape.selector = uint64(vm.parseJsonUint(j, ".apechain.selector"));
        c.ape.router = vm.parseJsonAddress(j, ".apechain.router");
        c.ape.control = vm.parseJsonAddress(j, ".apechain.control");
        c.ape.vault = vm.parseJsonAddress(j, ".apechain.vault");
        c.ape.ore = vm.parseJsonAddress(j, ".apechain.ore");
        c.ape.vrng = vm.parseJsonAddress(j, ".apechain.vrng");
        c.ape.vrngNative = vm.parseJsonAddress(j, ".apechain.vrngNative");
        c.ape.vrngKind = vm.parseJsonString(j, ".apechain.vrngKind");
        c.ape.sink = vm.parseJsonAddress(j, ".apechain.sink");
        if (vm.keyExistsJson(j, ".apechain.registry")) c.ape.registry = vm.parseJsonAddress(j, ".apechain.registry");
        c.ape.rpc = vm.parseJsonString(j, ".apechain.rpc");

        c.rob.chainId = vm.parseJsonUint(j, ".robinhood.chainId");
        c.rob.selector = uint64(vm.parseJsonUint(j, ".robinhood.selector"));
        c.rob.router = vm.parseJsonAddress(j, ".robinhood.router");
        c.rob.alien = vm.parseJsonAddress(j, ".robinhood.alien");
        c.rob.data = vm.parseJsonAddress(j, ".robinhood.data");
        c.rob.renderer = vm.parseJsonAddress(j, ".robinhood.renderer");
        c.rob.receiver = vm.parseJsonAddress(j, ".robinhood.receiver");
        c.rob.redeemer = vm.parseJsonAddress(j, ".robinhood.redeemer");
        c.rob.validator = vm.parseJsonAddress(j, ".robinhood.validator");
        c.rob.traitRoot = vm.parseJsonBytes32(j, ".robinhood.traitRoot");
        c.rob.rpc = vm.parseJsonString(j, ".robinhood.rpc");
        // Optional: older deployment files predate the dynamic layers.
        if (vm.keyExistsJson(j, ".robinhood.wardrobe")) c.rob.wardrobe = vm.parseJsonAddress(j, ".robinhood.wardrobe");
        if (vm.keyExistsJson(j, ".robinhood.rendererV2")) c.rob.rendererV2 = vm.parseJsonAddress(j, ".robinhood.rendererV2");
        if (vm.keyExistsJson(j, ".robinhood.apeToken")) c.rob.apeToken = vm.parseJsonAddress(j, ".robinhood.apeToken");
    }

    /// @dev Written line by line: one large `string.concat` overflows the Yul stack under via_ir.
    function save(Config memory c) internal {
        string memory j = string.concat("{\n", '  "deployer": "', vm.toString(c.deployer), '",\n', '  "apechain": {\n');
        j = string.concat(j, '    "chainId": ', vm.toString(c.ape.chainId), ",\n");
        j = string.concat(j, '    "selector": ', vm.toString(uint256(c.ape.selector)), ",\n");
        j = string.concat(j, '    "router": "', vm.toString(c.ape.router), '",\n');
        j = string.concat(j, '    "control": "', vm.toString(c.ape.control), '",\n');
        j = string.concat(j, '    "vault": "', vm.toString(c.ape.vault), '",\n');
        j = string.concat(j, '    "ore": "', vm.toString(c.ape.ore), '",\n');
        j = string.concat(j, '    "vrng": "', vm.toString(c.ape.vrng), '",\n');
        j = string.concat(j, '    "vrngNative": "', vm.toString(c.ape.vrngNative), '",\n');
        j = string.concat(j, '    "vrngKind": "', c.ape.vrngKind, '",\n');
        j = string.concat(j, '    "sink": "', vm.toString(c.ape.sink), '",\n');
        j = string.concat(j, '    "registry": "', vm.toString(c.ape.registry), '",\n');
        j = string.concat(j, '    "rpc": "', c.ape.rpc, '"\n', "  },\n");
        j = string.concat(j, '  "robinhood": {\n');
        j = string.concat(j, '    "chainId": ', vm.toString(c.rob.chainId), ",\n");
        j = string.concat(j, '    "selector": ', vm.toString(uint256(c.rob.selector)), ",\n");
        j = string.concat(j, '    "router": "', vm.toString(c.rob.router), '",\n');
        j = string.concat(j, '    "alien": "', vm.toString(c.rob.alien), '",\n');
        j = string.concat(j, '    "data": "', vm.toString(c.rob.data), '",\n');
        j = string.concat(j, '    "renderer": "', vm.toString(c.rob.renderer), '",\n');
        j = string.concat(j, '    "receiver": "', vm.toString(c.rob.receiver), '",\n');
        j = string.concat(j, '    "redeemer": "', vm.toString(c.rob.redeemer), '",\n');
        j = string.concat(j, '    "validator": "', vm.toString(c.rob.validator), '",\n');
        j = string.concat(j, '    "traitRoot": "', vm.toString(c.rob.traitRoot), '",\n');
        j = string.concat(j, '    "rpc": "', c.rob.rpc, '",\n');
        j = string.concat(j, '    "wardrobe": "', vm.toString(c.rob.wardrobe), '",\n');
        j = string.concat(j, '    "rendererV2": "', vm.toString(c.rob.rendererV2), '",\n');
        j = string.concat(j, '    "apeToken": "', vm.toString(c.rob.apeToken), '"\n', "  }\n", "}\n");
        vm.writeFile(_path(), j);
        console2.log("wrote", _path());
    }

    /// @notice The frontend reads only these; generating the file from the JSON keeps both in step.
    function frontendEnv(Config memory c) internal pure returns (string memory) {
        return string.concat(
            "# generated from deployments/deployment.json -- do not edit\n",
            "NEXT_PUBLIC_CHAIN_ID=", _s(c.rob.chainId), "\n",
            "NEXT_PUBLIC_APE_CHAIN_ID=", _s(c.ape.chainId), "\n",
            "NEXT_PUBLIC_ALIEN=", _a(c.rob.alien), "\n",
            "NEXT_PUBLIC_ALIEN_DATA=", _a(c.rob.data), "\n",
            "NEXT_PUBLIC_MISSION_RECEIVER=", _a(c.rob.receiver), "\n",
            "NEXT_PUBLIC_MISSION_CONTROL=", _a(c.ape.control), "\n",
            "NEXT_PUBLIC_VAULT=", _a(c.ape.vault), "\n",
            "NEXT_PUBLIC_GEM=", _a(c.ape.ore), "\n",
            "NEXT_PUBLIC_VRNG=", _a(c.ape.vrng), "\n",
            "NEXT_PUBLIC_VRNG_KIND=", c.ape.vrngKind, "\n",
            "NEXT_PUBLIC_BURN_SINK=", _a(c.ape.sink), "\n",
            "NEXT_PUBLIC_TRAIT_ROOT=", vm.toString(c.rob.traitRoot), "\n"
        );
    }

    function _s(uint256 v) private pure returns (string memory) {
        // small helper so frontendEnv can stay `pure` for ids
        if (v == 0) return "0";
        uint256 t = v;
        uint256 digits;
        while (t != 0) {
            digits++;
            t /= 10;
        }
        bytes memory b = new bytes(digits);
        while (v != 0) {
            digits -= 1;
            b[digits] = bytes1(uint8(48 + (v % 10)));
            v /= 10;
        }
        return string(b);
    }

    function _a(address a) private pure returns (string memory) {
        bytes memory out = new bytes(42);
        out[0] = "0";
        out[1] = "x";
        bytes memory hexChars = bytes("0123456789abcdef");
        uint160 v = uint160(a);
        for (uint256 i = 0; i < 40; i++) {
            out[41 - i] = hexChars[v & 0xf];
            v >>= 4;
        }
        return string(out);
    }
}
