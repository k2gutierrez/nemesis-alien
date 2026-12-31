// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { ERC721A } from "erc721a/contracts/ERC721A.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ERC2981 } from "@openzeppelin/contracts/token/common/ERC2981.sol";
import { ECDSA } from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import { ITransferValidator, ITransferValidatorAdmin, ICreatorToken, ICreatorTokenLegacy } from "../interfaces/ITransferValidator.sol";
import { IAlienRenderer } from "../interfaces/IAlienRenderer.sol";
import { IAlienData } from "../interfaces/IAlienData.sol";
import { MerkleProof } from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import { IRedemptionDispatcher } from "../interfaces/IRedemptionDispatcher.sol";
import { MissionTypes } from "../shared/MissionTypes.sol";
import { NemesisInventory } from "./NemesisInventory.sol";

interface IMissionReceiverLike {
    function ALIEN() external view returns (address);
    function APECHAIN_CHAIN_SELECTOR() external view returns (uint64);
}

/**
 * @title NemesisAlien
 * @notice The Alien. Fully onchain, mutable only by proven GEM destruction on ApeChain.
 *         Robinhood Chain — mainnet 4663, testnet 46630.
 *
 * @dev Design notes worth knowing before editing:
 *
 *      ERC721A over ERC721Enumerable. Project 9 paired Enumerable with an unbounded do/while
 *      loop searching for an unused random id, which degrades badly as supply fills. ERC721A
 *      makes a batch of N cost roughly one write instead of N. Ownership indexing moves
 *      offchain, read from Transfer logs.
 *
 *      Royalty enforcement calls the validator directly rather than inheriting Limit Break's
 *      CreatorTokenBase — see ITransferValidator.sol for why, and for the on-chain selector
 *      verification against the live validator.
 *
 *      Traits live in AlienData, not here. This contract owns the merkle commitment, the
 *      reactor counters, and permissioning; AlienData owns storage and rendering.
 */
