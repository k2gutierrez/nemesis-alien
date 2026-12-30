# Implementation plan — CCIP direct + relayer emergency + ERC-721C completion

State at the start: Foundry-only repo, `src/` layout, `lib/` submodules, `forge test` = 168 passed
(1 skipped). Current transport is LayerZero.

Decision (meeting): **CCIP direct is the primary route** (lane promised for January 2027);
**the relayer is the emergency route only**. No Arbitrum bridge.

Guiding rules
- One delivery core; the transport only changes the envelope.
- Message identity is ours: `keccak256(abi.encode("MISSION", payload))` / `"REDEMPTION"`. The payload
  already carries a per-burner monotonic `srcNonce`, so the id is unique. Same id for every route.
- `processed[messageId]` guards every action (Feed and First Contact never wrote `activations[...]`).
- Payload, `SCHEMA_VERSION`, state machine, game rules: untouched.
- End every phase with `forge test` green and its own commit.
- CCIP starts disabled (no lane yet). The relayer carries traffic until the lane exists.

---

## Phase 0 — prep

```bash
git checkout -b feat/ccip-transport
forge install smartcontractkit/chainlink-ccip@contracts-ccip-v2.0.0
forge install smartcontractkit/chainlink-evm@contracts-v2.0.0
```

Add to `remappings.txt`:

```
@chainlink/contracts-ccip/contracts/=lib/chainlink-ccip/chains/evm/contracts/
@chainlink/contracts/=lib/chainlink-evm/contracts/
```

If compilation complains about introspection remap, add (per the docs):

```
@openzeppelin/contracts@5.3.0/utils/introspection/=lib/forge-std/src/interfaces/
```

Smoke-test one import, then `forge build`.

Config values — read from the CCIP directory at deploy time, not from memory:

| | ApeChain | Robinhood Chain |
|---|---|---|
| chain selector | `14894068710063348487` | `6180753054346818345` |
| CCIP router | `0xe9c6945281028cb6530d43F998eE539dFE2a9191` | `0x06fC836cf9839B1cd891C440A0a45242DA6Ae1c9` |

As of Dec 2026 the directory lists NO direct ApeChain↔Robinhood lane (ApeChain outbound: Arbitrum,
Base, Ethereum, Polygon, Solana). Re-check before enabling.

Checkpoint: `forge build`, `forge test` = 168 passed.

---

## Phase 1 — the delivery core (no behaviour change yet, LZ still in place)

### MissionReceiver (`src/robinhood/MissionReceiver.sol`)

1. Move everything the current `_lzReceive` does after its `_origin.srcEid` check into
   `function _deliverMission(bytes32 messageId, bytes calldata message) internal`.
   The body is: decode, owner check, `creditBurn`, Feed/FirstContact early returns,
   `activations[...]` writes, events.
2. Add `mapping(bytes32 => bool) public processed;` and, at the top of `_deliverMission`:

   ```solidity
   if (processed[messageId]) revert AlreadyProcessed(messageId);
   processed[messageId] = true;
   ```

   This is what protects Feed / First Contact (they return before writing `activations`).
3. In `_lzReceive`: keep the srcEid check, then
   `_deliverMission(keccak256(abi.encode("MISSION", _message)), _message);`
   (ignore the LZ `_guid` from now on).
4. Every use of `_guid`: `activations[messageId]`, events, errors → use the new id.

### MissionControl (`src/apechain/MissionControl.sol`)

Same refactor for the redemption path: body of `_lzReceive` (after srcEid check) becomes
`_deliverRedemption(bytes32 messageId, bytes calldata message)`; add the `processed` guard;
`_lzReceive` passes `keccak256(abi.encode("REDEMPTION", _message))`.

### Tests

All helpers that computed an LZ `guid` now compute the payload-derived id
(`keccak256(abi.encode("MISSION", encodeMission(order)))`). Replace `activations(guid)` reads.

**Done when:** 168 tests green · commit `refactor: delivery core + payload-derived message ids`.

---

## Phase 2 — relayer envelope + remove LayerZero

### State (both contracts; owner-only setters + events)

