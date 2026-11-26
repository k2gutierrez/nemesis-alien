#!/usr/bin/env bash
# Checks that every address in the deployment files actually has code on its chain.
# A silent broadcast failure leaves the env file looking correct while the chain is empty.
set -uo pipefail

RPC_C=${CURTIS_RPC:-https://curtis.rpc.caldera.xyz/http}
RPC_R=${RH_RPC:-https://rpc.testnet.chain.robinhood.com}
LANE_EID=${RH_EID:-40451}
APECHAIN_EID=${APECHAIN_EID_VAL:-40306}

# Same priority as the Makefile: the active build wins over the stale testnet files.
FILES="deployments/spore.env deployments/apechain.env deployments/robinhood.env"
get() {
  for f in $FILES; do
    v=$(grep -h "^NEXT_PUBLIC_$1=" "$f" 2>/dev/null | head -1 | cut -d= -f2)
    [ -n "$v" ] && { printf '%s' "$v"; return; }
  done
}

fail=0
check() {
  local label=$1 addr=$2 rpc=$3 code
  if [ -z "$addr" ]; then printf '  %-22s %-46s MISSING\n' "$label" "(no address)"; fail=1; return; fi
  # the Robinhood RPC is load balanced and sometimes answers "no code" for a live contract
  for attempt in 1 2 3; do
    code=$(cast code "$addr" --rpc-url "$rpc" 2>/dev/null)
    [ "${#code}" -gt 10 ] && break
    sleep 1
  done
  if [ "${#code}" -gt 10 ]; then
    printf '  %-22s %s  ok\n' "$label" "$addr"
  else
    printf '  %-22s %s  NO CODE\n' "$label" "$addr"
    fail=1
  fi
}

echo "apechain"
check "MissionControl" "$(get MISSION_CONTROL)" "$RPC_C"
check "RedemptionVault" "$(get VAULT)" "$RPC_C"
check "ORE" "$(get ORE)" "$RPC_C"
check "vRNG" "$(get VRNG)" "$RPC_C"

echo "collection"
check "NFT" "$(get ALIEN)" "$RPC_R"
check "AlienData" "$(get ALIEN_DATA)" "$RPC_R"
check "MissionReceiver" "$(get MISSION_RECEIVER)" "$RPC_R"

echo "wiring"
CONTROL=$(get MISSION_CONTROL); RECV=$(get MISSION_RECEIVER)
tail40() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tail -c 40; }

if [ -n "$CONTROL" ] && [ -n "$RECV" ]; then
  p=$(cast call "$CONTROL" "peers(uint32)(bytes32)" "$LANE_EID" --rpc-url "$RPC_C" 2>/dev/null || echo "")
  if [ -n "$p" ] && [ "$(tail40 "$p")" = "$(tail40 "$RECV")" ]; then
    echo "  peer apechain -> collection  ok"
  else
    echo "  peer apechain -> collection  NOT SET  (make peers)"; fail=1
  fi

  q=$(cast call "$RECV" "peers(uint32)(bytes32)" "$APECHAIN_EID" --rpc-url "$RPC_R" 2>/dev/null || echo "")
  if [ -n "$q" ] && [ "$(tail40 "$q")" = "$(tail40 "$CONTROL")" ]; then
    echo "  peer collection -> apechain  ok"
  else
    echo "  peer collection -> apechain  NOT SET  (make peers)"; fail=1
  fi
fi

ALIEN=$(get ALIEN)
if [ -n "$ALIEN" ]; then
  m=$(cast call "$ALIEN" "totalMinted()(uint256)" --rpc-url "$RPC_R" 2>/dev/null || echo "")
  [ -n "$m" ] && echo "  minted                       $((m))"
fi

echo
[ $fail -eq 0 ] && echo "ALL GOOD" || { echo "INCOMPLETE — see the lines above"; exit 1; }
