// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title Sprites
 * @notice Deterministic 24x24 placeholder art for local deployments and previews.
 *
 * @dev Structure matters more than detail at this resolution: the canvas is 24x24, so art is
 *      authored on a 4x4 block grid and mirrored horizontally. That reads as a creature instead of
 *      noise, and it exercises the renderer's block-sized runs.
 *
 *      This is NOT the collection's art. Real tokens get their pixels from
 *      `AlienData.storePixelData`, one 1728-byte RGB blob each.
 */
library Sprites {
    uint256 internal constant SIZE = 24;
    uint256 internal constant BLOCK = 4; // 6 blocks per side

    function sprite(uint256 seed) internal pure returns (bytes memory px) {
        px = new bytes(SIZE * SIZE * 3);
        _background(px);

        // One hue per token, shaded per block, so members of a set look related.
        (bytes1 br, bytes1 bg, bytes1 bb) = _hue(uint256(keccak256(abi.encode(seed, "hue"))));

        for (uint256 by = 0; by < 6; by++) {
            for (uint256 bx = 0; bx < 3; bx++) {
                uint256 h = uint256(keccak256(abi.encode(seed, bx, by)));

                // Silhouette: skip the four corners and let the middle fill first.
                if ((by == 0 || by == 5) && bx == 0) continue;
                if ((by == 0) && (bx == 1 || bx == 2) && h % 100 < 30) continue;
                if (h % 100 >= 62) continue;

                (bytes1 r, bytes1 g, bytes1 b) = _shade(h, br, bg, bb);
                _block(px, by, bx, r, g, b);
                _block(px, by, 5 - bx, r, g, b);
            }
        }

        _eyes(px);
    }

    // ---------------------------------------------------------------------

    function _background(bytes memory px) private pure {
        for (uint256 i = 0; i < SIZE * SIZE; i++) {
            px[i * 3] = 0x0b;
            px[i * 3 + 1] = 0x0e;
            px[i * 3 + 2] = 0x14;
        }
    }

    function _block(bytes memory px, uint256 by, uint256 bx, bytes1 r, bytes1 g, bytes1 b) private pure {
        for (uint256 y = by * BLOCK; y < by * BLOCK + BLOCK; y++) {
            for (uint256 x = bx * BLOCK; x < bx * BLOCK + BLOCK; x++) {
                uint256 o = (y * SIZE + x) * 3;
                px[o] = r;
                px[o + 1] = g;
                px[o + 2] = b;
            }
        }
    }

    function _hue(uint256 h) private pure returns (bytes1 r, bytes1 g, bytes1 b) {
        uint8 k = uint8(h >> 8) % 5;
        if (k == 0) return (0x9b, 0x5d, 0xe5); // violet
        if (k == 1) return (0x3d, 0xd6, 0x8c); // green
        if (k == 2) return (0xff, 0x6b, 0x3d); // orange
        if (k == 3) return (0x6c, 0x9f, 0xf5); // blue
        return (0xe8, 0xd4, 0x7a); // amber
    }

    /// @dev +/- two steps of brightness, so blocks read as volume rather than a flat patch.
    function _shade(uint256 h, bytes1 r, bytes1 g, bytes1 b)
        private
        pure
        returns (bytes1, bytes1, bytes1)
    {
        uint8 delta = uint8(h >> 128) % 5;
        int256 d = int256(uint256(delta)) - 2;
        return (_clamp(r, d), _clamp(g, d), _clamp(b, d));
    }

    function _clamp(bytes1 c, int256 d) private pure returns (bytes1) {
        int256 v = int256(uint256(uint8(c))) + d * 18;
        if (v < 0) v = 0;
        if (v > 255) v = 255;
        return bytes1(uint8(uint256(v)));
    }

    function _eyes(bytes memory px) private pure {
        // Whites, then pupils one row down — visible at any zoom level.
        _set(px, 10, 7, 0xff, 0xff, 0xff);
        _set(px, 10, 8, 0xff, 0xff, 0xff);
        _set(px, 10, 15, 0xff, 0xff, 0xff);
        _set(px, 10, 16, 0xff, 0xff, 0xff);
        _set(px, 11, 7, 0xff, 0x3b, 0x3b);
        _set(px, 11, 8, 0xff, 0x3b, 0x3b);
        _set(px, 11, 15, 0xff, 0x3b, 0x3b);
        _set(px, 11, 16, 0xff, 0x3b, 0x3b);
    }

    function _set(bytes memory px, uint256 y, uint256 x, bytes1 r, bytes1 g, bytes1 b) private pure {
        uint256 o = (y * SIZE + x) * 3;
        px[o] = r;
        px[o + 1] = g;
        px[o + 2] = b;
    }
}
