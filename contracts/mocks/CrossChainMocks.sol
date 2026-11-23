// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

import {
    MessagingParams,
    MessagingReceipt,
    MessagingFee,
    Origin
} from "@layerzerolabs/lz-evm-protocol-v2/contracts/interfaces/ILayerZeroEndpointV2.sol";

import {IVRNGConsumer} from "../interfaces/IVRNG.sol";

/**
 * @notice One endpoint standing in for two chains, so a full round trip can be tested in a single
 *         EVM. The only thing that distinguishes "ApeChain" from "Robinhood" here is the eid the
 *         OApp was registered under, which is exactly what the real endpoints differ on.
 */
contract MockLZRouter {
    mapping(address => uint32) public eidOfApp;
    mapping(uint32 => address) public appOnEid;

    uint64 public nonce;

    struct Sent {
        uint32 srcEid;
        uint32 dstEid;
        bytes32 guid;
        bytes message;
    }

    Sent[] public sent;

    error NotRegistered(address app);

    function register(uint32 eid, address app) external {
        eidOfApp[app] = eid;
        appOnEid[eid] = app;
    }

    function sentCount() external view returns (uint256) {
        return sent.length;
    }

    // ---- ILayerZeroEndpointV2 surface used by OApp ----
    function setDelegate(address) external {}

    function lzToken() external pure returns (address) {
        return address(0);
    }

    function quote(MessagingParams calldata, address) external pure returns (MessagingFee memory) {
        return MessagingFee({nativeFee: 0, lzTokenFee: 0});
    }

    function send(MessagingParams calldata params, address) external payable returns (MessagingReceipt memory) {
        uint32 srcEid = eidOfApp[msg.sender];
        if (srcEid == 0) revert NotRegistered(msg.sender);

        address dstApp = appOnEid[params.dstEid];
        if (dstApp == address(0)) revert NotRegistered(address(uint160(params.dstEid)));

        uint64 n = ++nonce;
        bytes32 guid = keccak256(abi.encode(srcEid, params.dstEid, n, params.message));
        sent.push(Sent({srcEid: srcEid, dstEid: params.dstEid, guid: guid, message: params.message}));

        // Deliver synchronously: same EVM, so the whole round trip happens inside one call.
        ILzReceiver(dstApp).lzReceive(
            Origin({srcEid: srcEid, sender: bytes32(uint256(uint160(msg.sender))), nonce: n}),
            guid,
            params.message,
            address(this),
            ""
        );

        return MessagingReceipt({guid: guid, nonce: n, fee: MessagingFee({nativeFee: 0, lzTokenFee: 0})});
    }

    /// @notice Inject a message into an OApp as if it had arrived from `srcEid`.
    function deliver(address app, uint32 srcEid, address sender, bytes calldata message) external {
        uint64 n = ++nonce;
        bytes32 guid = keccak256(abi.encode(srcEid, app, n, message));
        ILzReceiver(app).lzReceive(
            Origin({srcEid: srcEid, sender: bytes32(uint256(uint160(sender))), nonce: n}),
            guid,
            message,
            address(this),
            ""
        );
    }

    function lastSent() external view returns (Sent memory) {
        return sent[sent.length - 1];
    }
}

interface ILzReceiver {
    function lzReceive(
        Origin calldata origin,
        bytes32 guid,
        bytes calldata message,
        address executor,
        bytes calldata extraData
    ) external payable;
}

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
