import { expect } from "chai";
import { ethers, network } from "hardhat";
import { loadFixture } from "@nomicfoundation/hardhat-network-helpers";
import { installTokenbound, TBA } from "./helpers/tokenbound";

/**
 * ERC-6551 inventory ("backpack") behaviour.
 *
 * Runs against the real Tokenbound AccountV3 bytecode captured from Robinhood Chain mainnet — see
 * test/helpers/tokenbound.ts — so the authorisation and permission assertions here reflect what the
 * production accounts actually do.
 */

// Mirrors NemesisInventory.AssetKind
const NATIVE = 0;
const ERC20 = 1;
const ERC721 = 2;
const ERC1155 = 3;

const NO_OPTS = "0x";

describe("NemesisInventory", () => {
  async function deploy() {
    await installTokenbound();

    const [deployer, alice, bob] = await ethers.getSigners();

    const validator = await (await ethers.getContractFactory("MockTransferValidator")).deploy();

    const Alien = await ethers.getContractFactory("NemesisAlien");
    const alien = await Alien.deploy(
      deployer.address,
      100,
      deployer.address,
      500,
      await validator.getAddress(),
      TBA.registry,
      TBA.accountProxy,
      TBA.accountImpl,
      TBA.salt
    );

    const Redeemer = await ethers.getContractFactory("NemesisRedeemer");
    const redeemer = await Redeemer.deploy(await alien.getAddress());

    const dispatcher = await (await ethers.getContractFactory("MockRedemptionDispatcher")).deploy();
    await alien.setRedemptionDispatcher(await dispatcher.getAddress());
    await alien.setRedemptionPolicy(ethers.parseEther("100"), ethers.parseEther("1"));

    const erc20 = await (await ethers.getContractFactory("MockERC20")).deploy();
    const erc721 = await (await ethers.getContractFactory("MockERC721")).deploy();
    const erc1155 = await (await ethers.getContractFactory("MockERC1155")).deploy();

    await alien.setMinter(deployer.address, true);
    await alien.batchMint(alice.address, 3); // ids 1,2,3

    return { alien, redeemer, dispatcher, erc20, erc721, erc1155, deployer, alice, bob };
  }

  // -------------------------------------------------------------------------
  // Address derivation
  // -------------------------------------------------------------------------

  describe("address derivation", () => {
    it("matches the registry's own computation", async () => {
      const { alien } = await loadFixture(deploy);

      const registry = await ethers.getContractAt("IERC6551Registry", TBA.registry);
      const expected = await registry.account(
        TBA.accountProxy,
        TBA.salt,
        network.config.chainId ?? 31337,
        await alien.getAddress(),
        1n
      );

      expect(await alien.inventoryOf(1)).to.equal(expected);
    });

    it("is knowable for an unminted token, and unchanged by mint or transfer", async () => {
      const { alien, alice, bob } = await loadFixture(deploy);

      const beforeMint = await alien.inventoryOf(99); // never minted
      expect(beforeMint).to.properAddress;

      const derived = await alien.inventoryOf(1);
      await alien.connect(alice).transferFrom(alice.address, bob.address, 1);

      // The account address is a function of (collection, tokenId) — never of who holds it.
      expect(await alien.inventoryOf(1)).to.equal(derived);
    });

    it("gives different tokens different inventories", async () => {
      const { alien } = await loadFixture(deploy);
      expect(await alien.inventoryOf(1)).to.not.equal(await alien.inventoryOf(2));
    });
  });

  // -------------------------------------------------------------------------
  // Deployment
  // -------------------------------------------------------------------------

  describe("createInventory", () => {
    it("deploys at the derived address and initialises the proxy", async () => {
      const { alien, alice } = await loadFixture(deploy);

      const derived = await alien.inventoryOf(1);
      expect(await alien.inventoryExists(1)).to.equal(false);

      await expect(alien.connect(alice).createInventory(1))
        .to.emit(alien, "InventoryDeployed")
        .withArgs(1n, derived);

      expect(await alien.inventoryExists(1)).to.equal(true);

      // Initialised means the proxy answers token() through AccountV3 with the right binding.
      const account = await ethers.getContractAt("IERC6551Account", derived);
      const [chainId, tokenContract, tokenId] = await account.token();
      expect(tokenContract).to.equal(await alien.getAddress());
      expect(tokenId).to.equal(1n);
      expect(chainId).to.equal(BigInt(network.config.chainId ?? 31337));
    });

    it("is idempotent — a second call is a no-op, not a revert", async () => {
      const { alien, alice } = await loadFixture(deploy);

      await alien.connect(alice).createInventory(1);
      // AccountProxy.initialize reverts with AlreadyInitialized if called twice; this must not.
      await expect(alien.connect(alice).createInventory(1)).to.not.be.reverted;
      await expect(alien.connect(alice).createInventory(1)).to.not.emit(alien, "InventoryDeployed");
    });

    it("is permissionless — a stranger may materialise someone else's inventory", async () => {
      const { alien, bob } = await loadFixture(deploy);
      // Authority is derived from ownerOf, so paying the gas grants the caller nothing.
      await expect(alien.connect(bob).createInventory(1)).to.not.be.reverted;
    });
  });

  // -------------------------------------------------------------------------
  // Custody
  // -------------------------------------------------------------------------

  describe("custody", () => {
    it("assets follow the Alien to its new owner", async () => {
      const { alien, erc20, alice, bob } = await loadFixture(deploy);

      const account = await alien.inventoryOf(1);
      await alien.connect(alice).createInventory(1);
      await erc20.mint(account, ethers.parseEther("100"));

      // Alice can move it out while she holds the Alien.
      const executable = await ethers.getContractAt("IERC6551Executable", account);
      const transfer = erc20.interface.encodeFunctionData("transfer", [alice.address, 1n]);
      await expect(executable.connect(alice).execute(await erc20.getAddress(), 0, transfer, 0)).to.not.be
        .reverted;

      await alien.connect(alice).transferFrom(alice.address, bob.address, 1);

      // After the sale the backpack answers to Bob, and no longer to Alice.
      await expect(executable.connect(alice).execute(await erc20.getAddress(), 0, transfer, 0)).to.be
        .reverted;
      await expect(executable.connect(bob).execute(await erc20.getAddress(), 0, transfer, 0)).to.not.be
        .reverted;

      expect(await erc20.balanceOf(account)).to.equal(ethers.parseEther("100") - 2n);
    });

    it("the collection contract itself cannot execute — this is why NemesisRedeemer exists", async () => {
      const { alien, erc20, alice } = await loadFixture(deploy);

      const account = await alien.inventoryOf(1);
      await alien.connect(alice).createInventory(1);
      await erc20.mint(account, ethers.parseEther("10"));

      const alienAddr = await alien.getAddress();
      await network.provider.send("hardhat_impersonateAccount", [alienAddr]);
      await network.provider.send("hardhat_setBalance", [alienAddr, "0x56bc75e2d63100000"]);
      const asAlien = await ethers.getSigner(alienAddr);

      const executable = await ethers.getContractAt("IERC6551Executable", account);
      const transfer = erc20.interface.encodeFunctionData("transfer", [alienAddr, 1n]);

      await expect(executable.connect(asAlien).execute(await erc20.getAddress(), 0, transfer, 0)).to.be
        .reverted;

      await network.provider.send("hardhat_stopImpersonatingAccount", [alienAddr]);
    });
  });

  // -------------------------------------------------------------------------
  // The redemption guard
  // -------------------------------------------------------------------------

  describe("redeem — emptiness guard", () => {
    it("redeems when the inventory was never created", async () => {
      const { alien, alice } = await loadFixture(deploy);
      await expect(alien.connect(alice).redeem(1, [], NO_OPTS))
        .to.emit(alien, "AlienRedeemed")
        .withArgs(1n, alice.address, 1n);
    });

    it("reverts on stranded native currency, even when nothing is declared", async () => {
      const { alien, alice } = await loadFixture(deploy);

      const account = await alien.inventoryOf(1);
      await alice.sendTransaction({ to: account, value: ethers.parseEther("1") });

      await expect(alien.connect(alice).redeem(1, [], NO_OPTS))
        .to.be.revertedWithCustomError(alien, "InventoryNotEmpty")
        .withArgs(ethers.ZeroAddress, 0n);
    });

    it("reverts on a declared ERC-20 still held", async () => {
      const { alien, erc20, alice } = await loadFixture(deploy);

      const account = await alien.inventoryOf(1);
      await alien.connect(alice).createInventory(1);
      await erc20.mint(account, 1n);

      const declared = [{ kind: ERC20, token: await erc20.getAddress(), id: 0, amount: 0 }];
      await expect(alien.connect(alice).redeem(1, declared, NO_OPTS))
        .to.be.revertedWithCustomError(alien, "InventoryNotEmpty")
        .withArgs(await erc20.getAddress(), 0n);
    });

    it("reverts on a declared ERC-721 still held", async () => {
      const { alien, erc721, alice } = await loadFixture(deploy);

      const account = await alien.inventoryOf(1);
      await alien.connect(alice).createInventory(1);
      await erc721.mint(account, 7n);

      const declared = [{ kind: ERC721, token: await erc721.getAddress(), id: 7, amount: 0 }];
      await expect(alien.connect(alice).redeem(1, declared, NO_OPTS))
        .to.be.revertedWithCustomError(alien, "InventoryNotEmpty")
        .withArgs(await erc721.getAddress(), 7n);
    });

    it("reverts on a declared ERC-1155 still held", async () => {
      const { alien, erc1155, alice } = await loadFixture(deploy);

      const account = await alien.inventoryOf(1);
      await alien.connect(alice).createInventory(1);
      await erc1155.mint(account, 5n, 3n);

      const declared = [{ kind: ERC1155, token: await erc1155.getAddress(), id: 5, amount: 0 }];
      await expect(alien.connect(alice).redeem(1, declared, NO_OPTS))
        .to.be.revertedWithCustomError(alien, "InventoryNotEmpty")
        .withArgs(await erc1155.getAddress(), 5n);
    });

    it("does not revert for an ERC-721 the inventory does not hold", async () => {
      const { alien, erc721, alice } = await loadFixture(deploy);

      await alien.connect(alice).createInventory(1);
      await erc721.mint(alice.address, 7n); // held by Alice, not the backpack

      const declared = [{ kind: ERC721, token: await erc721.getAddress(), id: 7, amount: 0 }];
      await expect(alien.connect(alice).redeem(1, declared, NO_OPTS)).to.not.be.reverted;
    });

    it("rejects a non-owner", async () => {
      const { alien, bob } = await loadFixture(deploy);
      await expect(alien.connect(bob).redeem(1, [], NO_OPTS)).to.be.revertedWithCustomError(
        alien,
        "NotAlienOwner"
      );
    });

    it("orphans the account once burned — the reason the guard exists", async () => {
      const { alien, alice } = await loadFixture(deploy);

      await alien.connect(alice).createInventory(1);
      const account = await alien.inventoryOf(1);
      await alien.connect(alice).redeem(1, [], NO_OPTS);

      // The account still has code, but its owner is now unreachable: anything sent here is lost.
      expect(await ethers.provider.getCode(account)).to.not.equal("0x");
      await expect(alien.ownerOf(1)).to.be.reverted;

      const executable = await ethers.getContractAt("IERC6551Executable", account);
      await expect(executable.connect(alice).execute(alice.address, 0, "0x", 0)).to.be.reverted;
    });
  });

  // -------------------------------------------------------------------------
  // Atomic sweep + burn
  // -------------------------------------------------------------------------

  describe("NemesisRedeemer.sweepAndRedeem", () => {
    async function withPermission() {
      const ctx = await loadFixture(deploy);
      const { alien, redeemer, alice } = ctx;

      const account = await alien.connect(alice).createInventory.staticCall(1);
      await alien.connect(alice).createInventory(1);

      // AccountV3 exposes setPermissions; the canonical IERC6551Account interface does not, so
      // attach the one method directly rather than pulling in the Tokenbound ABI.
      const permissioned = new ethers.Contract(
        account,
        ["function setPermissions(address[] callers, bool[] permissions) external"],
        alice
      );
      await permissioned.setPermissions([await redeemer.getAddress()], [true]);

      // The Redeemer burns on Alice's behalf, so it also needs ERC-721 authority over the Alien.
      await alien.connect(alice).setApprovalForAll(await redeemer.getAddress(), true);

      return { ...ctx, account };
    }

    it("moves all four asset kinds out and burns, in one transaction", async () => {
      const { alien, redeemer, erc20, erc721, erc1155, alice, account } = await withPermission();

      await erc20.mint(account, ethers.parseEther("50"));
      await erc721.mint(account, 7n);
      await erc1155.mint(account, 5n, 3n);
      await alice.sendTransaction({ to: account, value: ethers.parseEther("1") });

      const items = [
        { kind: ERC20, token: await erc20.getAddress(), id: 0, amount: 0 },
        { kind: ERC721, token: await erc721.getAddress(), id: 7, amount: 0 },
        { kind: ERC1155, token: await erc1155.getAddress(), id: 5, amount: 0 },
        { kind: NATIVE, token: ethers.ZeroAddress, id: 0, amount: 0 },
      ];

      await expect(redeemer.connect(alice).sweepAndRedeem(1, items, NO_OPTS)).to.emit(alien, "AlienRedeemed");

      expect(await erc20.balanceOf(account)).to.equal(0n);
      expect(await erc721.ownerOf(7n)).to.equal(alice.address);
      expect(await erc1155.balanceOf(account, 5n)).to.equal(0n);
      expect(await ethers.provider.getBalance(account)).to.equal(0n);

      expect(await erc20.balanceOf(alice.address)).to.equal(ethers.parseEther("50"));
      await expect(alien.ownerOf(1)).to.be.reverted;
    });

    it("reverts without a permission grant", async () => {
      const { alien, redeemer, erc20, alice } = await loadFixture(deploy);

      await alien.connect(alice).createInventory(1);
      const account = await alien.inventoryOf(1);
      await erc20.mint(account, ethers.parseEther("1"));

      const items = [{ kind: ERC20, token: await erc20.getAddress(), id: 0, amount: 0 }];
      await expect(redeemer.connect(alice).sweepAndRedeem(1, items, NO_OPTS)).to.be.reverted;
    });

    it("rejects a non-owner", async () => {
      const { redeemer, bob } = await withPermission();
      await expect(redeemer.connect(bob).sweepAndRedeem(1, [], NO_OPTS)).to.be.revertedWithCustomError(
        redeemer,
        "NotAlienOwner"
      );
    });

    it("a permission grant does not survive the Alien changing hands", async () => {
      const { alien, redeemer, erc20, alice, bob, account } = await withPermission();

      await erc20.mint(account, ethers.parseEther("5"));
      await alien.connect(alice).transferFrom(alice.address, bob.address, 1);

      // Permissions in AccountV3 are keyed by root owner, so Alice's grant is void for Bob.
      const items = [{ kind: ERC20, token: await erc20.getAddress(), id: 0, amount: 0 }];
      await expect(redeemer.connect(bob).sweepAndRedeem(1, items, NO_OPTS)).to.be.reverted;
    });
  });
});
