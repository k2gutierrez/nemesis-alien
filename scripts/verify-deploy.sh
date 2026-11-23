#!/usr/bin/env bash
# Checks that every address in deployments/*.env actually has code on its chain.
# A silent broadcast failure leaves the env file looking correct while the chain is empty.
set -uo pipefail

RPC_C=${CURTIS_RPC:-https://curtis.rpc.caldera.xyz/http}
RPC_R=${RH_RPC:-https://rpc.testnet.chain.robinhood.com}
LANE_EID=${RH_EID:-40451}

get() { grep -h "^NEXT_PUBLIC_$1=" deployments/*.env 2>/dev/null | head -1 | cut -d= -f2; }

fail=0
check() {
  local label=$1 addr=$2 rpc=$3
  if [ -z "$addr" ]; then printf '  %-22s %-46s MISSING\n' "$label" "(no address)"; fail=1; return; fi
  local code
  code=$(cast code "$addr" --rpc-url "$rpc" 2>/dev/null)
  if [ "${#code}" -gt 10 ]; then
    printf '  %-22s %s  ok\n' "$label" "$addr"
  else
    printf '  %-22s %s  NO CODE\n' "$label" "$addr"
    fail=1
  fi
}

echo "curtis"
check "MissionControl" "$(get MISSION_CONTROL)" "$RPC_C"
check "RedemptionVault" "$(get VAULT)" "$RPC_C"
check "GEM" "$(get GEM)" "$RPC_C"
check "vRNG" "$(get VRNG)" "$RPC_C"

echo "robinhood testnet"
check "NemesisAlien" "$(get ALIEN)" "$RPC_R"
check "AlienData" "$(get ALIEN_DATA)" "$RPC_R"
check "MissionReceiver" "$(get MISSION_RECEIVER)" "$RPC_R"

echo "wiring"
CONTROL=$(get MISSION_CONTROL); RECV=$(get MISSION_RECEIVER); ALIEN=$(get ALIEN)
# peers() returns the address left-padded into a bytes32, so the address is the LAST 20 bytes.
# The env holds checksummed addresses, so both sides are lowercased before comparing.
tail40() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tail -c 40; }

if [ -n "$CONTROL" ] && [ -n "$RECV" ]; then
  p=$(cast call "$CONTROL" "peers(uint32)(bytes32)" "$LANE_EID" --rpc-url "$RPC_C" 2>/dev/null || echo "")
  if [ -n "$p" ] && [ "$(tail40 "$p")" = "$(tail40 "$RECV")" ]; then
    echo "  peer curtis -> robinhood  ok"
  else
    echo "  peer curtis -> robinhood  NOT SET  (make peers)"; fail=1
  fi

  q=$(cast call "$RECV" "peers(uint32)(bytes32)" "${APECHAIN_EID:-40306}" --rpc-url "$RPC_R" 2>/dev/null || echo "")
  if [ -n "$q" ] && [ "$(tail40 "$q")" = "$(tail40 "$CONTROL")" ]; then
    echo "  peer robinhood -> curtis  ok"
  else
    echo "  peer robinhood -> curtis  NOT SET  (make peers)"; fail=1
  fi
fi
if [ -n "$ALIEN" ]; then
  m=$(cast call "$ALIEN" "totalMinted()(uint256)" --rpc-url "$RPC_R" 2>/dev/null || echo "")
  [ -n "$m" ] && echo "  aliens minted             $((m))"
fi

echo
[ $fail -eq 0 ] && echo "ALL GOOD" || { echo "INCOMPLETE — see the lines above"; exit 1; }
