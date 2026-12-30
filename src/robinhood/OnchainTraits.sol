// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {MissionTypes} from "../shared/MissionTypes.sol";

/**
 * @title OnchainTraits
 * @notice Trait assignment entirely in Solidity, with a commit/reveal seed that makes sniping the
 *         rare tokens impossible during the sale.
 *
 * @dev WHY THIS SHAPE (the pattern used by Robinhood Chain collections like Stonkers/StonkBrokers)
 *
 *      A merkle root commits to *values*. That stops the operator from changing traits, but it does
 *      not stop anyone from *predicting* them if the table or its seed leaks -- and a leaked table
 *      is exactly how rare tokens get sniped at mint.
 *
 *      This contract commits to *entropy* instead:
 *
 *        1. before mint, the operator calls `commitSeed(keccak256(preSeed))`
 *        2. mint happens; nobody can compute a single trait
 *        3. `closeMint()` -- finalisation is refused while the sale is open
 *        4. `finalizeSeed(preSeed)`:
 *              seed = keccak256(preSeed, blockhash(block.number - 1))
 *           The blockhash does not exist until this moment, so the operator could not choose it,
 *           and the commitment proves the preSeed did not change.
 *        5. traits are derived on demand: `traitIndex(tokenId, slot)`.
 *
 *      Anti-snipe holds because step 4 cannot run before step 3, and until step 4 the seed has no
 *      value at all. Every trait is a pure function of (seed, tokenId, slot), so anyone can
 *      recompute the whole collection after the fact and check it was not curated.
 *
 * @dev TRADE-OFF, STATED PLAINLY
 *
 *      Once the seed is finalised, every trait is computable by anyone. That is the price of
 *      on-chain derivation. It does not conflict with a *paid reveal* -- the GEM spend still gates
 *      the on-chain `Revealed` state and the metadata -- but it does mean a player can see what a
 *      slot holds before paying to reveal it. If the game needs traits to stay secret, the merkle
 *      scheme is the right tool and this contract is not.
 *
 *      A weaker but common variant keeps the seed in storage and never exposes it during the sale.
 *      That only hides it from casual observers: `eth_getStorageAt` still reads it. This contract
 *      does not pretend otherwise.
 */
