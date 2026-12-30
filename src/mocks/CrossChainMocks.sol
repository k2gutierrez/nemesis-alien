// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

import {IVRNGConsumer} from "../interfaces/IVRNG.sol";

/// @notice ERC-20 with a real burn, matching what `MissionControl` expects from GEM.
contract MockGEM is ERC20 {
    constructor() ERC20("GEM", "GEM") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function burnFrom(address account, uint256 amount) external {
        _spendAllowance(account, msg.sender, amount);
        _burn(account, amount);
    }
}

contract MockPNINE is ERC721 {
    constructor() ERC721("PNINE", "PNINE") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

/// @notice Proof of Play style vRNG: asynchronous, fulfilled explicitly by the test.
contract MockVRNG {
    address public consumer;
    uint256 public nextId;
    mapping(uint256 => uint256) public traceOf;

    function requestRandomNumberWithTraceId(uint256 traceId) external returns (uint256) {
        consumer = msg.sender;
        uint256 id = ++nextId;
        traceOf[id] = traceId;
        return id;
    }

    function fulfill(uint256 requestId, uint256 randomness) external {
        IVRNGConsumer(consumer).randomNumberCallback(requestId, randomness);
    }
}
