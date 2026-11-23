`tokenbound-robinhood.json` holds the deployed runtime bytecode of the ERC-6551 registry and the
Tokenbound V3 account stack, captured from Robinhood Chain mainnet (chainId 4663).

Regenerate with:

    npx hardhat run scripts/fetch-tba-bytecode.ts --network robinhood

It is committed so the test suite runs offline and deterministically against the same code that is
live on chain. See `scripts/fetch-tba-bytecode.ts` for why the sources are not compiled instead.
