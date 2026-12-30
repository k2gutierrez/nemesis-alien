// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

import {NemesisAlien} from "../src/robinhood/NemesisAlien.sol";
import {AlienData} from "../src/robinhood/AlienData.sol";
import {AlienRenderer} from "../src/robinhood/AlienRenderer.sol";
import {MissionReceiver} from "../src/robinhood/MissionReceiver.sol";
import {NemesisRedeemer} from "../src/robinhood/NemesisRedeemer.sol";
import {MissionControl} from "../src/apechain/MissionControl.sol";
import {RedemptionVault} from "../src/apechain/RedemptionVault.sol";
import {MockCCIPRouter} from "../src/mocks/MockCCIPRouter.sol";
import {MockGEM, MockVRNG} from "../src/mocks/CrossChainMocks.sol";
import {MockERC721CValidator} from "../src/mocks/MockERC721CValidator.sol";
import {MissionTypes} from "../src/shared/MissionTypes.sol";

/**
 * @title DeployLocal
 * @notice Stands up the WHOLE two-sided system on one anvil chain: both contracts, a mock CCIP
 *         router (synchronous delivery), a mock GEM, a mock vRNG, the vault and a seeded collection.
 *
 * @dev One EVM plays both chains. The router remembers which selector each app belongs to
 *      (`register`), so the source-selector check behaves exactly like the real lane.
 *
 *        anvil --chain-id 31337
 *        make deploy-local
 *        cd ../frontend && npm run dev
 *
 *      Writes ../frontend/.env.local with chain ids 31337 and the localhost RPC.
 *
 *      CCIP route is the default (mock delivers synchronously); the relayer route is enabled with
 *      RELAYER=<addr>, mirroring the production emergency path.
 */
