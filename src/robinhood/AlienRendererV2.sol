// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { Base64 } from "@openzeppelin/contracts/utils/Base64.sol";
import { Strings } from "@openzeppelin/contracts/utils/Strings.sol";

import { IAlienRenderer } from "../interfaces/IAlienRenderer.sol";
import { IAlienData } from "../interfaces/IAlienData.sol";
import { IAlienWardrobe } from "../interfaces/IAlienWardrobe.sol";

/**
 * @title AlienRendererV2
 * @notice The sealed pixel art of AlienRenderer plus the wardrobe's dynamic layers.
 *
 * @dev Background paints just above the plain canvas rect and under the stage aura/pixels.
 *      Hat and Accessory paint at the end of the SVG, on top of everything. Each item carries
 *      its own 24x24 rectangle, so an accessory in a bottom corner is simply x/y/width/height.
 *
 *      Swap in with NemesisAlien.setRenderer(this). Its tokenURI still reads AlienData for the
 *      sealed traits — those do not change here. The wardrobe only adds attributes.
 */
contract AlienRendererV2 is IAlienRenderer {
    using Strings for uint256;

    IAlienData public immutable data;
    IAlienWardrobe public immutable wardrobe;

    string public collectionName;

    string private constant DESCRIPTION =
        "A sealed organism on Robinhood Chain. It yields nothing freely. "
        "Every trait it surrenders was paid for in GEM destroyed on ApeChain.";

    bytes private constant BASE_RECT = '<rect width="100%" height="100%" fill="#0B0E14"/>';
    bytes private constant CLOSE = "</svg>";

    constructor(address alienData, address wardrobe_, string memory collectionName_) {
        data = IAlienData(alienData);
        wardrobe = IAlienWardrobe(wardrobe_);
        collectionName = collectionName_;
    }

    function tokenURI(uint256 alienId, uint256 energy, uint8 stage) external view returns (string memory) {
        string memory svg = data.getSVG(alienId, stage);
        string memory traits = data.getTraits(alienId, energy);

        for (uint8 layer = 0; layer < 3; ++layer) {
            uint256 itemId = wardrobe.equipped(alienId, layer);
            if (itemId == 0) continue;
            IAlienWardrobe.Item memory it = wardrobe.getItem(itemId);
            string memory tag = _imageTag(it.uri, it.x, it.y, it.width, it.height);
            if (layer == 0) {
                svg = _insertAfter(svg, BASE_RECT, tag);
            } else {
                svg = _insertBeforeClose(svg, tag);
            }
            traits = _appendTrait(traits, _layerName(layer), it.name);
        }

        bytes memory json = abi.encodePacked(
            '{"name":"',
            collectionName,
            ' #',
            alienId.toString(),
            '","description":"',
            DESCRIPTION,
            '","image":"data:image/svg+xml;base64,',
            Base64.encode(bytes(svg)),
            '","attributes":',
            traits,
            ',"nemesis":{"energy":',
            energy.toString(),
            ',"stage":',
            uint256(stage).toString(),
            "}}"
        );

        return string(abi.encodePacked("data:application/json;base64,", Base64.encode(json)));
    }

    // ---------------------------------------------------------------------
    // SVG composition
    // ---------------------------------------------------------------------

    function _imageTag(
        string memory uri,
        uint8 x,
        uint8 y,
        uint8 width,
        uint8 height
    ) internal pure returns (string memory) {
        return
            string.concat(
                '<image href="',
                uri,
                '" x="',
                uint256(x).toString(),
                '" y="',
                uint256(y).toString(),
                '" width="',
                uint256(width).toString(),
                '" height="',
                uint256(height).toString(),
                '" preserveAspectRatio="none"/>'
            );
    }

    /// @dev Insert right after the plain canvas background, so the layer sits above it but below
    ///      the stage aura and the pixels.
    function _insertAfter(string memory src, bytes memory needle, string memory insert) internal pure returns (string memory) {
        bytes memory b = bytes(src);
        uint256 at = _find(b, needle);
        if (at == type(uint256).max) return string.concat(src, insert);
        uint256 cut = at + needle.length;
        return string.concat(_slice(b, 0, cut), insert, _slice(b, cut, b.length));
    }

    /// @dev Hat and Accessory go just before the closing tag, i.e. on top of the sprite.
    function _insertBeforeClose(string memory src, string memory insert) internal pure returns (string memory) {
        bytes memory b = bytes(src);
        uint256 n = b.length;
        if (n >= CLOSE.length && _equalsAt(b, n - CLOSE.length, CLOSE)) {
            return string.concat(_slice(b, 0, n - CLOSE.length), insert, "</svg>");
        }
        return string.concat(src, insert);
    }

    function _find(bytes memory haystack, bytes memory needle) internal pure returns (uint256) {
        if (needle.length == 0) return 0;
        if (haystack.length < needle.length) return type(uint256).max;
        for (uint256 i = 0; i <= haystack.length - needle.length; ++i) {
            if (_equalsAt(haystack, i, needle)) return i;
        }
        return type(uint256).max;
    }

    function _equalsAt(bytes memory haystack, uint256 at, bytes memory needle) internal pure returns (bool) {
        for (uint256 j = 0; j < needle.length; ++j) {
            if (haystack[at + j] != needle[j]) return false;
        }
        return true;
    }

    function _slice(bytes memory b, uint256 from, uint256 to) internal pure returns (string memory) {
        bytes memory out = new bytes(to - from);
        for (uint256 i = from; i < to; ++i) out[i - from] = b[i];
        return string(out);
    }

    // ---------------------------------------------------------------------
    // Metadata
    // ---------------------------------------------------------------------

    /// @dev `traits` is the JSON array from AlienData, ending in `]`. Put the dynamic attribute
    ///      before that bracket. The wardrobe rejects quotes and angle brackets on add.
    function _appendTrait(string memory traits, string memory traitType, string memory value) internal pure returns (string memory) {
        bytes memory t = bytes(traits);
        return
            string.concat(
                _slice(t, 0, t.length - 1),
                ',{"trait_type":"',
                traitType,
                '","value":"',
                value,
                '"}]'
            );
    }

    function _layerName(uint8 layer) internal pure returns (string memory) {
        if (layer == 0) return "Background";
        if (layer == 1) return "Hat";
        if (layer == 2) return "Accessory";
        return "Layer";
    }
}