```solidity
address public relayer;
bool    public relayerEnabled;   // emergency switch
uint256 public relayFee;         // native, per message; 0 = free
address public feeTreasury;
bool    public paused;
// optional backstop
uint64  public windowDuration;        // e.g. 1 hours
uint32  public maxDeliveriesPerWindow; // 0 = unlimited
uint64  public windowStart;
uint32  public windowCount;
```

Setters: `setRelayer` (two-step is better: pending → accept), `setRelayerEnabled`, `setRelayFee`,
`setFeeTreasury`, `setPaused`, `setDeliveryLimit`. All `onlyOwner`.

### Inbound

```solidity
// MissionReceiver
function deliverMission(bytes calldata payload)
    external onlyRelayer whenNotPaused
{ _countDelivery(); _deliverMission(keccak256(abi.encode("MISSION", payload)), payload); }

// MissionControl
function deliverRedemption(bytes calldata payload) external onlyRelayer whenNotPaused { ... }
```

Modifiers: `onlyRelayer`, `whenNotPaused`; `_countDelivery()` implements the fixed-window counter
(revert `RateLimited` when `windowCount > maxDeliveriesPerWindow`).

### Outbound — `_lzSend` becomes an event with the full payload

```solidity
bytes memory payload = MissionTypes.encodeMission(o);
bytes32 id = keccak256(abi.encode("MISSION", payload));
emit MissionQueued(id, payload);
```

New events: `MissionQueued(bytes32 messageId, bytes payload)` on MissionControl,
`RedemptionQueued(bytes32 messageId, bytes payload)` on MissionReceiver.
The relayer needs the bytes; the current `MissionSent(guid, requestId, activationId, alienId)`
does not carry them.

- `activate(...)` / `dispatch(...)` charge `relayFee` (require `msg.value == relayFee`; or refund).
- `quote(...)` / `quoteDispatch(...)` → native fee is now `relayFee`.
- Return the messageId instead of a guid.

### Remove LayerZero

- OApp imports/inheritance, constructor endpoint arg, `_send`, `_options`, `_lzReceive`, `_quote`,
  `peers`/`_setPeer`, `ROBINHOOD_EID`, `APECHAIN_EID`.
- `IRedemptionDispatcher.dispatchRedemption(order)` — drop `lzOptions`;
  `NemesisAlien.redeem(alienId, declared)` — drop `lzOptions` (ABI change for the frontend).
- Delete `Wire.s.sol`, `CopyLzConfig.s.sol`, `SetLzUln.s.sol`; adapt Deploy* constructors;
  the LZ mocks/tests become relayer tests.

**Done when:** relayer delivers; non-relayer/paused/fee/duplicate tests pass; commit.

---

## Phase 3 — CCIP direct route

### Imports

```solidity
import { IRouterClient } from "@chainlink/contracts-ccip/contracts/interfaces/IRouterClient.sol";
import { Client } from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import { CCIPReceiver } from "@chainlink/contracts-ccip/contracts/applications/CCIPReceiver.sol";
import { ExtraArgsCodec } from "@chainlink/contracts-ccip/contracts/libraries/ExtraArgsCodec.sol";
```

### Inbound (both contracts become `CCIPReceiver`)

Constructor gains `router`, `expectedChainSelector` (uint64), `expectedSender` (address) — immutable.
`CCIPReceiver(router)` already gives `onlyRouter`.

```solidity
function _ccipReceive(Client.Any2EVMMessage memory m) internal override {
    address sender = abi.decode(m.sender, (address));
    if (m.sourceChainSelector != EXPECTED_SELECTOR || sender != EXPECTED_SENDER) revert BadCcipSource();
    _deliverMission(keccak256(abi.encode("MISSION", m.data)), m.data);
}
```

`MissionControl` does the same for redemptions. Check the v2 sample's optional
`getCCVsAndFinalityConfig` override (advertise `WAIT_FOR_FINALITY_FLAG`).

### Outbound

```solidity
enum Route { RELAYER, CCIP }
// route added to activate(..., Route), dispatch(requestId, Route), redeem(..., Route)
// setRouteEnabled(Route,bool) onlyOwner; CCIP starts disabled

Client.EVM2AnyMessage memory out = Client.EVM2AnyMessage({
    receiver: abi.encode(destinationReceiver),
    data: payload,
    tokenAmounts: new Client.EVMTokenAmount[](0),
    extraArgs: ExtraArgsCodec._getBasicEncodedExtraArgsV3(ccipGasLimit, bytes4(0)),
    feeToken: address(0)                     // pay in native APE / ETH
});
uint256 fee = router.getFee(DEST_SELECTOR, out);
router.ccipSend{value: fee}(DEST_SELECTOR, out);
```

