import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";
import { buildTraitTable, buildTree, SLOT, TraitLeaf } from "../scripts/lib/traitTable";
import { installTokenbound, TBA } from "./helpers/tokenbound";

const GEM = (n: number | bigint) => ethers.parseEther(n.toString());
const CAT = { NONE: 0, BIOLOGY: 1, WEAPONRY: 2, ORIGIN: 3, WEAKNESS: 4 };
const SUPPLY = 20;

/** 24x24 RGB, background #0B0E14, with a recognisable non-background blob. */
function makePixels(seed: number): string {
  const bytes = new Uint8Array(24 * 24 * 3);
  for (let i = 0; i < 24 * 24; i++) {
    bytes[i * 3] = 0x0b;
    bytes[i * 3 + 1] = 0x0e;
    bytes[i * 3 + 2] = 0x14;
  }
  for (let y = 8; y < 16; y++) {
    for (let x = 8; x < 16; x++) {
      const p = (y * 24 + x) * 3;
      bytes[p] = (seed * 37 + x * 5) % 256;
      bytes[p + 1] = (seed * 17 + y * 9) % 256;
      bytes[p + 2] = (seed * 91 + x * y) % 256;
    }
  }
  return ethers.hexlify(bytes);
}

async function deploy() {
  const [owner, receiver, alice, bob, operator, signer] = await ethers.getSigners();

  // The ERC-6551 stack the Aliens bind their inventories to.
  await installTokenbound();

  const validator = await (await ethers.getContractFactory("MockTransferValidator")).deploy();
  const data = await (await ethers.getContractFactory("AlienData")).deploy(owner.address);
  const nft = await (
    await ethers.getContractFactory("NemesisAlien")
  ).deploy(
    owner.address,
    SUPPLY,
    owner.address,
    500,
    await validator.getAddress(),
    TBA.registry,
    TBA.accountProxy,
    TBA.accountImpl,
    TBA.salt
  );
  const renderer = await (
    await ethers.getContractFactory("AlienRenderer")
  ).deploy(await data.getAddress(), "Nemesis");

  await nft.setAlienData(await data.getAddress());
  await nft.setRenderer(await renderer.getAddress());
  await nft.setMissionReceiver(receiver.address);
  await nft.setRedemptionPolicy(ethers.parseEther("100"), ethers.parseEther("1"));
  await nft.setMinter(owner.address, true);
  await nft.setAttestationSigner(signer.address);
  await data.setMutator(await nft.getAddress());

  const leaves = buildTraitTable(SUPPLY, "nemesis-test-seed");
  const { root, proofFor } = buildTree(leaves);
  await nft.commitTraitRoot(root);

  const find = (alienId: number, slot: number): TraitLeaf =>
    leaves.find((l) => l.alienId === alienId && l.slot === slot)!;

  return { owner, receiver, alice, bob, operator, signer, validator, data, nft, renderer, leaves, root, proofFor, find };
}

