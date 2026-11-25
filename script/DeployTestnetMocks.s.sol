// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

import {MockGEM, MockVRNG} from "../contracts/mocks/CrossChainMocks.sol";

/**
 * @title DeployTestnetMocks
 * @notice Stands up the ApeChain-side dependencies that do not exist on testnet, so the full lane
 *         can be rehearsed on Curtis before touching mainnet.
 *
 * @dev Run against Curtis:
 *
 *        forge script script/DeployTestnetMocks.s.sol --account k2-new \
 *          --rpc-url https://curtis.rpc.caldera.xyz/http --broadcast
 *
 *      It deploys a mintable GEM and a vRNG stand-in, and funds the deployer with GEM. PNINE is not
 *      part of the project, so no stand-in is deployed and `PNINE_ADDRESS` stays at 0x0. Then run
 *      DeployApechain with these addresses:
 *
 *        GEM_ADDRESS=<GEM>  PNINE_ADDRESS=0x0  VRNG_ADDRESS=<VRNG>
 *        LAYERZERO_ENDPOINT=0x6c7ab2202c98c4227c5c46f1417d81144da716ff
 *        ROBINHOOD_EID=40451
 *        BURN_SINK=0x000000000000000000000000000000000000dEaD
 *
 *      With `PNINE_ADDRESS=0x0` the holder gate on MissionControl is disabled entirely, which is the
 *      intended configuration: the project does not use PNINE.
 */
contract DeployTestnetMocks is Script {
    function run() external {
        // Seeded by the Makefile / deploy script from `cast wallet address --account $ACCOUNT`.
        // Reading msg.sender here would return Foundry's default sender, not the keystore account.
        address deployer = vm.envAddress("SENDER");

        vm.startBroadcast();

        MockGEM gem = new MockGEM();
        MockVRNG vrng = new MockVRNG();

        // PNINE is not part of the project; skip it unless a rehearsal actually needs it.
        bool withPnine = vm.envOr("DEPLOY_PNINE", false);
        MockPNINE pnine;
        if (withPnine) pnine = new MockPNINE();

        gem.mint(deployer, 1_000_000 ether);

        vm.stopBroadcast();

        console2.log("");
        console2.log("=== ApeChain testnet mocks ===");
        console2.log("deployer  ", deployer);
        console2.log("GEM       ", address(gem), "(1,000,000 minted to the deployer)");

        console2.log("vRNG      ", address(vrng), "(manual: call fulfill(requestId, randomness))");
        console2.log("");
        console2.log("Next: DeployApechain with these addresses in the environment.");
        console2.log("BURN_SINK must NOT be 0x0 -- ERC-20 transfers to the zero address revert.");
    }
}
