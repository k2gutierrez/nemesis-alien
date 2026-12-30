// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { Ownable2Step, Ownable } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { Strings } from "@openzeppelin/contracts/utils/Strings.sol";

import { IAlienData } from "../interfaces/IAlienData.sol";
import { MissionTypes } from "../shared/MissionTypes.sol";

/**
 * @title AlienData
 * @notice Onchain pixels and trait slots for Nemesis. Robinhood Chain (4663).
 *
 * @dev Descended from ProjectNineData on ApeChain. The pixel format and the RGB-to-<rect> loop
 *      are carried over unchanged — 24x24, three bytes per pixel, background pixels skipped so
 *      the SVG stays small. Two things are new:
 *
 *      1. Traits are ten addressable slots rather than a flat array, so an activation can name
 *         one. Each slot is Sealed until an activation reveals it.
 *      2. Nothing here decides *what* a trait is. Values arrive already proven against the
 *         merkle root committed in NemesisAlien. This contract only stores and renders.
 *
 *      Energy is never stored. It is derived from the reactor and passed into getTraits() by
 *      the caller, so feeding an Alien changes its rendered metadata with no write here.
 */
contract AlienData is IAlienData, Ownable2Step {
    using Strings for uint256;

    // ---------------------------------------------------------------------
    // Canvas
    // ---------------------------------------------------------------------

    uint256 public constant CANVAS_SIZE = 24;
    uint256 public constant PIXEL_DATA_SIZE = CANVAS_SIZE * CANVAS_SIZE * 3;

    /// @dev Background colour, skipped when rendering. #0B0E14 — near-black void.
    bytes1 private constant BG_R = 0x0b;
    bytes1 private constant BG_G = 0x0e;
    bytes1 private constant BG_B = 0x14;

    /// @dev Awakened / Evolved canvas tints. A placeholder for art direction, not final.
    string private constant STAGE_AURA_1 =
        '<rect width="100%" height="100%" fill="#1E4C7A" fill-opacity="0.55"/>';
    string private constant STAGE_AURA_2 =
        '<rect width="100%" height="100%" fill="#5B2A8C" fill-opacity="0.6"/>';

    string private constant SVG_HEADER =
        '<svg xmlns="http://www.w3.org/2000/svg" version="1.2" viewBox="0 0 24 24" shape-rendering="crispEdges">'
        '<rect width="100%" height="100%" fill="#0B0E14"/>';

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------

    /// @notice The contract permitted to mutate traits — MissionReceiver, set once wired.
    address public mutator;

    /// @notice One-way freeze on art. Mirrors ProjectNineData.lockContract().
    bool public artLocked;

    mapping(uint256 => bytes) private _pixels;
    mapping(uint256 => mapping(uint8 => TraitSlot)) private _slots;
    mapping(uint256 => GraftedTrait[]) private _grafted;
    mapping(uint256 => uint256) private _revealedCount;

    // ---------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------

    event MutatorUpdated(address indexed oldMutator, address indexed newMutator);
    event ArtLocked();
    event TraitRevealed(uint256 indexed alienId, uint8 indexed slot, string value);
    event TraitExposed(uint256 indexed alienId, uint8 indexed slot, string value, uint64 until);
    event TraitGrafted(uint256 indexed alienId, string traitType, string value);
    event TraitRerolled(uint256 indexed alienId, uint8 indexed slot, string oldValue, string newValue);

    error OnlyMutator();
    error ArtIsLocked();
    error BadPixelLength(uint256 got, uint256 want);
    error BadSlot(uint8 slot);
    error SlotNotSealed(uint8 slot);
    error SlotNotRevealed(uint8 slot);
    error EnergySlotIsDerived();
    error LengthMismatch();
    error PixelsNotSet(uint256 alienId);

    modifier onlyMutator() {
        if (msg.sender != mutator) revert OnlyMutator();
        _;
    }

    modifier unlocked() {
        if (artLocked) revert ArtIsLocked();
        _;
    }

    /// @dev Slot 1 (Energy) is rendered from the reactor and can never be written.
    modifier writableSlot(uint8 slot) {
        if (slot >= MissionTypes.SLOT_COUNT) revert BadSlot(slot);
        if (slot == MissionTypes.SLOT_ENERGY) revert EnergySlotIsDerived();
        _;
    }

    constructor(address initialOwner) Ownable(initialOwner) {}

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    function setMutator(address newMutator) external onlyOwner {
        emit MutatorUpdated(mutator, newMutator);
        mutator = newMutator;
    }

    /// @notice Irreversibly freeze the art. Traits stay mutable; only pixels are sealed.
    function lockArt() external onlyOwner unlocked {
        artLocked = true;
        emit ArtLocked();
    }

    function storePixelData(uint256 alienId, bytes calldata pixelData) external onlyOwner unlocked {
        if (pixelData.length != PIXEL_DATA_SIZE) revert BadPixelLength(pixelData.length, PIXEL_DATA_SIZE);
        _pixels[alienId] = pixelData;
    }

    function batchStorePixelData(
        uint256[] calldata alienIds,
        bytes[] calldata pixelDataArray
    ) external onlyOwner unlocked {
        if (alienIds.length != pixelDataArray.length) revert LengthMismatch();
        for (uint256 i = 0; i < alienIds.length; ++i) {
            if (pixelDataArray[i].length != PIXEL_DATA_SIZE) {
                revert BadPixelLength(pixelDataArray[i].length, PIXEL_DATA_SIZE);
            }
            _pixels[alienIds[i]] = pixelDataArray[i];
        }
    }

    // ---------------------------------------------------------------------
    // Mutation — MissionReceiver only, and only after a proven GEM burn
    // ---------------------------------------------------------------------

    function revealTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value
    ) external onlyMutator writableSlot(slot) {
        TraitSlot storage s = _slots[alienId][slot];
        // Exposed -> Revealed is a legitimate upgrade: a Breach made it briefly visible, an
        // Identify makes it permanent. Revealed -> Revealed is not.
        if (s.state == SlotState.Revealed) revert SlotNotSealed(slot);

        s.state = SlotState.Revealed;
        s.exposedUntil = 0;
        s.value = value;
        unchecked {
            ++_revealedCount[alienId];
        }

        emit TraitRevealed(alienId, slot, value);
    }

    function exposeTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value,
        uint64 until
    ) external onlyMutator writableSlot(slot) {
        TraitSlot storage s = _slots[alienId][slot];
        if (s.state == SlotState.Revealed) revert SlotNotSealed(slot);

        s.state = SlotState.Exposed;
        s.exposedUntil = until;
        s.value = value;

        emit TraitExposed(alienId, slot, value, until);
    }

    function graftTrait(
        uint256 alienId,
        string calldata traitType,
        string calldata value
    ) external onlyMutator {
        _grafted[alienId].push(GraftedTrait({ traitType: traitType, value: value }));
        emit TraitGrafted(alienId, traitType, value);
    }

    function rerollTrait(
        uint256 alienId,
        uint8 slot,
        string calldata value
    ) external onlyMutator writableSlot(slot) {
        TraitSlot storage s = _slots[alienId][slot];
        // You cannot mutate what has never been seen — Mutation rerolls a known trait.
        if (s.state != SlotState.Revealed) revert SlotNotRevealed(slot);

        string memory old = s.value;
        s.value = value;

        emit TraitRerolled(alienId, slot, old, value);
    }

    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    function getPixelData(uint256 alienId) external view returns (bytes memory) {
        return _pixels[alienId];
    }

    function slotState(uint256 alienId, uint8 slot) public view returns (SlotState) {
        TraitSlot storage s = _slots[alienId][slot];
        // A lapsed Breach reads as Sealed again without anyone paying to clean it up.
        if (s.state == SlotState.Exposed && block.timestamp >= s.exposedUntil) {
            return SlotState.Sealed;
        }
        return s.state;
    }

    function slotValue(uint256 alienId, uint8 slot) external view returns (string memory) {
        if (slotState(alienId, slot) == SlotState.Sealed) return "";
        return _slots[alienId][slot].value;
    }

    function revealedCount(uint256 alienId) external view returns (uint256) {
        return _revealedCount[alienId];
    }

    function graftedTraits(uint256 alienId) external view returns (GraftedTrait[] memory) {
        return _grafted[alienId];
    }

    /**
     * @notice Build the JSON attributes array.
     * @param energy Reactor energy, supplied by the caller so nothing is stored here.
     * @dev Sealed slots are omitted entirely rather than rendered as "Unknown": an unscanned
     *      Alien should look genuinely blank, not like a checklist of things to buy.
     */
    function getTraits(uint256 alienId, uint256 energy) external view returns (string memory) {
        bytes memory out = "[";
        bool first = true;

        for (uint8 slot = 0; slot < MissionTypes.SLOT_COUNT; ++slot) {
            if (slot == MissionTypes.SLOT_ENERGY) continue;
            if (slotState(alienId, slot) == SlotState.Sealed) continue;

            out = abi.encodePacked(
                out,
                first ? "" : ",",
                '{"trait_type":"',
                MissionTypes.slotName(slot),
                '","value":"',
                _slots[alienId][slot].value,
                '"}'
            );
            first = false;
        }

        GraftedTrait[] storage grafts = _grafted[alienId];
        for (uint256 i = 0; i < grafts.length; ++i) {
            out = abi.encodePacked(
                out,
                first ? "" : ",",
                '{"trait_type":"',
                grafts[i].traitType,
                '","value":"',
                grafts[i].value,
                '"}'
            );
            first = false;
        }

        // Energy last, always present, always derived.
        out = abi.encodePacked(
            out,
            first ? "" : ",",
            '{"trait_type":"Energy","value":"',
            energy.toString(),
            '"},',
            '{"trait_type":"Status","value":"',
            _statusName(energy),
            '"}]'
        );

        return string(out);
    }

    function _statusName(uint256 energy) internal pure returns (string memory) {
        if (energy >= MissionTypes.ENERGY_EVOLVED) return "Evolved";
        if (energy >= MissionTypes.ENERGY_AWAKENED) return "Awakened";
        return "Dormant";
    }

    /**
     * @notice Render the Alien as SVG.
     * @dev The pixel loop is carried over from ProjectNineData.getNineSVG, including the
     *      background-skip that keeps output small. Kept as a view so the frontend can mirror
     *      it offchain (see project_nine/src/utils/helpers/nineSvg.js) and preview before gas.
     *
     *      Output is assembled into one preallocated buffer. The previous version concatenated
     *      with `abi.encodePacked` inside the loop, which reallocated and copied the whole string
     *      on every drawn pixel: memory grew quadratically and a fully drawn canvas reached
     *      ~180M gas -- above the block gas limit, and above the `eth_call` cap of most RPC
     *      providers, which makes tokenURI unusable for marketplaces. Same bytes out, ~27x
     *      cheaper; see test/foundry/SvgEquivalence.t.sol for the regression guard.
     */
    function getSVG(uint256 alienId, uint8 stage) external view returns (string memory) {
        bytes memory pixels = _pixels[alienId];
        if (pixels.length != PIXEL_DATA_SIZE) revert PixelsNotSet(alienId);

        // Worst case: all 576 pixels drawn with two-digit coordinates -> 58 bytes per <rect>.
        // The extra 256 bytes cover the header and the 32-byte word-write overshoot of _putWord.
        bytes memory buf = new bytes(256 + CANVAS_SIZE * CANVAS_SIZE * 58 + 160);
        uint256 p;
        assembly {
            p := add(buf, 0x20)
        }

        p = _copy(p, bytes(SVG_HEADER));

        // Stage aura. Drawn UNDER the pixels, so the sprite stays untouched and only the empty
        // canvas changes colour. Stage 0 emits nothing, which keeps the Dormant render identical
        // to the pre-stage output.
        if (stage == 1) {
            p = _copy(p, bytes(STAGE_AURA_1));
        } else if (stage >= 2) {
            p = _copy(p, bytes(STAGE_AURA_2));
        }

        for (uint256 y = 0; y < CANVAS_SIZE; ++y) {
            for (uint256 x = 0; x < CANVAS_SIZE; ++x) {
                uint256 o = (y * CANVAS_SIZE + x) * 3;
                if (pixels[o] == BG_R && pixels[o + 1] == BG_G && pixels[o + 2] == BG_B) continue;

                p = _putWord(p, '<rect x="', 9);
                p = _putNumber(p, x);
                p = _putWord(p, '" y="', 5);
                p = _putNumber(p, y);
                p = _putWord(p, '" width="1" height="1" fill="#', 30);
                p = _putColor(p, pixels[o], pixels[o + 1], pixels[o + 2]);
                p = _putWord(p, '"/>', 3);
            }
        }

        p = _putWord(p, "</svg>", 6);

        uint256 body;
        assembly {
            body := add(buf, 0x20)
            mstore(buf, sub(p, body))
        }
        return string(buf);
    }

    /// @dev Copy an arbitrary byte string into `dst`, returning the advanced pointer.
    function _copy(uint256 dst, bytes memory src) private pure returns (uint256) {
        uint256 n = src.length;
        assembly {
            let s := add(src, 0x20)
            for { let i := 0 } lt(i, n) { i := add(i, 0x20) } { mstore(add(dst, i), mload(add(s, i))) }
            dst := add(dst, n)
        }
        return dst;
    }

    /// @dev Write a right-padded literal, advancing by its true length (not the 32-byte word).
    function _putWord(uint256 dst, bytes32 word, uint256 len) private pure returns (uint256) {
        assembly {
            mstore(dst, word)
        }
        return dst + len;
    }

    /// @dev Decimal 0..23, the only range a canvas coordinate can take.
    function _putNumber(uint256 dst, uint256 v) private pure returns (uint256) {
        assembly {
            switch lt(v, 10)
            case 1 {
                mstore8(dst, add(48, v))
                dst := add(dst, 1)
            }
            default {
                mstore8(dst, add(48, div(v, 10)))
                mstore8(add(dst, 1), add(48, mod(v, 10)))
                dst := add(dst, 2)
            }
        }
        return dst;
    }

    /// @dev `#rrggbb`, lowercase hex.
    function _putColor(uint256 dst, bytes1 r, bytes1 g, bytes1 b) private pure returns (uint256) {
        uint256 v = (uint256(uint8(r)) << 16) | (uint256(uint8(g)) << 8) | uint256(uint8(b));
        assembly {
            let chars := "0123456789abcdef"
            for { let i := 0 } lt(i, 6) { i := add(i, 1) } {
                let shift := mul(4, sub(5, i))
                mstore8(add(dst, i), byte(and(shr(shift, v), 0xf), chars))
            }
            dst := add(dst, 6)
        }
        return dst;
    }
}
