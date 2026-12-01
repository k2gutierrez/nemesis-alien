// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";

/**
 * @title Env
 * @notice Regenerates `frontend/.env.local` from the single deployment file, so the app and the
 *         scripts can never disagree about an address.
 *
 *        forge script script/Env.s.sol
 */
contract Env is Deployment {
    function run() external {
        Config memory c = load();

        string memory out = frontendEnv(c);
        out = string.concat(
            out,
            "NEXT_PUBLIC_APECHAIN_RPC=", c.ape.rpc, "\n",
            "NEXT_PUBLIC_ROBINHOOD_RPC=", c.rob.rpc, "\n",
            "NEXT_PUBLIC_CURTIS_RPC=https://curtis.rpc.caldera.xyz/http\n",
            "NEXT_PUBLIC_BASE_SEPOLIA_RPC=https://sepolia.base.org\n",
            "NEXT_PUBLIC_WC_PROJECT_ID=", vm.envOr("WC_PROJECT_ID", string("e51166754b3faef1714e5f0d8b7f437b")), "\n"
        );

        vm.writeFile("../frontend/.env.local", out);
        console2.log("wrote ../frontend/.env.local");
        console2.log("  collection", c.rob.alien);
        console2.log("  control   ", c.ape.control);
    }
}
