// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";

import {CCIPReceiver} from "@chainlink/contracts-ccip/contracts/applications/CCIPReceiver.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {IRouterClient} from "@chainlink/contracts-ccip/contracts/interfaces/IRouterClient.sol";
import {ExtraArgsCodec} from "@chainlink/contracts-ccip/contracts/libraries/ExtraArgsCodec.sol";

import {IRedemptionDispatcher} from "../interfaces/IRedemptionDispatcher.sol";
import {MissionTypes} from "../shared/MissionTypes.sol";
import {NemesisAlien} from "./NemesisAlien.sol";

/**
 * @title MissionReceiver
 * @notice The Robinhood Chain end of the lane. Turns a proven GEM burn into Alien state.
 *
 *         Inbound  (ApeChain -> Robinhood): MissionOrder — CCIP direct, or the emergency relayer.
 *         Outbound (Robinhood -> ApeChain): RedemptionOrder — CCIP direct, or the emergency relayer.
 *
 * @dev TWO TRANSPORTS, ONE CORE
 *
 *      `Route.CCIP`     Chainlink CCIP direct lane (primary).
 *      `Route.RELAYER`  a trusted off-chain relayer (emergency only).
 *
 *      The message id is `keccak256(abi.encode("MISSION", payload))` — payload-derived, so it is
 *      the same whichever transport delivers it. `processed[messageId]` is the replay guard and
 *      covers every action, including Feed / First Contact that never write an `activations[...]`.
 *
 * @dev REVERT DISCIPLINE (unchanged)
 *
 *      By the time a message lands the GEM is already destroyed on ApeChain. A business failure
 *      (unknown activation, slot outside its category, empty category) must not revert: the energy
 *      is credited and what can be recorded is recorded. A configuration failure (e.g. ALIEN not
 *      pointed at this receiver yet) may revert — CCIP can manually execute a failed message, so
 *      reverting keeps the payload alive until the wiring is fixed.
 */
