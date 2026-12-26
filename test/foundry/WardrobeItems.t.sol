// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {SetWardrobeItems} from "../../script/SetWardrobeItems.s.sol";
import {AlienWardrobe} from "../../contracts/robinhood/AlienWardrobe.sol";
import {IAlienWardrobe} from "../../contracts/interfaces/IAlienWardrobe.sol";

/// @dev Exposes the script's internal parsing/upsert to a test.
contract ItemsHarness is SetWardrobeItems {
    function parse(string memory j, string memory base) external view returns (ItemInput memory) {
        return _parse(j, base);
    }

    function applyItem(AlienWardrobe w, ItemInput memory it) external {
        _apply(w, it);
    }
}

contract WardrobeItemsTest is BaseTest {
    ItemsHarness internal harness;
    AlienWardrobe internal wardrobe;
    string internal j;

    function setUp() public override {
        super.setUp();
        harness = new ItemsHarness();
        wardrobe = new AlienWardrobe(address(alien));
        wardrobe.transferOwnership(address(harness));
        vm.prank(address(harness));
        wardrobe.acceptOwnership();
        j = vm.readFile("script/data/wardrobe-items.example.json");
    }

    function test_ParsesTheExampleFile() public {
        SetWardrobeItems.ItemInput memory a = harness.parse(j, ".items[0]");
        assertEq(a.layer, 0);
        assertEq(a.minEnergy, 25);
        assertEq(a.name, "Example backdrop");
        assertEq(a.price, 0);
        assertEq(a.width, 24);
        assertTrue(a.enabled);

        SetWardrobeItems.ItemInput memory c = harness.parse(j, ".items[2]");
        assertEq(c.layer, 2);
        assertEq(c.x, 18);
        assertEq(c.y, 18);
        assertEq(c.width, 6);
        assertEq(c.height, 6);
        assertEq(c.price, 250 ether);
    }

    function test_ApplyAddsThenUpdatesByName() public {
        harness.applyItem(wardrobe, harness.parse(j, ".items[0]"));
        assertEq(wardrobe.itemCount(), 1);

        IAlienWardrobe.Item memory a = wardrobe.getItem(1);
        assertEq(a.layer, 0);
        assertEq(a.minEnergy, 25);
        assertEq(a.name, "Example backdrop");

        // same name -> update, not a second item
        harness.applyItem(wardrobe, harness.parse(j, ".items[0]"));
        assertEq(wardrobe.itemCount(), 1);
    }

    function test_ApplyByExplicitId() public {
        harness.applyItem(wardrobe, harness.parse(j, ".items[0]"));

        // add a 'id' through a tiny JSON of our own: reuse the example's fields but pin id=1
        string memory one = '{"items":[{"id":1,"layer":2,"name":"Renamed","uri":"ipfs://x","price":"1","minEnergy":0,"x":0,"y":0,"width":4,"height":4}]}';
        SetWardrobeItems.ItemInput memory it = harness.parse(one, ".items[0]");
        harness.applyItem(wardrobe, it);

        assertEq(wardrobe.itemCount(), 1);
        IAlienWardrobe.Item memory a = wardrobe.getItem(1);
        assertEq(a.layer, 2);
        assertEq(a.name, "Renamed");
    }

    function test_ApplyDisabledByDefaultStaysEnabled() public {
        harness.applyItem(wardrobe, harness.parse(j, ".items[0]"));
        assertTrue(wardrobe.getItem(1).enabled);
    }
}
