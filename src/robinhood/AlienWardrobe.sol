// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { Ownable, Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { IERC721 } from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import { IAlienWardrobe } from "../interfaces/IAlienWardrobe.sol";

interface IAlienEnergyWardrobe {
    function energy(uint256 tokenId) external view returns (uint256);
}

/**
 * @title AlienWardrobe
 * @notice Dynamic layers for the Aliens: Background, Hat and Accessory.
 *
 * @dev These are NOT sealed traits. The seal is the merkle table; it cannot change after the
 *      first mint. The wardrobe is the opposite: the owner adds items (name, image URI, price,
 *      placement) at any time, and the owner of an Alien can equip one per layer.
 *
 *      Nothing is free: an item must have a price > 0 or a minEnergy gate. The owner can still
 *      gift an item with `gift`, and can also force-remove with `adminUnequip`.
 *
 *      The image is a URI (https, ipfs, or a data: URI). The renderer paints it with an SVG
 *      <image> tag at the rectangle this item declares: 24x24 is the whole canvas, so a small
 *      accessory is just x/y/width/height in a bottom corner.
 */
contract AlienWardrobe is Ownable2Step, ReentrancyGuard, IAlienWardrobe {
    using SafeERC20 for IERC20;

    uint8 public constant LAYER_BACKGROUND = 0;
    uint8 public constant LAYER_HAT = 1;
    uint8 public constant LAYER_ACCESSORY = 2;
    uint8 public constant LAYER_COUNT = 3;
    uint8 public constant CANVAS = 24;

    IERC721 public immutable alien;

    /// @notice Price token. address(0) means native currency (ETH on Robinhood).
    IERC20 public paymentToken;
    address public treasury;

    /// @dev index 0 is unused: an itemId of 0 means "nothing equipped".
    Item[] private _items;
    mapping(uint256 tokenId => mapping(uint8 layer => uint256 itemId)) private _equipped;

    event ItemAdded(uint256 indexed itemId, uint8 indexed layer, string name);
    event ItemUpdated(uint256 indexed itemId);
    event ItemEnabled(uint256 indexed itemId, bool enabled);
    event PaymentSet(address token, address treasury);
    event Equipped(uint256 indexed tokenId, uint8 indexed layer, uint256 indexed itemId, address by, uint256 paid);
    event Unequipped(uint256 indexed tokenId, uint8 indexed layer, address by);

    error UnknownItem(uint256 itemId);
    error ItemDisabled(uint256 itemId);
    error NotAlienOwner(uint256 tokenId);
    error NotEnoughEnergy(uint256 tokenId, uint16 needed);
    error BadLayer(uint8 layer);
    error BadRect();
    error BadText();
    error BadTreasury();
    error WrongPayment(uint256 expected, uint256 got);
    error NeedsGate();

    constructor(address alien_) Ownable(msg.sender) {
        alien = IERC721(alien_);
        treasury = msg.sender;
        // index 0 is the "nothing equipped" sentinel; real items start at id 1
        _items.push(Item({layer: 0, enabled: false, minEnergy: 0, x: 0, y: 0, width: 0, height: 0, price: 0, name: "", uri: ""}));
    }

    // ---------------------------------------------------------------------
    // Owner: catalogue
    // ---------------------------------------------------------------------

    function addItem(
        uint8 layer,
        uint16 minEnergy,
        uint8 x,
        uint8 y,
        uint8 width,
        uint8 height,
        uint256 price,
        string calldata name,
        string calldata uri
    ) external onlyOwner returns (uint256 itemId) {
        _validate(layer, minEnergy, x, y, width, height, price, name, uri);
        _items.push(
            Item({
                layer: layer,
                enabled: true,
                minEnergy: minEnergy,
                x: x,
                y: y,
                width: width,
                height: height,
                price: price,
                name: name,
                uri: uri
            })
        );
        itemId = _items.length - 1;
        emit ItemAdded(itemId, layer, name);
    }

    function updateItem(
        uint256 itemId,
        uint8 layer,
        uint16 minEnergy,
        uint8 x,
        uint8 y,
        uint8 width,
        uint8 height,
        uint256 price,
        string calldata name,
        string calldata uri
    ) external onlyOwner {
        _validate(layer, minEnergy, x, y, width, height, price, name, uri);
        Item storage it = _item(itemId);
        it.layer = layer;
        it.minEnergy = minEnergy;
        it.x = x;
        it.y = y;
        it.width = width;
        it.height = height;
        it.price = price;
        it.name = name;
        it.uri = uri;
        emit ItemUpdated(itemId);
    }

    function setItemEnabled(uint256 itemId, bool enabled) external onlyOwner {
        _item(itemId).enabled = enabled;
        emit ItemEnabled(itemId, enabled);
    }

    /// @notice Price in `paymentToken` (or native if the token is zero). 0 disables paid equips.
    function setItemPrice(uint256 itemId, uint256 price) external onlyOwner {
        _item(itemId).price = price;
    }

    /// @notice Minimum reactor energy required to equip. 0 = no energy gate.
    function setItemMinEnergy(uint256 itemId, uint16 minEnergy) external onlyOwner {
        _item(itemId).minEnergy = minEnergy;
    }

    function setPaymentToken(address token) external onlyOwner {
        paymentToken = IERC20(token);
        emit PaymentSet(token, treasury);
    }

    function setTreasury(address treasury_) external onlyOwner {
        if (treasury_ == address(0)) revert BadTreasury();
        treasury = treasury_;
        emit PaymentSet(address(paymentToken), treasury_);
    }

    /// @notice Give an item to an Alien without payment or gate.
    function gift(uint256 tokenId, uint256 itemId) external onlyOwner {
        Item storage it = _item(itemId);
        alien.ownerOf(tokenId); // reverts for a token that does not exist
        _equipped[tokenId][it.layer] = itemId;
        emit Equipped(tokenId, it.layer, itemId, msg.sender, 0);
    }

    function adminUnequip(uint256 tokenId, uint8 layer) external onlyOwner {
        if (layer >= LAYER_COUNT) revert BadLayer(layer);
        delete _equipped[tokenId][layer];
        emit Unequipped(tokenId, layer, msg.sender);
    }

    // ---------------------------------------------------------------------
    // Owner of the Alien: equip / unequip
    // ---------------------------------------------------------------------

    /**
     * @notice Equip an item on an Alien you own.
     * @dev Pays the item price (paymentToken or native) straight to the treasury.
     *      A free item still needs minEnergy > 0, enforced when the item is created.
     */
    function equip(uint256 tokenId, uint256 itemId) external payable nonReentrant {
        Item storage it = _item(itemId);
        if (!it.enabled) revert ItemDisabled(itemId);
        if (!_isAuthorized(tokenId, msg.sender)) revert NotAlienOwner(tokenId);

        if (it.minEnergy > 0) {
            uint256 power = IAlienEnergyWardrobe(address(alien)).energy(tokenId);
            if (power < it.minEnergy) revert NotEnoughEnergy(tokenId, it.minEnergy);
        }

        uint8 layer = it.layer;
        uint256 price = it.price;
        _equipped[tokenId][layer] = itemId;

        if (price > 0) {
            if (address(paymentToken) == address(0)) {
                if (msg.value != price) revert WrongPayment(price, msg.value);
                (bool ok, ) = treasury.call{value: price}("");
                require(ok, "treasury refused");
            } else {
                if (msg.value != 0) revert WrongPayment(0, msg.value);
                paymentToken.safeTransferFrom(msg.sender, treasury, price);
            }
        } else if (msg.value != 0) {
            revert WrongPayment(0, msg.value);
        }

        emit Equipped(tokenId, layer, itemId, msg.sender, price);
    }

    /// @notice Take off a dynamic layer. Free, and only by the Alien's owner (or an approved caller).
    function unequip(uint256 tokenId, uint8 layer) external {
        if (layer >= LAYER_COUNT) revert BadLayer(layer);
        if (!_isAuthorized(tokenId, msg.sender)) revert NotAlienOwner(tokenId);
        delete _equipped[tokenId][layer];
        emit Unequipped(tokenId, layer, msg.sender);
    }

    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    function itemCount() external view returns (uint256) {
        return _items.length - 1;
    }

    function getItem(uint256 itemId) external view returns (Item memory) {
        return _item(itemId);
    }

    function equipped(uint256 tokenId, uint8 layer) external view returns (uint256) {
        return _equipped[tokenId][layer];
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    function _item(uint256 itemId) internal view returns (Item storage) {
        if (itemId == 0 || itemId >= _items.length) revert UnknownItem(itemId);
        return _items[itemId];
    }

    function _isAuthorized(uint256 tokenId, address who) internal view returns (bool) {
        address owner = alien.ownerOf(tokenId);
        return owner == who || alien.getApproved(tokenId) == who || alien.isApprovedForAll(owner, who);
    }

    function _validate(
        uint8 layer,
        uint16 minEnergy,
        uint8 x,
        uint8 y,
        uint8 width,
        uint8 height,
        uint256 price,
        string calldata name,
        string calldata uri
    ) internal pure {
        if (layer >= LAYER_COUNT) revert BadLayer(layer);
        if (width == 0 || height == 0) revert BadRect();
        if (uint256(x) + width > CANVAS || uint256(y) + height > CANVAS) revert BadRect();
        if (price == 0 && minEnergy == 0) revert NeedsGate();
        if (bytes(name).length == 0 || bytes(uri).length == 0) revert BadText();
        if (!_safeText(name) || !_safeText(uri)) revert BadText();
    }

    /// @dev No quote/angle brackets/backslash: this text goes straight into JSON and SVG.
    function _safeText(string calldata s) internal pure returns (bool) {
        bytes calldata b = bytes(s);
        for (uint256 i = 0; i < b.length; ++i) {
            bytes1 c = b[i];
            if (c == '"' || c == '<' || c == '>' || c == "\\" || c == 0x0a || c == 0x0d) return false;
        }
        return true;
    }
}
