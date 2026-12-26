// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {AlienWardrobe} from "../contracts/robinhood/AlienWardrobe.sol";
import {IAlienWardrobe} from "../contracts/interfaces/IAlienWardrobe.sol";

/**
 * @title SetWardrobeItems
 * @notice Upserts the dynamic-layer catalogue of AlienWardrobe from a JSON file.
 *
 * @dev The script is an upsert, not an append:
 *        - an entry with an `id` updates that item (rename it, move it, reprice it)
 *        - without `id`, it looks for an item with the same `name` and updates it
 *        - if neither, it calls addItem
 *
 *      The file lives at script/data/wardrobe-items.json (copy the .example.json).
 *      Fields, in the contract's terms:
 *
 *        layer      0 Background | 1 Hat | 2 Accessory
 *        name       trait value shown in the metadata
 *        uri        image URL (https, ipfs, or a data: URI); no quotes or angle brackets
 *        price      in the payment token set on the wardrobe (ApeCoin), 0 = no price
 *        minEnergy  minimum reactor energy to equip, 0 = no gate
 *        x, y, width, height   rectangle in the 24x24 canvas
 *        enabled    optional, default true
 *
 *      An item needs price > 0 or minEnergy > 0 (the contract enforces it).
 *
 *        make wardrobe-items
 */
contract SetWardrobeItems is Deployment {
    struct ItemInput {
        uint256 id;        // 0 = no id, match by name
        uint8 layer;
        uint16 minEnergy;
        uint8 x;
        uint8 y;
        uint8 width;
        uint8 height;
        uint256 price;
        bool enabled;
        string name;
        string uri;
    }

    function run() external {
        Config memory c = load();
        require(c.rob.wardrobe != address(0), "deployment.json: missing robinhood.wardrobe");

        string memory path = vm.envOr("ITEMS_FILE", string("script/data/wardrobe-items.json"));
        string memory j = vm.readFile(path);

        vm.createSelectFork(c.rob.rpc);
        AlienWardrobe wardrobe = AlienWardrobe(c.rob.wardrobe);

        uint256 count;
        for (uint256 i; ; ++i) {
            if (!vm.keyExistsJson(j, string.concat(".items[", vm.toString(i), "]"))) break;
            count++;
        }
        require(count > 0, "wardrobe items file is empty");

        vm.startBroadcast();
        for (uint256 i; i < count; ++i) {
            ItemInput memory it = _parse(j, string.concat(".items[", vm.toString(i), "]"));
            _apply(wardrobe, it);
        }
        vm.stopBroadcast();

        console2.log("wardrobe items applied:", count);
        console2.log("wardrobe item count now:", wardrobe.itemCount());
    }

    function _parse(string memory j, string memory base) internal view returns (ItemInput memory it) {
        it.id = vm.keyExistsJson(j, string.concat(base, ".id"))
            ? vm.parseJsonUint(j, string.concat(base, ".id"))
            : 0;
        it.layer = uint8(vm.parseJsonUint(j, string.concat(base, ".layer")));
        it.minEnergy = uint16(vm.parseJsonUint(j, string.concat(base, ".minEnergy")));
        it.x = uint8(vm.parseJsonUint(j, string.concat(base, ".x")));
        it.y = uint8(vm.parseJsonUint(j, string.concat(base, ".y")));
        it.width = uint8(vm.parseJsonUint(j, string.concat(base, ".width")));
        it.height = uint8(vm.parseJsonUint(j, string.concat(base, ".height")));
        it.price = vm.parseJsonUint(j, string.concat(base, ".price"));
        it.name = vm.parseJsonString(j, string.concat(base, ".name"));
        it.uri = vm.parseJsonString(j, string.concat(base, ".uri"));
        it.enabled = vm.keyExistsJson(j, string.concat(base, ".enabled"))
            ? vm.parseJsonBool(j, string.concat(base, ".enabled"))
            : true;
    }

    function _apply(AlienWardrobe wardrobe, ItemInput memory it) internal {
        uint256 itemId;

        if (it.id != 0) {
            require(it.id <= wardrobe.itemCount(), "unknown item id");
            itemId = it.id;
            wardrobe.updateItem(itemId, it.layer, it.minEnergy, it.x, it.y, it.width, it.height, it.price, it.name, it.uri);
            console2.log("updated by id", itemId);
        } else {
            itemId = _findByName(wardrobe, it.name);
            if (itemId == 0) {
                itemId = wardrobe.addItem(
                    it.layer, it.minEnergy, it.x, it.y, it.width, it.height, it.price, it.name, it.uri
                );
                console2.log("added", itemId);
            } else {
                wardrobe.updateItem(itemId, it.layer, it.minEnergy, it.x, it.y, it.width, it.height, it.price, it.name, it.uri);
                console2.log("updated by name", itemId);
            }
        }

        if (wardrobe.getItem(itemId).enabled != it.enabled) {
            wardrobe.setItemEnabled(itemId, it.enabled);
        }
    }

    /// @dev Linear scan over the catalogue. Small on purpose: a wardrobe is tens of items.
    function _findByName(AlienWardrobe wardrobe, string memory name) internal view returns (uint256) {
        uint256 n = wardrobe.itemCount();
        for (uint256 i = 1; i <= n; ++i) {
            IAlienWardrobe.Item memory item = wardrobe.getItem(i);
            if (keccak256(bytes(item.name)) == keccak256(bytes(name))) return i;
        }
        return 0;
    }
}
