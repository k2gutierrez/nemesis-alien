import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";
import { buildTraitTable, buildTree, SLOT, TraitLeaf } from "../scripts/lib/traitTable";
import { installTokenbound, TBA } from "./helpers/tokenbound";

const GEM = (n: number | bigint) => ethers.parseEther(n.toString());
const SUPPLY = 20;

const APECHAIN_EID = 30312;
const ROBINHOOD_EID = 30416;

const ACT = { IDENTIFY: 1, EXTRACT_DNA: 2, BREACH: 3, FIRST_CONTACT: 4, MUTATION: 5, FEED: 6 };
const CAT = { NONE: 0, BIOLOGY: 1, WEAPONRY: 2, ORIGIN: 3, WEAKNESS: 4 };
const TIMING = { PRE_ASK: 0, POST_SOLVE: 1 };

/** Enough GEM to open every category gate and clear the Evolved rung. */
const UNLOCK = GEM(100_000);

const MISSION_ORDER =
  "tuple(uint8 schemaVersion,uint8 activationId,uint256 alienId,uint256 protagonistId,address burner,uint256 amount," +
  "uint8 categoryId,uint8 slot,uint8 timing,uint256 randomness,uint64 srcNonce)";
const REDEMPTION_ORDER =
  "tuple(uint8 schemaVersion,uint256 redemptionAmount,uint256 alienId,address redeemer,uint64 srcNonce)";

interface OrderFields {
  activationId: number;
  alienId: number;
  protagonistId?: number;
  burner: string;
  amount?: bigint;
  categoryId?: number;
  slot?: number;
  timing?: number;
  randomness?: bigint;
  srcNonce?: number;
}

function encodeMission(o: OrderFields): string {
  return ethers.AbiCoder.defaultAbiCoder().encode(
    [MISSION_ORDER],
    [
      {
        schemaVersion: 1,
        activationId: o.activationId,
        alienId: o.alienId,
        protagonistId: o.protagonistId ?? 1,
        burner: o.burner,
        amount: o.amount ?? UNLOCK,
        categoryId: o.categoryId ?? CAT.BIOLOGY,
        slot: o.slot ?? SLOT.Energy, // Energy is the "no slot committed" sentinel
        timing: o.timing ?? TIMING.PRE_ASK,
        randomness: o.randomness ?? 0n,
        srcNonce: o.srcNonce ?? 1,
      },
    ]
  );
}

async function deploy() {
  const [owner, alice, bob, grafter, apePeer] = await ethers.getSigners();

  await installTokenbound();

  const endpoint = await (await ethers.getContractFactory("MockLZEndpoint")).deploy();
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

  const receiver = await (
    await ethers.getContractFactory("MissionReceiver")
  ).deploy(await endpoint.getAddress(), owner.address, await nft.getAddress(), APECHAIN_EID);

  await nft.setAlienData(await data.getAddress());
  await nft.setRenderer(await renderer.getAddress());
  await nft.setMissionReceiver(await receiver.getAddress());
  await nft.setRedemptionPolicy(ethers.parseEther("100"), ethers.parseEther("1"));
  await nft.setRedemptionDispatcher(await receiver.getAddress());
  await nft.setMinter(owner.address, true);
  await data.setMutator(await nft.getAddress());

  await receiver.setApechainPeer(apePeer.address);
  await receiver.setGrafter(grafter.address);

  const leaves = buildTraitTable(SUPPLY, "nemesis-test-seed");
  const { root, proofFor } = buildTree(leaves);
  await nft.commitTraitRoot(root);

  await nft.batchMint(alice.address, 5);

  const find = (alienId: number, slot: number): TraitLeaf =>
    leaves.find((l) => l.alienId === alienId && l.slot === slot)!;

  let guidSeq = 0;
  /** Push a MissionOrder through the endpoint exactly as LayerZero would. */
  async function deliver(o: OrderFields, guid?: string) {
    const g = guid ?? ethers.zeroPadValue(ethers.toBeHex(++guidSeq), 32);
    const tx = await endpoint.deliver(
      await receiver.getAddress(),
      APECHAIN_EID,
      apePeer.address,
      guidSeq,
      g,
      encodeMission(o)
    );
    return { guid: g, tx };
  }

  return {
    owner, alice, bob, grafter, apePeer,
    endpoint, validator, data, nft, renderer, receiver,
    leaves, root, proofFor, find, deliver,
  };
}

