// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

import {AlienData} from "../contracts/robinhood/AlienData.sol";
import {Sprites} from "./lib/Sprites.sol";

/**
 * @title RenderToken
 * @notice Renders real onchain SVG from `AlienData.getSVG` into files you can look at.
 *
 * @dev Run:
 *
 *          forge script script/RenderToken.s.sol
 *
 *      Writes:
 *          out/token1.svg    -- the exact bytes getSVG returns
 *          out/preview.html  -- hero + contact sheet of tokens 1..12
 *
 *      The art here is the placeholder sprite from `Sprites`, not the collection's real art, so
 *      what you are inspecting is the renderer and the canvas format, not the final look.
 */
contract RenderToken is Script {
    uint256 internal constant SUPPLY = 12;
    uint256 internal constant HERO = 1;

    function run() external {
        // Scripts must not rely on their own address; use a fixed owner and impersonate it.
        address owner = address(0xBEEF);
        AlienData data = new AlienData(owner);

        uint256[] memory ids = new uint256[](SUPPLY);
        bytes[] memory pixels = new bytes[](SUPPLY);
        for (uint256 i = 0; i < SUPPLY; i++) {
            ids[i] = i + 1;
            pixels[i] = Sprites.sprite(i + 1);
        }
        vm.startPrank(owner);
        data.batchStorePixelData(ids, pixels);
        vm.stopPrank();

        string memory heroSvg = data.getSVG(HERO, 0);
        vm.writeFile("out/token1.svg", heroSvg);

        string memory html = _html(data);
        vm.writeFile("out/preview.html", html);

        console2.log("token1.svg bytes:", bytes(heroSvg).length);
        console2.log("wrote out/token1.svg and out/preview.html");
    }

    function _html(AlienData data) internal view returns (string memory) {
        string memory grid = "";
        for (uint256 i = 1; i <= SUPPLY; i++) {
            grid = string(
                abi.encodePacked(
                    grid,
                    '<div class="cell">',
                    data.getSVG(i, 0),
                    '<div class="id">#',
                    _num(i),
                    "</div></div>"
                )
            );
        }

        return
            string(
                abi.encodePacked(
                    "<!doctype html><meta charset=\"utf-8\">",
                    _css(),
                    '<div class="wrap">',
                    '<h1>Nemesis</h1>',
                    '<div class="sub">Onchain SVG from AlienData.getSVG &middot; placeholder sprite, not final art</div>',
                    '<div class="hero">',
                    data.getSVG(HERO, 0),
                    '<div class="meta">',
                    "#1<br>",
                    "24 &times; 24 canvas<br>",
                    "1728 bytes of RGB per token<br>",
                    _num(bytes(data.getSVG(HERO, 0)).length),
                    " bytes of SVG<br>",
                    "energy 0 &middot; dormant",
                    "</div></div>",
                    '<div class="grid">',
                    grid,
                    "</div></div>"
                )
            );
    }

    function _css() internal pure returns (string memory) {
        return
            "<style>"
            "body{margin:0;background:#0B0E14;font-family:-apple-system,'Helvetica Neue',Arial;color:#cfc9bd}"
            ".wrap{padding:26px 30px}"
            "h1{font-size:15px;letter-spacing:4px;text-transform:uppercase;color:#e8d47a;margin:0 0 3px}"
            ".sub{font-size:11px;color:#6f6a5d;margin-bottom:22px}"
            ".hero{display:flex;gap:26px;align-items:flex-start;margin-bottom:22px}"
            ".hero>svg{width:300px;height:300px;border:1px solid #262b36;background:#0B0E14}"
            ".meta{font-size:11px;line-height:1.9;color:#8d8677}"
            ".grid{display:grid;grid-template-columns:repeat(6,1fr);gap:10px}"
            ".cell{background:#10141b;border:1px solid #1d232e;padding:7px}"
            ".cell>svg{width:100%;height:auto;display:block}"
            ".id{font-size:9px;color:#625d50;margin-top:4px;text-align:center}"
            "svg{shape-rendering:crispEdges;image-rendering:pixelated}"
            "</style>";
    }

    function _num(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        bytes memory b = new bytes(20);
        uint8 n;
        while (v > 0) {
            b[n++] = bytes1(uint8(48 + (v % 10)));
            v /= 10;
        }
        bytes memory out = new bytes(n);
        for (uint8 i = 0; i < n; i++) out[i] = b[n - 1 - i];
        return string(out);
    }
}
