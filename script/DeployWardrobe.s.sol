// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {console2} from "forge-std/Script.sol";
import {Deployment} from "./lib/Deployment.sol";
import {AlienWardrobe} from "../contracts/robinhood/AlienWardrobe.sol";
import {AlienRendererV2} from "../contracts/robinhood/AlienRendererV2.sol";
import {NemesisAlien} from "../contracts/robinhood/NemesisAlien.sol";

/**
 * @title DeployWardrobe
 * @notice Deploys the dynamic-layer wardrobe and the renderer that paints it, then swaps the
 *         collection's renderer. The collection is not redeployed: `setRenderer` is allowed
 *         until `rendererSealed` is set.
 *
 * @dev After this, the owner adds the actual items with `wardrobe.addItem(...)`. Nothing is
 *      listed here: the catalogue can grow at any time.
 *
 *        make deploy-wardrobe
 */
contract DeployWardrobe is Deployment {
    function run() external {
        Config memory c = load();
        address deployer = vm.envAddress("SENDER");
        vm.createSelectFork(c.rob.rpc);

        vm.startBroadcast();

        AlienWardrobe wardrobe = new AlienWardrobe(c.rob.alien);
        AlienRendererV2 rendererV2 = new AlienRendererV2(c.rob.data, address(wardrobe), "Alien Nemesis");

        address token = vm.envOr("APE_TOKEN", c.rob.apeToken);
        if (token != address(0)) wardrobe.setPaymentToken(token);
        wardrobe.setTreasury(vm.envOr("MINT_TREASURY", deployer));

        // The collection reads its tokenURI from the renderer; point it at the new one.
        NemesisAlien(c.rob.alien).setRenderer(address(rendererV2));

        vm.stopBroadcast();

        c.rob.wardrobe = address(wardrobe);
        c.rob.rendererV2 = address(rendererV2);
        c.rob.renderer = address(rendererV2);
        if (token != address(0)) c.rob.apeToken = token;
        save(c);

        console2.log("wardrobe    ", address(wardrobe));
        console2.log("renderer v2 ", address(rendererV2));
    }
}
