// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {CCIPReceiver} from "@chainlink/contracts-ccip/contracts/applications/CCIPReceiver.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {IRouterClient} from "@chainlink/contracts-ccip/contracts/interfaces/IRouterClient.sol";
import {ExtraArgsCodec} from "@chainlink/contracts-ccip/contracts/libraries/ExtraArgsCodec.sol";

import {MissionTypes} from "../shared/MissionTypes.sol";
import {IGEM} from "../interfaces/IGEM.sol";
import {IPNINE} from "../interfaces/IPNINE.sol";
import {IVRNG, IVRNGConsumer} from "../interfaces/IVRNG.sol";
import {IRedemptionVault} from "../interfaces/IRedemptionVault.sol";

/**
 * @title MissionControl
 * @notice The ApeChain end of the lane. Burns GEM, resolves entropy, and emits a `MissionOrder`
 *         that `MissionReceiver` turns into Alien state on Robinhood Chain.
 *
 * @dev TWO TRANSPORTS, ONE CORE
 *
 *      `Route.CCIP`     Chainlink CCIP direct lane, the primary path (when the lane exists).
 *      `Route.RELAYER`  a trusted off-chain relayer, kept as the emergency path.
 *
 *      The message is the same in both cases: `MissionTypes.encodeMission(order)`. The message id is
 *      `keccak256(abi.encode("MISSION", payload))` -- derived from the payload, not from the
 *      transport, so it survives a switch of route. `processed[messageId]` is the replay guard.
 *
 * @dev THE TWO PATHS (unchanged)
 *
 *      Activations that need randomness cannot be sent in the same transaction: the vRNG answer is
 *      asynchronous and its callback must not revert. So:
 *
 *        requestActivation()      burns GEM, asks vRNG, records a Pending       (no send)
 *        randomNumberCallback()   writes the randomness, marks it Ready         (no send)
 *        dispatch()               builds the order and sends it                  (permissionless)
 *
 *      Activations that need no entropy go through `activate()`, which does all three at once.
 *
 * @dev FEE HANDLING
 *
 *      CCIP route: `router.getFee(selector, message)` is the exact fee; the caller attaches it as
 *      msg.value and it is forwarded to `ccipSend` (feeToken = address(0), native).
 *      Relayer route: a flat `relayFee` (native), 0 = free, paid to `feeTreasury`.
 *      Both value checks are exact (`WrongFee`).
 */
