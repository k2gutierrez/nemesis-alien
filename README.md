# NEMESIS contracts

Two-chain system. GEM is spent on ApeChain, the Aliens live on Robinhood Chain, and a LayerZero
message carries the result between them.

## Layout

```
contracts/
  apechain/      MissionControl (burns GEM, requests vRNG, sends the mission), RedemptionVault
  robinhood/     NemesisAlien, AlienData, MissionReceiver, NemesisRedeemer, OnchainTraits
  shared/        MissionTypes: slots, categories, wire schema
  interfaces/    IGEM, IPNINE, IRedemptionVault, IOnchainTraits
  mocks/         Local test doubles: router, GEM, vRNG, simulator, ERC721C validator
test/
  foundry/       Foundry suites
  *.test.ts      Hardhat suite inherited from the original repo
script/          Deploy and local-deploy scripts
scripts/         Shell helpers and the TypeScript trait-table generator
```

## Build and test

```bash
forge build
forge test
npx hardhat test
```

## Deploy

Local (one anvil, both halves):

```bash
anvil
bash scripts/local/install-tokenbound.sh
forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
```

Testnet (Curtis + Robinhood testnet), which also writes the frontend env file:

```bash
export DEPLOYER_KEY=0x...
bash scripts/deploy-testnet.sh
```

## Notes

- Trait values are proven against a merkle root committed **before the first mint**, which the
  contract enforces. The table itself is generated off chain by `frontend/scripts/build-trait-table.mjs`.
- GEM has no burn function on ApeChain, so activations move it to an immutable sink instead.
- Minting is free; GEM is burned by activations, and redemption pays GEM back from the vault.
