// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {OApp, Origin, MessagingFee, MessagingReceipt} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oapp/OApp.sol";
import {OptionsBuilder} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oapp/libs/OptionsBuilder.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

import {MissionTypes} from "../shared/MissionTypes.sol";
import {IGEM} from "../interfaces/IGEM.sol";
import {IPNINE} from "../interfaces/IPNINE.sol";
import {IVRNG, IVRNGConsumer} from "../interfaces/IVRNG.sol";
import {IRedemptionVault} from "../interfaces/IRedemptionVault.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title MissionControl
 * @notice The ApeChain end of the lane. Burns GEM, resolves entropy, and emits a `MissionOrder`
 *         that `MissionReceiver` turns into Alien state on Robinhood Chain.
 *
 * @dev THE TWO PATHS
 *
 *      Activations that need randomness cannot be sent in the same transaction: Proof of Play vRNG
 *      is asynchronous, and its callback must not revert (a reverting callback strands the request
 *      after the GEM is already destroyed). But `_lzSend` *can* revert -- fee too low, peer unset,
 *      endpoint paused. So the work is split:
 *
 *        requestActivation()      burns GEM, asks vRNG, records a Pending       (no send)
 *        randomNumberCallback()   writes the randomness, marks it Ready         (no send)
 *        dispatch()               builds the order and pays for the message      (permissionless)
 *
 *      Splitting them is what keeps the callback revert-free and lets a relayer finish the job
 *      without holding the player's funds.
 *
 *      Activations that need no entropy go through `activate()`, which does all three at once.
 *
 * @dev FEE HANDLING
 *
 *      `_payNative` in OAppSender requires `msg.value == fee.nativeFee` exactly. Both send paths
 *      therefore declare `nativeFee = msg.value` and let the endpoint refund the excess, which is
 *      the same trick `MissionReceiver.dispatchRedemption` uses. Over-quoting is free; under-quoting
 *      reverts at the endpoint.
 */
