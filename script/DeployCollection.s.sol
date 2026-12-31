// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

import {NemesisAlien} from "../src/robinhood/NemesisAlien.sol";
import {AlienData} from "../src/robinhood/AlienData.sol";
import {AlienRenderer} from "../src/robinhood/AlienRenderer.sol";
import {MissionReceiver} from "../src/robinhood/MissionReceiver.sol";
import {NemesisRedeemer} from "../src/robinhood/NemesisRedeemer.sol";
import {MockCCIPRouter} from "../src/mocks/MockCCIPRouter.sol";
import {MockERC721CValidator} from "../src/mocks/MockERC721CValidator.sol";
import {LocalMissionSimulator} from "../src/mocks/LocalMissionSimulator.sol";
import {MissionTypes} from "../src/shared/MissionTypes.sol";

/**
 * @title DeployLocal
 * @notice Stands up the whole Robinhood-side stack on a local chain (anvil), wires it, stores
 *         art for `SEED_SUPPLY` tokens, commits a demo trait root and prints everything a
 *         frontend or a script needs.
 *
 * @dev Run against anvil:
 *
 *          anvil
 *          bash scripts/local/install-tokenbound.sh        # ERC-6551 stack at canonical addresses
 *          forge script script/DeployLocal.s.sol \
 *              --rpc-url http://127.0.0.1:8545 --broadcast
 *
 *      The Alien's `missionReceiver` is pointed at `LocalMissionSimulator`, not at the real
 *      `MissionReceiver`, because there is no ApeChain side to send messages yet. The real
 *      receiver is still deployed so its wiring can be exercised; switch with
 *      `setMissionReceiver` when a transport exists.
 */
