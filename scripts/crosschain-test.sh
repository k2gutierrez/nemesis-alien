#!/usr/bin/env bash
# Sends one Feed from ApeChain and waits for it to land on the collection chain.
# Proves the LayerZero lane end to end, independently of the UI.
#
#   ALIEN_ID=1 bash scripts/crosschain-test.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

ACCOUNT=${ACCOUNT:-k2-new}
CURTIS_RPC=${CURTIS_RPC:-https://curtis.rpc.caldera.xyz/http}
RH_RPC=${RH_RPC:-https://sepolia.base.org}
ALIEN_ID=${ALIEN_ID:-1}

# The active build wins over the stale testnet files, same order as the Makefile.
get() { for f in deployments/spore.env deployments/apechain.env deployments/robinhood.env; do
  v=$(grep -h "^NEXT_PUBLIC_$1=" "$f" 2>/dev/null | head -1 | cut -d= -f2); [ -n "$v" ] && { printf '%s' "$v"; return; }; done; }
CONTROL=$(get MISSION_CONTROL); RECEIVER=$(get MISSION_RECEIVER); GEM=$(get ORE)
[ -n "$CONTROL" ] && [ -n "$RECEIVER" ] || { echo "missing addresses in deployments/"; exit 1; }

# Fail loudly here rather than sending a transaction to an address with no contract behind it.
check_code() {
  local name=$1 addr=$2 rpc=$3 code=""
  # the Robinhood RPC is load balanced and sometimes answers "no code" for a live contract
  for attempt in 1 2 3 4 5; do
    code=$(cast code "$addr" --rpc-url "$rpc" 2>/dev/null)
    [ "${#code}" -gt 10 ] && return 0
    sleep 2
  done
  echo "$name $addr has no code on $rpc"
  return 1
}
check_code control "$CONTROL" "$CURTIS_RPC" || exit 1
check_code receiver "$RECEIVER" "$RH_RPC" || exit 1

echo "control   $CONTROL"
echo "receiver  $RECEIVER"
echo "alien     #$ALIEN_ID"

echo "==> 1/4 quote"
Q=$(cast call "$CONTROL" "quote(uint8)(uint256,uint256)" 6 --rpc-url "$CURTIS_RPC")
PRICE=$(echo "$Q" | head -1 | awk '{print $1}')
FEE=$(echo "$Q" | tail -1 | awk '{print $1}')
echo "    price $PRICE wei GEM · fee $FEE wei APE"

echo "==> 2/4 approve"
cast send "$GEM" "approve(address,uint256)" "$CONTROL" "$PRICE" \
  --account "$ACCOUNT" --rpc-url "$CURTIS_RPC" >/dev/null
echo "    ok"

echo "==> 3/4 activate"
TX=$(cast send "$CONTROL" "activate(uint8,uint256,uint256,uint8,uint8,uint8)" \
  6 "$ALIEN_ID" 1 0 0 0 --value "$FEE" \
  --account "$ACCOUNT" --rpc-url "$CURTIS_RPC" --json | python3 -c "import json,sys;print(json.load(sys.stdin)['transactionHash'])")
echo "    tx $TX"

TOPIC=$(cast sig-event "MissionSent(bytes32,uint256,uint8,uint256)")
GUID=$(cast receipt "$TX" --rpc-url "$CURTIS_RPC" --json | python3 -c "
import json,sys
r=json.load(sys.stdin)
for l in r['logs']:
    if l['topics'][0].lower()=='$TOPIC'.lower():
        print(l['topics'][1]); break
")
[ -n "$GUID" ] || { echo "no MissionSent event found"; exit 1; }
echo "    guid $GUID"

echo "==> 4/4 waiting for delivery (up to 3 min)"
START=$(date +%s)
for i in $(seq 1 60); do
  S=$(cast call "$RECEIVER" "activations(bytes32)(uint8,uint8,uint8,uint8,uint8,address,uint256,uint256)" \
      "$GUID" --rpc-url "$RH_RPC" 2>/dev/null | head -1 | awk '{print $1}')
  case "$S" in
    1) echo "    delivered in $(( $(date +%s) - START ))s · status Pending"; exit 0 ;;
    2) echo "    already settled"; exit 0 ;;
    *) sleep 3 ;;
  esac
done
echo "    NOT delivered after 3 min — check the DVN config for this path"
exit 1
