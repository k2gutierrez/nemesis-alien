// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

interface IAlienArt {
    function batchStorePixelData(uint256[] calldata alienIds, bytes[] calldata pixelDataArray) external;
    function storePixelData(uint256 alienId, bytes calldata pixelData) external;
    function lockArt() external;
    function artLocked() external view returns (bool);
    function getPixelData(uint256 alienId) external view returns (bytes memory);
}

/**
 * @title SetClientArt
 * @notice Writes the client's composed sprites over the collection's pixels.
 *
 * @dev The art lives in the data contract, not in the renderer, so it can be replaced without
 *      redeploying anything. The sprites come from `scripts/compose_client_art.py`, which flattens
 *      their Firestore layers (24x24, palette index, transparency) into the 24x24 RGB the contract
 *      stores.
 *
 *      Writing is only allowed while `artLocked` is false. Once the art is final, `LOCK=true` seals
 *      it — after that no owner can change how a token looks.
 *
 *        make client-art
 *        make client-art LOCK=true
 */
contract SetClientArt is Deployment {
    function run() external {
        Config memory c = load();
        vm.createSelectFork(c.rob.rpc);

        IAlienArt data = IAlienArt(c.rob.data);
        require(!data.artLocked(), "art is locked");

        string memory j = vm.readFile("script/data/client-art.json");
        uint256 count;
        for (uint256 i = 0; i < 64; i++) {
            if (!vm.keyExistsJson(j, string.concat(".tokens[", vm.toString(i), "]"))) break;
            count++;
        }
        require(count > 0, "no tokens in script/data/client-art.json");

        uint256[] memory ids = new uint256[](count);
        bytes[] memory pixels = new bytes[](count);

        for (uint256 i = 0; i < count; i++) {
            string memory base = string.concat(".tokens[", vm.toString(i), "]");
            ids[i] = vm.parseJsonUint(j, string.concat(base, ".id"));
            pixels[i] = vm.parseJsonBytes(j, string.concat(base, ".pixels"));
            require(pixels[i].length == 24 * 24 * 3, "pixel length must be 24x24x3");
        }

        console2.log("art contract", c.rob.data);
        console2.log("tokens      ", count);

        vm.startBroadcast();
        data.batchStorePixelData(ids, pixels);
        if (vm.envOr("LOCK", false)) {
            console2.log("locking art");
            data.lockArt();
        }
        vm.stopBroadcast();

        console2.log("art written");
        console2.log("first token bytes", data.getPixelData(ids[0]).length);
    }
}
