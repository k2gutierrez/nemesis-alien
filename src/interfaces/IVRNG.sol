// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/**
 * @title IVRNG / IVRNGConsumer — Proof of Play verified RNG, ApeChain side.
 * @dev No verifiable randomness provider is deployed on Robinhood Chain: Proof of Play vRNG,
 *      Pyth Entropy and Chainlink VRF v2.5 are all absent there. Entropy therefore originates
 *      on ApeChain, where GEM burns anyway, and rides the LayerZero message across.
 *
 *      Mainnet (33139): 0x9eC728Fce50c77e0BeF7d34F1ab28a46409b7aF1
 *      Fulfilment lands in roughly 3 seconds, backed by drand quicknet.
 */
interface IVRNG {
    function requestRandomNumberWithTraceId(uint256 traceId) external returns (uint256 requestId);
}

interface IVRNGConsumer {
    /// @dev Must stay cheap and must not revert: a reverting callback strands the request,
    ///      and by that point the caller's GEM is already destroyed.
    function randomNumberCallback(uint256 requestId, uint256 randomNumber) external;
}
