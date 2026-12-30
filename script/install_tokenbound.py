#!/usr/bin/env python3
"""Install the canonical ERC-6551 Tokenbound bytecode on a local anvil chain.

`DeployLocal` cannot do this: vm.etch is a Foundry cheatcode and does not persist through a
broadcast. anvil_setCode writes the runtime bytecode to the state the chain actually uses.

Usage: python3 script/install_tokenbound.py [rpc-url]
"""
import json
import subprocess
import sys
from pathlib import Path

rpc = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8545"
fixture = Path(__file__).resolve().parent.parent / "test" / "fixtures" / "tokenbound-robinhood.json"
contracts = json.loads(fixture.read_text())["contracts"]

for name, entry in contracts.items():
    out = subprocess.run(
        ["cast", "rpc", "anvil_setCode", entry["address"], entry["code"], "--rpc-url", rpc],
        capture_output=True,
        text=True,
    )
    if out.returncode != 0:
        print(f"FAILED {name} {entry['address']}: {out.stderr.strip()}")
        sys.exit(1)
    print(f"  {name:<16} {entry['address']}  ({len(entry['code']) // 2 - 1} bytes)")
print("tokenbound installed on", rpc)
