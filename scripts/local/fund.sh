#!/usr/bin/env bash
# Funds a wallet on the local anvil with GEM, some Aliens and gas money.
#
#   bash scripts/local/fund.sh 0xYourWallet [howManyAliens]
#
# Reads the addresses the deploy scripts wrote into deployments/*.env, so it always targets the
# contracts of the run that is actually on chain.
set -euo pipefail

TO=${1:?usage: fund.sh 0xADDRESS [aliens]}
COUNT=${2:-3}
RPC=${RPC:-http://127.0.0.1:8545}
# Anvil prints its funded accounts on startup; export the first one. The key is deliberately not
# committed.
: "${ANVIL_KEY:?export ANVIL_KEY=0x... (the first key anvil prints)}"
PK=$ANVIL_KEY
FROM=$(cast wallet address --private-key "$PK")

# pipefail + grep with no match would abort the script, so the failure is swallowed here.
read_env() { grep -h "^NEXT_PUBLIC_$1=" deployments/*.env 2>/dev/null | head -1 | cut -d= -f2 || true; }
GEM=$(read_env GEM)
ALIEN=$(read_env ALIEN)
if [ -z "$ALIEN" ]; then echo "Missing NEXT_PUBLIC_ALIEN. Run DeployLocal first."; exit 1; fi
if [ -z "$GEM" ]; then echo "Missing NEXT_PUBLIC_ORE. Run DeployApechain (or DeployTestnetMocks) first."; exit 1; fi

echo "deployer  $FROM"
echo "to        $TO"
echo "GEM       $GEM"
echo "ALIEN     $ALIEN"

send() { cast send "$@" --private-key "$PK" --rpc-url "$RPC" >/dev/null; echo "  ok"; }

echo "==> gas"
cast rpc anvil_setBalance "$TO" 0x56BC75E2D63100000 --rpc-url "$RPC" >/dev/null && echo "  100 ETH"

echo "==> GEM"
send "$GEM" "transfer(address,uint256)" "$TO" 500000ether

echo "==> aliens"
for i in $(seq 1 "$COUNT"); do
  send "$ALIEN" "transferFrom(address,address,uint256)" "$FROM" "$TO" "$i"
done

echo
echo "balances:"
echo "  GEM   $(cast call "$GEM" 'balanceOf(address)(uint256)' "$TO" --rpc-url "$RPC")"
echo "  owned $(cast call "$ALIEN" 'balanceOf(address)(uint256)' "$TO" --rpc-url "$RPC") aliens"
