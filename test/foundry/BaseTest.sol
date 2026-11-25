// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {NemesisAlien} from "../../contracts/robinhood/NemesisAlien.sol";
import {AlienData} from "../../contracts/robinhood/AlienData.sol";
import {AlienRenderer} from "../../contracts/robinhood/AlienRenderer.sol";
import {MissionReceiver} from "../../contracts/robinhood/MissionReceiver.sol";
import {NemesisRedeemer} from "../../contracts/robinhood/NemesisRedeemer.sol";
import {MockLZEndpoint} from "../../contracts/mocks/MockLZEndpoint.sol";
import {MockTransferValidator} from "../../contracts/mocks/MockTransferValidator.sol";
import {MockERC20, MockERC721, MockERC1155} from "../../contracts/mocks/InventoryMocks.sol";
import {MissionTypes} from "../../contracts/shared/MissionTypes.sol";
import {IAlienData} from "../../contracts/interfaces/IAlienData.sol";

/**
 * @title BaseTest
 * @notice Shared deployment + the sealed-merkle fixture, ported from the Hardhat suite.
 *
 * The Tokenbound stack is installed from the same mainnet bytecode dump the Hardhat tests use
 * (`test/fixtures/tokenbound-robinhood.json`), so the ERC-6551 behaviour exercised here is the
 * real AccountV3 logic rather than a stand-in.
 */
