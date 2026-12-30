`tokenbound-robinhood.json` holds the deployed runtime bytecode of the ERC-6551 registry and the
Tokenbound V3 account stack, captured from Robinhood Chain mainnet (chainId 4663).

The fixture is committed so the suite runs offline and deterministically against the same code that
is live on chain. If the Tokenbound stack changes, regenerate it from the explorer's runtime
bytecode (see `test/foundry/BaseTest.sol` for how it is loaded).