contract DeployLocal is Script {
    address internal constant REGISTRY = 0x000000006551c19487814612e58FE06813775758;
    address internal constant ACCOUNT_PROXY = 0x55266d75D1a14E4572138116aF39863Ed6596E7F;
    address internal constant ACCOUNT_IMPL = 0x41C8f39463A868d3A88af00cd0fe7102F30E44eC;
    address internal constant BURN_SINK = address(0x000000000000000000000000000000000000dEaD);

    uint64 internal constant APECHAIN_SELECTOR = 14894068710063348487;
    uint64 internal constant ROBINHOOD_SELECTOR = 6180753054346818345;

    uint256 internal constant SEED_SUPPLY = 12;
    uint256 internal constant MAX_SUPPLY = 5_000;

    function run() external {
        address deployer = vm.envAddress("SENDER");

        vm.startBroadcast();

        // ---- Robinhood side ----
        AlienData data = new AlienData(deployer);
        AlienRenderer renderer = new AlienRenderer(address(data), "Alien Nemesis");
        MockERC721CValidator validator = new MockERC721CValidator();

        NemesisAlien alien = new NemesisAlien(
            deployer, MAX_SUPPLY, deployer, 500, address(validator), REGISTRY, ACCOUNT_PROXY, ACCOUNT_IMPL, bytes32(0)
        );

        // ---- mock transports and ApeChain side ----
        MockCCIPRouter router = new MockCCIPRouter();
        MockGEM gem = new MockGEM();
        MockVRNG vrng = new MockVRNG();
        RedemptionVault vault = new RedemptionVault(address(gem), deployer);

        MissionReceiver receiver = new MissionReceiver(address(router), deployer, address(alien), APECHAIN_SELECTOR, address(0));
        MissionControl control = new MissionControl(
            address(router),
            deployer,
            ROBINHOOD_SELECTOR,
            address(receiver),
            address(gem),
            address(0),
            address(vrng),
            address(vault),
            BURN_SINK
        );

        NemesisRedeemer redeemer = new NemesisRedeemer(address(alien));

        router.register(APECHAIN_SELECTOR, address(control));
        router.register(ROBINHOOD_SELECTOR, address(receiver));

        // ---- wiring ----
        alien.setAlienData(address(data));
        alien.setRenderer(address(renderer));
        alien.setMinter(deployer, true);
        alien.setRedemptionDispatcher(address(receiver));
        alien.setMissionReceiver(address(receiver));
        data.setMutator(address(alien));

        receiver.setApechainControl(address(control));
        receiver.setDefaultRoute(MissionReceiver.Route.CCIP);
        receiver.setCcipEnabled(true);

        control.setRobinhoodReceiver(address(receiver));
        control.setDefaultRoute(MissionControl.Route.CCIP);
        control.setCcipEnabled(true);

        // local prices: 1 GEM each, 2 for Breach
        control.setParams(MissionTypes.ACT_IDENTIFY, 1 ether, true);
        control.setParams(MissionTypes.ACT_EXTRACT_DNA, 1 ether, true);
        control.setParams(MissionTypes.ACT_BREACH, 2 ether, true);
        control.setParams(MissionTypes.ACT_FIRST_CONTACT, 1 ether, true);
        control.setParams(MissionTypes.ACT_MUTATION, 1 ether, true);
        control.setParams(MissionTypes.ACT_FEED, 1 ether, true);

        vault.setMissionControl(address(control));

        alien.setEconomics(1 ether, 3, 10, 10 ether);
        alien.setRedemptionPolicy(100 ether, 1 ether);

        // optional: enable the emergency relayer route in the local deployment
        address relayer = vm.envOr("RELAYER", address(0));
        if (relayer != address(0)) {
            control.setRelayer(relayer);
            control.setRelayerEnabled(true);
            receiver.setRelayer(relayer);
            receiver.setRelayerEnabled(true);
        }

        _seedArt(data, SEED_SUPPLY);
        bytes32 root = _commitDemoRoot(alien);

        if (vm.envOr("OPEN_MINT", true)) {
            alien.setOpenMint(true);
            alien.setOpenMintCap(uint256(vm.envOr("OPEN_MINT_CAP", uint256(2))));
        }

        alien.batchMint(deployer, SEED_SUPPLY);
        gem.mint(deployer, 1_000_000 ether);
        // fund the redemption vault so the redeem flow works out of the box
        gem.approve(address(vault), type(uint256).max);
        vault.fund(100_000 ether);

        vm.stopBroadcast();

        console2.log("");
        console2.log("=== local deployment (both sides, one anvil) ===");
        console2.log("deployer        ", deployer);
        console2.log("CCIP mock router", address(router));
        console2.log("Mock GEM        ", address(gem));
        console2.log("Mock vRNG       ", address(vrng));
        console2.log("AlienData       ", address(data));
        console2.log("AlienRenderer   ", address(renderer));
        console2.log("Validator(721C) ", address(validator));
        console2.log("NemesisAlien    ", address(alien));
        console2.log("MissionReceiver ", address(receiver));
        console2.log("MissionControl  ", address(control));
        console2.log("RedemptionVault ", address(vault));
        console2.log("NemesisRedeemer ", address(redeemer));
        console2.log("trait root      ", vm.toString(root));
        console2.log("tokens minted   ", SEED_SUPPLY);
        console2.log("GEM to deployer ", gem.balanceOf(deployer));
        console2.log("");
        console2.log("wrote ../frontend/.env.local");

        _writeEnv(data, alien, receiver, control, vault, gem, vrng, router, root);

        console2.log("");
        console2.log("Try:");
        console2.log("  cast call", address(alien), "--rpc-url http://127.0.0.1:8545 \\");
        console2.log("    \"tokenURI(uint256)(string)\" 1");
    }

    // ---------------------------------------------------------------------
    // env for the frontend
    // ---------------------------------------------------------------------

    function _writeEnv(
        AlienData data,
        NemesisAlien alien,
        MissionReceiver receiver,
        MissionControl control,
        RedemptionVault vault,
        MockGEM gem,
        MockVRNG vrng,
        MockCCIPRouter router,
        bytes32 root
    ) internal {
        string memory localRpc = vm.envOr("LOCAL_RPC", string("http://127.0.0.1:8545"));
        string memory out = string.concat("# generated by DeployLocal for anvil\n");
        out = string.concat(out, "NEXT_PUBLIC_CHAIN_ID=31337\n");
        out = string.concat(out, "NEXT_PUBLIC_APE_CHAIN_ID=31337\n");
        out = string.concat(out, "NEXT_PUBLIC_LOCAL_RPC=", localRpc, "\n");
        out = string.concat(out, "NEXT_PUBLIC_ALIEN=", vm.toString(address(alien)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_ALIEN_DATA=", vm.toString(address(data)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_MISSION_RECEIVER=", vm.toString(address(receiver)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_MISSION_CONTROL=", vm.toString(address(control)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_VAULT=", vm.toString(address(vault)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_GEM=", vm.toString(address(gem)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_VRNG=", vm.toString(address(vrng)), "\n");
        out = string.concat(out, "NEXT_PUBLIC_VRNG_KIND=mock\n");
        out = string.concat(out, "NEXT_PUBLIC_BURN_SINK=", vm.toString(BURN_SINK), "\n");
        out = string.concat(out, "NEXT_PUBLIC_TRAIT_ROOT=", vm.toString(root), "\n");
        out = string.concat(out, "NEXT_PUBLIC_CCIP_ROUTER=", vm.toString(address(router)), "\n");
        vm.writeFile("../frontend/.env.local", out);
        vm.writeFile("deployments/local.env", out);
    }

    // ---------------------------------------------------------------------
    // Art (deterministic sprite for the seeded tokens)
    // ---------------------------------------------------------------------

    function _sprite(uint256 seed) internal pure returns (bytes memory px) {
        px = new bytes(24 * 24 * 3);
        for (uint256 i = 0; i < 576; i++) {
            px[i * 3] = 0x0b;
            px[i * 3 + 1] = 0x0e;
            px[i * 3 + 2] = 0x14;
        }

        for (uint256 y = 0; y < 24; y++) {
            for (uint256 x = 0; x < 12; x++) {
                uint256 h = uint256(keccak256(abi.encode(seed, x, y)));
                if (h % 100 >= 42) continue;

                (bytes1 r, bytes1 g, bytes1 b) = _colour(h);
                uint256 left = (y * 24 + x) * 3;
                uint256 right = (y * 24 + (23 - x)) * 3;
                px[left] = r;
                px[left + 1] = g;
                px[left + 2] = b;
                px[right] = r;
                px[right + 1] = g;
                px[right + 2] = b;
            }
        }
    }

    function _colour(uint256 h) internal pure returns (bytes1 r, bytes1 g, bytes1 b) {
        uint8 k = uint8(h >> 8) % 4;
        if (k == 0) return (0x9b, 0x5d, 0xe5);
        if (k == 1) return (0x3d, 0xd6, 0x8c);
        if (k == 2) return (0xff, 0x6b, 0x3d);
        return (0x6c, 0x9f, 0xf5);
    }

    function _seedArt(AlienData data, uint256 supply) internal {
        uint256 chunk = 3;
        for (uint256 start = 0; start < supply; start += chunk) {
            uint256 n = supply - start < chunk ? supply - start : chunk;
            uint256[] memory ids = new uint256[](n);
            bytes[] memory pixels = new bytes[](n);
            for (uint256 i = 0; i < n; i++) {
                ids[i] = start + i + 1;
                pixels[i] = _sprite(start + i + 1);
            }
            data.batchStorePixelData(ids, pixels);
        }
    }

    // ---------------------------------------------------------------------
    // Sealed trait table (demo root)
    // ---------------------------------------------------------------------

    function _commitDemoRoot(NemesisAlien alien) internal returns (bytes32 root) {
        bytes32 external_ = vm.envOr("TRAIT_ROOT", bytes32(0));
        if (external_ != bytes32(0)) {
            alien.commitTraitRoot(external_);
            return external_;
        }

        bytes32 s0 = keccak256("salt.species");
        bytes32 s1 = keccak256("salt.armor");
        bytes32 s2 = keccak256("salt.weakness");
        bytes32 s3 = keccak256("salt.mutation");

        bytes32 l0 = _leaf(1, MissionTypes.SLOT_BODY, "Green", s0);
        bytes32 l1 = _leaf(1, MissionTypes.SLOT_CLOTHES, "White shirt", s1);
        bytes32 l2 = _leaf(1, MissionTypes.SLOT_MAIN, "Frame", s2);
        bytes32 l3 = _leaf(1, MissionTypes.SLOT_NECK, "Silver chain", s3);

        root = _pair(_pair(l0, l1), _pair(l2, l3));
        alien.commitTraitRoot(root);
    }

    function _leaf(uint256 alienId, uint8 slot, string memory value, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(alienId, slot, value, salt))));
    }

    function _pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}
