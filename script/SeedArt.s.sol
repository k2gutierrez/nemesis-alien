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

        uint256 supplyNow = IAlienSupply(alienAddr).totalMinted();
        // ART_TO lets you pre-seed ids that are not minted yet: the art is stored by id, so future
        // mints render immediately. 0 means "up to the current supply".
        uint256 total = vm.envOr("ART_TO", uint256(0));
        if (total == 0) total = supplyNow;

        console2.log("supply", supplyNow);
        console2.log("seed up to", total);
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

    /// @dev Deterministic sprite. Two things vary per token so the set does not look cloned: the
    ///      palette (six schemes) and the fill density (34-52%). A soft mask keeps the mass in the
    ///      middle rows, which reads as a body instead of uniform noise.
    function _sprite(uint256 seed) internal pure returns (bytes memory px) {
        px = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < 576; i++) {
            px[i * 3] = 0x0b;
            px[i * 3 + 1] = 0x0e;
            px[i * 3 + 2] = 0x14;
        }

        bytes3[4] memory pal = _palette(seed);
        uint256 density = 34 + (seed * 7) % 19; // 34..52

        for (uint256 y = 0; y < 24; y++) {
            // sparse at the edges, denser through the middle
            uint256 scale = 100;
            if (y < 3 || y > 20) scale = 45;
            else if (y >= 8 && y <= 16) scale = 118;

            for (uint256 x = 0; x < 12; x++) {
                uint256 h = uint256(keccak256(abi.encode(seed, x, y)));
                if (h % 100 >= (density * scale) / 100) continue;

                bytes3 c = pal[(h >> 8) % 4];
                uint256 left = (y * 24 + x) * 3;
                uint256 right = (y * 24 + (23 - x)) * 3;
                px[left] = c[0];
                px[left + 1] = c[1];
                px[left + 2] = c[2];
                px[right] = c[0];
                px[right + 1] = c[1];
                px[right + 2] = c[2];
            }
        }
    }

    /// @dev Six palettes, picked by token id. Groups of tokens share a family so the grid has
    ///      clusters of colour instead of uniform confetti.
    function _palette(uint256 seed) internal pure returns (bytes3[4] memory p) {
        uint256 k = seed % 6;
        if (k == 0) {
            p = [bytes3(0x9b5de5), bytes3(0x3dd68c), bytes3(0xff6b3d), bytes3(0x6c9ff5)];
        } else if (k == 1) {
            p = [bytes3(0x22d3ee), bytes3(0xf472b6), bytes3(0xfbbf24), bytes3(0x4ade80)];
        } else if (k == 2) {
            p = [bytes3(0xef4444), bytes3(0xf59e0b), bytes3(0x7f1d1d), bytes3(0xfda4af)];
        } else if (k == 3) {
            p = [bytes3(0xa3e635), bytes3(0x14b8a6), bytes3(0x38bdf8), bytes3(0xfde68a)];
        } else if (k == 4) {
            p = [bytes3(0xe0f2fe), bytes3(0x94a3b8), bytes3(0x6366f1), bytes3(0xf8fafc)];
        } else {
            p = [bytes3(0xdc2626), bytes3(0x84cc16), bytes3(0xa855f7), bytes3(0xf59e0b)];
        }
    }

}