contract MissionReceiver is CCIPReceiver, Ownable2Step, IRedemptionDispatcher {
    enum Route {
        RELAYER,
        CCIP
    }

    // ---------------------------------------------------------------------
    // Wiring
    // ---------------------------------------------------------------------

    /// @notice The collection this receiver is allowed to mutate.
    NemesisAlien public immutable ALIEN;

    /// @notice ApeChain CCIP chain selector — 14894068710063348487 on mainnet.
    uint64 public immutable APECHAIN_CHAIN_SELECTOR;

    /// @notice ApeChain MissionControl: the only sender accepted on the mission path, and the
    ///         receiver address of a redemption message going the other way.
    address public apechainControl;

    /// @notice The only address permitted to settle an Extract DNA activation.
    address public grafter;

    // ---------------------------------------------------------------------
    // Transport configuration
    // ---------------------------------------------------------------------

    Route public defaultRoute;
    bool public relayerEnabled;
    bool public ccipEnabled;

    /// @notice Emergency relayer. Same address on both chains.
    address public relayer;

    /// @notice Flat native fee per relayer-delivered redemption. 0 = free.
    uint256 public relayFee;

    /// @notice Recipient of `relayFee`.
    address public feeTreasury;

    /// @notice Fixed-window cap on relayer deliveries. 0 = unlimited.
    uint64 public deliveryWindow = 1 hours;
    uint32 public maxDeliveriesPerWindow;
    uint64 public windowStart;
    uint32 public windowCount;

    /// @notice Gas the CCIP executor is given for `_ccipReceive`.
    uint32 public ccipGasLimit = 300_000;

    /// @notice messageId => was this payload already delivered?
    mapping(bytes32 => bool) public processed;

    // ---------------------------------------------------------------------
    // Activations
    // ---------------------------------------------------------------------

    enum Status {
        None,
        Pending,
        Settled
    }

    struct Activation {
        Status status;
        uint8 activationId;
        uint8 categoryId;
        uint8 slot;
        MissionTypes.ParamTiming timing;
        address burner;
        uint256 alienId;
        uint256 randomness;
    }

    /// @notice Open activations, keyed by the payload-derived message id.
    mapping(bytes32 => Activation) public activations;

    /// @notice First Contact is a permanent bond between a burner and an Alien.
    mapping(uint256 => address) public bondedTo;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    error NotAlienOwner(uint256 alienId, address burner);
    error UnexpectedSource(uint32 srcEid);

    event MissionReceived(bytes32 indexed guid, uint256 indexed alienId, uint8 activationId, uint256 amount);
    event ActivationOpened(
        bytes32 indexed guid,
        uint256 indexed alienId,
        uint8 activationId,
        address burner,
        uint8 slot,
        MissionTypes.ParamTiming timing,
        uint256 randomness
    );
    event ActivationSettled(bytes32 indexed guid, uint256 indexed alienId, uint8 activationId, uint8 slot);
    event AlienBonded(uint256 indexed alienId, address indexed burner);
    event UnknownActivation(bytes32 indexed guid, uint256 indexed alienId, uint8 activationId);
    event RedemptionDispatched(uint256 indexed alienId, address indexed redeemer, bytes32 guid, uint64 srcNonce);
    event RedemptionQueued(bytes32 indexed messageId, bytes payload);
    event GrafterUpdated(address indexed oldGrafter, address indexed newGrafter);

    event DefaultRouteSet(Route route);
    event RelayerSet(address indexed oldRelayer, address indexed newRelayer);
    event RelayerEnabledSet(bool enabled);
    event CcipEnabledSet(bool enabled);
    event RelayFeeSet(uint256 fee);
    event FeeTreasurySet(address treasury);
    event CcipGasLimitSet(uint32 gas);
    event DeliveryLimitSet(uint64 window, uint32 maxDeliveries);
    event ApechainControlSet(address indexed control);

    error ActivationExists(bytes32 guid);
    error NotPending(bytes32 guid);
    error WrongActivation(bytes32 guid, uint8 actual);
    error SlotIsFixed(uint8 slot);
    error SlotOutsideCategory(uint8 slot, uint8 categoryId);
    error OnlyBurnerMayChoose();
    error OnlyGrafter();
    error OnlyAlien();
    error ZeroAddress();
    error NotRelayer();
    error RouteDisabled(Route route);
    error WrongFee(uint256 expected, uint256 received);
    error AlreadyProcessed(bytes32 messageId);
    error RateLimited();
    error BadCcipSource(uint64 selector, address sender);

    modifier onlyRelayer() {
        if (msg.sender != relayer) revert NotRelayer();
        _;
    }

    constructor(
        address ccipRouter_,
        address initialOwner,
        address alien_,
        uint64 apechainSelector_,
        address apechainControl_
    ) CCIPReceiver(ccipRouter_) Ownable(initialOwner) {
        if (alien_ == address(0)) revert ZeroAddress();
        ALIEN = NemesisAlien(alien_);
        APECHAIN_CHAIN_SELECTOR = apechainSelector_;
        apechainControl = apechainControl_;
    }

    // ---------------------------------------------------------------------
    // Inbound — ApeChain -> Robinhood
    // ---------------------------------------------------------------------

    /// @notice Relayer-delivered mission. Emergency path only.
    function deliverMission(bytes calldata payload) external onlyRelayer {
        if (!relayerEnabled) revert RouteDisabled(Route.RELAYER);
        _countRelayDelivery();
        _deliverMission(payload);
    }

    function _ccipReceive(Client.Any2EVMMessage memory message) internal override {
        address sender = abi.decode(message.sender, (address));
        if (message.sourceChainSelector != APECHAIN_CHAIN_SELECTOR || sender != apechainControl) {
            revert BadCcipSource(message.sourceChainSelector, sender);
        }
        _deliverMission(message.data);
    }

    /// @dev Transport-neutral mission core. Both the relayer and CCIP land here.
    function _deliverMission(bytes memory message) internal {
        bytes32 messageId = MissionTypes.missionMessageId(message);
        if (processed[messageId]) revert AlreadyProcessed(messageId);
        processed[messageId] = true;

        MissionTypes.MissionOrder memory o = MissionTypes.decodeMission(message);

        // The burner must own the Alien. ApeChain cannot check this — the NFT lives here.
        if (ALIEN.ownerOf(o.alienId) != o.burner) revert NotAlienOwner(o.alienId, o.burner);

        // Energy first and unconditionally.
        ALIEN.creditBurn(o.alienId, o.categoryId, o.amount);
        emit MissionReceived(messageId, o.alienId, o.activationId, o.amount);

        // Activations that resolve entirely at receipt.
        if (o.activationId == MissionTypes.ACT_FEED) return;

        if (o.activationId == MissionTypes.ACT_FIRST_CONTACT) {
            bondedTo[o.alienId] = o.burner;
            emit AlienBonded(o.alienId, o.burner);
            return;
        }

        if (!_isSettleable(o.activationId)) {
            emit UnknownActivation(messageId, o.alienId, o.activationId);
            return;
        }

        uint8 slot = _resolveSlot(o);

        activations[messageId] = Activation({
            status: Status.Pending,
            activationId: o.activationId,
            categoryId: o.categoryId,
            slot: slot,
            timing: o.timing,
            burner: o.burner,
            alienId: o.alienId,
            randomness: o.randomness
        });

        emit ActivationOpened(messageId, o.alienId, o.activationId, o.burner, slot, o.timing, o.randomness);
    }

    /**
     * @notice Decide the activation's target slot at receipt, or defer it to settlement.
     * @dev PreAsk vs PostSolve — see the original comment: PreAsk commits the slot, PostSolve
     *      leaves the choice to the burner at settlement (SLOT_ENERGY sentinel).
     */
    function _resolveSlot(MissionTypes.MissionOrder memory o) internal pure returns (uint8) {
        if (o.timing == MissionTypes.ParamTiming.PostSolve) return MissionTypes.SLOT_ENERGY;
        if (_inCategory(o.slot, o.categoryId)) return o.slot;
        return _slotFromEntropy(o.categoryId, o.randomness);
    }

    function _slotFromEntropy(uint8 categoryId, uint256 randomness) internal pure returns (uint8) {
        uint8[] memory slots = MissionTypes.slotsForCategory(categoryId);
        if (slots.length == 0) return MissionTypes.SLOT_ENERGY;
        return slots[randomness % slots.length];
    }

    function _inCategory(uint8 slot, uint8 categoryId) internal pure returns (bool) {
        if (slot >= MissionTypes.SLOT_COUNT || slot == MissionTypes.SLOT_ENERGY) return false;
        if (categoryId == MissionTypes.CAT_NONE) return true;
        return MissionTypes.categoryForSlot(slot) == categoryId;
    }

    function _isSettleable(uint8 activationId) internal pure returns (bool) {
        return
            activationId == MissionTypes.ACT_IDENTIFY ||
            activationId == MissionTypes.ACT_EXTRACT_DNA ||
            activationId == MissionTypes.ACT_BREACH ||
            activationId == MissionTypes.ACT_MUTATION;
    }

    // ---------------------------------------------------------------------
    // Settlement — proof supplied here, effect applied on the Alien
    // ---------------------------------------------------------------------

    /// @notice Identify: permanently reveal one sealed trait.
    function settleIdentify(
        bytes32 guid,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof
    ) external {
        Activation memory a = _consume(guid, MissionTypes.ACT_IDENTIFY);
        uint8 target = _targetSlot(a, slot);
        ALIEN.revealTrait(a.alienId, target, value, salt, proof);
        emit ActivationSettled(guid, a.alienId, MissionTypes.ACT_IDENTIFY, target);
    }

    /// @notice Breach: expose an ultra-rare trait for a window, bypassing the category gate.
    function settleBreach(
        bytes32 guid,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof
    ) external {
        Activation memory a = _consume(guid, MissionTypes.ACT_BREACH);
        uint8 target = _targetSlot(a, slot);
        ALIEN.exposeTrait(a.alienId, target, value, salt, proof, uint64(block.timestamp) + MissionTypes.BREACH_WINDOW);
        emit ActivationSettled(guid, a.alienId, MissionTypes.ACT_BREACH, target);
    }

    /**
     * @notice Mutation: reroll an already-revealed slot to another proven value.
     * @dev KNOWN GAP — one leaf per (alienId, slot) in the table today. See the original comment:
     *      the transport is complete; the commitment scheme is what still needs a decision.
     */
    function settleMutation(
        bytes32 guid,
        uint8 slot,
        string calldata value,
        bytes32 salt,
        bytes32[] calldata proof
    ) external {
        Activation memory a = _consume(guid, MissionTypes.ACT_MUTATION);
        uint8 target = _targetSlot(a, slot);
        ALIEN.rerollTrait(a.alienId, target, value, salt, proof);
        emit ActivationSettled(guid, a.alienId, MissionTypes.ACT_MUTATION, target);
    }

    /**
     * @notice Extract DNA: graft an authored trait onto the Alien. Grafter-only.
     */
    function settleExtraction(bytes32 guid, string calldata traitType, string calldata value) external {
        if (msg.sender != grafter) revert OnlyGrafter();
        Activation memory a = _consume(guid, MissionTypes.ACT_EXTRACT_DNA);
        ALIEN.graftTrait(a.alienId, traitType, value);
        emit ActivationSettled(guid, a.alienId, MissionTypes.ACT_EXTRACT_DNA, MissionTypes.SLOT_ENERGY);
    }

    function _consume(bytes32 guid, uint8 expected) internal returns (Activation memory a) {
        a = activations[guid];
        if (a.status != Status.Pending) revert NotPending(guid);
        if (a.activationId != expected) revert WrongActivation(guid, a.activationId);
        activations[guid].status = Status.Settled;
    }

    function _targetSlot(Activation memory a, uint8 requested) internal view returns (uint8) {
        if (a.slot != MissionTypes.SLOT_ENERGY) {
            if (requested != a.slot && requested != MissionTypes.SLOT_ENERGY) revert SlotIsFixed(a.slot);
            return a.slot;
        }
        if (msg.sender != a.burner) revert OnlyBurnerMayChoose();
        if (!_inCategory(requested, a.categoryId)) revert SlotOutsideCategory(requested, a.categoryId);
        return requested;
    }

    // ---------------------------------------------------------------------
    // Outbound — Robinhood -> ApeChain
    // ---------------------------------------------------------------------

    /// @notice Legacy-signature entrypoint (the extra bytes are ignored): uses `defaultRoute`.
    function dispatchRedemption(
        MissionTypes.RedemptionOrder calldata order,
        bytes calldata
    ) external payable override {
        _dispatchRedemption(order, defaultRoute);
    }

    /// @notice Same, choosing the transport explicitly.
    function dispatchRedemption(
        MissionTypes.RedemptionOrder calldata order,
        Route route
    ) external payable {
        _dispatchRedemption(order, route);
    }

    function _dispatchRedemption(MissionTypes.RedemptionOrder memory order, Route route) internal {
        if (msg.sender != address(ALIEN)) revert OnlyAlien();

        bytes memory payload = MissionTypes.encodeRedemption(order);
        bytes32 messageId = MissionTypes.redemptionMessageId(payload);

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
            if (apechainControl == address(0)) revert ZeroAddress();
            Client.EVM2AnyMessage memory m = Client.EVM2AnyMessage({
                receiver: abi.encode(apechainControl),
                data: payload,
                tokenAmounts: new Client.EVMTokenAmount[](0),
                extraArgs: ExtraArgsCodec._getBasicEncodedExtraArgsV3(ccipGasLimit, bytes4(0)),
                feeToken: address(0)
            });
            uint256 fee = IRouterClient(getRouter()).getFee(APECHAIN_CHAIN_SELECTOR, m);
            if (msg.value != fee) revert WrongFee(fee, msg.value);
            IRouterClient(getRouter()).ccipSend{value: fee}(APECHAIN_CHAIN_SELECTOR, m);
        }

        emit RedemptionQueued(messageId, payload);
        emit RedemptionDispatched(order.alienId, order.redeemer, messageId, order.srcNonce);
    }

    /// @notice Native fee a redemption will cost (default route), for the frontend.
    function quoteRedemption(
        MissionTypes.RedemptionOrder calldata order,
        bytes calldata
    ) external view returns (uint256 nativeFee) {
        return quoteRedemption(order, defaultRoute);
    }

    function quoteRedemption(
        MissionTypes.RedemptionOrder calldata order,
        Route route
    ) public view returns (uint256 nativeFee) {
        bytes memory payload = MissionTypes.encodeRedemption(order);
        if (route == Route.RELAYER) return relayFee;

        Client.EVM2AnyMessage memory m = Client.EVM2AnyMessage({
            receiver: abi.encode(apechainControl),
            data: payload,
            tokenAmounts: new Client.EVMTokenAmount[](0),
            extraArgs: ExtraArgsCodec._getBasicEncodedExtraArgsV3(ccipGasLimit, bytes4(0)),
            feeToken: address(0)
        });
        return IRouterClient(getRouter()).getFee(APECHAIN_CHAIN_SELECTOR, m);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    /// @notice The MissionControl on ApeChain. The CCIP counterparty and receiver address.
    function setApechainControl(address control) external onlyOwner {
        if (control == address(0)) revert ZeroAddress();
        apechainControl = control;
        emit ApechainControlSet(control);
    }

    function setGrafter(address newGrafter) external onlyOwner {
        emit GrafterUpdated(grafter, newGrafter);
        grafter = newGrafter;
    }

    function setDefaultRoute(Route route) external onlyOwner {
        defaultRoute = route;
        emit DefaultRouteSet(route);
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
}
