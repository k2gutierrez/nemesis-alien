#!/usr/bin/env bash
# Prints the deployer address for the key in DEPLOYER_KEY, and the balance on both testnets.
set -euo pipefail
: "${DEPLOYER_KEY:?export DEPLOYER_KEY=0x... }"
ADDR=$(cast wallet address --private-key "$DEPLOYER_KEY")
echo "deployer   $ADDR"
echo "curtis     $(cast balance "$ADDR" --rpc-url ${CURTIS_RPC:-https://curtis.rpc.caldera.xyz/http} --ether) APE"
echo "robinhood  $(cast balance "$ADDR" --rpc-url ${RH_TESTNET_RPC:-https://rpc.testnet.chain.robinhood.com} --ether) ETH"
