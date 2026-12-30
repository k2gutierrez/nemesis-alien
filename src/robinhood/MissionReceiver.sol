// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { OApp, Origin, MessagingFee } from "@layerzerolabs/lz-evm-oapp-v2/contracts/oapp/OApp.sol";
import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";

import { IRedemptionDispatcher } from "../interfaces/IRedemptionDispatcher.sol";
import { MissionTypes } from "../shared/MissionTypes.sol";
import { NemesisAlien } from "./NemesisAlien.sol";

/**
 * @title MissionReceiver
 * @notice The Robinhood Chain end of the ApeChain lane. Turns a proven GEM burn into Alien state.
 *
 *         Inbound  (ApeChain eid 30312 -> Robinhood eid 30416): MissionOrder.
 *         Outbound (Robinhood -> ApeChain):                     RedemptionOrder.
 *
 * @dev THE CENTRAL PROBLEM THIS CONTRACT SOLVES
 *
 *      A MissionOrder cannot carry everything a trait mutation needs. `NemesisAlien.revealTrait`
 *      wants a value, a salt and a merkle proof against the sealed table — none of which exist on
 *      ApeChain, and all of which are far too large to pay LayerZero to carry. So receipt and
 *      effect are split in two:
 *
 *        1. `_lzReceive` credits the reactor and OPENS an activation, keyed by the message guid.
 *        2. A permissionless `settle*` call supplies the offchain proof and applies the effect.
 *
 *      That split is also what makes the doc comment on `NemesisAlien.revealTrait` true. The Alien
 *      gates reveals to `onlyMissionReceiver`, but the settlement in front of it is open to anyone,
 *      so a bad proof costs the submitter gas instead of stranding a paid-for activation.
 *
 * @dev REVERT DISCIPLINE
 *
 *      By the time a message lands the GEM is already destroyed on ApeChain. `_lzReceive`
 *      therefore never reverts for a business reason — an unknown activation id, a slot outside
 *      its category, an empty category — it credits the energy and records what it can.
 *
 *      It DOES let a configuration failure revert (a `creditBurn` rejected because the Alien has
 *      not been pointed at this contract yet). That is deliberate: LayerZero V2 stores the payload
 *      and lets a failed `lzReceive` be re-executed, so reverting keeps the message alive until an
 *      admin fixes the wiring, whereas swallowing it would silently destroy the energy. Delivery
 *      is unordered (`nextNonce` is 0), so a stuck message blocks no other message.
 */
