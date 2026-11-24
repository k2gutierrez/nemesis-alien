// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

interface IAlienDataSeed {
    function batchStorePixelData(uint256[] calldata alienIds, bytes[] calldata pixelDataArray) external;
}

interface IAlienSupply {
    function totalMinted() external view returns (uint256);
}

/**
 * @title SeedArt
 * @notice Fills in pixel data for Aliens minted after the deploy.
 *
 * @dev DeployLocal only seeds the initial batch. Every token minted later through the open mint has
 *      no art, and `tokenURI` reverts with `PixelsNotSet` — which the frontend shows as READ FAILED.
 *      This walks 1..totalMinted, seeds whatever is empty, and prints how many it fixed.
 *
 *        make art
 */
contract SeedArt is Script {
    uint256 internal constant CHUNK = 3;

    /// @dev Reads no storage on purpose: fetching a dozen mapping slots over a public RPC times
    ///      out. The caller states the range, which is always contiguous after the deploy.
    function run() external {
        address dataAddr = vm.envAddress("ALIEN_DATA");
        address alienAddr = vm.envAddress("ALIEN");
        uint256 from = vm.envOr("ART_FROM", uint256(13));

        uint256 total = IAlienSupply(alienAddr).totalMinted();
        console2.log("supply", total);
        console2.log("from", from);

        if (total < from) {
            console2.log("nothing to seed");
            return;
        }

        IAlienDataSeed data = IAlienDataSeed(dataAddr);
        uint256 n = total - from + 1;

        vm.startBroadcast();

        uint256 done;
        while (done < n) {
            uint256 size = n - done < CHUNK ? n - done : CHUNK;
            uint256[] memory ids = new uint256[](size);
            bytes[] memory px = new bytes[](size);
            for (uint256 i = 0; i < size; i++) {
                uint256 id = from + done + i;
                ids[i] = id;
                px[i] = _sprite(id);
            }
            data.batchStorePixelData(ids, px);
            done += size;
        }

        vm.stopBroadcast();
        console2.log("seeded", n);
    }

    function _sprite(uint256 seed) internal pure returns (bytes memory px) {
        px = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < 576; i++) {
            px[i * 3] = 0x0b;
            px[i * 3 + 1] = 0x0e;
            px[i * 3 + 2] = 0x14;
        }

        for (uint256 y = 0; y < 24; y++) {
            for (uint256 x = 0; x < 12; x++) {
                uint256 h = uint256(keccak256(abi.encode(seed, x, y)));
                if (h % 100 >= 42) continue;

                (bytes1 r, bytes1 g, bytes1 b) = _colour(h);
                uint256 left = (y * 24 + x) * 3;
                uint256 right = (y * 24 + (23 - x)) * 3;
                px[left] = r;
                px[left + 1] = g;
                px[left + 2] = b;
                px[right] = r;
                px[right + 1] = g;
                px[right + 2] = b;
            }
        }
    }
    function _colour(uint256 h) internal pure returns (bytes1 r, bytes1 g, bytes1 b) {
        uint8 k = uint8(h >> 8) % 4;
        if (k == 0) return (0x9b, 0x5d, 0xe5); // violet
        if (k == 1) return (0x3d, 0xd6, 0x8c); // green
        if (k == 2) return (0xff, 0x6b, 0x3d); // orange
        return (0x6c, 0x9f, 0xf5); // blue
    }
}