contract NemesisAlien is ERC721A, Ownable2Step, ERC2981, ICreatorToken, NemesisInventory, ReentrancyGuard {
    using MissionTypes for uint256;
    using SafeERC20 for IERC20;

    // ---------------------------------------------------------------------
    // Modules — swappable until sealed
    // ---------------------------------------------------------------------

    IAlienRenderer public renderer;
    IAlienData public alienData;

    /// @notice The LayerZero MissionReceiver. The only address allowed to move trait state.
    address public missionReceiver;

    /// @notice Outbound transport for redemptions. Until set, Aliens cannot be redeemed — better
    ///         than burning a token and releasing nothing on the far side.
    IRedemptionDispatcher public redemptionDispatcher;

    /// @notice Addresses permitted to mint. The Veil relayer signer lives here too.
    mapping(address => bool) public isMinter;

    /// @notice Monotonic per-redeemer nonce, mirrored into `RedemptionOrder.srcNonce`.
    mapping(address => uint64) public redemptionNonce;

    /// @notice GEM released when an Alien is burned: base + per-energy. Zero means "not priced".
    uint256 public redemptionBase;
    uint256 public redemptionPerEnergy;

    bool public rendererSealed;
    bool public traitRootSealed;

    // ---------------------------------------------------------------------
    // Economics (owner-tunable, defaults reproduce the original constants)
    // ---------------------------------------------------------------------

    /// @notice GEM burned per point of reactor energy.
    uint256 public gemPerEnergy = 1_000 ether;
    /// @notice Energy needed for the Awakened stage.
    uint256 public energyAwakened = 100;
    /// @notice Energy needed for the Evolved stage.
    uint256 public energyEvolved = 1_000;
    /// @notice GEM burned in a category before its slots can be revealed permanently.
    uint256 public categoryUnlockThreshold = 100_000 ether;

    /// @notice Display name and symbol, so a test deployment can look different.
    string private _tokenName = "Alien Nemesis";
    string private _tokenSymbol = "NEMESIS";

    /// @notice When true, anyone may mint up to `openMintCap` per address.
    bool public openMint;

    /// @notice How many Aliens one address may mint while `openMint` is on.
    uint256 public openMintCap = 1;

    mapping(address => uint256) public openMinted;

    // ---- Premint whitelist ----
    // The burn-GEM registry lives on ApeChain; there is no cross-chain message for it. The owner
    // mirrors its address list here (addWhitelist(address[])) by hand.
    /// @notice Addresses allowed to use mintWhitelist.
    mapping(address => bool) public whitelisted;
    /// @notice How many Aliens a whitelisted address already minted in the premint.
    mapping(address => uint256) public whitelistMinted;
    /// @notice Per-address premint allowance.
    uint256 public whitelistMintCap = 1;
    /// @notice Premint switch.
    bool public whitelistMintOpen;

    /// @notice ERC-20 accepted by mintWithApe (the ApeCoin on Robinhood) and its price per Alien.
    ///         A zero price or a zero token disables the paid mint.
    IERC20 public apeToken;
    uint256 public apeMintPrice;
    /// @notice Native (ETH on Robinhood) paid mint price per Alien. 0 disables it.
    uint256 public ethMintPrice;
    /// @notice Where both paid mints (APE and native) send their money.
    address public mintTreasury;
    /// @notice Per-wallet cap for mintWithApe. 0 = unlimited.
    uint256 public apeMintCap;
    /// @notice Per-wallet cap for mintWithEth. 0 = unlimited.
    uint256 public ethMintCap;
    /// @notice Aliens already bought per wallet in the ApeCoin paid mint.
    mapping(address => uint256) public apeMinted;
    /// @notice Aliens already bought per wallet in the native paid mint.
    mapping(address => uint256) public ethMinted;
    /// @notice One owner switch that closes every mint path at once.
    bool public mintPaused;

    // ---------------------------------------------------------------------
    // Sealed trait commitment
    // ---------------------------------------------------------------------

    /**
     * @notice Merkle root over every trait of every Alien, committed BEFORE the first mint.
     * @dev Leaf: keccak256(bytes.concat(keccak256(abi.encode(alienId, slot, value, salt))))
     *      The double hash is the OpenZeppelin convention that makes second-preimage attacks on
     *      internal nodes infeasible. The salt is what keeps the values hidden: the vocabulary is
     *      small, so without it the root could be brute-forced leaf by leaf.
     *
     *      `commitTraitRoot` refuses once any token exists, so the commitment provably predates
     *      the sale. That is the difference from the original version, where the owner could
     *      commit a root generated after seeing demand.
     */
    bytes32 public traitRoot;

    // ---------------------------------------------------------------------
    // Reactor — the unified GEM counter
    // ---------------------------------------------------------------------

    mapping(uint256 => uint256) public totalBurned;
    mapping(uint256 => mapping(uint8 => uint256)) public categoryBurned;
    mapping(uint256 => mapping(uint8 => bool)) public categoryUnlocked;

    /// @dev Highest reactor milestone already announced, so events fire exactly once.
    mapping(uint256 => uint8) private _milestone;

    // ---------------------------------------------------------------------
    // Supply / mint attestations
    // ---------------------------------------------------------------------

    uint256 public immutable maxSupply;

    /// @dev Cap per batch so one mint can never exceed the block gas limit.
    uint256 public constant MAX_BATCH = 50;

    address public attestationSigner;
    mapping(bytes32 => bool) public usedNonce;

    /// @notice Signed by `attestationSigner` off-chain, redeemed here.
    /// @dev `nonce` is derived from the source event as keccak256(txHash, logIndex), so every
    ///      attestation traces back to exactly one real event and cannot be replayed.
    struct Attestation {
        address to;
        uint256[] tokenIds;
        bytes32 nonce;
        uint64 expiry;
        bytes signature;
    }

    // ---------------------------------------------------------------------
    // Royalty enforcement
    // ---------------------------------------------------------------------

    address private _transferValidator;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    // ERC-4906. Declared locally rather than inherited: OpenZeppelin's IERC4906 extends IERC721,
    // whose transferFrom/approve signatures collide with ERC721A's own. The event signatures and
    // the 0x49064906 interface id are what marketplaces actually key on.
    event MetadataUpdate(uint256 _tokenId);
    event BatchMetadataUpdate(uint256 _fromTokenId, uint256 _toTokenId);

    event RendererUpdated(address indexed oldRenderer, address indexed newRenderer);
    event RendererSealed();
    event TraitRootCommitted(bytes32 root);
    event OpenMintSet(bool enabled);
    event WhitelistUpdated(address indexed account, bool allowed);
    event WhitelistMintOpenSet(bool enabled);
    event WhitelistMintCapSet(uint256 cap);
    event MintedWhitelist(address indexed to, uint256 qty);
    event ApeMintSet(address indexed token, uint256 price, address indexed treasury);
    event MintedWithApe(address indexed to, uint256 qty, uint256 paid);
    event EthMintSet(uint256 price, address indexed treasury);
    event ApeMintCapSet(uint256 cap);
    event EthMintCapSet(uint256 cap);
    event MintPausedSet(bool paused);
    event MintedWithEth(address indexed to, uint256 qty, uint256 paid);
    event EconomicsUpdated(uint256 gemPerEnergy, uint256 awakened, uint256 evolved, uint256 unlockThreshold);
    event TraitRootSealed();
    event MissionReceiverUpdated(address indexed oldReceiver, address indexed newReceiver);
    event MinterUpdated(address indexed account, bool allowed);
    event AttestationSignerUpdated(address indexed oldSigner, address indexed newSigner);
    event RedemptionDispatcherUpdated(address indexed oldDispatcher, address indexed newDispatcher);
    event TransferSecurityLevelSet(uint8 level);
    event OperatorListApplied(uint120 listId);
    event AlienRedeemed(uint256 indexed alienId, address indexed redeemer, uint64 srcNonce);

    event EnergyCredited(uint256 indexed alienId, uint256 amount, uint256 newEnergy);
    event CategoryUnlocked(uint256 indexed alienId, uint8 indexed categoryId);
    event AlienAwakened(uint256 indexed alienId);
    event TraitSlotUnlocked(uint256 indexed alienId);
    event AlienEvolved(uint256 indexed alienId);

    error OnlyMissionReceiver();
    error OnlyMinter();
    error AlreadySealed();
    error MaxSupplyExceeded();
    error BatchTooLarge();
    error InvalidProof();
    error MintAlreadyStarted();
    error OpenMintCapExceeded(address to, uint256 cap);
    error ApeMintClosed();
    error WhitelistMintClosed();
    error NotWhitelisted(address account);
    error WhitelistCapExceeded(address to, uint256 cap);
    error EthMintClosed();
    error ApeMintCapExceeded(address to, uint256 cap);
    error EthMintCapExceeded(address to, uint256 cap);
    error MintPaused();
    error WrongValue(uint256 expected, uint256 got);
    error CategoryLocked(uint8 categoryId);
    error AttestationExpired();
    error AttestationUsed();
    error BadSignature();
    error EmptyBatch();
    error ZeroAddress();
    error BadThresholds();
    error NotAlienOwner(uint256 alienId, address caller);
    error RedemptionTransportUnset();
    error ValidatorUnset();
    error RedemptionNotPriced();
    error InvalidSecurityLevel(uint8 level);
    error WrongMissionReceiver(address newReceiver);
    error WrongRedemptionDispatcher(address newDispatcher);

    modifier onlyMissionReceiver() {
        if (msg.sender != missionReceiver) revert OnlyMissionReceiver();
        _;
    }

    /// @notice One switch that closes every mint path (batchMint included).
    modifier whenMintNotPaused() {
        if (mintPaused) revert MintPaused();
        _;
    }

    constructor(
        address initialOwner,
        uint256 maxSupply_,
        address royaltyReceiver,
        uint96 royaltyBps,
        address transferValidator_,
        address registry_,
        address accountProxy_,
        address accountImpl_,
        bytes32 accountSalt_
    )
        ERC721A("Alien Nemesis", "NEMESIS")
        Ownable(initialOwner)
        NemesisInventory(registry_, accountProxy_, accountImpl_, accountSalt_)
    {
        maxSupply = maxSupply_;
        _setDefaultRoyalty(royaltyReceiver, royaltyBps);
        _transferValidator = transferValidator_;
        emit TransferValidatorUpdated(address(0), transferValidator_);
    }

    // ---------------------------------------------------------------------
    // Minting
    // ---------------------------------------------------------------------

    /**
     * @notice Mint Aliens.
     * @dev Two modes. A minter may mint any quantity, at any time — that is the distribution path.
     *      Anyone else may mint only while `openMint` is true, and only up to `openMintCap` per
     *      address. `openMint` exists for testnet runs and public drops; it is false by default and
     *      the owner controls it.
     *
     *      Minting never costs GEM. GEM is burned by activations on ApeChain, which is what the
     *      traits are paid for; the mint is distribution, not the sink.
     */
    function batchMint(address to, uint256 qty) external whenMintNotPaused {
        if (isMinter[msg.sender]) {
            _guardedMint(to, qty);
            return;
        }

        if (!openMint) revert OnlyMinter();
        if (openMinted[to] + qty > openMintCap) revert OpenMintCapExceeded(to, openMintCap);
        openMinted[to] += qty;
        _guardedMint(to, qty);
    }

    /**
     * @notice Mint Aliens paying in the APE ERC-20 on Robinhood.
     * @dev Public, supply-bound paid path: no allowlist, no per-address cap. Price is per Alien
     *      and is paid straight to `mintTreasury`. `setApeMint(..., price = 0)` closes it.
     *      Unlike batchMint this does not consume the free-mint allowance.
     */
    function mintWithApe(uint256 qty) external nonReentrant whenMintNotPaused {
        if (apeMintPrice == 0 || address(apeToken) == address(0)) revert ApeMintClosed();
        if (qty == 0) revert EmptyBatch();
        if (qty > MAX_BATCH) revert BatchTooLarge();
        if (_totalMinted() + qty > maxSupply) revert MaxSupplyExceeded();

        uint256 cap = apeMintCap;
        if (cap != 0 && apeMinted[msg.sender] + qty > cap) revert ApeMintCapExceeded(msg.sender, cap);
        apeMinted[msg.sender] += qty;

        uint256 cost = qty * apeMintPrice;
        apeToken.safeTransferFrom(msg.sender, mintTreasury, cost);
        _mint(msg.sender, qty);
        emit MintedWithApe(msg.sender, qty, cost);
    }

    /**
     * @notice Mint Aliens paying with native ETH on Robinhood.
     * @dev Same rules as mintWithApe: public, supply-bound, max 50 per call, no per-address cap.
     *      The exact price must be sent: a wrong value reverts instead of keeping the surplus.
     */
    function mintWithEth(uint256 qty) external payable nonReentrant whenMintNotPaused {
        if (ethMintPrice == 0) revert EthMintClosed();
        if (qty == 0) revert EmptyBatch();
        if (qty > MAX_BATCH) revert BatchTooLarge();
        if (_totalMinted() + qty > maxSupply) revert MaxSupplyExceeded();

        uint256 cap = ethMintCap;
        if (cap != 0 && ethMinted[msg.sender] + qty > cap) revert EthMintCapExceeded(msg.sender, cap);
        ethMinted[msg.sender] += qty;

        uint256 cost = qty * ethMintPrice;
        if (msg.value != cost) revert WrongValue(cost, msg.value);

        (bool ok, ) = mintTreasury.call{value: cost}("");
        require(ok, "treasury refused");

        _mint(msg.sender, qty);
        emit MintedWithEth(msg.sender, qty, cost);
    }

    /// @notice Configure the native paid mint. price 0 disables it.
    function setEthMint(uint256 price, address treasury_) external onlyOwner {
        if (treasury_ == address(0)) revert ZeroAddress();
        ethMintPrice = price;
        mintTreasury = treasury_;
        emit EthMintSet(price, treasury_);
    }

    /// @notice Configure the APE ERC-20 paid mint. price 0 disables it. treasury defaults to owner.
    function setApeMint(address token, uint256 price, address treasury_) external onlyOwner {
        if (treasury_ == address(0)) revert ZeroAddress();
        apeToken = IERC20(token);
        apeMintPrice = price;
        mintTreasury = treasury_;
        emit ApeMintSet(token, price, treasury_);
    }

    /// @notice Per-wallet cap for the ApeCoin paid mint. 0 = unlimited.
    function setApeMintCap(uint256 cap) external onlyOwner {
        apeMintCap = cap;
        emit ApeMintCapSet(cap);
    }

    /// @notice Per-wallet cap for the native paid mint. 0 = unlimited.
    function setEthMintCap(uint256 cap) external onlyOwner {
        ethMintCap = cap;
        emit EthMintCapSet(cap);
    }

    /// @notice Close (true) or reopen (false) every mint path in one call: batchMint, whitelist,
    ///         ApeCoin, native and attestation. Owner-only.
    function setMintPaused(bool paused_) external onlyOwner {
        mintPaused = paused_;
        emit MintPausedSet(paused_);
    }

    // ---------------------------------------------------------------------
    // Premint whitelist
    // ---------------------------------------------------------------------

    /**
     * @notice Add addresses to the premint whitelist.
     * @dev The array form is deliberate: the ApeChain burn-GEM registry produces a list of
     *      addresses and the owner copies it here. No LayerZero, no proof.
     */
    function addWhitelist(address[] calldata accounts) external onlyOwner {
        for (uint256 i = 0; i < accounts.length; ++i) {
            if (accounts[i] == address(0)) revert ZeroAddress();
            whitelisted[accounts[i]] = true;
            emit WhitelistUpdated(accounts[i], true);
        }
    }

    function removeWhitelist(address[] calldata accounts) external onlyOwner {
        for (uint256 i = 0; i < accounts.length; ++i) {
            whitelisted[accounts[i]] = false;
            emit WhitelistUpdated(accounts[i], false);
        }
    }

    function setWhitelistMintOpen(bool enabled) external onlyOwner {
        whitelistMintOpen = enabled;
        emit WhitelistMintOpenSet(enabled);
    }

    function setWhitelistMintCap(uint256 cap) external onlyOwner {
        whitelistMintCap = cap;
        emit WhitelistMintCapSet(cap);
    }

    /**
     * @notice Premint: a whitelisted address mints up to `whitelistMintCap` Aliens. Free — the
     *         price of the list was the GEM burned on ApeChain. This side only checks the list.
     */
    function mintWhitelist(uint256 qty) external nonReentrant whenMintNotPaused {
        if (!whitelistMintOpen) revert WhitelistMintClosed();
        if (!whitelisted[msg.sender]) revert NotWhitelisted(msg.sender);
        if (qty == 0) revert EmptyBatch();
        if (qty > MAX_BATCH) revert BatchTooLarge();
        if (whitelistMinted[msg.sender] + qty > whitelistMintCap) revert WhitelistCapExceeded(msg.sender, whitelistMintCap);
        if (_totalMinted() + qty > maxSupply) revert MaxSupplyExceeded();

        whitelistMinted[msg.sender] += qty;
        _mint(msg.sender, qty);
        emit MintedWhitelist(msg.sender, qty);
    }

    /// @notice Open minting to anyone, capped per address. Testnet and public drops only.
    function setOpenMint(bool enabled) external onlyOwner {
        openMint = enabled;
        emit OpenMintSet(enabled);
    }

    /// @notice Tune the economy. Set before the mint; every value defaults to the original.
    function setEconomics(
        uint256 gemPerEnergy_,
        uint256 energyAwakened_,
        uint256 energyEvolved_,
        uint256 categoryUnlockThreshold_
    ) external onlyOwner {
        if (gemPerEnergy_ == 0) revert ZeroAddress();
        if (energyEvolved_ < energyAwakened_) revert BadThresholds();
        gemPerEnergy = gemPerEnergy_;
        energyAwakened = energyAwakened_;
        energyEvolved = energyEvolved_;
        categoryUnlockThreshold = categoryUnlockThreshold_;
        emit EconomicsUpdated(gemPerEnergy_, energyAwakened_, energyEvolved_, categoryUnlockThreshold_);
    }

    /// @notice Rename the collection. Metadata only; the contracts keep their own names.
    function setCollectionName(string calldata name_, string calldata symbol_) external onlyOwner {
        _tokenName = name_;
        _tokenSymbol = symbol_;
    }

    function setOpenMintCap(uint256 cap) external onlyOwner {
        openMintCap = cap;
    }

    /**
     * @notice Redeem one signed attestation covering a whole batch.
     * @dev One ecrecover for N tokens rather than N. The signature commits to the full id list
     *      via keccak256(abi.encodePacked(tokenIds)), so a relayer cannot reorder or trim it.
     *
     *      Note the ids are committed to but ERC721A assigns sequential ids on mint. The id
     *      list is what the source chain locked; it is bound into the signature for audit and
     *      for the relayer's own bookkeeping, not used to choose ids here.
     */
    function batchMintWithAttestation(Attestation calldata a) external whenMintNotPaused {
        if (a.tokenIds.length == 0) revert EmptyBatch();
        if (block.timestamp > a.expiry) revert AttestationExpired();
        if (usedNonce[a.nonce]) revert AttestationUsed();

        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(
            keccak256(
                abi.encode(
                    "NEMESIS_MINT_BATCH",
                    address(this),
                    block.chainid,
                    keccak256(abi.encodePacked(a.tokenIds)),
                    a.to,
                    a.nonce,
                    a.expiry
                )
            )
        );

        if (ECDSA.recover(digest, a.signature) != attestationSigner) revert BadSignature();

        usedNonce[a.nonce] = true;
        _guardedMint(a.to, a.tokenIds.length);
    }

    function _guardedMint(address to, uint256 qty) internal {
        if (qty == 0) revert EmptyBatch();
        if (qty > MAX_BATCH) revert BatchTooLarge();
        if (_totalMinted() + qty > maxSupply) revert MaxSupplyExceeded();
        _mint(to, qty);
    }

    function _startTokenId() internal pure override returns (uint256) {
        return 1;
    }

    // ---------------------------------------------------------------------
    // Reactor — credited by MissionReceiver on every proven burn
    // ---------------------------------------------------------------------

    /**
     * @notice Record destroyed GEM against an Alien.
     * @dev Must never revert on business logic. By the time this runs the GEM is already gone
     *      on ApeChain; a revert here would strand real value inside an undeliverable message.
     *      Every branch below is arithmetic or a bounded write.
     */
    function creditBurn(uint256 alienId, uint8 categoryId, uint256 amount) external onlyMissionReceiver {
        totalBurned[alienId] += amount;

        if (categoryId != MissionTypes.CAT_NONE && categoryId < MissionTypes.CAT_COUNT) {
            uint256 catTotal = categoryBurned[alienId][categoryId] + amount;
            categoryBurned[alienId][categoryId] = catTotal;

            if (!categoryUnlocked[alienId][categoryId] && catTotal >= categoryUnlockThreshold) {
                categoryUnlocked[alienId][categoryId] = true;
                emit CategoryUnlocked(alienId, categoryId);
            }
        }

        uint256 newEnergy = MissionTypes.energyOf(totalBurned[alienId]);
        emit EnergyCredited(alienId, amount, newEnergy);

        _announceMilestones(alienId, newEnergy);
        emit MetadataUpdate(alienId);
    }

    function _announceMilestones(uint256 alienId, uint256 energy) internal {
        uint8 reached = _milestone[alienId];

        if (reached < 1 && energy >= MissionTypes.ENERGY_AWAKENED) {
            reached = 1;
            emit AlienAwakened(alienId);
        }
        if (reached < 2 && energy >= MissionTypes.ENERGY_TRAIT_UNLOCK) {
            reached = 2;
            emit TraitSlotUnlocked(alienId);
        }
        if (reached < 3 && energy >= MissionTypes.ENERGY_EVOLVED) {
            reached = 3;
            emit AlienEvolved(alienId);
        }

        _milestone[alienId] = reached;
    }

    // ---------------------------------------------------------------------
    // Trait mutation — proof checked here, storage written in AlienData
    // ---------------------------------------------------------------------

    /**
     * @notice Reveal a sealed trait. The value is read from `OnchainTraits`, not supplied.
     * @dev Permissionless by design. The GEM burn already authorised this reveal, and the value is
     *      deterministic, so anyone can settle it. MissionReceiver gates *whether* a reveal is owed;
     *      this function only applies it.
     */
    function revealTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof
    ) external onlyMissionReceiver {
        uint8 categoryId = MissionTypes.categoryForSlot(slot);
        if (categoryId != MissionTypes.CAT_NONE && !categoryUnlocked[alienId][categoryId]) {
            revert CategoryLocked(categoryId);
        }
        _verifyTrait(alienId, slot, value, salt, proof);

        alienData.revealTrait(alienId, slot, value);
        emit MetadataUpdate(alienId);
    }

    function exposeTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof,
        uint64 until
    ) external onlyMissionReceiver {
        // Breach deliberately skips the category gate — that is what 2,500 GEM buys, and it is
        // why the reveal is temporary rather than permanent.
        _verifyTrait(alienId, slot, value, salt, proof);

        alienData.exposeTrait(alienId, slot, value, until);
        emit MetadataUpdate(alienId);
    }

    function graftTrait(
        uint256 alienId,
        string calldata traitType,
        string calldata value
    ) external onlyMissionReceiver {
        // Grafted traits are authored by the activation, not drawn from the sealed table, so
        // there is no proof to check here.
        alienData.graftTrait(alienId, traitType, value);
        emit MetadataUpdate(alienId);
    }

    /**
     * @notice Reroll a revealed trait.
     * @dev KNOWN GAP: the sealed table holds one leaf per (alienId, slot), so the only value that
     *      can be proven is the one the slot already holds and a reroll lands on itself. Making
     *      Mutation meaningful needs alternate leaves per slot, selected by the activation's
     *      randomness rather than by the settler — otherwise a settler could pick the rarest.
     */
    function rerollTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof
    ) external onlyMissionReceiver {
        _verifyTrait(alienId, slot, value, salt, proof);

        alienData.rerollTrait(alienId, slot, value);
        emit MetadataUpdate(alienId);
    }

    function _verifyTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof
    ) internal view {
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(alienId, slot, value, salt))));
        if (!MerkleProof.verifyCalldata(proof, traitRoot, leaf)) revert InvalidProof();
    }

    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    // ---------------------------------------------------------------------
    // Redemption — burn the Alien, release its GEM on ApeChain
    // ---------------------------------------------------------------------

    /**
     * @notice Burn an Alien to release its fixed GEM redemption on ApeChain.
     *
     * @param alienId   The Alien to destroy.
     * @param declared  Assets the caller asserts the Alien's ERC-6551 inventory no longer holds.
     *                  Every entry is verified; one still held reverts the whole redemption.
     * @param lzOptions LayerZero execution options for the outbound message.
     *
     * @dev THE GUARD IS NOT OPTIONAL. An Alien's inventory account derives its owner from
     *      `ownerOf(alienId)`. The moment this function burns the token that call reverts forever,
     *      the account has no reachable owner, and everything inside it is unrecoverable. So
     *      `_assertInventoryEmpty` runs first, and the burn happens only if it passes.
     *
     *      `declared` is caller-supplied and cannot be exhaustive — an airdrop the holder never
     *      knew about will not be checked. That residual case is unfixable given ERC-6551's design
     *      and is documented rather than hidden. The unconditional native-balance check inside the
     *      guard costs nothing and catches the most common accident.
     *
     *      Holders who want the sweep performed for them should call
     *      `NemesisRedeemer.sweepAndRedeem`, which empties the account and calls through to here in
     *      a single transaction.
     */
    function redeem(
        uint256 alienId,
        Asset[] calldata declared,
        bytes calldata lzOptions
    ) external payable {
        if (address(redemptionDispatcher) == address(0)) revert RedemptionTransportUnset();

        address holder = ownerOf(alienId);
        if (
            msg.sender != holder &&
            !isApprovedForAll(holder, msg.sender) &&
            getApproved(alienId) != msg.sender
        ) revert NotAlienOwner(alienId, msg.sender);

        _assertInventoryEmpty(alienId, declared);

        // Priced before the burn: after it the reactor counters are still readable, but reading
        // first keeps the payout obviously independent of any post-burn state.
        uint256 payout = redemptionBase + energy(alienId) * redemptionPerEnergy;
        if (payout == 0) revert RedemptionNotPriced();

        uint64 nonce = ++redemptionNonce[holder];
        _burn(alienId);

        redemptionDispatcher.dispatchRedemption{ value: msg.value }(
            MissionTypes.RedemptionOrder({
                schemaVersion: MissionTypes.SCHEMA_VERSION,
                redemptionAmount: payout,
                alienId: alienId,
                redeemer: holder,
                srcNonce: nonce
            }),
            lzOptions
        );

        emit AlienRedeemed(alienId, holder, nonce);
    }

    function name() public view virtual override returns (string memory) {
        return _tokenName;
    }

    function symbol() public view virtual override returns (string memory) {
        return _tokenSymbol;
    }

    function energy(uint256 alienId) public view returns (uint256) {
        return totalBurned[alienId] / gemPerEnergy;
    }

    /// @notice 0 Dormant, 1 Awakened, 2 Evolved.
    function stage(uint256 alienId) public view returns (uint8) {
        uint256 e = energy(alienId);
        if (e >= energyEvolved) return 2;
        if (e >= energyAwakened) return 1;
        return 0;
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        if (!_exists(tokenId)) revert URIQueryForNonexistentToken();
        return renderer.tokenURI(tokenId, energy(tokenId), stage(tokenId));
    }

    function totalMinted() external view returns (uint256) {
        return _totalMinted();
    }

    // ---------------------------------------------------------------------
    // Royalty enforcement
    // ---------------------------------------------------------------------

    function getTransferValidator() public view returns (address) {
        return _transferValidator;
    }

    /// @notice The selector a marketplace should simulate for this collection's validation call.
    /// @dev Limit Break's ERC-721C discovery function. Calls the same 4-arg validateTransfer we
    ///      invoke in `_beforeTokenTransfers`.
    function getTransferValidationFunction()
        external
        pure
        returns (bytes4 functionSignature, bool isViewFunction)
    {
        return (ITransferValidator.validateTransfer.selector, true);
    }

    /// @notice Point the collection at a validator, or at `address(0)` to disable enforcement.
    /// @dev `address(0)` is a first-class state, not an accident: with no validator set every
    ///      transfer passes, which is the correct default for a chain where the validator stack is
    ///      not deployed yet. Enforcement is opt-in and reversible.
    function setTransferValidator(address newValidator) external onlyOwner {
        emit TransferValidatorUpdated(_transferValidator, newValidator);
        _transferValidator = newValidator;
    }

    /**
     * @notice Set this collection's transfer security level on the validator.
     *
     * @dev Only the collection can do this: the validator keys its per-collection policy on
     *      `msg.sender`, so an EOA calling the validator directly would configure nothing.
     *
     *      Levels run 0..9 inclusive; 9 is the maximum and anything above reverts.
     *
     *        0  recommended       operator whitelist, owner carve-out
     *        1  no constraints    the most permissive level
     *        2  blacklist         operator blacklist
     *        3  whitelist         operator whitelist, owner carve-out   <- usual choice
     *        4  whitelist strict  owner carve-out disabled
     *        5  no-code receiver  whitelist + receiver must have no code
     *        6  EOA receiver      whitelist + receiver must be an EOA
     *        7  strict + no code  whitelist strict + receiver no code
     *        8  strict + EOA      whitelist strict + receiver EOA
     *        9  soulbound         non-transferable
     *
     *      This overload turns off the two bypasses and leaves account freezing alone, which is
     *      the safe default for a royalty-enforcing collection. Use
     *      `configureTransferSecurity` for full control.
     */
    function setTransferSecurityLevel(uint8 level) external onlyOwner {
        _configureTransferSecurity(level, true, true, false);
    }

    /// @notice Full-control variant of `setTransferSecurityLevel`.
    function configureTransferSecurity(
        uint8 level,
        bool disableAuthorizationMode,
        bool disableWildcardOperators,
        bool enableAccountFreezingMode
    ) external onlyOwner {
        _configureTransferSecurity(level, disableAuthorizationMode, disableWildcardOperators, enableAccountFreezingMode);
    }

    function _configureTransferSecurity(
        uint8 level,
        bool disableAuthorizationMode,
        bool disableWildcardOperators,
        bool enableAccountFreezingMode
    ) internal {
        if (level > 9) revert InvalidSecurityLevel(level);
        address validator = _transferValidator;
        if (validator == address(0)) revert ValidatorUnset();

        ITransferValidatorAdmin(validator).setTransferSecurityLevelOfCollection(
            address(this), level, disableAuthorizationMode, disableWildcardOperators, enableAccountFreezingMode
        );
        emit TransferSecurityLevelSet(level);
    }

    /**
     * @notice Apply one of the validator's operator lists to this collection.
     * @dev The list itself (which marketplaces are on it) is managed on the validator, not here.
     */
    function applyOperatorList(uint120 listId) external onlyOwner {
        address validator = _transferValidator;
        if (validator == address(0)) revert ValidatorUnset();
        ITransferValidatorAdmin(validator).applyListToCollection(address(this), listId);
        emit OperatorListApplied(listId);
    }

    /**
     * @dev Every transfer passes through the validator. Mints and burns are exempt: there is no
     *      sale to take a royalty on, and routing them through the validator would let a
     *      misconfigured policy brick minting entirely.
     */
    function _beforeTokenTransfers(
        address from,
        address to,
        uint256 startTokenId,
        uint256 quantity
    ) internal virtual override {
        address validator = _transferValidator;

        if (validator != address(0) && from != address(0) && to != address(0) && msg.sender != validator) {
            unchecked {
                for (uint256 i = 0; i < quantity; ++i) {
                    ITransferValidator(validator).validateTransfer(msg.sender, from, to, startTokenId + i);
                }
            }
        }

        super._beforeTokenTransfers(from, to, startTokenId, quantity);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setRenderer(address newRenderer) external onlyOwner {
        if (rendererSealed) revert AlreadySealed();
        if (newRenderer == address(0)) revert ZeroAddress();
        emit RendererUpdated(address(renderer), newRenderer);
        renderer = IAlienRenderer(newRenderer);
    }

    /// @notice Irreversibly freeze the renderer. The credible half of "upgradable metadata".
    function sealRenderer() external onlyOwner {
        if (rendererSealed) revert AlreadySealed();
        rendererSealed = true;
        emit RendererSealed();
    }

    function setAlienData(address newData) external onlyOwner {
        if (newData == address(0)) revert ZeroAddress();
        alienData = IAlienData(newData);
    }

    /**
     * @notice Commit the sealed trait table.
     * @dev Refuses once any token exists. That guard is the whole point: it makes the commitment
     *      provably predate the sale, so nobody can generate a table after seeing demand.
     */
    function commitTraitRoot(bytes32 root) external onlyOwner {
        if (_totalMinted() != 0) revert MintAlreadyStarted();
        if (traitRootSealed) revert AlreadySealed();
        traitRoot = root;
        emit TraitRootCommitted(root);
    }

    function sealTraitRoot() external onlyOwner {
        if (traitRootSealed) revert AlreadySealed();
        traitRootSealed = true;
        emit TraitRootSealed();
    }

    function setMissionReceiver(address newReceiver) external onlyOwner {
        if (newReceiver.code.length == 0) revert ZeroAddress();
        bool looksRight;
        try IMissionReceiverLike(newReceiver).APECHAIN_CHAIN_SELECTOR() returns (uint64) {
            looksRight = IMissionReceiverLike(newReceiver).ALIEN() == address(this);
        } catch {
            looksRight = false;
        }
        if (!looksRight) revert WrongMissionReceiver(newReceiver);

        emit MissionReceiverUpdated(missionReceiver, newReceiver);
        missionReceiver = newReceiver;
    }

    function setMinter(address account, bool allowed) external onlyOwner {
        isMinter[account] = allowed;
        emit MinterUpdated(account, allowed);
    }

    function setAttestationSigner(address newSigner) external onlyOwner {
        emit AttestationSignerUpdated(attestationSigner, newSigner);
        attestationSigner = newSigner;
    }

    /// @notice Set how much GEM a burned Alien releases. `base + energy * perEnergy`.
    function setRedemptionPolicy(uint256 base_, uint256 perEnergy_) external onlyOwner {
        redemptionBase = base_;
        redemptionPerEnergy = perEnergy_;
    }

    function setRedemptionDispatcher(address newDispatcher) external onlyOwner {
        // Zero is a deliberate unwiring: redemption stops, and `redeem` says so with
        // RedemptionTransportUnset instead of burning into a dead call.
        if (newDispatcher == address(0)) {
            emit RedemptionDispatcherUpdated(address(redemptionDispatcher), address(0));
            redemptionDispatcher = IRedemptionDispatcher(address(0));
            return;
        }

        // Anything else must prove it is the transport for THIS collection. A valid contract at the
        // wrong address takes the call and does nothing useful, which is the failure that costs a
        // token before anyone notices.
        if (newDispatcher.code.length == 0) revert ZeroAddress();
        bool looksRight;
        try IMissionReceiverLike(newDispatcher).APECHAIN_CHAIN_SELECTOR() returns (uint64) {
            looksRight = IMissionReceiverLike(newDispatcher).ALIEN() == address(this);
        } catch {
            looksRight = false;
        }
        if (!looksRight) revert WrongRedemptionDispatcher(newDispatcher);

        emit RedemptionDispatcherUpdated(address(redemptionDispatcher), newDispatcher);
        redemptionDispatcher = IRedemptionDispatcher(newDispatcher);
    }

    function setDefaultRoyalty(address receiver, uint96 bps) external onlyOwner {
        _setDefaultRoyalty(receiver, bps);
    }

    /// @notice Nudge marketplaces to re-read a whole range after a renderer swap.
    function refreshMetadata(uint256 fromTokenId, uint256 toTokenId) external onlyOwner {
        emit BatchMetadataUpdate(fromTokenId, toTokenId);
    }

    // ---------------------------------------------------------------------
    // ERC165
    // ---------------------------------------------------------------------

    function supportsInterface(
        bytes4 interfaceId
    ) public view virtual override(ERC721A, ERC2981) returns (bool) {
        return
            interfaceId == type(ICreatorToken).interfaceId ||
            interfaceId == type(ICreatorTokenLegacy).interfaceId ||
            interfaceId == bytes4(0x098144d4) || // the minimal getTransferValidator id we declared before
            interfaceId == bytes4(0x49064906) || // ERC-4906
            ERC721A.supportsInterface(interfaceId) ||
            ERC2981.supportsInterface(interfaceId);
    }
}