abstract contract BaseTest is Test {
    // Canonical ERC-6551 / Tokenbound addresses on Robinhood Chain (4663).
    address internal constant REGISTRY = 0x000000006551c19487814612e58FE06813775758;
    address internal constant ACCOUNT_PROXY = 0x55266d75D1a14E4572138116aF39863Ed6596E7F;
    address internal constant ACCOUNT_IMPL = 0x41C8f39463A868d3A88af00cd0fe7102F30E44eC;
    address internal constant GUARDIAN = 0x2FE5ccb0d7Ea195FEb87987d3573F9fcCE2b5D57;
    address internal constant MULTICALL_FORWARDER = 0xcA1167915584462449EE5b4Ea51c37fE81eCDCCD;

    uint32 internal constant APECHAIN_EID = 30312;
    address internal constant APECHAIN_SENDER = address(0xA9E);

    uint256 internal constant MAX_SUPPLY = 5_000;

    address internal owner = makeAddr("owner");
    address internal minter = makeAddr("minter");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal royaltyReceiver = makeAddr("royaltyReceiver");

    NemesisAlien internal alien;
    AlienData internal data;
    AlienRenderer internal renderer;
    MissionReceiver internal receiver;
    NemesisRedeemer internal redeemer;
    MockLZEndpoint internal endpoint;
    MockTransferValidator internal validator;

    // ---- sealed trait fixture: four leaves for Alien #1 ----
    bytes32 internal constant SALT_SPECIES = keccak256("salt.species");
    bytes32 internal constant SALT_ARMOR = keccak256("salt.armor");
    bytes32 internal constant SALT_WEAKNESS = keccak256("salt.weakness");
    bytes32 internal constant SALT_MUTATION = keccak256("salt.mutation");

    string internal constant V_SPECIES = "Xenomorph";
    string internal constant V_ARMOR = "Chitin";
    string internal constant V_WEAKNESS = "Light";
    string internal constant V_MUTATION = "Stable";

    bytes32 internal l0;
    bytes32 internal l1;
    bytes32 internal l2;
    bytes32 internal l3;
    bytes32 internal root;

    function setUp() public virtual {
        _installTokenbound();

        data = new AlienData(owner);
        renderer = new AlienRenderer(address(data), "Nemesis");
        validator = new MockTransferValidator();
        endpoint = new MockLZEndpoint();
        endpoint.setNativeFee(0); // tests that care about fees set it explicitly

        alien = new NemesisAlien(
            owner,
            MAX_SUPPLY,
            royaltyReceiver,
            500,
            address(validator),
            REGISTRY,
            ACCOUNT_PROXY,
            ACCOUNT_IMPL,
            bytes32(0)
        );

        receiver = new MissionReceiver(address(endpoint), owner, address(alien), APECHAIN_EID);
        redeemer = new NemesisRedeemer(address(alien));

        _buildTree();

        vm.startPrank(owner);
        alien.setAlienData(address(data));
        alien.setRenderer(address(renderer));
        alien.setMissionReceiver(address(receiver));
        alien.setMinter(minter, true);
        alien.setRedemptionDispatcher(address(receiver));
        // Redemption must be priced, otherwise `redeem` refuses to burn anything for free.
        alien.setRedemptionPolicy(100 ether, 1 ether);
        receiver.setApechainPeer(APECHAIN_SENDER);
        // The Alien is the caller of AlienData, so IT is the mutator -- not the receiver.
        data.setMutator(address(alien));
        alien.commitTraitRoot(root);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------------
    // Tokenbound install
    // ---------------------------------------------------------------------

    function _installTokenbound() internal {
        string memory json = vm.readFile("test/fixtures/tokenbound-robinhood.json");
        vm.etch(REGISTRY, vm.parseJsonBytes(json, ".contracts.registry.code"));
        vm.etch(ACCOUNT_PROXY, vm.parseJsonBytes(json, ".contracts.accountProxy.code"));
        vm.etch(ACCOUNT_IMPL, vm.parseJsonBytes(json, ".contracts.accountImpl.code"));
        vm.etch(GUARDIAN, vm.parseJsonBytes(json, ".contracts.guardian.code"));
        vm.etch(MULTICALL_FORWARDER, vm.parseJsonBytes(json, ".contracts.multicallForwarder.code"));
    }

    // ---------------------------------------------------------------------
    // Merkle fixture
    // ---------------------------------------------------------------------

    function leafOf(uint256 alienId, uint8 slot, string memory value, bytes32 salt)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(bytes.concat(keccak256(abi.encode(alienId, slot, value, salt))));
    }

    function pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function _buildTree() internal {
        l0 = leafOf(1, MissionTypes.SLOT_SPECIES, V_SPECIES, SALT_SPECIES);
        l1 = leafOf(1, MissionTypes.SLOT_ARMOR, V_ARMOR, SALT_ARMOR);
        l2 = leafOf(1, MissionTypes.SLOT_WEAKNESS, V_WEAKNESS, SALT_WEAKNESS);
        l3 = leafOf(1, MissionTypes.SLOT_MUTATION, V_MUTATION, SALT_MUTATION);
        root = pair(pair(l0, l1), pair(l2, l3));
    }

    /// @dev OZ's MerkleProof hashes sorted pairs, so any consistent pairing yields a valid proof.
    function proofFor(bytes32 leaf) internal view returns (bytes32[] memory p) {
        bytes32 h01 = pair(l0, l1);
        bytes32 h23 = pair(l2, l3);
        p = new bytes32[](2);
        if (leaf == l0) {
            p[0] = l1;
            p[1] = h23;
        } else if (leaf == l1) {
            p[0] = l0;
            p[1] = h23;
        } else if (leaf == l2) {
            p[0] = l3;
            p[1] = h01;
        } else {
            p[0] = l2;
            p[1] = h01;
        }
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _mint(uint256 qty, address to) internal {
        vm.prank(minter);
        alien.batchMint(to, qty);
    }

    function _credit(uint256 alienId, uint8 category, uint256 amount) internal {
        vm.prank(address(receiver));
        alien.creditBurn(alienId, category, amount);
    }

    function _order(
        uint8 activationId,
        uint256 alienId,
        address burner,
        uint256 amount,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing,
        uint256 randomness,
        uint64 srcNonce
    ) internal pure returns (MissionTypes.MissionOrder memory) {
        return MissionTypes.MissionOrder({
            schemaVersion: MissionTypes.SCHEMA_VERSION,
            activationId: activationId,
            alienId: alienId,
            protagonistId: 1,
            burner: burner,
            amount: amount,
            categoryId: categoryId,
            slot: slot,
            timing: timing,
            randomness: randomness,
            srcNonce: srcNonce
        });
    }

    uint64 internal _guidNonce;

    function _deliver(MissionTypes.MissionOrder memory o) internal returns (bytes32 guid) {
        guid = keccak256(abi.encode("guid", _guidNonce++));
        endpoint.deliver(
            address(receiver), APECHAIN_EID, APECHAIN_SENDER, _guidNonce, guid, MissionTypes.encodeMission(o)
        );
    }
}
