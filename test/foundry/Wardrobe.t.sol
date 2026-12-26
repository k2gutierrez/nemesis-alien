// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {AlienWardrobe} from "../../contracts/robinhood/AlienWardrobe.sol";
import {AlienRendererV2} from "../../contracts/robinhood/AlienRendererV2.sol";
import {MockERC20} from "../../contracts/mocks/InventoryMocks.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

/**
 * @title WardrobeTest
 * @notice The dynamic layers: owner-managed catalogue, a real cost (or energy gate) to equip,
 *         and both the SVG and the metadata showing the layer.
 */
contract WardrobeTest is BaseTest {
    AlienWardrobe internal wardrobe;
    AlienRendererV2 internal rendererV2;
    MockERC20 internal ape;

    string internal constant SKY = "https://example.org/sky.svg";
    string internal constant HAT = "https://example.org/hat.svg";
    string internal constant ACC = "https://example.org/bottom-right.svg";

    function setUp() public override {
        super.setUp();

        wardrobe = new AlienWardrobe(address(alien));
        rendererV2 = new AlienRendererV2(address(data), address(wardrobe), "Alien Nemesis");
        ape = new MockERC20();

        // The test contract deployed the wardrobe; hand it to the real owner (two-step).
        wardrobe.transferOwnership(owner);
        vm.prank(owner);
        wardrobe.acceptOwnership();

        vm.startPrank(owner);
        wardrobe.setPaymentToken(address(ape));
        wardrobe.setTreasury(owner);
        alien.setRenderer(address(rendererV2));
        vm.stopPrank();
    }

    function _add(
        uint8 layer,
        uint16 minEnergy,
        uint8 x,
        uint8 y,
        uint8 w,
        uint8 h,
        uint256 price,
        string memory name,
        string memory uri
    ) internal returns (uint256) {
        vm.prank(owner);
        return wardrobe.addItem(layer, minEnergy, x, y, w, h, price, name, uri);
    }

    // ---------------------------------------------------------------------
    // Catalogue
    // ---------------------------------------------------------------------

    function test_ItemNeedsAGate() public {
        vm.prank(owner);
        vm.expectRevert(AlienWardrobe.NeedsGate.selector);
        wardrobe.addItem(0, 0, 0, 0, 24, 24, 0, "Sky", SKY);
    }

    function test_ItemMustFitTheCanvas() public {
        vm.prank(owner);
        vm.expectRevert(AlienWardrobe.BadRect.selector);
        wardrobe.addItem(2, 0, 20, 20, 8, 8, 1 ether, "Hat", HAT);
    }

    function test_UriRejectsQuotes() public {
        vm.prank(owner);
        vm.expectRevert(AlienWardrobe.BadText.selector);
        wardrobe.addItem(0, 0, 0, 0, 24, 24, 1 ether, "Sky", 'https://example.org/a"b.svg');
    }

    function test_AddAndRead() public {
        uint256 id = _add(2, 0, 18, 18, 6, 6, 1 ether, "Corner thing", ACC);
        assertEq(id, 1);
        assertEq(wardrobe.itemCount(), 1);
        assertEq(wardrobe.equipped(1, 2), 0);
    }

    function test_OnlyOwnerAdds() public {
        vm.prank(alice);
        vm.expectRevert();
        wardrobe.addItem(0, 0, 0, 0, 24, 24, 1 ether, "Sky", SKY);
    }

    // ---------------------------------------------------------------------
    // Equip
    // ---------------------------------------------------------------------

    function test_EquipChargesThePrice() public {
        _mint(1, alice);
        uint256 id = _add(0, 0, 0, 0, 24, 24, 5 ether, "Sky", SKY);

        ape.mint(alice, 5 ether);
        vm.startPrank(alice);
        ape.approve(address(wardrobe), 5 ether);
        wardrobe.equip(1, id);
        vm.stopPrank();

        assertEq(wardrobe.equipped(1, 0), id);
        assertEq(ape.balanceOf(owner), 5 ether);
    }

    function test_EquipNeedsApproval() public {
        _mint(1, alice);
        uint256 id = _add(0, 0, 0, 0, 24, 24, 5 ether, "Sky", SKY);
        ape.mint(alice, 5 ether);
        vm.prank(alice);
        vm.expectRevert();
        wardrobe.equip(1, id);
    }

    function test_OnlyTheAlienOwnerEquips() public {
        _mint(1, alice);
        uint256 id = _add(0, 0, 0, 0, 24, 24, 5 ether, "Sky", SKY);
        ape.mint(bob, 5 ether);
        vm.startPrank(bob);
        ape.approve(address(wardrobe), 5 ether);
        vm.expectRevert(abi.encodeWithSelector(AlienWardrobe.NotAlienOwner.selector, 1));
        wardrobe.equip(1, id);
        vm.stopPrank();
    }

    function test_EnergyGateBlocksUntilEnough() public {
        _mint(1, alice);
        uint256 id = _add(1, 50, 0, 0, 24, 24, 0, "Hat", HAT);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlienWardrobe.NotEnoughEnergy.selector, 1, 50));
        wardrobe.equip(1, id);

        _credit(1, 1, 50_000 ether); // 1000 GEM per energy -> 50

        vm.prank(alice);
        wardrobe.equip(1, id);
        assertEq(wardrobe.equipped(1, 1), id);
    }

    function test_DisabledItemCannotBeEquipped() public {
        _mint(1, alice);
        uint256 id = _add(0, 0, 0, 0, 24, 24, 5 ether, "Sky", SKY);
        vm.prank(owner);
        wardrobe.setItemEnabled(id, false);
        ape.mint(alice, 5 ether);
        vm.startPrank(alice);
        ape.approve(address(wardrobe), 5 ether);
        vm.expectRevert(abi.encodeWithSelector(AlienWardrobe.ItemDisabled.selector, id));
        wardrobe.equip(1, id);
        vm.stopPrank();
    }

    function test_OwnerGiftsWithoutPayment() public {
        _mint(1, alice);
        uint256 id = _add(2, 0, 18, 18, 6, 6, 20 ether, "Bolt", ACC);
        vm.prank(owner);
        wardrobe.gift(1, id);
        assertEq(wardrobe.equipped(1, 2), id);
    }

    function test_Unequip() public {
        _mint(1, alice);
        uint256 id = _add(0, 0, 0, 0, 24, 24, 5 ether, "Sky", SKY);
        vm.prank(owner);
        wardrobe.gift(1, id);
        vm.prank(alice);
        wardrobe.unequip(1, 0);
        assertEq(wardrobe.equipped(1, 0), 0);
    }

    function test_OnlyOwnerUnequips() public {
        _mint(1, alice);
        uint256 id = _add(0, 0, 0, 0, 24, 24, 5 ether, "Sky", SKY);
        vm.prank(owner);
        wardrobe.gift(1, id);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(AlienWardrobe.NotAlienOwner.selector, 1));
        wardrobe.unequip(1, 0);
    }

    // ---------------------------------------------------------------------
    // Renderer
    // ---------------------------------------------------------------------

    function test_RendererShowsLayerInSvgAndMetadata() public {
        _mint(1, alice);
        vm.prank(owner);
        data.storePixelData(1, new bytes(24 * 24 * 3));

        uint256 bg = _add(0, 0, 0, 0, 24, 24, 1 ether, "Sky", SKY);
        uint256 hat = _add(1, 0, 0, 0, 24, 24, 1 ether, "Crown", HAT);
        uint256 acc = _add(2, 0, 18, 18, 6, 6, 1 ether, "Corner", ACC);
        vm.startPrank(owner);
        wardrobe.gift(1, bg);
        wardrobe.gift(1, hat);
        wardrobe.gift(1, acc);
        vm.stopPrank();

        string memory json = _json(alien.tokenURI(1));
        assertTrue(_contains(json, '"trait_type":"Background","value":"Sky"'), "background trait");
        assertTrue(_contains(json, '"trait_type":"Hat","value":"Crown"'), "hat trait");
        assertTrue(_contains(json, '"trait_type":"Accessory","value":"Corner"'), "accessory trait");

        string memory svg = _svgFromJson(json);
        assertTrue(_contains(svg, '<image href="' ), "image tag present");
        assertTrue(_contains(svg, SKY), "background uri");
        assertTrue(_contains(svg, HAT), "hat uri");
        assertTrue(_contains(svg, ACC), "accessory uri");
        // background is inserted right after the plain canvas rect, i.e. under the sprite
        assertTrue(_contains(svg, 'fill="#0B0E14"/><image href="https://example.org/sky.svg"'), "background under sprite");
        // accessory uses the rectangle the item declared: 18,18 6x6
        assertTrue(_contains(svg, 'x="18" y="18" width="6" height="6"'), "accessory anchored bottom-right");
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _json(string memory uri) internal pure returns (string memory) {
        bytes memory b = bytes(uri);
        uint256 start = 29; // "data:application/json;base64,"
        bytes memory payload = new bytes(b.length - start);
        for (uint256 i = 0; i < payload.length; i++) payload[i] = b[start + i];
        return string(Base64.decode(string(payload)));
    }

    function _svgFromJson(string memory json) internal pure returns (string memory) {
        bytes memory j = bytes(json);
        bytes memory marker = bytes('"image":"data:image/svg+xml;base64,');
        uint256 at = _indexOf(j, marker);
        require(at != type(uint256).max, "no image");
        uint256 start = at + marker.length;
        uint256 end = start;
        while (end < j.length && j[end] != '"') end++;
        bytes memory payload = new bytes(end - start);
        for (uint256 i = 0; i < payload.length; i++) payload[i] = j[start + i];
        return string(Base64.decode(string(payload)));
    }

    function _indexOf(bytes memory haystack, bytes memory needle) internal pure returns (uint256) {
        for (uint256 i = 0; i + needle.length <= haystack.length; i++) {
            bool hit = true;
            for (uint256 j = 0; j < needle.length; j++) {
                if (haystack[i + j] != needle[j]) { hit = false; break; }
            }
            if (hit) return i;
        }
        return type(uint256).max;
    }

    function _contains(string memory haystack, string memory needle) internal pure returns (bool) {
        return _indexOf(bytes(haystack), bytes(needle)) != type(uint256).max;
    }
}