describe("MissionReceiver", () => {
  // -------------------------------------------------------------------
  describe("inbound authentication", () => {
    it("accepts a mission from the registered ApeChain peer", async () => {
      const { alice, nft, deliver } = await deploy();
      await deliver({ activationId: ACT.FEED, alienId: 1, burner: alice.address, amount: GEM(5_000) });
      expect(await nft.totalBurned(1)).to.equal(GEM(5_000));
    });

    it("rejects a message the endpoint did not deliver", async () => {
      const { alice, receiver, apePeer } = await deploy();
      await expect(
        receiver.connect(alice).lzReceive(
          { srcEid: APECHAIN_EID, sender: ethers.zeroPadValue(apePeer.address, 32), nonce: 1 },
          ethers.id("g"),
          encodeMission({ activationId: ACT.FEED, alienId: 1, burner: alice.address }),
          alice.address,
          "0x"
        )
      ).to.be.revertedWithCustomError(receiver, "OnlyEndpoint");
    });

    it("rejects a sender that is not the registered peer", async () => {
      const { alice, bob, receiver, endpoint } = await deploy();
      await expect(
        endpoint.deliver(
          await receiver.getAddress(),
          APECHAIN_EID,
          bob.address,
          1,
          ethers.id("g"),
          encodeMission({ activationId: ACT.FEED, alienId: 1, burner: alice.address })
        )
      ).to.be.revertedWithCustomError(receiver, "OnlyPeer");
    });

    it("rejects a peer registered on some other eid", async () => {
      const { alice, bob, receiver, endpoint } = await deploy();
      // A second lane, wired by mistake. `peers` alone would accept it; APECHAIN_EID does not.
      await receiver.setPeer(ROBINHOOD_EID, ethers.zeroPadValue(bob.address, 32));
      await expect(
        endpoint.deliver(
          await receiver.getAddress(),
          ROBINHOOD_EID,
          bob.address,
          1,
          ethers.id("g"),
          encodeMission({ activationId: ACT.FEED, alienId: 1, burner: alice.address })
        )
      ).to.be.revertedWithCustomError(receiver, "UnexpectedSource");
    });
  });

  // -------------------------------------------------------------------
  describe("energy is credited before anything else can go wrong", () => {
    it("credits the reactor and unlocks the category", async () => {
      const { alice, nft, deliver } = await deploy();
      await deliver({ activationId: ACT.FEED, alienId: 1, burner: alice.address, amount: UNLOCK });

      expect(await nft.totalBurned(1)).to.equal(UNLOCK);
      expect(await nft.energy(1)).to.equal(100);
      expect(await nft.categoryUnlocked(1, CAT.BIOLOGY)).to.equal(true);
    });

    it("credits an unknown activation id instead of reverting — the GEM is already gone", async () => {
      const { alice, nft, receiver, deliver } = await deploy();
      const { tx } = await deliver({ activationId: 99, alienId: 1, burner: alice.address, amount: GEM(2_000) });

      await expect(tx).to.emit(receiver, "UnknownActivation");
      expect(await nft.totalBurned(1)).to.equal(GEM(2_000));
    });

    it("stays retryable when the Alien has not been wired to this receiver yet", async () => {
      const { alice, nft, owner, deliver } = await deploy();
      // Misconfiguration, not a business failure: it must revert so LayerZero can re-execute.
      await nft.connect(owner).setMissionReceiver(ethers.ZeroAddress);
      await expect(
        deliver({ activationId: ACT.FEED, alienId: 1, burner: alice.address })
      ).to.be.revertedWithCustomError(nft, "OnlyMissionReceiver");
    });

    it("opens no activation for a Feed", async () => {
      const { alice, receiver, deliver } = await deploy();
      const { guid } = await deliver({ activationId: ACT.FEED, alienId: 1, burner: alice.address });
      expect((await receiver.activations(guid)).status).to.equal(0); // None
    });
  });

  // -------------------------------------------------------------------
  describe("First Contact", () => {
    it("bonds the Alien to the burner at receipt, with nothing left to settle", async () => {
      const { alice, receiver, deliver } = await deploy();
      const { tx, guid } = await deliver({
        activationId: ACT.FIRST_CONTACT,
        alienId: 3,
        burner: alice.address,
        amount: GEM(10_000),
      });

      await expect(tx).to.emit(receiver, "AlienBonded").withArgs(3, alice.address);
      expect(await receiver.bondedTo(3)).to.equal(alice.address);
      expect((await receiver.activations(guid)).status).to.equal(0);
    });
  });

  // -------------------------------------------------------------------
  describe("Identify — PreAsk", () => {
    it("fixes the committed slot and lets anyone settle it", async () => {
      const { alice, bob, nft, data, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      const a = await receiver.activations(guid);
      expect(a.status).to.equal(1); // Pending
      expect(a.slot).to.equal(SLOT.Species);

      // bob is a stranger; a bad proof would only cost him gas, so settlement is open.
      await expect(
        receiver.connect(bob).settleIdentify(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf))
      )
        .to.emit(receiver, "ActivationSettled")
        .withArgs(guid, 1, ACT.IDENTIFY, SLOT.Species);

      expect(await data.slotState(1, SLOT.Species)).to.equal(1); // Revealed
      expect(await data.slotValue(1, SLOT.Species)).to.equal(leaf.value);
      expect(await nft.energy(1)).to.equal(100);
    });

    it("will not let a settler retarget a committed slot", async () => {
      const { alice, receiver, deliver, find, proofFor } = await deploy();
      const other = find(1, SLOT.Mutation);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      await expect(
        receiver.settleIdentify(guid, SLOT.Mutation, other.value, other.salt, proofFor(other))
      ).to.be.revertedWithCustomError(receiver, "SlotIsFixed");
    });

    it("draws the slot from vRNG when the order committed none", async () => {
      const { alice, data, receiver, deliver, find, proofFor } = await deploy();

      // BIOLOGY = [Species, Mutation, Intelligence]; randomness 1 selects index 1.
      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Energy,
        timing: TIMING.PRE_ASK,
        randomness: 1n,
      });

      expect((await receiver.activations(guid)).slot).to.equal(SLOT.Mutation);

      const leaf = find(1, SLOT.Mutation);
      await receiver.settleIdentify(guid, SLOT.Mutation, leaf.value, leaf.salt, proofFor(leaf));
      expect(await data.slotValue(1, SLOT.Mutation)).to.equal(leaf.value);
    });

    it("treats a slot outside its own burn category as no commitment", async () => {
      const { alice, receiver, deliver } = await deploy();
      // Armor is WEAPONRY, but the burn was into BIOLOGY. Neither retarget nor revert: unresolve.
      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Armor,
        timing: TIMING.PRE_ASK,
        randomness: 0n,
      });
      expect((await receiver.activations(guid)).slot).to.equal(SLOT.Species); // BIOLOGY[0]
    });

    it("rejects a proof that does not match the sealed root", async () => {
      const { alice, receiver, nft, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      await expect(
        receiver.settleIdentify(guid, SLOT.Species, "Progenitor", leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(nft, "InvalidProof");
    });

    it("leaves the activation pending after a failed settle, so it can be retried", async () => {
      const { alice, receiver, data, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      await expect(receiver.settleIdentify(guid, SLOT.Species, "Wrong", leaf.salt, proofFor(leaf))).to.be
        .reverted;
      expect((await receiver.activations(guid)).status).to.equal(1); // still Pending

      await receiver.settleIdentify(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf));
      expect(await data.slotValue(1, SLOT.Species)).to.equal(leaf.value);
    });

    it("cannot be settled twice", async () => {
      const { alice, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      await receiver.settleIdentify(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf));
      await expect(
        receiver.settleIdentify(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(receiver, "NotPending");
    });

    it("refuses to settle one activation as another kind", async () => {
      const { alice, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      await expect(
        receiver.settleBreach(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(receiver, "WrongActivation");
    });

    it("still refuses a reveal whose category never unlocked", async () => {
      const { alice, receiver, nft, deliver, find, proofFor } = await deploy();
      const leaf = find(2, SLOT.Species);

      // One tenth of the threshold: energy accrues, the gate stays shut.
      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 2,
        burner: alice.address,
        amount: GEM(10_000),
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        timing: TIMING.PRE_ASK,
      });

      await expect(
        receiver.settleIdentify(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(nft, "CategoryLocked");
    });
  });

  // -------------------------------------------------------------------
  describe("Identify — PostSolve", () => {
    it("leaves the slot unresolved and lets the burner choose after seeing the roll", async () => {
      const { alice, data, receiver, deliver, find, proofFor } = await deploy();

      const { guid, tx } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        timing: TIMING.POST_SOLVE,
        randomness: 12345n,
      });

      // The roll is public before the choice is made — that is what makes it tactical.
      await expect(tx)
        .to.emit(receiver, "ActivationOpened")
        .withArgs(guid, 1, ACT.IDENTIFY, alice.address, SLOT.Energy, TIMING.POST_SOLVE, 12345n);

      const leaf = find(1, SLOT.Intelligence);
      await receiver
        .connect(alice)
        .settleIdentify(guid, SLOT.Intelligence, leaf.value, leaf.salt, proofFor(leaf));

      expect(await data.slotValue(1, SLOT.Intelligence)).to.equal(leaf.value);
    });

    it("gives the tactical choice to the burner alone", async () => {
      const { alice, bob, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        timing: TIMING.POST_SOLVE,
      });

      await expect(
        receiver.connect(bob).settleIdentify(guid, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(receiver, "OnlyBurnerMayChoose");
    });

    it("confines the choice to the category the burn paid into", async () => {
      const { alice, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Armor); // WEAPONRY

      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        timing: TIMING.POST_SOLVE,
      });

      await expect(
        receiver.connect(alice).settleIdentify(guid, SLOT.Armor, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(receiver, "SlotOutsideCategory");
    });

    it("never lets Energy be chosen — it is derived, not revealed", async () => {
      const { alice, receiver, deliver } = await deploy();
      const { guid } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        timing: TIMING.POST_SOLVE,
      });

      await expect(
        receiver.connect(alice).settleIdentify(guid, SLOT.Energy, "x", ethers.ZeroHash, [])
      ).to.be.revertedWithCustomError(receiver, "SlotOutsideCategory");
    });
  });

  // -------------------------------------------------------------------
  describe("Breach", () => {
    it("exposes a trait for the breach window, bypassing the category gate", async () => {
      const { alice, data, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(4, SLOT.Weakness);

      // Nothing near the unlock threshold, and a WEAKNESS slot from a BIOLOGY-less burn.
      const { guid } = await deliver({
        activationId: ACT.BREACH,
        alienId: 4,
        burner: alice.address,
        amount: GEM(2_500),
        categoryId: CAT.WEAKNESS,
        slot: SLOT.Weakness,
        timing: TIMING.PRE_ASK,
      });

      expect(await (await ethers.getContractAt("NemesisAlien", await data.mutator())).categoryUnlocked(4, CAT.WEAKNESS))
        .to.equal(false);

      await receiver.settleBreach(guid, SLOT.Weakness, leaf.value, leaf.salt, proofFor(leaf));
      expect(await data.slotState(4, SLOT.Weakness)).to.equal(2); // Exposed
      expect(await data.slotValue(4, SLOT.Weakness)).to.equal(leaf.value);
    });

    it("lapses back to Sealed after seven days", async () => {
      const { alice, data, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(4, SLOT.Weakness);

      const { guid } = await deliver({
        activationId: ACT.BREACH,
        alienId: 4,
        burner: alice.address,
        amount: GEM(2_500),
        categoryId: CAT.WEAKNESS,
        slot: SLOT.Weakness,
        timing: TIMING.PRE_ASK,
      });
      await receiver.settleBreach(guid, SLOT.Weakness, leaf.value, leaf.salt, proofFor(leaf));

      await time.increase(7 * 24 * 60 * 60 + 1);
      expect(await data.slotState(4, SLOT.Weakness)).to.equal(0); // Sealed
      expect(await data.slotValue(4, SLOT.Weakness)).to.equal("");
    });
  });

  // -------------------------------------------------------------------
  describe("Mutation", () => {
    /**
     * NOTE: the sealed table holds exactly one leaf per (alienId, slot), and
     * NemesisAlien._verifyTrait binds alienId into the leaf. So a reroll can only ever re-prove
     * the value the slot already holds — ACT_MUTATION cannot currently change anything. These
     * two tests pin that behaviour rather than pretending otherwise; see the settleMutation
     * doc comment for what would have to change.
     */
    it("routes a reroll through to the Alien and re-proves the sealed leaf", async () => {
      const { alice, data, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Species);

      const { guid: g1 } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
      });
      await receiver.settleIdentify(g1, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf));

      const { guid: g2 } = await deliver({
        activationId: ACT.MUTATION,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        srcNonce: 2,
      });

      await expect(receiver.settleMutation(g2, SLOT.Species, leaf.value, leaf.salt, proofFor(leaf)))
        .to.emit(data, "TraitRerolled")
        .withArgs(1, SLOT.Species, leaf.value, leaf.value);
    });

    it("cannot reroll to another Alien's value — the merkle leaf binds alienId", async () => {
      const { alice, nft, receiver, deliver, find, proofFor } = await deploy();

      const own = find(1, SLOT.Species);
      const { guid: g1 } = await deliver({
        activationId: ACT.IDENTIFY,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
      });
      await receiver.settleIdentify(g1, SLOT.Species, own.value, own.salt, proofFor(own));

      const other = find(7, SLOT.Species);
      const { guid: g2 } = await deliver({
        activationId: ACT.MUTATION,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Species,
        srcNonce: 2,
      });

      await expect(
        receiver.settleMutation(g2, SLOT.Species, other.value, other.salt, proofFor(other))
      ).to.be.revertedWithCustomError(nft, "InvalidProof");
    });

    it("cannot reroll a slot nobody has ever seen", async () => {
      const { alice, data, receiver, deliver, find, proofFor } = await deploy();
      const leaf = find(1, SLOT.Mutation);

      const { guid } = await deliver({
        activationId: ACT.MUTATION,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.BIOLOGY,
        slot: SLOT.Mutation,
      });

      await expect(
        receiver.settleMutation(guid, SLOT.Mutation, leaf.value, leaf.salt, proofFor(leaf))
      ).to.be.revertedWithCustomError(data, "SlotNotRevealed");
    });
  });

  // -------------------------------------------------------------------
  describe("Extract DNA", () => {
    it("grafts an authored trait", async () => {
      const { alice, grafter, data, receiver, deliver } = await deploy();
      const { guid } = await deliver({
        activationId: ACT.EXTRACT_DNA,
        alienId: 1,
        burner: alice.address,
        amount: GEM(750),
        categoryId: CAT.NONE,
      });

      await expect(receiver.connect(grafter).settleExtraction(guid, "Symbiote", "Kindred"))
        .to.emit(data, "TraitGrafted")
        .withArgs(1, "Symbiote", "Kindred");

      const grafts = await data.graftedTraits(1);
      expect(grafts.length).to.equal(1);
      expect(grafts[0].value).to.equal("Kindred");
    });

    it("is the one settlement that is not permissionless", async () => {
      const { alice, receiver, deliver } = await deploy();
      const { guid } = await deliver({
        activationId: ACT.EXTRACT_DNA,
        alienId: 1,
        burner: alice.address,
        categoryId: CAT.NONE,
      });

      // Otherwise anyone could write arbitrary strings onto someone else's Alien.
      await expect(
        receiver.connect(alice).settleExtraction(guid, "Slur", "Anything")
      ).to.be.revertedWithCustomError(receiver, "OnlyGrafter");
    });
  });

  // -------------------------------------------------------------------
  describe("outbound redemption", () => {
    const OPTIONS = "0x0003010011010000000000000000000000000000ea60";

    it("quotes, then carries a burned Alien's order to ApeChain", async () => {
      const { alice, nft, receiver, endpoint } = await deploy();

      const fee = await receiver.quoteRedemption({ schemaVersion: 1, redemptionAmount: 0, alienId: 1, redeemer: alice.address, srcNonce: 1 }, OPTIONS);
      expect(fee).to.equal(ethers.parseEther("0.01"));

      await expect(nft.connect(alice).redeem(1, [], OPTIONS, { value: fee }))
        .to.emit(receiver, "RedemptionDispatched");

      expect(await endpoint.sentCount()).to.equal(1);
      const sent = await endpoint.lastSent();
      expect(sent.dstEid).to.equal(APECHAIN_EID);

      const [decoded] = ethers.AbiCoder.defaultAbiCoder().decode([REDEMPTION_ORDER], sent.message);
      expect(decoded.alienId).to.equal(1n);
      expect(decoded.redeemer).to.equal(alice.address);
      expect(decoded.srcNonce).to.equal(1n);

      await expect(nft.ownerOf(1)).to.be.reverted;
    });

    it("refunds the surplus of an over-quoted redemption to the redeemer", async () => {
      const { alice, nft, endpoint } = await deploy();
      const fee = ethers.parseEther("0.01");

      const tx = await nft.connect(alice).redeem(2, [], OPTIONS, { value: fee * 3n });
      const rc = (await tx.wait())!;

      const sent = await endpoint.lastSent();
      expect(sent.refundAddress).to.equal(alice.address);
      // The endpoint kept only the quoted fee.
      expect(await ethers.provider.getBalance(await endpoint.getAddress())).to.equal(fee);
      rc; // gas accounting is not what this asserts
    });

    it("accepts redemption orders from the collection alone", async () => {
      const { alice, receiver } = await deploy();
      await expect(
        receiver.connect(alice).dispatchRedemption({ schemaVersion: 1, redemptionAmount: 0, alienId: 1, redeemer: alice.address, srcNonce: 1 }, OPTIONS)
      ).to.be.revertedWithCustomError(receiver, "OnlyAlien");
    });
  });

  // -------------------------------------------------------------------
  describe("admin", () => {
    it("hands ownership over in two steps", async () => {
      const { owner, bob, receiver } = await deploy();
      await receiver.connect(owner).transferOwnership(bob.address);
      expect(await receiver.owner()).to.equal(owner.address); // not yet
      expect(await receiver.pendingOwner()).to.equal(bob.address);

      await receiver.connect(bob).acceptOwnership();
      expect(await receiver.owner()).to.equal(bob.address);
    });

    it("keeps peers and the grafter behind the owner", async () => {
      const { alice, bob, receiver } = await deploy();
      await expect(receiver.connect(alice).setGrafter(bob.address)).to.be.revertedWithCustomError(
        receiver,
        "OwnableUnauthorizedAccount"
      );
      await expect(receiver.connect(alice).setApechainPeer(bob.address)).to.be.revertedWithCustomError(
        receiver,
        "OwnableUnauthorizedAccount"
      );
    });
  });
});