contract MissionControl is CCIPReceiver, Ownable2Step, IVRNGConsumer, ReentrancyGuard {
    using SafeERC20 for IGEM;

    enum Route {
        RELAYER,
        CCIP
    }

    // ---------------------------------------------------------------------
    // Wiring
    // ---------------------------------------------------------------------

    /// @notice Robinhood Chain CCIP chain selector — destination of every mission.
    uint64 public immutable ROBINHOOD_CHAIN_SELECTOR;

    /// @notice The MissionReceiver on Robinhood: the receiver address of the CCIP message, and the
    ///         only sender accepted on the redemption path back.
    address public robinhoodReceiver;

    IGEM public immutable GEM;

    /// @notice Where activation payments go. Immutable, and it must be unspendable.
    /// @dev GEM has no burn function, so this is a sink rather than a destruction. See IGEM.
    address public immutable BURN_SINK;

    IPNINE public immutable PNINE;
    IVRNG public immutable VRNG;
    IRedemptionVault public immutable VAULT;

    // ---------------------------------------------------------------------
    // Transport configuration
    // ---------------------------------------------------------------------

    /// @notice The route the no-route (legacy-signature) entrypoints use.
    Route public defaultRoute;

    bool public relayerEnabled;
    bool public ccipEnabled;

    /// @notice Emergency relayer. Same address on both chains.
    address public relayer;

    /// @notice Flat native fee per relayer-delivered message. 0 = free.
    uint256 public relayFee;

    /// @notice Recipient of `relayFee`.
    address public feeTreasury;

    /// @notice Fixed-window cap on relayer deliveries. 0 = unlimited.
    uint64 public deliveryWindow = 1 hours;
    uint32 public maxDeliveriesPerWindow;
    uint64 public windowStart;
    uint32 public windowCount;

    // ---------------------------------------------------------------------
    // Activation params
    // ---------------------------------------------------------------------

    struct ActivationParams {
        uint256 price; // GEM destroyed, in wei
        bool enabled;
    }

    mapping(uint8 => ActivationParams) public params;

    /// @notice Gas the CCIP executor is given to run `_ccipReceive` on Robinhood.
    uint32 public ccipGasLimit = 300_000;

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

    /// @notice messageId => was this payload already delivered? Covers every action.
    mapping(bytes32 => bool) public processed;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    event GemBurned(address burner, uint256 amount);
    event ParamsUpdated(uint8 indexed activationId, uint256 price, bool enabled);
    event ActivationRequested(
        uint256 indexed requestId, uint8 indexed activationId, uint256 indexed alienId, address burner, uint256 amount
    );
    event EntropyResolved(uint256 indexed requestId, uint256 randomness);

    /// @dev Signature kept identical to the LayerZero era so an existing frontend can keep reading
    ///      topics[1] as the handle. The value is now the payload-derived `messageId`.
    event MissionSent(bytes32 indexed guid, uint256 indexed requestId, uint8 indexed activationId, uint256 alienId);
    /// @notice The full payload, for the off-chain relayer.
    event MissionQueued(bytes32 indexed messageId, bytes payload);

    event RedemptionFulfilled(bytes32 indexed guid, uint256 indexed alienId, address indexed redeemer, uint256 amount);

    event DefaultRouteSet(Route route);
    event RelayerSet(address indexed oldRelayer, address indexed newRelayer);
    event RelayerEnabledSet(bool enabled);
    event CcipEnabledSet(bool enabled);
    event RelayFeeSet(uint256 fee);
    event FeeTreasurySet(address treasury);
    event CcipGasLimitSet(uint32 gas);
    event DeliveryLimitSet(uint64 window, uint32 maxDeliveries);
    event PausedSet(bool paused);
    event RobinhoodReceiverSet(address indexed receiver);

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
    error NotRelayer();
    error RouteDisabled(Route route);
    error WrongFee(uint256 expected, uint256 received);
    error AlreadyProcessed(bytes32 messageId);
    error RateLimited();
    error BadCcipSource(uint64 selector, address sender);

    modifier whenNotPaused() {
        if (paused) revert IsPaused();
        _;
    }

    modifier onlyRelayer() {
        if (msg.sender != relayer) revert NotRelayer();
        _;
    }

    constructor(
        address ccipRouter_,
        address initialOwner,
        uint64 robinhoodSelector_,
        address robinhoodReceiver_,
        address gem_,
        address pnine_,
        address vrng_,
        address vault_,
        address burnSink_
    ) CCIPReceiver(ccipRouter_) Ownable(initialOwner) {
        // PNINE is optional: address(0) disables the holder gate entirely.
        if (gem_ == address(0) || vrng_ == address(0) || vault_ == address(0)) revert ZeroAddress();
        if (burnSink_ == address(0)) revert ZeroAddress();
        if (gem_.code.length == 0) revert NotAContract(gem_);
        if (vrng_.code.length == 0) revert NotAContract(vrng_);
        ROBINHOOD_CHAIN_SELECTOR = robinhoodSelector_;
        robinhoodReceiver = robinhoodReceiver_;
        GEM = IGEM(gem_);
        PNINE = IPNINE(pnine_);
        VRNG = IVRNG(vrng_);
        VAULT = IRedemptionVault(vault_);
        BURN_SINK = burnSink_;
    }

    // ---------------------------------------------------------------------
    // Activation -- no entropy
    // ---------------------------------------------------------------------

    /// @notice Legacy-signature entrypoint: uses `defaultRoute`.
    function activate(
        uint8 activationId,
        uint256 alienId,
        uint256 protagonistId,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing
    ) external payable nonReentrant whenNotPaused returns (bytes32 messageId) {
        return _activate(activationId, alienId, protagonistId, categoryId, slot, timing, defaultRoute);
    }

    /// @notice Same, choosing the transport explicitly.
    function activate(
        uint8 activationId,
        uint256 alienId,
        uint256 protagonistId,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing,
        Route route
    ) external payable nonReentrant whenNotPaused returns (bytes32 messageId) {
        return _activate(activationId, alienId, protagonistId, categoryId, slot, timing, route);
    }

    function _activate(
        uint8 activationId,
        uint256 alienId,
        uint256 protagonistId,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing,
        Route route
    ) internal returns (bytes32 messageId) {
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

        messageId = _send(o, route);
        emit MissionSent(messageId, 0, activationId, alienId);
    }

    // ---------------------------------------------------------------------
    // Activation -- entropy
    // ---------------------------------------------------------------------

    /**
     * @notice Burn GEM and ask vRNG for the roll. Does not send anything.
     * @dev Not payable: the transport fee is paid later in `dispatch`.
     */
    function requestActivation(
        uint8 activationId,
        uint256 alienId,
        uint256 protagonistId,
        uint8 categoryId,
        uint8 slot,
        MissionTypes.ParamTiming timing
    ) external nonReentrant whenNotPaused returns (uint256 requestId) {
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
     * @dev Must never revert for business reasons: the GEM is already gone.
     */
    function randomNumberCallback(uint256 requestId, uint256 randomNumber) external nonReentrant {
        if (msg.sender != address(VRNG)) revert NotRelayer(); // vRNG is the only caller
        Pending storage p = pendingByRequest[requestId];
        if (p.status != Status.AwaitingEntropy) return; // unknown or already handled: ignore

        p.randomness = randomNumber;
        p.status = Status.Ready;
        emit EntropyResolved(requestId, randomNumber);
    }

    /// @notice Legacy-signature entrypoint: uses `defaultRoute`.
    function dispatch(uint256 requestId) external payable nonReentrant whenNotPaused returns (bytes32 messageId) {
        return _dispatch(requestId, defaultRoute);
    }

    /// @notice Same, choosing the transport explicitly.
    function dispatch(
        uint256 requestId,
        Route route
    ) external payable nonReentrant whenNotPaused returns (bytes32 messageId) {
        return _dispatch(requestId, route);
    }

    function _dispatch(uint256 requestId, Route route) internal returns (bytes32 messageId) {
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

        messageId = _send(o, route);
        emit MissionSent(messageId, requestId, p.activationId, p.alienId);
    }

    // ---------------------------------------------------------------------
    // Inbound: redemptions (Robinhood -> ApeChain)
    // ---------------------------------------------------------------------

    /// @notice Relayer-delivered redemption. Emergency path only.
    function deliverRedemption(bytes calldata payload) external nonReentrant onlyRelayer {
        if (!relayerEnabled) revert RouteDisabled(Route.RELAYER);
        _countRelayDelivery();
        _deliverRedemption(payload);
    }

    function _ccipReceive(Client.Any2EVMMessage memory message) internal override {
        address sender = abi.decode(message.sender, (address));
        if (message.sourceChainSelector != ROBINHOOD_CHAIN_SELECTOR || sender != robinhoodReceiver) {
            revert BadCcipSource(message.sourceChainSelector, sender);
        }
        _deliverRedemption(message.data);
    }

    /// @dev Transport-neutral redemption core: the relayer and CCIP both land here.
    function _deliverRedemption(bytes memory payload) internal {
        bytes32 messageId = MissionTypes.redemptionMessageId(payload);
        if (processed[messageId]) revert AlreadyProcessed(messageId);
        processed[messageId] = true;

        MissionTypes.RedemptionOrder memory o = MissionTypes.decodeRedemption(payload);
        if (o.schemaVersion != MissionTypes.SCHEMA_VERSION) revert SchemaMismatch(o.schemaVersion);

        VAULT.release(o.redeemer, o.redemptionAmount);
        emit RedemptionFulfilled(messageId, o.alienId, o.redeemer, o.redemptionAmount);
    }

    // ---------------------------------------------------------------------
    // Quoting
    // ---------------------------------------------------------------------

    /// @notice GEM cost and native fee for an activation using `defaultRoute`.
    function quote(uint8 activationId) external view returns (uint256 gemPrice, uint256 nativeFee) {
        return quote(activationId, defaultRoute);
    }

    function quote(uint8 activationId, Route route) public view returns (uint256 gemPrice, uint256 nativeFee) {
        gemPrice = params[activationId].price;
        nativeFee = _quoteFee(route, MissionTypes.encodeMission(_sampleMission(activationId)));
    }

    /// @notice Native fee for a resolved activation waiting to be dispatched (default route).
    function quoteDispatch(uint256 requestId) external view returns (uint256 nativeFee) {
        return quoteDispatch(requestId, defaultRoute);
    }

    function quoteDispatch(uint256 requestId, Route route) public view returns (uint256 nativeFee) {
        Pending memory p = pendingByRequest[requestId];
        return _quoteFee(route, MissionTypes.encodeMission(_sampleMission(p.activationId)));
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setParams(uint8 activationId, uint256 price, bool enabled) external onlyOwner {
        params[activationId] = ActivationParams({price: price, enabled: enabled});
        emit ParamsUpdated(activationId, price, enabled);
    }

    function setPaused(bool value) external onlyOwner {
        paused = value;
        emit PausedSet(value);
    }

    function setDefaultRoute(Route route) external onlyOwner {
        defaultRoute = route;
        emit DefaultRouteSet(route);
    }

    /// @notice The MissionReceiver on Robinhood. The CCIP counterparty and receiver address.
    function setRobinhoodReceiver(address receiver) external onlyOwner {
        if (receiver == address(0)) revert ZeroAddress();
        robinhoodReceiver = receiver;
        emit RobinhoodReceiverSet(receiver);
    }

    function setRelayer(address newRelayer) external onlyOwner {
        if (newRelayer == address(0)) revert ZeroAddress();
        emit RelayerSet(relayer, newRelayer);
        relayer = newRelayer;
    }

    function setRelayerEnabled(bool enabled) external onlyOwner {
        relayerEnabled = enabled;
        emit RelayerEnabledSet(enabled);
    }

    function setCcipEnabled(bool enabled) external onlyOwner {
        ccipEnabled = enabled;
        emit CcipEnabledSet(enabled);
    }

    function setRelayFee(uint256 fee) external onlyOwner {
        relayFee = fee;
        emit RelayFeeSet(fee);
    }

    function setFeeTreasury(address treasury) external onlyOwner {
        if (treasury == address(0)) revert ZeroAddress();
        feeTreasury = treasury;
        emit FeeTreasurySet(treasury);
    }

    function setCcipGasLimit(uint32 gas) external onlyOwner {
        ccipGasLimit = gas;
        emit CcipGasLimitSet(gas);
    }

    /// @param window_ seconds of the fixed window (ignored when maxDeliveries_ == 0)
    /// @param maxDeliveries_ 0 = unlimited
    function setDeliveryLimit(uint64 window_, uint32 maxDeliveries_) external onlyOwner {
        deliveryWindow = window_;
        maxDeliveriesPerWindow = maxDeliveries_;
        windowStart = 0;
        windowCount = 0;
        emit DeliveryLimitSet(window_, maxDeliveries_);
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    function _priceOrRevert(uint8 activationId) internal view returns (uint256) {
        ActivationParams memory p = params[activationId];
        if (!p.enabled) revert ActivationDisabled(activationId);
        if (p.price == 0) revert ActivationDisabled(activationId);
        return p.price;
    }

    /// @dev Moves GEM to the immutable sink. Not a burn: the token has no burn function.
    function _takePayment(uint256 protagonistId, uint256 price) internal {
        uint256 gemBalance = GEM.balanceOf(msg.sender);
        if (gemBalance < price) revert InsufficientAmount(gemBalance);

        address pnine = address(PNINE);
        if (pnine != address(0) && IPNINE(pnine).ownerOf(protagonistId) != msg.sender) {
            revert NotProtagonistOwner(protagonistId, msg.sender);
        }

        emit GemBurned(msg.sender, price);
        GEM.safeTransferFrom(msg.sender, BURN_SINK, price);
    }

    /// @dev Sends the mission over the requested transport. Charges the exact fee in msg.value.
    function _send(MissionTypes.MissionOrder memory o, Route route) internal returns (bytes32 messageId) {
        bytes memory payload = MissionTypes.encodeMission(o);
        messageId = MissionTypes.missionMessageId(payload);

        if (route == Route.RELAYER) {
            if (!relayerEnabled) revert RouteDisabled(route);
            uint256 fee = relayFee;
            if (msg.value != fee) revert WrongFee(fee, msg.value);
            if (fee != 0) {
                address treasury = feeTreasury;
                if (treasury == address(0)) revert ZeroAddress();
                (bool ok,) = payable(treasury).call{value: fee}("");
                require(ok, "fee transfer failed");
            }
        } else {
            if (!ccipEnabled) revert RouteDisabled(route);
            if (robinhoodReceiver == address(0)) revert ZeroAddress();
            Client.EVM2AnyMessage memory m = _ccipMessage(payload);
            uint256 fee = IRouterClient(getRouter()).getFee(ROBINHOOD_CHAIN_SELECTOR, m);
            if (msg.value != fee) revert WrongFee(fee, msg.value);
            IRouterClient(getRouter()).ccipSend{value: fee}(ROBINHOOD_CHAIN_SELECTOR, m);
        }

        emit MissionQueued(messageId, payload);
    }

    function _quoteFee(Route route, bytes memory payload) internal view returns (uint256) {
        if (route == Route.RELAYER) return relayFee;
        uint256 fee = IRouterClient(getRouter()).getFee(ROBINHOOD_CHAIN_SELECTOR, _ccipMessage(payload));
        // getFee can revert on a lane that does not exist; the route flag lets the UI avoid it.
        return fee;
    }

    function _ccipMessage(bytes memory payload) internal view returns (Client.EVM2AnyMessage memory) {
        return Client.EVM2AnyMessage({
            receiver: abi.encode(robinhoodReceiver),
            data: payload,
            tokenAmounts: new Client.EVMTokenAmount[](0),
            extraArgs: ExtraArgsCodec._getBasicEncodedExtraArgsV3(ccipGasLimit, bytes4(0)),
            feeToken: address(0)
        });
    }

    /// @dev Fixed-window counter for relayer deliveries (a backstop if the relayer key leaks).
    function _countRelayDelivery() internal {
        if (maxDeliveriesPerWindow == 0) return;
        if (windowStart == 0 || block.timestamp >= uint256(windowStart) + deliveryWindow) {
            windowStart = uint64(block.timestamp);
            windowCount = 0;
        }
        windowCount += 1;
        if (windowCount > maxDeliveriesPerWindow) revert RateLimited();
    }

    /// @dev Same field shape as a real order, so the quoted payload length is the real one.
    function _sampleMission(uint8 activationId) internal pure returns (MissionTypes.MissionOrder memory) {
        return MissionTypes.MissionOrder({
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
        });
    }
}
