// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title IAlienWardrobe
 * @notice Dynamic layers on top of the sealed Alien: the images the studio can add later.
 *         Background paints under the sprite, Hat and Accessory paint over it.
 */
interface IAlienWardrobe {
    struct Item {
        uint8 layer;
        bool enabled;
        uint16 minEnergy;
        uint8 x;
        uint8 y;
        uint8 width;
        uint8 height;
        uint256 price;
        string name;
        string uri;
    }

    function equipped(uint256 tokenId, uint8 layer) external view returns (uint256);
    function getItem(uint256 itemId) external view returns (Item memory);
}
