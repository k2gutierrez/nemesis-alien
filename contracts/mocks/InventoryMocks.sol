// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { ERC721 } from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import { ERC1155 } from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import { IRedemptionDispatcher } from "../interfaces/IRedemptionDispatcher.sol";
import { MissionTypes } from "../shared/MissionTypes.sol";

// Imported purely so Hardhat emits artifacts for them; the tests attach to live accounts by ABI.
import { IERC6551Account } from "erc6551/interfaces/IERC6551Account.sol";
import { IERC6551Registry } from "erc6551/interfaces/IERC6551Registry.sol";
import { IERC6551Executable } from "erc6551/interfaces/IERC6551Executable.sol";

/// @dev Test fixtures for the ERC-6551 inventory suite. Never deployed to a live network.

contract MockERC20 is ERC20 {
    constructor() ERC20("Mock", "MOCK") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract MockERC721 is ERC721 {
    constructor() ERC721("MockNFT", "MNFT") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

contract MockERC1155 is ERC1155 {
    constructor() ERC1155("") {}

    function mint(address to, uint256 id, uint256 amount) external {
        _mint(to, id, amount, "");
    }
}

/// @notice Stands in for the LayerZero OApp on the outbound lane, recording what it was handed.
contract MockRedemptionDispatcher is IRedemptionDispatcher {
    event Dispatched(uint256 alienId, address redeemer, uint64 srcNonce, uint256 value);

    function dispatchRedemption(
        MissionTypes.RedemptionOrder calldata order,
        bytes calldata
    ) external payable {
        emit Dispatched(order.alienId, order.redeemer, order.srcNonce, msg.value);
    }
}
