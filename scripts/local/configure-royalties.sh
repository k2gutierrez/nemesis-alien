#!/usr/bin/env bash
# Configures ERC-721C royalty enforcement end to end.
#
# Usage:
#   ALIEN=0x... VALIDATOR=0x... MARKETPLACES=0xabc...,0xdef... \
#     bash scripts/local/configure-royalties.sh
#
#   ALIEN=0x... DISABLE=1 bash scripts/local/configure-royalties.sh   # back to allow-all
#
# Optional:
#   LEVEL=3          security level, 0..9 (default 3: operator whitelist)
#   RPC=http://...   default http://127.0.0.1:8545
#
# The addresses are printed by script/DeployLocal.s.sol.
set -euo pipefail

RPC="${RPC:-http://127.0.0.1:8545}"
: "${ANVIL_KEY:?export ANVIL_KEY=0x... (the first key anvil prints)}"
PK=$ANVIL_KEY
LEVEL="${LEVEL:-3}"
MARKETPLACES="${MARKETPLACES:-}"

: "${ALIEN:?set ALIEN=0x... (printed by DeployLocal)}"

send() { cast send "$@" --rpc-url "$RPC" --private-key "$PK" >/dev/null; }
call() { cast call "$@" --rpc-url "$RPC"; }

# ---------------------------------------------------------------------------
# Disable: address(0) is a supported state and means "allow every transfer".
# ---------------------------------------------------------------------------
if [ "${DISABLE:-0}" = "1" ]; then
  echo "disabling enforcement (validator -> address(0))"
  send "$ALIEN" "setTransferValidator(address)" 0x0000000000000000000000000000000000000000
  echo "getTransferValidator: $(call "$ALIEN" 'getTransferValidator()(address)')"
  exit 0
fi

: "${VALIDATOR:?set VALIDATOR=0x... (printed by DeployLocal)}"

echo "collection : $ALIEN"
echo "validator  : $VALIDATOR"
echo "level      : $LEVEL"
echo

# ---------------------------------------------------------------------------
# 1. Create the operator list on the validator.
#    cast send cannot read return values, so read listCount before and after.
# ---------------------------------------------------------------------------
before=$(call "$VALIDATOR" "listCount()(uint120)")
send "$VALIDATOR" "createList(string)" "Nemesis Marketplaces"
LIST_ID=$(call "$VALIDATOR" "listCount()(uint120)")
echo "1. list created            id=$LIST_ID (was $before)"

# ---------------------------------------------------------------------------
# 2. Add the marketplaces to that list.
# ---------------------------------------------------------------------------
if [ -n "$MARKETPLACES" ]; then
  arr="[$(echo "$MARKETPLACES" | sed 's/,/,/g')]"
  send "$VALIDATOR" "addAccountsToWhitelist(uint120,address[])" "$LIST_ID" "$arr"
  echo "2. allowlisted             $arr"
else
  echo "2. allowlist empty         (no MARKETPLACES given)"
fi

# ---------------------------------------------------------------------------
# 3. Apply the list to this collection. Only the collection can do this: the
#    validator keys everything on msg.sender, so this must go through the NFT.
# ---------------------------------------------------------------------------
send "$ALIEN" "applyOperatorList(uint120)" "$LIST_ID"
echo "3. list applied            id=$LIST_ID"

# ---------------------------------------------------------------------------
# 4. Set the security level.
# ---------------------------------------------------------------------------
send "$ALIEN" "setTransferSecurityLevel(uint8)" "$LEVEL"
echo "4. level set               $LEVEL"
echo

# ---------------------------------------------------------------------------
# 5. Verify what the chain now reports.
# ---------------------------------------------------------------------------
echo "verification"
echo "  getTransferValidator            $(call "$ALIEN" 'getTransferValidator()(address)')"
echo "  securityLevelOfCollection       $(call "$VALIDATOR" 'securityLevelOfCollection(address)(uint8)' "$ALIEN")"
echo "  collectionList                  $(call "$VALIDATOR" 'collectionList(address)(uint120)' "$ALIEN")"
echo "  royaltyInfo(1, 1e18)            $(call "$ALIEN" 'royaltyInfo(uint256,uint256)(address,uint256)' 1 1000000000000000000 | tr '\n' ' ')"