contract MissionControl is OApp, Ownable2Step, IVRNGConsumer, ReentrancyGuard {
    using SafeERC20 for IGEM;

    // ---------------------------------------------------------------------
    // Wiring
    // ---------------------------------------------------------------------

    /// @notice Robinhood Chain endpoint id -- the destination of every mission.
    uint32 public immutable ROBINHOOD_EID;

    IGEM public immutable GEM;

    /// @notice Where activation payments go. Immutable, and it must be unspendable.
    /// @dev GEM has no burn function, so this is a sink rather than a destruction. See IGEM.
    address public immutable BURN_SINK;
    IPNINE public immutable PNINE;
    IVRNG public immutable VRNG;
    IRedemptionVault public immutable VAULT;

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    struct ActivationParams {
        uint256 price; // GEM destroyed, in wei
        bool enabled;
    }

    mapping(uint8 => ActivationParams) public params;

    /// @notice Gas the executor is given to run `_lzReceive` on Robinhood.
    uint128 public lzReceiveGas = 300_000;

    bool public paused;

    // ---------------------------------------------------------------------
    // Pending activations
    // ---------------------------------------------------------------------

    enum Status {
        None,
        AwaitingEntropy,
        Ready,
        Sent
    }

    struct Pending {
        Status status;
        uint8 activationId;
        uint256 alienId;
        uint256 protagonistId;
        address burner;
        uint256 amount;
        uint8 categoryId;
        uint8 slot;
        MissionTypes.ParamTiming timing;
        uint256 randomness;
    }

    /// @notice vRNG requestId => the activation waiting on it.
    mapping(uint256 => Pending) public pendingByRequest;

    /// @notice Monotonic per-burner nonce, mirrored into the order.
    mapping(address => uint64) public nonce;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    event GemBurned(address burner, uint256 amount);
    event ParamsUpdated(uint8 indexed activationId, uint256 price, bool enabled);
    event ActivationRequested(
        uint256 indexed requestId, uint8 indexed activationId, uint256 indexed alienId, address burner, uint256 amount
    );
    event EntropyResolved(uint256 indexed requestId, uint256 randomness);
    event MissionSent(bytes32 indexed guid, uint256 indexed requestId, uint8 indexed activationId, uint256 alienId);
    event RedemptionFulfilled(bytes32 indexed guid, uint256 indexed alienId, address indexed redeemer, uint256 amount);
    event PausedSet(bool paused);
    event LzReceiveGasSet(uint128 gas);

    error ZeroAddress();
    error IsPaused();
    error ActivationDisabled(uint8 activationId);
    error NotProtagonistOwner(uint256 protagonistId, address caller);
    error EntropyNotNeeded(uint8 activationId);
    error EntropyRequired(uint8 activationId);
    error NotReady(uint256 requestId, Status status);
    error SchemaMismatch(uint8 received);
    error NotAContract(address target);
    error BadCategory(uint8 categoryId);
    error InsufficientAmount(uint256 userBalance);

    modifier whenNotPaused() {
        if (paused) revert IsPaused();
        _;
    }

    constructor(
        address endpoint_,
        address initialOwner,
        uint32 robinhoodEid_,
        address gem_,
        address pnine_,
        address vrng_,
        address vault_,
        address burnSink_
    ) OApp(endpoint_, initialOwner) Ownable(initialOwner) {
        // PNINE is optional: address(0) disables the holder gate entirely.
        if (gem_ == address(0) || vrng_ == address(0) || vault_ == address(0)) {
            revert ZeroAddress();
        }
        if (burnSink_ == address(0)) revert ZeroAddress();
        // A typo in GEM or PNINE would otherwise deploy a control contract that can never work,
        // and the immutables mean the only fix is redeploying. Fail here instead.
        if (gem_.code.length == 0) revert NotAContract(gem_);
        if (vrng_.code.length == 0) revert NotAContract(vrng_);
        ROBINHOOD_EID = robinhoodEid_;
        GEM = IGEM(gem_);
        PNINE = IPNINE(pnine_);
        VRNG = IVRNG(vrng_);
        VAULT = IRedemptionVault(vault_);
        BURN_SINK = burnSink_;
    }

    // ---------------------------------------------------------------------
    // Activation -- no entropy
    // ---------------------------------------------------------------------

    /**
     * @notice Burn GEM and send the mission in one transaction.
     * @dev Only for activations whose `needsEntropy` is false. Paying in GEM requires the caller to
     *      have approved this contract first. `msg.value` should equal the quoted LayerZero fee; the
     *      endpoint refunds any excess to the caller.
     */
    function activate(
        uint8 activationId,
        uint256 alienId,
        uint256 protagonistId,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing
    ) external payable whenNotPaused nonReentrant returns (bytes32 guid) {
        uint256 price = _priceOrRevert(activationId);
        if (categoryId >= MissionTypes.CAT_COUNT) revert BadCategory(categoryId);
        if (MissionTypes.needsEntropy(activationId)) revert EntropyRequired(activationId);

        _takePayment(protagonistId, price);

        uint64 n = ++nonce[msg.sender];
        MissionTypes.MissionOrder memory o = MissionTypes.MissionOrder({
            schemaVersion: MissionTypes.SCHEMA_VERSION,
            activationId: activationId,
            alienId: alienId,
            protagonistId: protagonistId,
            burner: msg.sender,
            amount: price,
            categoryId: categoryId,
            slot: slot,
            timing: timing,
            randomness: 0,
            srcNonce: n
        });

        guid = _send(o);
        emit MissionSent(guid, 0, activationId, alienId);
    }

    // ---------------------------------------------------------------------
    // Activation -- entropy
    // ---------------------------------------------------------------------

    /**
     * @notice Burn GEM and ask vRNG for the roll. Does not send anything.
     * @dev Not payable: the LayerZero fee is paid later in `dispatch`, so nothing has to be carried
     *      across the asynchronous boundary.
     */
    function requestActivation(
        uint8 activationId,
        uint256 alienId,
        uint256 protagonistId,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing
    ) external whenNotPaused nonReentrant returns (uint256 requestId) {
        uint256 price = _priceOrRevert(activationId);
        if (categoryId >= MissionTypes.CAT_COUNT) revert BadCategory(categoryId);
        if (!MissionTypes.needsEntropy(activationId)) revert EntropyNotNeeded(activationId);

        _takePayment(protagonistId, price);

        uint64 n = ++nonce[msg.sender];
        uint256 traceId = uint256(keccak256(abi.encode(msg.sender, n, activationId, alienId, block.chainid)));

        requestId = VRNG.requestRandomNumberWithTraceId(traceId);

        pendingByRequest[requestId] = Pending({
            status: Status.AwaitingEntropy,
            activationId: activationId,
            alienId: alienId,
            protagonistId: protagonistId,
            burner: msg.sender,
            amount: price,
            categoryId: categoryId,
            slot: slot,
            timing: timing,
            randomness: 0
        });

        emit ActivationRequested(requestId, activationId, alienId, msg.sender, price);
    }

    /**
     * @notice vRNG fulfilment.
     * @dev Deliberately does nothing but write storage. No external calls, no reverts for unknown
     *      ids: by the time this runs the GEM is already gone, and a revert here would strand the
     *      request with no way to recover it.
     */
    function randomNumberCallback(uint256 requestId, uint256 randomNumber) external nonReentrant {
        Pending storage p = pendingByRequest[requestId];
        if (p.status != Status.AwaitingEntropy) return; // unknown or already handled: ignore

        p.randomness = randomNumber;
        p.status = Status.Ready;
        emit EntropyResolved(requestId, randomNumber);
    }

    /**
     * @notice Send a resolved activation to Robinhood.
     * @dev Permissionless: the burner may do it, but so may a relayer. The LayerZero fee is paid
     *      here, which is why it was not taken at request time.
     */
    function dispatch(uint256 requestId) external payable whenNotPaused nonReentrant returns (bytes32 guid) {
        Pending storage p = pendingByRequest[requestId];
        if (p.status != Status.Ready) revert NotReady(requestId, p.status);

        p.status = Status.Sent;

        MissionTypes.MissionOrder memory o = MissionTypes.MissionOrder({
            schemaVersion: MissionTypes.SCHEMA_VERSION,
            activationId: p.activationId,
            alienId: p.alienId,
            protagonistId: p.protagonistId,
            burner: p.burner,
            amount: p.amount,
            categoryId: p.categoryId,
            slot: p.slot,
            timing: p.timing,
            randomness: p.randomness,
            srcNonce: nonce[p.burner]
        });

        guid = _send(o);
        emit MissionSent(guid, requestId, p.activationId, p.alienId);
    }

    // ---------------------------------------------------------------------
    // Inbound: redemptions
    // ---------------------------------------------------------------------

    function _lzReceive(
        Origin calldata _origin,
        bytes32 _guid,
        bytes calldata _message,
        address,
        bytes calldata
    ) internal override {
        if (_origin.srcEid != ROBINHOOD_EID) revert SchemaMismatch(0); // wrong lane: refuse loudly

        MissionTypes.RedemptionOrder memory o = MissionTypes.decodeRedemption(_message);
        if (o.schemaVersion != MissionTypes.SCHEMA_VERSION) revert SchemaMismatch(o.schemaVersion);

        VAULT.release(o.redeemer, o.redemptionAmount);
        emit RedemptionFulfilled(_guid, o.alienId, o.redeemer, o.redemptionAmount);
    }

    // ---------------------------------------------------------------------
    // Quoting
    // ---------------------------------------------------------------------

    /// @notice GEM cost and LayerZero fee for an activation, for the frontend.
    function quote(uint8 activationId) external view returns (uint256 gemPrice, uint256 nativeFee) {
        gemPrice = params[activationId].price;
        nativeFee = _quote(ROBINHOOD_EID, _sampleMission(activationId), _options(), false).nativeFee;
    }

    /// @notice LayerZero fee for a resolved activation that is waiting to be dispatched.
    function quoteDispatch(uint256 requestId) external view returns (uint256 nativeFee) {
        Pending memory p = pendingByRequest[requestId];
        nativeFee = _quote(ROBINHOOD_EID, _sampleMission(p.activationId), _options(), false).nativeFee;
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setParams(uint8 activationId, uint256 price, bool enabled) external onlyOwner {
        params[activationId] = ActivationParams({price: price, enabled: enabled});
        emit ParamsUpdated(activationId, price, enabled);
    }

    function setRobinhoodPeer(address peer) external onlyOwner {
        _setPeer(ROBINHOOD_EID, bytes32(uint256(uint160(peer))));
    }

    function setPaused(bool value) external onlyOwner {
        paused = value;
        emit PausedSet(value);
    }

    function setLzReceiveGas(uint128 gas) external onlyOwner {
        lzReceiveGas = gas;
        emit LzReceiveGasSet(gas);
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    /// @dev Entropy is not a parameter: `MissionTypes.needsEntropy` already declares which
    ///      activations require a roll, and duplicating it here is one more thing to get wrong.
    function _priceOrRevert(uint8 activationId) internal view returns (uint256) {
        ActivationParams memory p = params[activationId];
        if (!p.enabled) revert ActivationDisabled(activationId);
        if (p.price == 0) revert ActivationDisabled(activationId);
        return p.price;
    }

    /// @dev Moves GEM to the immutable sink. It is not a burn: the token has no burn function, so
    ///      supply stays where it is and the tokens are simply unreachable forever.
    ///      When PNINE is the zero address the holder gate is skipped, so any wallet can activate.
    function _takePayment(uint256 protagonistId, uint256 price) internal {
        uint256 gemBalance = GEM.balanceOf(msg.sender);
        if (gemBalance < price) {
            revert InsufficientAmount(gemBalance);
        }
        
        address pnine = address(PNINE);
        if (pnine != address(0) && IPNINE(pnine).ownerOf(protagonistId) != msg.sender) {
            revert NotProtagonistOwner(protagonistId, msg.sender);
        }

        emit GemBurned(msg.sender, price);

        GEM.safeTransferFrom(msg.sender, BURN_SINK, price);
    }

    function _send(MissionTypes.MissionOrder memory o) internal returns (bytes32 guid) {
        MessagingReceipt memory receipt = _lzSend(
            ROBINHOOD_EID,
            MissionTypes.encodeMission(o),
            _options(),
            MessagingFee({ nativeFee: msg.value, lzTokenFee: 0 }),
            payable(msg.sender)
        );
        return receipt.guid;
    }

    /// @dev Same field shape as a real order, so the quoted payload length is the real one.
    function _sampleMission(uint8 activationId) internal pure returns (bytes memory) {
        return
            MissionTypes.encodeMission(
                MissionTypes.MissionOrder({
                    schemaVersion: MissionTypes.SCHEMA_VERSION,
                    activationId: activationId,
                    alienId: 0,
                    protagonistId: 0,
                    burner: address(0),
                    amount: 0,
                    categoryId: 0,
                    slot: 0,
                    timing: MissionTypes.ParamTiming.PreAsk,
                    randomness: 0,
                    srcNonce: 0
                })
            );
    }

    function _options() internal view returns (bytes memory) {
        return OptionsBuilder.addExecutorLzReceiveOption(OptionsBuilder.newOptions(), lzReceiveGas, 0);
    }

    // ---------------------------------------------------------------------
    // Ownable2Step over OAppCore's Ownable -- this contract holds the burn keys.
    // ---------------------------------------------------------------------

    function transferOwnership(address newOwner) public override(Ownable, Ownable2Step) onlyOwner {
        Ownable2Step.transferOwnership(newOwner);
    }

    function _transferOwnership(address newOwner) internal override(Ownable, Ownable2Step) {
        Ownable2Step._transferOwnership(newOwner);
    }
}