contract DeployCollection is Deployment {
    // Canonical ERC-6551 / Tokenbound addresses on Robinhood Chain. They must stay canonical:
    // AccountV3 and AccountProxy have their references baked into the runtime bytecode.
    address internal constant REGISTRY = 0x000000006551c19487814612e58FE06813775758;
    address internal constant ACCOUNT_PROXY = 0x55266d75D1a14E4572138116aF39863Ed6596E7F;
    address internal constant ACCOUNT_IMPL = 0x41C8f39463A868d3A88af00cd0fe7102F30E44eC;

    uint64 internal constant APECHAIN_SELECTOR = 14894068710063348487;

    uint256 internal constant SEED_SUPPLY = 12;
    uint256 internal constant MAX_SUPPLY = 5_000;

    function run() external {
        // Seeded by the Makefile / deploy script from `cast wallet address --account $ACCOUNT`.
        // Reading msg.sender here would return Foundry's default sender, not the keystore account.
        address deployer = vm.envAddress("SENDER");

        vm.startBroadcast();

        AlienData data = new AlienData(deployer);
        AlienRenderer renderer = new AlienRenderer(address(data), "Alien Nemesis");
        // On a real network pass VALIDATOR=<Limit Break validator, e.g. 0xA000027A9B2802E1ddf7000061001e5c005A0000>.
        // Without it a MockERC721CValidator is deployed: fine for anvil, but NO enforcement.
        address validatorAddr = vm.envOr("VALIDATOR", address(0));
        if (validatorAddr == address(0)) {
            MockERC721CValidator mockValidator = new MockERC721CValidator();
            validatorAddr = address(mockValidator);
            console2.log("WARNING: no VALIDATOR env -> deployed MockERC721CValidator (no enforcement)");
        } else if (validatorAddr.code.length == 0) {
            revert("VALIDATOR has no code on this chain");
        }
        // On a real network RH_CCIP_ROUTER is set and the mock is skipped.
        address routerAddr = vm.envOr("RH_CCIP_ROUTER", address(0));
        if (routerAddr == address(0)) {
            MockCCIPRouter mockRouter = new MockCCIPRouter();
            routerAddr = address(mockRouter);
        }

        NemesisAlien alien = new NemesisAlien(
            deployer, MAX_SUPPLY, deployer, 500, validatorAddr, REGISTRY, ACCOUNT_PROXY, ACCOUNT_IMPL, bytes32(0)
        );

        uint64 apeSelector = uint64(vm.envOr("APECHAIN_SELECTOR", uint256(APECHAIN_SELECTOR)));
        address apeControl = vm.envOr("APECHAIN_CONTROL", address(0));
        MissionReceiver receiver = new MissionReceiver(routerAddr, deployer, address(alien), apeSelector, apeControl);
        NemesisRedeemer redeemer = new NemesisRedeemer(address(alien));
        LocalMissionSimulator sim = new LocalMissionSimulator(address(alien));

        // Optional post-deploy validator policy (owner is the deployer here).
        uint256 levelRaw = vm.envOr("TRANSFER_SECURITY_LEVEL", uint256(999));
        if (levelRaw != 999) alien.setTransferSecurityLevel(uint8(levelRaw));
        uint256 listRaw = vm.envOr("OPERATOR_LIST_ID", uint256(999));
        if (listRaw != 999) alien.applyOperatorList(uint120(listRaw));

        alien.setAlienData(address(data));
        alien.setRenderer(address(renderer));
        alien.setMinter(deployer, true);
        alien.setRedemptionDispatcher(address(receiver));
        // The simulator is only for local rehearsals. A build with a real lane must accept
        // deliveries from the MissionReceiver, or every message reverts with OnlyMissionReceiver.
        bool useSim = vm.envOr("USE_SIMULATOR", false);
        alien.setMissionReceiver(useSim ? address(sim) : address(receiver));
        data.setMutator(address(alien));

        // ---- collection identity and cheap economics ----
        alien.setCollectionName("Alien Nemesis", "NEMESIS");
        alien.setEconomics(
            uint256(vm.envOr("GEM_PER_ENERGY", uint256(1 ether))),
            uint256(vm.envOr("ENERGY_AWAKENED", uint256(3))),
            uint256(vm.envOr("ENERGY_EVOLVED", uint256(10))),
            uint256(vm.envOr("UNLOCK_THRESHOLD", uint256(10 ether)))
        );

        // ---- paid mint in the ApeCoin ERC-20 on Robinhood ----
        address apeToken = vm.envOr("APE_TOKEN", address(0));
        if (apeToken != address(0)) {
            alien.setApeMint(
                apeToken,
                uint256(vm.envOr("APE_MINT_PRICE", uint256(0))),
                vm.envOr("MINT_TREASURY", deployer)
            );
            uint256 apeCap = vm.envOr("APE_MINT_CAP", uint256(0));
            if (apeCap != 0) alien.setApeMintCap(apeCap);
        }
        uint256 ethPrice = vm.envOr("ETH_MINT_PRICE", uint256(0));
        if (ethPrice != 0) {
            alien.setEthMint(ethPrice, vm.envOr("MINT_TREASURY", deployer));
            uint256 ethCap = vm.envOr("ETH_MINT_CAP", uint256(0));
            if (ethCap != 0) alien.setEthMintCap(ethCap);
        }

        _seedArt(data, SEED_SUPPLY);

        bytes32 root = _commitDemoRoot(alien);

        // Premint whitelist phase. The list itself is filled later (registry mirror, address[]).
        if (vm.envOr("WHITELIST_MINT_OPEN", false)) alien.setWhitelistMintOpen(true);
        uint256 wlCap = vm.envOr("WHITELIST_MINT_CAP", uint256(0));
        if (wlCap != 0) alien.setWhitelistMintCap(wlCap);

        // Test builds let anyone mint, so testers do not need the deployer key.
        if (vm.envOr("OPEN_MINT", false)) {
            alien.setOpenMint(true);
            alien.setOpenMintCap(uint256(vm.envOr("OPEN_MINT_CAP", uint256(1))));
        }

        alien.batchMint(deployer, SEED_SUPPLY);

        vm.stopBroadcast();

        console2.log("");
        console2.log("=== collection deployment ===");
        console2.log("deployer        ", deployer);
        console2.log("AlienData       ", address(data));
        console2.log("AlienRenderer   ", address(renderer));
        console2.log("Validator(721C) ", validatorAddr);
        console2.log("NemesisAlien    ", address(alien));
        console2.log("MissionReceiver ", address(receiver));
        console2.log("NemesisRedeemer ", address(redeemer));
        console2.log("LocalSimulator  ", address(sim));
        console2.log("CCIP Router     ", routerAddr);
        console2.log("");
        console2.log("Trait root      ", vm.toString(root));
        console2.log("Tokens minted   ", SEED_SUPPLY);
        console2.log("");
        // the deployment file is written by `make record`, from the broadcast artifact

        console2.log("");
        console2.log("Try:");
        console2.log("  cast call", address(alien), "--rpc-url http://127.0.0.1:8545 \\");
        console2.log("    \"tokenURI(uint256)(string)\" 1");
    }

    // ---------------------------------------------------------------------
    // Art
    // ---------------------------------------------------------------------

    /// @dev Deterministic, horizontally symmetric 24x24 sprite so every seeded token renders
    ///      something recognisable instead of a blank canvas.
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
        if (k == 0) return (0x9b, 0x5d, 0xe5); // violet
        if (k == 1) return (0x3d, 0xd6, 0x8c); // green
        if (k == 2) return (0xff, 0x6b, 0x3d); // orange
        return (0x6c, 0x9f, 0xf5); // blue
    }

    /// @dev Chunky on purpose. Every sprite is 1728 bytes of calldata, so storing all twelve in one
    ///      transaction needs ~21M gas — above the per-transaction cap that OP Stack chains such as
    ///      Base Sepolia enforce, which rejects it with "gas limit too high". Three at a time stays
    ///      around 5M and works everywhere.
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

    /// @dev Writes the collection half into the one deployment file. The ApeChain half is kept as
    ///      it was: deployed earlier, or still zero on a fresh install.


    // ---------------------------------------------------------------------
    // Sealed trait table (demo)
    // ---------------------------------------------------------------------

    /// @dev Uses TRAIT_ROOT when the off-chain generator produced a table, otherwise a four-leaf
    ///      demo root. Either way it is committed before the first mint, which the contract enforces.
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
