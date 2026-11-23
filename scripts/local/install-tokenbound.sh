#!/usr/bin/env bash
# Installs the real Tokenbound / ERC-6551 stack into a local anvil node at its canonical
# addresses, using the same mainnet bytecode dump the Foundry and Hardhat suites use.
#
# Why not a forge script: `vm.etch` only affects the local simulation, never the node. anvil_setCode
# is the only way to put code at an arbitrary address on a running node.
#
# Usage:
#   anvil &
#   bash scripts/local/install-tokenbound.sh
#
set -euo pipefail

RPC="${RPC:-http://127.0.0.1:8545}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FIXTURE="$ROOT/test/fixtures/tokenbound-robinhood.json"

if [ ! -f "$FIXTURE" ]; then
  echo "fixture not found: $FIXTURE" >&2
  exit 1
fi

if ! cast chain-id --rpc-url "$RPC" >/dev/null 2>&1; then
  echo "no node answering at $RPC — start anvil first" >&2
  exit 1
fi

echo "installing ERC-6551 stack at $RPC"

python3 - "$FIXTURE" <<'PY' | while read -r name addr code; do
import json, sys
d = json.load(open(sys.argv[1]))
for name, v in d["contracts"].items():
    print(name, v["address"], v["code"])
PY
  cast rpc anvil_setCode "$addr" "$code" --rpc-url "$RPC" >/dev/null
  printf '  %-20s %s\n' "$name" "$addr"
done

echo "done"
