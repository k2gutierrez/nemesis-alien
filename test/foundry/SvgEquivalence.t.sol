// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";

/**
 * @title SvgEquivalenceTest
 * @dev Regression guard for the rewritten `AlienData.getSVG`.
 *
 * The rewrite traded `abi.encodePacked` in a loop (quadratic memory growth, ~180M gas on a fully
 * drawn canvas) for a preallocated buffer. The only thing that must not change is the output, so
 * the original algorithm is reimplemented here verbatim and every case is compared byte for byte.
 */
contract SvgEquivalenceTest is BaseTest {
    bytes16 private constant HEX = "0123456789abcdef";
    bytes1 private constant BGR = 0x0b;
    bytes1 private constant BGG = 0x0e;
    bytes1 private constant BGB = 0x14;

    string private constant HEADER =
        '<svg xmlns="http://www.w3.org/2000/svg" version="1.2" viewBox="0 0 24 24" shape-rendering="crispEdges">'
        '<rect width="100%" height="100%" fill="#0B0E14"/>';

    // ---------------------------------------------------------------------
    // Reference implementation: the algorithm as it was before the rewrite.
    // ---------------------------------------------------------------------
    function _reference(bytes memory pixels) internal pure returns (string memory) {
        bytes memory result = bytes(HEADER);
        bytes memory buffer = new bytes(7);
        buffer[0] = "#";

        for (uint256 y = 0; y < 24; ++y) {
            for (uint256 x = 0; x < 24; ++x) {
                uint256 p = (y * 24 + x) * 3;
                if (pixels[p] == BGR && pixels[p + 1] == BGG && pixels[p + 2] == BGB) continue;

                for (uint256 i = 0; i < 3; ++i) {
                    uint8 v = uint8(pixels[p + i]);
                    buffer[1 + i * 2] = HEX[v >> 4];
                    buffer[2 + i * 2] = HEX[v & 0x0f];
                }

                result = abi.encodePacked(
                    result,
                    '<rect x="',
                    _str(x),
                    '" y="',
                    _str(y),
                    '" width="1" height="1" fill="',
                    buffer,
                    '"/>'
                );
            }
        }

        return string(abi.encodePacked(result, "</svg>"));
    }

    function _str(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        bytes memory b = new bytes(2);
        uint8 n;
        while (v > 0) {
            b[n++] = bytes1(uint8(48 + (v % 10)));
            v /= 10;
        }
        bytes memory out = new bytes(n);
        for (uint8 i = 0; i < n; i++) out[i] = b[n - 1 - i];
        return string(out);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _blank() internal pure returns (bytes memory px) {
        px = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < 576; i++) {
            px[i * 3] = BGR;
            px[i * 3 + 1] = BGG;
            px[i * 3 + 2] = BGB;
        }
    }

    function _assertSame(bytes memory px, string memory label) internal {
        vm.prank(owner);
        data.storePixelData(1, px);

        string memory got = data.getSVG(1, 0);
        string memory want = _reference(px);

        assertEq(keccak256(bytes(got)), keccak256(bytes(want)), label);
        assertEq(bytes(got).length, bytes(want).length, "length mismatch");
    }

    // ---------------------------------------------------------------------
    // Cases
    // ---------------------------------------------------------------------

    function test_EmptyCanvas() public {
        _assertSame(_blank(), "all background");
    }

    function test_FullCanvas() public {
        bytes memory px = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < px.length; i++) {
            px[i] = bytes1(uint8(i % 256));
        }
        _assertSame(px, "every pixel drawn");
    }

    /// @dev Corners exercise the single-digit and two-digit coordinate paths.
    function test_CoordinateExtremes() public {
        bytes memory px = _blank();
        uint256[4] memory cells = [uint256(0), 23, 23 * 24, 23 * 24 + 23];
        for (uint256 k = 0; k < 4; k++) {
            uint256 o = cells[k] * 3;
            px[o] = 0xff;
            px[o + 1] = 0x00;
            px[o + 2] = 0x0a;
        }
        _assertSame(px, "x/y = 0 and 23");
    }

    /// @dev Colour edge cases: 0x00 and 0xff nibbles, and the background triple.
    function test_ColourEdges() public {
        bytes memory px = _blank();
        px[0] = 0x00;
        px[1] = 0x00;
        px[2] = 0x00;
        px[3] = 0xff;
        px[4] = 0xff;
        px[5] = 0xff;
        px[6] = 0x0b;
        px[7] = 0x0e;
        px[8] = 0x14; // exactly background -> skipped
        _assertSame(px, "colour edges");
    }

    function test_PseudoRandomPatterns() public {
        for (uint256 seed = 1; seed <= 3; seed++) {
            bytes memory px = new bytes(24 * 24 * 3);
            uint256 acc = seed * 0x9e3779b97f4a7c15;
            for (uint256 i = 0; i < 576; i++) {
                unchecked {
                    acc = acc * 6364136223846793005 + 1442695040888963407;
                }
                // ~55% coverage, so both the skip and the draw paths are exercised
                if ((acc >> 200) % 100 < 55) {
                    px[i * 3] = bytes1(uint8(acc >> 8));
                    px[i * 3 + 1] = bytes1(uint8(acc >> 16));
                    px[i * 3 + 2] = bytes1(uint8(acc >> 24));
                } else {
                    px[i * 3] = BGR;
                    px[i * 3 + 1] = BGG;
                    px[i * 3 + 2] = BGB;
                }
            }
            _assertSame(px, "pseudo-random pattern");
        }
    }
}