contract MissionReceiver is OApp, Ownable2Step, IRedemptionDispatcher {
    // ---------------------------------------------------------------------
    // Wiring
    // ---------------------------------------------------------------------

    /// @notice The collection this receiver is allowed to mutate.
    NemesisAlien public immutable ALIEN;

    /// @notice ApeChain's LayerZero endpoint id — 30312 on mainnet.
    /// @dev Used in both directions. `peers` already authenticates the sender, but pinning the eid
    ///      means a peer accidentally registered on a second eid cannot inject missions.
    uint32 public immutable APECHAIN_EID;

    /**
     * @notice The only address permitted to settle an Extract DNA activation.
     * @dev Grafted traits are authored by the project rather than drawn from the sealed table, so
     *      there is no merkle proof to check and no way to make settlement permissionless without
     *      letting anyone write arbitrary strings onto someone else's Alien.
     */
    address public grafter;

    // ---------------------------------------------------------------------
    // Activations
    // ---------------------------------------------------------------------

    enum Status {
        None,
        Pending,
        Settled
    }

    /**
     * @param slot Resolved target, or `SLOT_ENERGY` meaning "not yet chosen". Energy is derived
     *             from the reactor and can never be written, so it is free to act as the sentinel.
     */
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

    /// @notice Open activations, keyed by LayerZero message guid — unique per message, so it is
    ///         both the replay guard and the handle a frontend can follow from the ApeChain send.
    mapping(bytes32 => Activation) public activations;

    /// @notice First Contact is a permanent bond between a burner and an Alien.
    mapping(uint256 => address) public bondedTo;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    error NotAlienOwner(uint256 alienId, address burner);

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
    event GrafterUpdated(address indexed oldGrafter, address indexed newGrafter);

    error UnexpectedSource(uint32 srcEid);
    error ActivationExists(bytes32 guid);
    error NotPending(bytes32 guid);
    error WrongActivation(bytes32 guid, uint8 actual);
    error SlotIsFixed(uint8 slot);
    error SlotOutsideCategory(uint8 slot, uint8 categoryId);
    error OnlyBurnerMayChoose();
    error OnlyGrafter();
    error OnlyAlien();
    error ZeroAddress();

    constructor(
        address endpoint_,
        address initialOwner,
        address alien_,
        uint32 apechainEid_
    ) OApp(endpoint_, initialOwner) Ownable(initialOwner) {
        if (alien_ == address(0)) revert ZeroAddress();
        ALIEN = NemesisAlien(alien_);
        APECHAIN_EID = apechainEid_;
    }

    // ---------------------------------------------------------------------
    // Inbound — ApeChain -> Robinhood
    // ---------------------------------------------------------------------

    function _lzReceive(
        Origin calldata _origin,
        bytes32 _guid,
        bytes calldata _message,
        address,
        bytes calldata
    ) internal override {
        if (_origin.srcEid != APECHAIN_EID) revert UnexpectedSource(_origin.srcEid);
        if (activations[_guid].status != Status.None) revert ActivationExists(_guid);

        MissionTypes.MissionOrder memory o = MissionTypes.decodeMission(_message);

        // The burner must own the Alien. ApeChain cannot check this — the NFT lives here — so this
        // is the only place the rule can be enforced. Reverting leaves the message retryable and
        // strands nothing on our side; the GEM is already destroyed on ApeChain either way.
        if (ALIEN.ownerOf(o.alienId) != o.burner) revert NotAlienOwner(o.alienId, o.burner);

        // Energy first and unconditionally. Every activation feeds the same reactor, whatever
        // else it does or fails to do.
        ALIEN.creditBurn(o.alienId, o.categoryId, o.amount);
        emit MissionReceived(_guid, o.alienId, o.activationId, o.amount);

        // Activations that resolve entirely at receipt — nothing offchain is needed.
        if (o.activationId == MissionTypes.ACT_FEED) return;

        if (o.activationId == MissionTypes.ACT_FIRST_CONTACT) {
            bondedTo[o.alienId] = o.burner;
            emit AlienBonded(o.alienId, o.burner);
            return;
        }

        if (!_isSettleable(o.activationId)) {
            // Energy is credited and the anomaly is on the record. Reverting would only strand a
            // burn that has already happened.
            emit UnknownActivation(_guid, o.alienId, o.activationId);
            return;
        }

        uint8 slot = _resolveSlot(o);

        activations[_guid] = Activation({
            status: Status.Pending,
            activationId: o.activationId,
            categoryId: o.categoryId,
            slot: slot,
            timing: o.timing,
            burner: o.burner,
            alienId: o.alienId,
            randomness: o.randomness
        });

        emit ActivationOpened(_guid, o.alienId, o.activationId, o.burner, slot, o.timing, o.randomness);
    }

    /**
     * @notice Decide the activation's target slot at receipt, or defer it to settlement.
     *
     * @dev This is where the two `ParamTiming` modes actually differ.
     *
     *      PostSolve is tactical: the roll is already public in `ActivationOpened`, and the burner
     *      picks where to spend it when they settle. The slot is left unresolved here.
     *
     *      PreAsk is the blind gamble: the target was committed on ApeChain before entropy
     *      resolved, so it is fixed now and anyone may settle it. A PreAsk order that names no slot
     *      — the `SLOT_ENERGY` sentinel — hands the choice to the vRNG output instead, which is
     *      what "vRNG chooses which slot, the merkle root proves what was there" means in code.
     *
     *      A committed slot outside its own burn category is treated as no commitment rather than
     *      retargeted or rejected: silently moving a player's target would be worse than asking
     *      them to choose again, and rejecting would strand the burn.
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
    // Settlement — offchain proof supplied here, effect applied on the Alien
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

    /// @notice Breach: expose an ultra-rare trait for `BREACH_WINDOW`, bypassing the category gate.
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
     *
     * @dev KNOWN GAP — this activation is inert as the trait table stands today.
     *
     *      The sealed table holds exactly one leaf per (alienId, slot), and
     *      `NemesisAlien._verifyTrait` binds `alienId` into the leaf. The only value that can be
     *      proven for a slot is therefore the value the slot already holds, so a reroll always
     *      lands on itself. The transport below is correct and complete; the commitment scheme is
     *      what needs a decision.
     *
     *      Whatever fixes it must not weaken Identify. Simply adding alternate leaves per slot
     *      would let a reveal settler pick the rarest of them, which is exactly the unfairness the
     *      sealed root exists to prevent. The alternates have to be selected by the vRNG output
     *      already carried in `Activation.randomness`, not by the settler — which means a second
     *      commitment domain keyed on that randomness, and a change to `NemesisAlien`.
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
     * @notice Extract DNA: graft an authored trait onto the Alien.
     * @dev Grafter-only, and the one settlement that is not permissionless — see `grafter`.
     *      Grafts append rather than target a slot, so no slot is involved.
     */
    function settleExtraction(bytes32 guid, string calldata traitType, string calldata value) external {
        if (msg.sender != grafter) revert OnlyGrafter();
        Activation memory a = _consume(guid, MissionTypes.ACT_EXTRACT_DNA);
        ALIEN.graftTrait(a.alienId, traitType, value);
        emit ActivationSettled(guid, a.alienId, MissionTypes.ACT_EXTRACT_DNA, MissionTypes.SLOT_ENERGY);
    }

    /**
     * @dev Marks the activation spent before the external call. A settlement whose proof fails
     *      reverts the whole transaction, so the activation rolls back to Pending and can be
     *      retried with a correct proof — the flag only stops a *successful* double spend.
     */
    function _consume(bytes32 guid, uint8 expected) internal returns (Activation memory a) {
        a = activations[guid];
        if (a.status != Status.Pending) revert NotPending(guid);
        if (a.activationId != expected) revert WrongActivation(guid, a.activationId);
        activations[guid].status = Status.Settled;
    }

    /**
     * @dev Reconcile the caller's requested slot with whatever was decided at receipt.
     *      Fixed at receipt: the caller may echo it or pass the sentinel, but cannot change it.
     *      Unresolved: only the burner chooses, and only within the category they paid into.
     */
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

    /**
     * @notice Carry a burned Alien's redemption to ApeChain.
     * @dev Only `NemesisAlien` may call: it burns the token and checks the inventory guard first,
     *      so accepting an order from anywhere else would mint GEM claims out of nothing.
     *
     *      The whole `msg.value` is declared as the native fee. The endpoint refunds the excess to
     *      the redeemer, so an over-quoted redemption costs the holder nothing.
     */
    function dispatchRedemption(
        MissionTypes.RedemptionOrder calldata order,
        bytes calldata lzOptions
    ) external payable override {
        if (msg.sender != address(ALIEN)) revert OnlyAlien();

        bytes32 guid = _lzSend(
            APECHAIN_EID,
            MissionTypes.encodeRedemption(order),
            lzOptions,
            MessagingFee({ nativeFee: msg.value, lzTokenFee: 0 }),
            order.redeemer
        ).guid;

        emit RedemptionDispatched(order.alienId, order.redeemer, guid, order.srcNonce);
    }

    /// @notice Native fee a redemption will cost, for the frontend to attach to `redeem`.
    function quoteRedemption(
        MissionTypes.RedemptionOrder calldata order,
        bytes calldata lzOptions
    ) external view returns (uint256 nativeFee) {
        return _quote(APECHAIN_EID, MissionTypes.encodeRedemption(order), lzOptions, false).nativeFee;
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setGrafter(address newGrafter) external onlyOwner {
        emit GrafterUpdated(grafter, newGrafter);
        grafter = newGrafter;
    }

    /// @notice Register the ApeChain MissionControl as the trusted peer on both lanes.
    function setApechainPeer(address peer) external onlyOwner {
        _setPeer(APECHAIN_EID, bytes32(uint256(uint160(peer))));
    }

    // ---------------------------------------------------------------------
    // Ownable2Step over OAppCore's plain Ownable — this contract holds the mutation keys.
    // ---------------------------------------------------------------------

    function transferOwnership(address newOwner) public override(Ownable, Ownable2Step) onlyOwner {
        Ownable2Step.transferOwnership(newOwner);
    }

    function _transferOwnership(address newOwner) internal override(Ownable, Ownable2Step) {
        Ownable2Step._transferOwnership(newOwner);
    }
}