describe("NemesisAlien", () => {
  describe("minting", () => {
    it("mints a batch and assigns sequential ids from 1", async () => {
      const { nft, alice } = await deploy();
      await nft.batchMint(alice.address, 5);
      expect(await nft.totalMinted()).to.equal(5);
      expect(await nft.ownerOf(1)).to.equal(alice.address);
      expect(await nft.ownerOf(5)).to.equal(alice.address);
      await expect(nft.ownerOf(6)).to.be.reverted;
    });

    it("batch mint is sublinear in gas — the reason for ERC721A over Enumerable", async () => {
      const { nft, alice } = await deploy();
      const gasFor = async (qty: number) =>
        (await (await nft.batchMint(alice.address, qty)).wait())!.gasUsed;

      const one = await gasFor(1);
      const ten = await gasFor(10);

      // Ten in one tx must cost far less than ten separate mints.
      expect(ten).to.be.lessThan(one * 10n);
      console.log(`        gas: 1 token=${one}  10 tokens=${ten}  (${(Number(ten) / 10 / Number(one) * 100).toFixed(1)}% per-token)`);
    });

    it("rejects a batch over MAX_BATCH and past max supply", async () => {
      const { nft, alice } = await deploy();
      await expect(nft.batchMint(alice.address, 51)).to.be.revertedWithCustomError(nft, "BatchTooLarge");
      await nft.batchMint(alice.address, SUPPLY);
      await expect(nft.batchMint(alice.address, 1)).to.be.revertedWithCustomError(nft, "MaxSupplyExceeded");
    });

    it("honours one signature over a whole batch, and refuses to replay it", async () => {
      const { nft, alice, signer } = await deploy();
      const tokenIds = [101, 102, 103];
      const nonce = ethers.keccak256(ethers.toUtf8Bytes("src-tx-hash:7"));
      const expiry = (await time.latest()) + 3600;

      const inner = ethers.AbiCoder.defaultAbiCoder().encode(
        ["string", "address", "uint256", "bytes32", "address", "bytes32", "uint64"],
        ["NEMESIS_MINT_BATCH", await nft.getAddress(), 31337,
         ethers.keccak256(ethers.solidityPacked(["uint256[]"], [tokenIds])),
         alice.address, nonce, expiry]
      );
      const signature = await signer.signMessage(ethers.getBytes(ethers.keccak256(inner)));
      const att = { to: alice.address, tokenIds, nonce, expiry, signature };

      await nft.batchMintWithAttestation(att);
      expect(await nft.balanceOf(alice.address)).to.equal(3);

      await expect(nft.batchMintWithAttestation(att)).to.be.revertedWithCustomError(nft, "AttestationUsed");
    });

    it("rejects an attestation signed by the wrong key", async () => {
      const { nft, alice, bob } = await deploy();
      const tokenIds = [1];
      const nonce = ethers.keccak256(ethers.toUtf8Bytes("forged"));
      const expiry = (await time.latest()) + 3600;
      const inner = ethers.AbiCoder.defaultAbiCoder().encode(
        ["string", "address", "uint256", "bytes32", "address", "bytes32", "uint64"],
        ["NEMESIS_MINT_BATCH", await nft.getAddress(), 31337,
         ethers.keccak256(ethers.solidityPacked(["uint256[]"], [tokenIds])),
         alice.address, nonce, expiry]
      );
      const signature = await bob.signMessage(ethers.getBytes(ethers.keccak256(inner)));
      await expect(
        nft.batchMintWithAttestation({ to: alice.address, tokenIds, nonce, expiry, signature })
      ).to.be.revertedWithCustomError(nft, "BadSignature");
    });
  });

  describe("reactor", () => {
    it("credits energy at 1,000 GEM per point and fires each milestone exactly once", async () => {
      const { nft, receiver, alice } = await deploy();
      await nft.batchMint(alice.address, 1);
      const n = nft.connect(receiver);

      await n.creditBurn(1, CAT.BIOLOGY, GEM(50_000));
      expect(await nft.energy(1)).to.equal(50);
      expect(await nft.stage(1)).to.equal(0);

      await expect(n.creditBurn(1, CAT.BIOLOGY, GEM(50_000))).to.emit(nft, "AlienAwakened");
      expect(await nft.energy(1)).to.equal(100);
      expect(await nft.stage(1)).to.equal(1);

      // Crossing the same line again must stay silent.
      await expect(n.creditBurn(1, CAT.BIOLOGY, GEM(1_000))).to.not.emit(nft, "AlienAwakened");

      await expect(n.creditBurn(1, CAT.BIOLOGY, GEM(899_000))).to.emit(nft, "AlienEvolved");
      expect(await nft.stage(1)).to.equal(2);
    });

    it("unlocks a category only at 100,000 GEM, and only that category", async () => {
      const { nft, receiver, alice } = await deploy();
      await nft.batchMint(alice.address, 1);
      const n = nft.connect(receiver);

      await n.creditBurn(1, CAT.BIOLOGY, GEM(99_999));
      expect(await nft.categoryUnlocked(1, CAT.BIOLOGY)).to.equal(false);

      await expect(n.creditBurn(1, CAT.BIOLOGY, GEM(1)))
        .to.emit(nft, "CategoryUnlocked").withArgs(1, CAT.BIOLOGY);

      expect(await nft.categoryUnlocked(1, CAT.BIOLOGY)).to.equal(true);
      expect(await nft.categoryUnlocked(1, CAT.ORIGIN)).to.equal(false);
    });

    it("emits MetadataUpdate so explorers re-read a mutated token", async () => {
      const { nft, receiver, alice } = await deploy();
      await nft.batchMint(alice.address, 1);
      await expect(nft.connect(receiver).creditBurn(1, CAT.BIOLOGY, GEM(1_000)))
        .to.emit(nft, "MetadataUpdate").withArgs(1);
    });

    it("refuses reactor credit from anyone but the mission receiver", async () => {
      const { nft, alice } = await deploy();
      await nft.batchMint(alice.address, 1);
      await expect(nft.connect(alice).creditBurn(1, CAT.BIOLOGY, GEM(1_000)))
        .to.be.revertedWithCustomError(nft, "OnlyMissionReceiver");
    });
  });

  describe("sealed trait reveals", () => {
    async function unlocked() {
      const ctx = await deploy();
      await ctx.nft.batchMint(ctx.alice.address, 1);
      await ctx.data.storePixelData(1, makePixels(1));
      await ctx.nft.connect(ctx.receiver).creditBurn(1, CAT.BIOLOGY, GEM(100_000));
      return ctx;
    }

    it("reveals a trait that proves against the committed root", async () => {
      const { nft, data, receiver, find, proofFor } = await unlocked();
      const leaf = find(1, SLOT.Species);

      await nft.connect(receiver).revealTrait(1, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf));

      expect(await data.slotState(1, SLOT.Species)).to.equal(1); // Revealed
      expect(await data.slotValue(1, SLOT.Species)).to.equal(leaf.value);
    });

    it("rejects a value that was not in the sealed table", async () => {
      const { nft, receiver, find, proofFor } = await unlocked();
      const leaf = find(1, SLOT.Species);
      await expect(
        nft.connect(receiver).revealTrait(1, SLOT.Species, "Fabricated", leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(nft, "InvalidProof");
    });

    it("rejects a valid trait proven against the wrong Alien", async () => {
      const { nft, receiver, find, proofFor } = await unlocked();
      const other = find(2, SLOT.Species);
      await expect(
        nft.connect(receiver).revealTrait(1, SLOT.Species, other.value, other.salt, proofFor(other))
      ).to.be.revertedWithCustomError(nft, "InvalidProof");
    });

    it("blocks a reveal while its category is still locked", async () => {
      const { nft, receiver, find, proofFor, data, alice } = await deploy();
      await nft.batchMint(alice.address, 1);
      await data.storePixelData(1, makePixels(1));
      const leaf = find(1, SLOT.Species); // BIOLOGY, not yet funded
      await expect(
        nft.connect(receiver).revealTrait(1, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(nft, "CategoryLocked");
    });

    it("Breach exposes a trait without the category gate, and it lapses on its own", async () => {
      const { nft, data, receiver, find, proofFor, alice } = await deploy();
      await nft.batchMint(alice.address, 1);
      await data.storePixelData(1, makePixels(1));

      const leaf = find(1, SLOT.Weakness); // WEAKNESS category never funded
      const until = (await time.latest()) + 7 * 24 * 3600;
      await nft.connect(receiver).exposeTrait(1, SLOT.Weakness, leaf.value, leaf.salt, proofFor(leaf), until);

      expect(await data.slotState(1, SLOT.Weakness)).to.equal(2); // Exposed
      expect(await data.slotValue(1, SLOT.Weakness)).to.equal(leaf.value);

      await time.increaseTo(until + 1);
      expect(await data.slotState(1, SLOT.Weakness)).to.equal(0); // back to Sealed
      expect(await data.slotValue(1, SLOT.Weakness)).to.equal("");
    });

    it("never writes the derived Energy slot, at either layer", async () => {
      const { nft, data, receiver, owner } = await unlocked();

      // Through the NFT: Energy is absent from the sealed table, so no proof can exist.
      await expect(
        nft.connect(receiver).revealTrait(1, SLOT.Energy, "999", ethers.ZeroHash, [])
      ).to.be.revertedWithCustomError(nft, "InvalidProof");

      // And AlienData refuses it outright even from a mutator that tried anyway.
      await data.setMutator(owner.address);
      await expect(
        data.revealTrait(1, SLOT.Energy, "999")
      ).to.be.revertedWithCustomError(data, "EnergySlotIsDerived");
      await expect(
        data.revealTrait(1, 99, "out-of-range")
      ).to.be.revertedWithCustomError(data, "BadSlot");
    });

    it("Mutation rerolls a revealed trait but refuses an unseen one", async () => {
      const { nft, data, receiver, find, proofFor } = await unlocked();
      const species = find(1, SLOT.Species);
      const intel = find(1, SLOT.Intelligence);

      await expect(
        nft.connect(receiver).rerollTrait(1, SLOT.Intelligence, intel.value, intel.salt, proofFor(intel))
      ).to.be.revertedWithCustomError(data, "SlotNotRevealed");

      await nft.connect(receiver).revealTrait(1, SLOT.Species, species.value, species.salt, proofFor(species));
      await nft.connect(receiver).rerollTrait(1, SLOT.Species, species.value, species.salt, proofFor(species));
      expect(await data.slotValue(1, SLOT.Species)).to.equal(species.value);
    });
  });

  describe("tokenURI", () => {
    it("returns base64 JSON with an inline SVG and only the revealed traits", async () => {
      const { nft, data, receiver, alice, find, proofFor } = await deploy();
      await nft.batchMint(alice.address, 1);
      await data.storePixelData(1, makePixels(1));
      await nft.connect(receiver).creditBurn(1, CAT.BIOLOGY, GEM(100_000));

      const before = JSON.parse(
        Buffer.from((await nft.tokenURI(1)).split(",")[1], "base64").toString()
      );
      expect(before.name).to.equal("Nemesis #1");
      // Only the derived pair before any reveal.
      expect(before.attributes.map((a: any) => a.trait_type).sort()).to.deep.equal(["Energy", "Status"]);
      expect(before.attributes.find((a: any) => a.trait_type === "Energy").value).to.equal("100");
      expect(before.attributes.find((a: any) => a.trait_type === "Status").value).to.equal("Awakened");

      const svg = Buffer.from(before.image.split(",")[1], "base64").toString();
      expect(svg.startsWith("<svg")).to.equal(true);
      expect(svg.endsWith("</svg>")).to.equal(true);
      // 8x8 painted blob + background + the Awakened aura.
      expect((svg.match(/<rect/g) || []).length).to.equal(64 + 1 + 1);

      const leaf = find(1, SLOT.Species);
      await nft.connect(receiver).revealTrait(1, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf));

      const after = JSON.parse(
        Buffer.from((await nft.tokenURI(1)).split(",")[1], "base64").toString()
      );
      expect(after.attributes.find((a: any) => a.trait_type === "Species").value).to.equal(leaf.value);
    });

    it("reverts for a token that does not exist", async () => {
      const { nft } = await deploy();
      await expect(nft.tokenURI(1)).to.be.revertedWithCustomError(nft, "URIQueryForNonexistentToken");
    });
  });

  describe("royalty enforcement", () => {
    it("reports ERC-2981 and advertises its validator", async () => {
      const { nft, validator, owner } = await deploy();
      const [receiverAddr, amount] = await nft.royaltyInfo(1, GEM(100));
      expect(receiverAddr).to.equal(owner.address);
      expect(amount).to.equal(GEM(5)); // 500 bps
      expect(await nft.getTransferValidator()).to.equal(await validator.getAddress());
      expect(await nft.supportsInterface("0x2a55205a")).to.equal(true); // ERC-2981
      expect(await nft.supportsInterface("0x49064906")).to.equal(true); // ERC-4906
    });

    it("lets an owner move their own token but blocks an unapproved operator", async () => {
      const { nft, alice, bob, operator } = await deploy();
      await nft.batchMint(alice.address, 1);

      await nft.connect(alice).transferFrom(alice.address, bob.address, 1);
      expect(await nft.ownerOf(1)).to.equal(bob.address);

      await nft.connect(bob).setApprovalForAll(operator.address, true);
      await expect(
        nft.connect(operator).transferFrom(bob.address, alice.address, 1)
      ).to.be.revertedWithCustomError({ interface: (await ethers.getContractFactory("MockTransferValidator")).interface }, "OperatorNotAllowed");
    });

    it("allows an allowlisted operator — the exact switch an AMM pool needs", async () => {
      const { nft, validator, alice, bob, operator } = await deploy();
      await nft.batchMint(alice.address, 1);
      await nft.connect(alice).setApprovalForAll(operator.address, true);
      await validator.setAllowedOperator(operator.address, true);

      await nft.connect(operator).transferFrom(alice.address, bob.address, 1);
      expect(await nft.ownerOf(1)).to.equal(bob.address);
    });

    it("never routes mints through the validator", async () => {
      const { nft, validator, alice } = await deploy();
      await validator.setBlockAll(true);
      await nft.batchMint(alice.address, 3); // must still succeed
      expect(await nft.balanceOf(alice.address)).to.equal(3);
    });
  });

  describe("module sealing", () => {
    it("swaps the renderer until sealed, then never again", async () => {
      const { nft, data, owner } = await deploy();
      const next = await (await ethers.getContractFactory("AlienRenderer")).deploy(await data.getAddress(), "Nemesis");

      await nft.setRenderer(await next.getAddress());
      expect(await nft.renderer()).to.equal(await next.getAddress());

      await nft.sealRenderer();
      await expect(nft.setRenderer(await next.getAddress()))
        .to.be.revertedWithCustomError(nft, "AlreadySealed");
    });

    it("freezes the trait root once sealed", async () => {
      const { nft } = await deploy();
      await nft.sealTraitRoot();
      await expect(nft.commitTraitRoot(ethers.ZeroHash))
        .to.be.revertedWithCustomError(nft, "AlreadySealed");
    });
  });
});

describe("batch mint gas ladder", () => {
  it("records per-token cost at 1 / 10 / 50", async () => {
    const [owner, , alice] = await ethers.getSigners();
    const validator = await (await ethers.getContractFactory("MockTransferValidator")).deploy();
    const rows: string[] = [];
    for (const qty of [1, 10, 50]) {
      const nft = await (
        await ethers.getContractFactory("NemesisAlien")
      ).deploy(
        owner.address,
        100,
        owner.address,
        500,
        await validator.getAddress(),
        TBA.registry,
        TBA.accountProxy,
        TBA.accountImpl,
        TBA.salt
      );
      await nft.setMinter(owner.address, true);
      const gas = (await (await nft.batchMint(alice.address, qty)).wait())!.gasUsed;
      rows.push(`qty=${String(qty).padStart(2)}  total=${String(gas).padStart(7)}  per-token=${String(gas / BigInt(qty)).padStart(6)}`);
    }
    rows.forEach((r) => console.log("        " + r));
  });
});
