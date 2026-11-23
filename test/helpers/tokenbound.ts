import { network } from "hardhat";
import fixture from "../fixtures/tokenbound-robinhood.json";

/**
 * Installs the real Tokenbound / ERC-6551 stack captured from Robinhood Chain mainnet into the
 * local Hardhat network, at its canonical addresses.
 *
 * This is not a stand-in: it is the exact runtime bytecode Nemesis will talk to in production, so
 * these tests exercise AccountV3's genuine authorisation and permission logic rather than a
 * simplified reference account that might disagree with it.
 *
 * Addresses must stay canonical — AccountV3's immutables (registry, guardian, EntryPoint) and
 * AccountProxy's `initialImplementation` are baked into the bytecode being installed.
 *
 * The guardian is installed code-only, so its storage is empty and it trusts nothing. That is
 * harmless here: `initialize` is always called with AccountProxy's baked-in `initialImplementation`,
 * which short-circuits the guardian check entirely.
 */
export const TBA = {
  registry: fixture.contracts.registry.address,
  accountProxy: fixture.contracts.accountProxy.address,
  accountImpl: fixture.contracts.accountImpl.address,
  guardian: fixture.contracts.guardian.address,
  multicallForwarder: fixture.contracts.multicallForwarder.address,
  salt: "0x" + "00".repeat(32),
};

export async function installTokenbound(): Promise<void> {
  for (const { address, code } of Object.values(fixture.contracts)) {
    await network.provider.send("hardhat_setCode", [address, code]);
  }
}