- `quote(activationId, route)` → CCIP: `router.getFee(...)`; RELAYER: `relayFee`.
- `ccipGasLimit` in storage/config (mutable) — must cover `_ccipReceive` (it does storage writes).
- Do not charge `relayFee` on the CCIP path.
- The id stays `keccak256("MISSION"||payload)` — ignore CCIP's own `messageId` as the key
  (keep it in the event for observability).
- Route disabled ⇒ revert.

**Done when:** mock router tests (wrong selector, wrong sender, route off, fee, double delivery via
relayer then CCIP rejected), both directions. commit.

---

## Phase 4 — config / scripts / docs

- `script/lib/Deployment.sol`: replace `endpoint`/`eid` with `router`/`selector`; add `relayer`,
  `relayFee`, `feeTreasury`, `ccipGasLimit`.
- `DeployCollection`, `DeployApechain`, `DeployLocal`: pass new constructor args; set relayer/fee.
- Delete the remaining LZ bits from `Status.s.sol`, `Verify.s.sol`, `PrintOptions.s.sol`,
  `Recover.s.sol`, `CrossChain.s.sol`.
- Remove `lib/LayerZero-v2` submodule + its remappings once no import remains.
- README + `docs/make_handbook.py` + regenerate the PDF.

---

## Phase 5 — ERC-721C completion (small, independent)

- `getTransferValidationFunction() external pure returns (bytes4, bool)` → `(0xcaee23ea, true)`.
- ERC-165: add the real Limit Break interface ids to `supportsInterface`:
  `0xad0d7f6c` (ICreatorToken) and `0xa07d229a` (ICreatorTokenLegacy).
  (Our current custom ICreatorToken id is `0x098144d4`; tested on chain: LB id returns false today.)
- Tests for both.
- Optional (not needed for basic enforcement): `_validateAfterTransfer` in `_afterTokenTransfer`,
  `AutomaticValidatorTransferApproval` (isApprovedForAll override), the
  `beforeAuthorizedTransfer`/`afterAuthorizedTransfer` callbacks.
- Programmable royalties / royalty rights NFT: out of scope unless asked.

---

## Phase 6 — the validator at deploy

- In `DeployCollection.s.sol`: stop deploying `MockERC721CValidator`; pass the live validator
  `0xA000027A9B2802E1ddf7000061001e5c005A0000` (Robinhood mainnet) to the constructor.
  Keep the mock for tests only.
- After deploy, as the owner: `alien.setTransferSecurityLevel(level)`.
  We checked `getCollectionSecurityPolicy(any)` = **3 by default**. Level 3 = operator whitelist
  with owner carve-out → without an applied list, marketplaces are blocked.
- Whitelist flow: `validator.createList("...")` → listId; `addAccountsToWhitelist(listId, [...])`;
  then `alien.applyOperatorList(listId)`.
- Decide the marketplaces to whitelist (or choose level 1 "no constraints" if you don't want a list).
- Fork test: validator has code, policy is 3, our wrapper sets it.

---

## Phase 7 — tests and rehearsal

- Unit: route matrix, replay (incl. Feed/FirstContact), fee, pause, rate limit, setters onlyOwner,
  CCIP source checks, quote = actual charge.
- Testnet end-to-end: deploy both sides, relayer delivers, both directions.
- Pre-lane state: `ccipEnabled=false`, relayer on.
- When the lane is listed: verify router/selectors, `setRouteEnabled(CCIP,true)`, send via CCIP,
  set `relayerEnabled=false`. Keep relayer wiring for an emergency.

## Open decisions before Phase 0

1. Relayer address (same on both chains) + whether to start with `relayerEnabled=true`.
2. `relayFee` (native) and `feeTreasury`.
3. Rate limit: window + count (or unlimited).
4. Security level + operator whitelist list strategy.
5. Supply / trait table coverage (12 rows vs maxSupply 5,000) — still open from before.
