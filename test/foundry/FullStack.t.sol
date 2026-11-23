// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseTest} from "./BaseTest.sol";
import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";
import {NemesisInventory} from "../../contracts/robinhood/NemesisInventory.sol";
import {MissionTypes} from "../../contracts/shared/MissionTypes.sol";
import {IERC6551Executable} from "erc6551/interfaces/IERC6551Executable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {MockERC20} from "../../contracts/mocks/InventoryMocks.sol";

/**
 * @title FullStackTest
 * @dev The end-to-end path a holder actually walks, in one place:
 *
 *        mint -> art -> LayerZero message -> energy credit -> merkle settlement -> metadata
 *        inventory account -> deposit -> transfer -> custody follows the token
 *        redeem guard -> assets block the burn
 *
 *      Everything here runs against the real Tokenbound bytecode (etched at its canonical
 *      addresses) and the real MissionReceiver, not a stand-in.
 */
contract FullStackTest is BaseTest {
    // ---------------------------------------------------------------------
    // 1. The mutation pipeline, from the wire to the tokenURI
    // ---------------------------------------------------------------------

    function test_FullPipeline_MessageSettlesAndChangesMetadata() public {
        _mint(1, alice);

        vm.startPrank(owner);
        data.storePixelData(1, _sprite());
        vm.stopPrank();

        // Metadata before anything happened. tokenURI is a base64 data URI, so decode first.
        string memory before = _json(alien.tokenURI(1));
        assertTrue(_contains(before, '"Status","value":"Dormant"'));
        assertFalse(_contains(before, "Xenomorph"), "nothing revealed yet");

        // A mission arrives from ApeChain: 100,000 GEM burned into BIOLOGY, blind target (PreAsk).
        MissionTypes.MissionOrder memory o = _order(
            MissionTypes.ACT_IDENTIFY,
            1,
            alice,
            100_000 ether,
            MissionTypes.CAT_BIOLOGY,
            MissionTypes.SLOT_SPECIES,
            MissionTypes.ParamTiming.PreAsk,
            0,
            1
        );
        bytes32 guid = _deliver(o);

        // Energy and category were credited on receipt.
        assertEq(alien.energy(1), 100);
        assertTrue(alien.categoryUnlocked(1, MissionTypes.CAT_BIOLOGY));

        // Metadata already reflects the energy, before the trait is settled.
        assertTrue(_contains(_json(alien.tokenURI(1)), '"Status","value":"Awakened"'));

        // A bystander settles the activation with the offchain proof.
        vm.prank(bob);
        receiver.settleIdentify(guid, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES, proofFor(l0));

        string memory afterJson = _json(alien.tokenURI(1));
        assertTrue(_contains(afterJson, "Xenomorph"), "revealed trait must reach the metadata");
        assertTrue(_contains(afterJson, '"Status","value":"Awakened"'));
    }

    // ---------------------------------------------------------------------
    // 2. ERC-6551 custody
    // ---------------------------------------------------------------------

    function test_InventoryCustodyFollowsTheToken() public {
        _mint(1, alice);
        address account = alien.createInventory(1);
        assertTrue(alien.inventoryExists(1));
        assertEq(account, alien.inventoryOf(1));

        // Deposit an ERC-20 straight into the account.
        MockERC20 token = new MockERC20();
        token.mint(account, 500 ether);

        // Move the Alien; the same account address stays bound to it, and custody follows.
        vm.prank(alice);
        alien.transferFrom(alice, bob, 1);
        assertEq(alien.ownerOf(1), bob);
        assertEq(alien.inventoryOf(1), account, "address is CREATE2-derived, never changes");
        assertEq(token.balanceOf(account), 500 ether);

        // The old owner can no longer move funds.
        vm.prank(alice);
        vm.expectRevert();
        IERC6551Executable(account).execute(address(token), 0, abi.encodeCall(IERC20.transfer, (alice, 1 ether)), 0);

        // The new owner can.
        vm.prank(bob);
        IERC6551Executable(account).execute(address(token), 0, abi.encodeCall(IERC20.transfer, (bob, 500 ether)), 0);
        assertEq(token.balanceOf(bob), 500 ether);
    }

    // ---------------------------------------------------------------------
    // 3. The redemption guard
    // ---------------------------------------------------------------------

    function test_RedeemIsBlockedWhileTheInventoryHoldsAssets() public {
        _mint(1, alice);
        address account = alien.createInventory(1);

        MockERC20 token = new MockERC20();
        token.mint(account, 1 ether);

        NemesisInventory.Asset[] memory declared = new NemesisInventory.Asset[](1);
        declared[0] = NemesisInventory.Asset({
            kind: NemesisInventory.AssetKind.ERC20,
            token: address(token),
            id: 0,
            amount: 0
        });

        vm.prank(alice);
        vm.expectRevert();
        alien.redeem(1, declared, "");

        // Still owned: the burn never happened.
        assertEq(alien.ownerOf(1), alice);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    /// @dev Deterministic sprite, dense enough that the SVG loop is genuinely exercised.
    function _sprite() internal pure returns (bytes memory px) {
        px = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < 576; i++) {
            uint256 h = uint256(keccak256(abi.encode(i, "px")));
            px[i * 3] = h % 3 == 0 ? bytes1(uint8(0x0b)) : bytes1(uint8(h >> 8));
            px[i * 3 + 1] = h % 3 == 0 ? bytes1(uint8(0x0e)) : bytes1(uint8(h >> 16));
            px[i * 3 + 2] = h % 3 == 0 ? bytes1(uint8(0x14)) : bytes1(uint8(h >> 24));
        }
    }

    /// @dev Strip the `data:application/json;base64,` prefix and decode the JSON payload.
    function _json(string memory uri) internal pure returns (string memory) {
        bytes memory b = bytes(uri);
        uint256 start = 29; // length of "data:application/json;base64,"
        bytes memory payload = new bytes(b.length - start);
        for (uint256 i = 0; i < payload.length; i++) {
            payload[i] = b[start + i];
        }
        return string(Base64.decode(string(payload)));
    }

    function _contains(string memory haystack, string memory needle) internal pure returns (bool) {
        bytes memory a = bytes(haystack);
        bytes memory n = bytes(needle);
        if (n.length == 0 || a.length < n.length) return false;
        for (uint256 i = 0; i + n.length <= a.length; i++) {
            bool hit = true;
            for (uint256 j = 0; j < n.length; j++) {
                if (a[i + j] != n[j]) {
                    hit = false;
                    break;
                }
            }
            if (hit) return true;
        }
        return false;
    }
}