contract OnchainTraits is Ownable2Step {
    // ---------------------------------------------------------------------
    // Vocabulary
    // ---------------------------------------------------------------------

    struct Trail {
        string[] values;
        uint16[] weights;
    }

    mapping(uint8 => Trail) internal _trail;
    mapping(uint8 => uint256) public totalWeight;
    mapping(uint8 => bool) public slotConfigured;

    // ---------------------------------------------------------------------
    // Seed
    // ---------------------------------------------------------------------

    /// @notice keccak256(preSeed), published before mint.
    bytes32 public seedCommitment;

    /// @notice The pre-image, published at finalisation so the commitment can be checked.
    bytes32 public preSeed;

    /// @notice Final entropy: keccak256(preSeed, blockhash at finalisation).
    bytes32 public seed;

    bool public mintClosed;
    bool public seedFinalized;

    /// @notice The only address allowed to consume rerolls -- the collection.
    address public roller;

    /// @notice The only address allowed to upload traits for tokens.
    address public loader;

    /// @notice Once sealed, no further uploads are possible.
    bool public traitsSealed;

    /// @dev Values pushed by the loader. They take precedence over the seed derivation.
    mapping(uint256 => mapping(uint8 => string)) private _loaded;
    mapping(uint256 => mapping(uint8 => bool)) private _isLoaded;

    /// @notice How many times a slot has been rerolled.
    mapping(uint256 => mapping(uint8 => uint256)) public rerollCount;

    /// @dev Index produced by the last reroll. Meaningful only while `rerollCount > 0`.
    mapping(uint256 => mapping(uint8 => uint8)) internal _rerolledIndex;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    event VocabularySet(uint8 indexed slot, uint256 count, uint256 totalWeight);
    event SeedCommitted(bytes32 commitment);
    event MintClosed();
    event SeedFinalized(bytes32 seed, bytes32 preSeed, uint256 blockNumber);
    event RollerSet(address indexed roller);
    event Rerolled(uint256 indexed tokenId, uint8 indexed slot, uint256 round);
    event LoaderSet(address indexed loader);
    event TraitsLoaded(uint256 indexed tokenId, uint8 indexed slot, string value);
    event TraitsSealed();

    error NotLoader();
    error MintNotClosed();
    error LoadedTraitsLocked();
    error LoadedTraitIsFixed();

    error AlreadyCommitted();
    error NotCommitted();
    error MintStillOpen();
    error AlreadyFinalized();
    error CommitmentMismatch(bytes32 expected, bytes32 actual);
    error SlotNotConfigured(uint8 slot);
    error NotFinalized();
    error LengthMismatch();
    error EmptyVocabulary();
    error BadSlot(uint8 slot);
    error ZeroCommitment();
    error NotRoller();
    error NoAlternative(uint8 slot);

    constructor(address initialOwner) Ownable(initialOwner) {}

    // ---------------------------------------------------------------------
    // Setup
    // ---------------------------------------------------------------------

    /**
     * @notice Define the values and relative weights for one slot.
     * @dev Locked once the seed is committed, so the vocabulary cannot be tuned after the operator
     *      has learned anything about demand.
     */
    function setVocabulary(uint8 slot, string[] calldata values, uint16[] calldata weights) external onlyOwner {
        if (seedCommitment != 0) revert AlreadyCommitted();
        if (slot >= MissionTypes.SLOT_COUNT) revert BadSlot(slot);
        if (slot == MissionTypes.SLOT_ENERGY) revert BadSlot(slot); // derived, never sealed
        if (values.length == 0) revert EmptyVocabulary();
        if (values.length != weights.length) revert LengthMismatch();

        delete _trail[slot];

        uint256 total;
        for (uint256 i = 0; i < values.length; i++) {
            _trail[slot].values.push(values[i]);
            _trail[slot].weights.push(weights[i]);
            total += weights[i];
        }
        if (total == 0) revert EmptyVocabulary();

        totalWeight[slot] = total;
        slotConfigured[slot] = true;

        emit VocabularySet(slot, values.length, total);
    }

    // ---------------------------------------------------------------------
    // Seed lifecycle
    // ---------------------------------------------------------------------

    /// @notice Allow the collection to consume rerolls.
    function setRoller(address newRoller) external onlyOwner {
        roller = newRoller;
        emit RollerSet(newRoller);
    }

    /// @notice Allow an address to upload trait values.
    function setLoader(address newLoader) external onlyOwner {
        loader = newLoader;
        emit LoaderSet(newLoader);
    }

    /**
     * @notice Upload trait values for a token, overriding the seed derivation.
     * @dev THE TRADE-OFF, STATED PLAINLY.
     *
     *      A derived trait is verifiable: anyone can recompute it from the published seed, so the
     *      operator cannot curate the outcome. An uploaded trait is whatever the loader says it is.
     *      That is why uploads are only accepted **after the mint is closed**: during the sale no
     *      trait exists yet, so nothing can be sniped; afterwards the whole table is public anyway.
     *
     *      It is also why `sealLoadedTraits` exists. Once the table is final, sealing it makes the
     *      last mutation of any trait auditable and permanent.
     *
     *      Cost: each value is a storage slot (~20k gas). 5,000 tokens x 9 slots is ~900M gas,
     *      compared with zero for derived traits.
     */
    function loadTraits(uint256 tokenId, uint8[] calldata slots, string[] calldata values) external {
        if (msg.sender != loader) revert NotLoader();
        if (!mintClosed) revert MintNotClosed();
        if (traitsSealed) revert LoadedTraitsLocked();
        if (slots.length != values.length) revert LengthMismatch();

        for (uint256 i = 0; i < slots.length; i++) {
            uint8 slot = slots[i];
            if (slot >= MissionTypes.SLOT_COUNT || slot == MissionTypes.SLOT_ENERGY) revert BadSlot(slot);

            _loaded[tokenId][slot] = values[i];
            _isLoaded[tokenId][slot] = true;
            emit TraitsLoaded(tokenId, slot, values[i]);
        }
    }

    /// @notice Freeze the uploaded table. Irreversible.
    function sealLoadedTraits() external onlyOwner {
        traitsSealed = true;
        emit TraitsSealed();
    }

    /// @notice True when a slot's value came from an upload rather than the seed.
    function isLoaded(uint256 tokenId, uint8 slot) external view returns (bool) {
        return _isLoaded[tokenId][slot];
    }

    /// @notice Commit to the preSeed before the first token is minted. One shot.
    function commitSeed(bytes32 commitment) external onlyOwner {
        if (seedCommitment != 0) revert AlreadyCommitted();
        if (commitment == 0) revert ZeroCommitment();

        seedCommitment = commitment;
        emit SeedCommitted(commitment);
    }

    /// @notice Close the sale. From here the operator may finalise the seed.
    function closeMint() external onlyOwner {
        mintClosed = true;
        emit MintClosed();
    }

    /**
     * @notice Reveal the preSeed and derive the final seed.
     * @dev Refused while the sale is open -- that is the anti-snipe rule. Uses the previous block's
     *      hash, which nobody could know in advance.
     */
    function finalizeSeed(bytes32 preSeed_) external onlyOwner {
        if (seedCommitment == 0) revert NotCommitted();
        if (!mintClosed) revert MintStillOpen();
        if (seedFinalized) revert AlreadyFinalized();

        bytes32 expected = keccak256(abi.encodePacked(preSeed_));
        if (expected != seedCommitment) revert CommitmentMismatch(seedCommitment, expected);

        preSeed = preSeed_;
        seed = keccak256(abi.encodePacked(preSeed_, blockhash(block.number - 1)));
        seedFinalized = true;

        emit SeedFinalized(seed, preSeed_, block.number - 1);
    }

    // ---------------------------------------------------------------------
    // Derivation
    // ---------------------------------------------------------------------

    /// @notice Index into the slot's vocabulary for a token.
    function traitIndex(uint256 tokenId, uint8 slot) public view returns (uint256) {
        if (!seedFinalized) revert NotFinalized();
        if (!slotConfigured[slot]) revert SlotNotConfigured(slot);
        return _baseIndex(tokenId, slot);
    }

    function _baseIndex(uint256 tokenId, uint8 slot) internal view returns (uint256) {
        uint256 total = totalWeight[slot];
        uint256 roll = uint256(keccak256(abi.encodePacked(seed, tokenId, slot))) % total;

        Trail storage t = _trail[slot];
        uint256 acc;
        for (uint256 i = 0; i < t.weights.length; i++) {
            acc += t.weights[i];
            if (roll < acc) return i;
        }
        return t.weights.length - 1; // unreachable
    }

    // ---------------------------------------------------------------------
    // Reroll — Mutation
    // ---------------------------------------------------------------------

    /**
     * @notice The value a reroll would produce right now, without consuming it.
     * @dev Excludes the value the slot currently holds, so a paid Mutation always visibly changes.
     *      Among the remaining values the choice is weighted by the configured rarity, which keeps
     *      the rest of the distribution honest.
     */
    function pendingReroll(uint256 tokenId, uint8 slot) external view returns (string memory) {
        uint256 round = rerollCount[tokenId][slot];
        uint256 current = round == 0 ? _baseIndex(tokenId, slot) : _rerolledIndex[tokenId][slot];
        return _trail[slot].values[_pickExcluding(tokenId, slot, current, round + 1)];
    }

    /**
     * @notice Consume one reroll for a slot and return the new value.
     * @dev Restricted to the collection: only a settled Mutation activation may call it, so a
     *      player cannot reroll for free.
     */
    function rollReroll(uint256 tokenId, uint8 slot) external returns (string memory) {
        if (msg.sender != roller) revert NotRoller();
        if (_isLoaded[tokenId][slot]) revert LoadedTraitIsFixed();
        if (!seedFinalized) revert NotFinalized();
        if (!slotConfigured[slot]) revert SlotNotConfigured(slot);

        uint256 round = rerollCount[tokenId][slot];
        uint256 current = round == 0 ? _baseIndex(tokenId, slot) : _rerolledIndex[tokenId][slot];
        uint256 next = _pickExcluding(tokenId, slot, current, round + 1);

        rerollCount[tokenId][slot] = round + 1;
        _rerolledIndex[tokenId][slot] = uint8(next);

        emit Rerolled(tokenId, slot, round + 1);
        return _trail[slot].values[next];
    }

    /// @dev Weighted pick over the vocabulary, skipping `exclude` entirely.
    function _pickExcluding(uint256 tokenId, uint8 slot, uint256 exclude, uint256 round)
        internal
        view
        returns (uint256)
    {
        Trail storage t = _trail[slot];
        uint256 total = totalWeight[slot];
        uint256 excluded = t.weights[exclude];
        if (total <= excluded) revert NoAlternative(slot);

        uint256 roll = uint256(keccak256(abi.encodePacked(seed, tokenId, slot, round))) % (total - excluded);

        uint256 acc;
        for (uint256 i = 0; i < t.weights.length; i++) {
            if (i == exclude) continue;
            acc += t.weights[i];
            if (roll < acc) return i;
        }
        return t.weights.length - 1; // unreachable
    }

    /// @notice The trait value itself, for metadata and rendering.
    /// @dev An uploaded value wins over the derived one.
    function traitValue(uint256 tokenId, uint8 slot) external view returns (string memory) {
        if (_isLoaded[tokenId][slot]) return _loaded[tokenId][slot];
        return _trail[slot].values[traitIndex(tokenId, slot)];
    }

    /// @notice Rarity of the assigned value, in basis points of the slot's total weight.
    function rarityBps(uint256 tokenId, uint8 slot) external view returns (uint256) {
        uint256 index = traitIndex(tokenId, slot);
        // Cast before multiplying: the weight is uint16 and 10_000 * weight overflows it.
        return (uint256(_trail[slot].weights[index]) * 10_000) / totalWeight[slot];
    }

    /// @notice The full vocabulary for a slot, for frontends and audits.
    function vocabularyOf(uint8 slot) external view returns (string[] memory values, uint16[] memory weights) {
        return (_trail[slot].values, _trail[slot].weights);
    }

    /// @notice Everything a token's traits depend on, exposed together for offchain derivation.
    function commitmentState() external view returns (bytes32 commitment, bytes32 _seed, bool finalized, bool closed) {
        return (seedCommitment, seed, seedFinalized, mintClosed);
    }

    /// @notice Check that a published preSeed matches the commitment made before mint.
    function verifyPreSeed(bytes32 preSeed_) external view returns (bool) {
        return keccak256(abi.encodePacked(preSeed_)) == seedCommitment;
    }
}
