#!/usr/bin/env bash
# Recovers a verified message that is stuck behind unverified nonces, and delivers it by hand.
#
# LayerZero delivers strictly in nonce order: nonce N can only run once every nonce below it is
# either verified or skipped. A message sent while the lane had a bad DVN set leaves a hole, and
# everything behind it waits forever — the endpoint reverts with LZ_InvalidNonce inside the
# executor's simulation, so the executor simply never delivers and never reports anything.
#
#   GUID=0x… NONCE=3 MESSAGE=0x… bash scripts/lz-recover.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

RPC=${RH_RPC:-https://rpc.mainnet.chain.robinhood.com}
ENDPOINT=${RH_ENDPOINT:-0x6f475642a6e85809b1c36fa62763669b1b48dd5b}
ACCOUNT=${ACCOUNT:-k2-new}
SRC_EID=${SRC_EID:-30312}
GUID=${GUID:?set GUID}
NONCE=${NONCE:?set NONCE}
MESSAGE=${MESSAGE:?set MESSAGE}

get() { for f in deployments/spore.env deployments/apechain.env deployments/robinhood.env; do
  v=$(grep -h "^NEXT_PUBLIC_$1=" "$f" 2>/dev/null | head -1 | cut -d= -f2); [ -n "$v" ] && { printf '%s' "$v"; return; }; done; }
RECEIVER=$(get MISSION_RECEIVER)
CONTROL=$(get MISSION_CONTROL)
# bytes32(uint160(addr)) — cast to-bytes32 pads on the right, the endpoint pads on the left
SENDER32="0x000000000000000000000000$(echo "${CONTROL#0x}" | tr "A-Z" "a-z")"

echo "endpoint  $ENDPOINT"
echo "receiver  $RECEIVER"
echo "guid      $GUID"
echo "nonce     $NONCE"

# 1. The exact bytes must hash to what the endpoint stored, or the call reverts.
WANT=$(cast call "$ENDPOINT" "inboundPayloadHash(address,uint32,bytes32,uint64)(bytes32)" \
  "$RECEIVER" "$SRC_EID" "$SENDER32" "$NONCE" --rpc-url "$RPC")
GOT=$(cast keccak $(cast concat-hex "$GUID" "$MESSAGE"))
echo "hash guardado  $WANT"
echo "hash calculado $GOT"
[ "$WANT" = "$GOT" ] || { echo "mismatch — the message bytes are wrong, nothing sent"; exit 1; }

# 2. The Alien only accepts creditBurn from its configured receiver. DeploySpore points it at the
#    local simulator because the ApeChain half did not exist then; a real delivery reverts with
#    OnlyMissionReceiver until that is switched.
ALIEN=$(get ALIEN)
if [ -n "$ALIEN" ]; then
  CURRENT=$(cast call "$ALIEN" "missionReceiver()(address)" --rpc-url "$RPC")
  echo "alien receiver $CURRENT"
  if [ "$(echo "$CURRENT" | tr "A-Z" "a-z")" != "$(echo "$RECEIVER" | tr "A-Z" "a-z")" ]; then
    echo "==> pointing the Alien at $RECEIVER"
    cast send "$ALIEN" "setMissionReceiver(address)" "$RECEIVER" \
      --account "$ACCOUNT" --rpc-url "$RPC" >/dev/null
  fi
fi

# 3. Every nonce below it has to be cleared first.
INBOUND=$(cast call "$ENDPOINT" "inboundNonce(address,uint32,bytes32)(uint64)" \
  "$RECEIVER" "$SRC_EID" "$SENDER32" --rpc-url "$RPC" | awk '{print $1}')
echo "inbound nonce $INBOUND"
for ((n = INBOUND + 1; n < NONCE; n++)); do
  h=$(cast call "$ENDPOINT" "inboundPayloadHash(address,uint32,bytes32,uint64)(bytes32)" \
    "$RECEIVER" "$SRC_EID" "$SENDER32" "$n" --rpc-url "$RPC")
  if [ "$h" = "0x0000000000000000000000000000000000000000000000000000000000000000" ]; then
    echo "==> skipping nonce $n (never verified)"
    cast send "$ENDPOINT" "skip(address,uint32,bytes32,uint64)" \
      "$RECEIVER" "$SRC_EID" "$SENDER32" "$n" --account "$ACCOUNT" --rpc-url "$RPC" >/dev/null
  else
    echo "nonce $n IS verified — stop, do not skip it" >&2
    exit 1
  fi
done

echo "==> delivering"
cast send "$ENDPOINT" "lzReceive((uint32,bytes32,uint64),address,bytes32,bytes,bytes)" \
  "($SRC_EID,$SENDER32,$NONCE)" "$RECEIVER" "$GUID" "$MESSAGE" 0x \
  --account "$ACCOUNT" --rpc-url "$RPC" --gas-limit 800000

echo "done"
