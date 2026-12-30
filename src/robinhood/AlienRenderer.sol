// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { Base64 } from "@openzeppelin/contracts/utils/Base64.sol";
import { Strings } from "@openzeppelin/contracts/utils/Strings.sol";

import { IAlienRenderer } from "../interfaces/IAlienRenderer.sol";
import { IAlienData } from "../interfaces/IAlienData.sol";

/**
 * @title AlienRenderer
 * @notice Builds the base64 data-URI tokenURI. Swappable, then sealable.
 *
 * @dev Uses OpenZeppelin Base64 and Strings only. ProjectNineMint imported OZ Base64 and then
 *      also carried a hand-rolled encodeBase64 plus a duplicate assembly toString, neither of
 *      which it called — that duplication is not repeated here.
 */
contract AlienRenderer is IAlienRenderer {
    using Strings for uint256;

    IAlienData public immutable data;

    /// @notice Collection name used in the metadata. A test build can call itself something else.
    string public collectionName;

    string private constant DESCRIPTION =
        "A sealed organism on Robinhood Chain. It yields nothing freely. "
        "Every trait it surrenders was paid for in GEM destroyed on ApeChain.";

    constructor(address alienData, string memory collectionName_) {
        data = IAlienData(alienData);
        collectionName = collectionName_;
    }

    function tokenURI(uint256 alienId, uint256 energy, uint8 stage) external view returns (string memory) {
        string memory svg = data.getSVG(alienId, stage);
        string memory traits = data.getTraits(alienId, energy);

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
}
