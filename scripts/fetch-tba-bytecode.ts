/**
 * Captures the deployed Tokenbound / ERC-6551 runtime bytecode from Robinhood Chain mainnet into
 * test/fixtures/tokenbound-robinhood.json.
 *
 * WHY THIS EXISTS
 * The Tokenbound sources cannot be compiled in this repo: AccountProxy imports OpenZeppelin v4's
 * `proxy/ERC1967/ERC1967Upgrade.sol`, which v5 removed, and Nemesis is on v5. Rather than vendor a
 * hand-adapted copy that would silently drift from what is actually deployed, the tests inject the
 * real runtime code at the real canonical addresses via `hardhat_setCode`.
 *
 * Every address below must keep its canonical value, because AccountV3's immutables are baked into
 * its runtime bytecode: it looks for the registry at 0x0000...5758 and the guardian at 0x2fE5...,
 * and AccountProxy has 0x41C8... baked in as its `initialImplementation`. Relocating any of them
 * would break the references inside the code we are copying.
 *
 * Usage: npx hardhat run scripts/fetch-tba-bytecode.ts --network robinhood
 */
import { ethers, network } from "hardhat";
import { writeFileSync, mkdirSync } from "fs";
import { join } from "path";

const TARGETS: Record<string, string> = {
  registry: "0x000000006551c19487814612e58FE06813775758",
  accountProxy: "0x55266d75D1a14E4572138116aF39863Ed6596E7F",
  accountImpl: "0x41C8f39463A868d3A88af00cd0fe7102F30E44eC",
  guardian: "0x2FE5ccb0d7Ea195FEb87987d3573F9fcCE2b5D57",
  multicallForwarder: "0xcA1167915584462449EE5b4Ea51c37fE81eCDCCD",
};

async function main() {
  if (network.name !== "robinhood") {
    throw new Error(`Refusing to capture from '${network.name}'. Run with --network robinhood.`);
  }

  const out: Record<string, { address: string; code: string }> = {};

  for (const [name, address] of Object.entries(TARGETS)) {
    const code = await ethers.provider.getCode(address);
    if (code === "0x") throw new Error(`${name} has no code at ${address} on ${network.name}`);
    out[name] = { address, code };
    console.log(`${name.padEnd(20)} ${address}  ${(code.length - 2) / 2} bytes`);
  }

  const dir = join(__dirname, "..", "test", "fixtures");
  mkdirSync(dir, { recursive: true });
  const path = join(dir, "tokenbound-robinhood.json");
  writeFileSync(
    path,
    JSON.stringify({ chainId: 4663, capturedAt: new Date().toISOString(), contracts: out }, null, 2) + "\n"
  );
  console.log(`\nwrote ${path}`);
}

main().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
