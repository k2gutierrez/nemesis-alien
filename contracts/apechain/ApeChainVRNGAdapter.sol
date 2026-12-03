// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IVRNG, IVRNGConsumer} from "../interfaces/IVRNG.sol";

interface INativeVRNG {
    function requestRandomness(bytes32 traceId) external payable returns (bytes32 requestId);
    function getFee(address consumer) external view returns (uint256);
}

/// @notice What the native provider calls back. Declared locally so the selector is pinned here.
interface INativeVRNGConsumer {
    function fulfillRandomness(bytes32 requestId, bytes32 randomValue) external;
}

/**
 * @title ApeChainVRNGAdapter
 * @notice Makes ApeChain's native randomness look like the interface MissionControl expects.
 *
 * @dev The two providers do not speak the same language:
 *
 *        Proof of Play   requestRandomNumberWithTraceId(uint256) -> uint256
 *                        randomNumberCallback(uint256, uint256) on the consumer
 *
 *        ApeChain        requestRandomness(bytes32) payable -> bytes32
 *                        fulfillRandomness(bytes32, bytes32) on the consumer
 *
 *      So a request costs a fee payable at request time, and the answer arrives as bytes32. This
 *      adapter maps both: it keeps its own sequential id (what the control stores), remembers the
 *      provider's id, and forwards the answer.
 *
 *      The provider's callback is non-blocking: if this contract reverts, the randomness is still
 *      recorded there and readable through `getProof`. It must therefore stay cheap and swallow
 *      unknown ids instead of reverting.
 */
contract ApeChainVRNGAdapter is IVRNG, INativeVRNGConsumer, Ownable {
    INativeVRNG public immutable VRNG;

    /// @notice The only address allowed to ask for a roll, and the one that receives it.
    address public consumer;

    /// @notice Sequential id handed to the control. The provider's ids are opaque bytes32.
    uint256 public nextId;

    mapping(bytes32 providerId => uint256 localId) public localIdOf;

    event ConsumerSet(address indexed consumer);
    event RollRequested(uint256 indexed localId, bytes32 indexed providerId, uint256 fee);
    event RollFulfilled(uint256 indexed localId, bytes32 indexed providerId, uint256 randomness);
    event Funded(address indexed from, uint256 amount);

    error NotConsumer();
    error NotProvider();
    error ConsumerAlreadySet();
    error ZeroAddress();
    error InsufficientAmountInContract();

    constructor(address vrng_, address initialOwner) Ownable(initialOwner) {
        if (vrng_ == address(0)) revert ZeroAddress();
        VRNG = INativeVRNG(vrng_);
    }

    /// @dev One-shot. The consumer is the controller, deployed after this contract, so this cannot
    ///      be a constructor argument.
    function setConsumer(address newConsumer) external onlyOwner {
        if (newConsumer == address(0)) revert ZeroAddress();
        if (consumer != address(0)) revert ConsumerAlreadySet();
        consumer = newConsumer;
        emit ConsumerSet(newConsumer);
    }

    /// @notice Current price of one roll, in wei. Read live: the provider may change it.
    function fee() public view returns (uint256) {
        return VRNG.getFee(address(this));
    }

    /**
     * @notice Ask for a roll. The fee is paid from this contract's balance, so it has to be funded
     *         beforehand — `MissionControl.requestActivation` is not payable by design, because the
     *         LayerZero fee is only known at dispatch time.
     */
    function requestRandomNumberWithTraceId(uint256 traceId) external returns (uint256 localId) {
        if (msg.sender != consumer) revert NotConsumer();

        uint256 price = fee();
        bytes32 providerId = VRNG.requestRandomness{value: price}(bytes32(traceId));

        localId = ++nextId;
        localIdOf[providerId] = localId;
        emit RollRequested(localId, providerId, price);
    }

    /// @notice Provider callback. Never reverts: a failure here would be recorded as a failed
    ///         callback on their side, and the roll would need a manual replay.
    function fulfillRandomness(bytes32 providerId, bytes32 randomValue) external {
        if (msg.sender != address(VRNG)) revert NotProvider();

        uint256 localId = localIdOf[providerId];
        if (localId == 0) return; // unknown id: ignore rather than strand the request

        IVRNGConsumer(consumer).randomNumberCallback(localId, uint256(randomValue));
        emit RollFulfilled(localId, providerId, uint256(randomValue));
    }

    function fund() external payable {
        emit Funded(msg.sender, msg.value);
    }

    /// @notice Recover APE that was not spent on rolls.
    function withdraw(uint256 amount, address to) external onlyOwner {
        if (amount > address(this).balance) revert InsufficientAmountInContract();
        (bool ok,) = to.call{value: amount}("");
        require(ok, "withdraw failed");
    }

    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }
}
