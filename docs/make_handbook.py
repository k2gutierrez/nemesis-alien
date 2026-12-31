# -*- coding: utf-8 -*-
import re, html
from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.lib import colors
from reportlab.lib.styles import ParagraphStyle
from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle, Preformatted, PageBreak

import os
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "AI-FRONTEND-HANDBOOK.pdf")

DARK = colors.HexColor("#1F3864")
GREY = colors.HexColor("#5A5A5A")
CODEBG = colors.HexColor("#F2F3F5")
HDRBG = colors.HexColor("#E8EDF3")

ss = {
    "title": ParagraphStyle("title", fontName="Helvetica-Bold", fontSize=22, leading=27, textColor=DARK),
    "sub": ParagraphStyle("sub", fontName="Helvetica", fontSize=11, leading=15, textColor=GREY),
    "h1": ParagraphStyle("h1", fontName="Helvetica-Bold", fontSize=15, leading=19, textColor=DARK, spaceBefore=14, spaceAfter=6),
    "h2": ParagraphStyle("h2", fontName="Helvetica-Bold", fontSize=11.5, leading=15, textColor=DARK, spaceBefore=9, spaceAfter=3),
    "body": ParagraphStyle("body", fontName="Helvetica", fontSize=9.3, leading=12.5, spaceAfter=4),
    "bullet": ParagraphStyle("bullet", fontName="Helvetica", fontSize=9.3, leading=12.3, leftIndent=11, bulletIndent=2, spaceAfter=2),
    "code": ParagraphStyle("code", fontName="Courier", fontSize=7.6, leading=9.6, backColor=CODEBG, borderPadding=3, spaceAfter=5, spaceBefore=2),
    "note": ParagraphStyle("note", fontName="Helvetica-Oblique", fontSize=8.4, leading=11, textColor=GREY, spaceAfter=4),
    "cell": ParagraphStyle("cell", fontName="Helvetica", fontSize=7.6, leading=9.4),
    "cellm": ParagraphStyle("cellm", fontName="Courier", fontSize=7.1, leading=8.8),
}

def esc(s):
    return html.escape(s, quote=False)

def md(s):
    s = esc(s)
    s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
    s = re.sub(r"`(.+?)`", r'<font name="Courier" size="8.2">\1</font>', s)
    return s

story = []
def H1(t): story.append(Paragraph(md(t), ss["h1"]))
def H2(t): story.append(Paragraph(md(t), ss["h2"]))
def P(t): story.append(Paragraph(md(t), ss["body"]))
def NOTE(t): story.append(Paragraph(md(t), ss["note"]))
def B(items):
    for it in items: story.append(Paragraph(md(it), ss["bullet"], bulletText="•"))
def CODE(t): story.append(Preformatted(t.strip("\n"), ss["code"]))
def GAP(h=4): story.append(Spacer(1, h))

def TABLE(headers, rows, widths=None, mono_cols=None):
    mono_cols = mono_cols or set()
    data = []
    data.append([Paragraph("<b>"+md(h)+"</b>", ss["cell"]) for h in headers])
    for r in rows:
        cells=[]
        for i,c in enumerate(r):
            sty = ss["cellm"] if i in mono_cols else ss["cell"]
            cells.append(Paragraph(md(str(c)), sty))
        data.append(cells)
    if widths is None:
        widths = [None]*len(headers)
    t = Table(data, colWidths=widths, repeatRows=1)
    t.setStyle(TableStyle([
        ("BACKGROUND",(0,0),(-1,0),HDRBG),
        ("GRID",(0,0),(-1,-1),0.4,colors.HexColor("#B8C0CC")),
        ("VALIGN",(0,0),(-1,-1),"TOP"),
        ("LEFTPADDING",(0,0),(-1,-1),3),("RIGHTPADDING",(0,0),(-1,-1),3),
        ("TOPPADDING",(0,0),(-1,-1),2),("BOTTOMPADDING",(0,0),(-1,-1),2),
    ]))
    story.append(t); GAP(5)

# ---------------------------------------------------------------- cover
story.append(Paragraph("ALIEN NEMESIS", ss["title"]))
story.append(Paragraph("Frontend handoff — contract and integration guide for an engineer or AI agent", ss["sub"]))
story.append(Spacer(1, 4))
story.append(Paragraph("smart-contracts · main branch · December 2026 · github.com/k2gutierrez/nemesis-alien", ss["note"]))

H2("How to use this document")
P("This brief is self-contained: it names the chains, contracts, state, functions, constants, flows and status codes the "
  "frontend needs. It does not assume you have read the repository. When a number can change (price, thresholds, supply) "
  "the text says which contract call to read it from — read it at runtime, do not hardcode it from this PDF.")
P("Legend: `monospace` = identifier, function or address. Every Solidity signature is written the way viem expects it.")

# ---------------------------------------------------------------- 1
H1("1. What Alien Nemesis is, in one page")
P("Alien Nemesis is a two-chain NFT game.")
B([
 "**The NFT lives on Robinhood Chain (4663).** It is an ERC-721A collection named **Alien Nemesis** (symbol **NEMESIS**), "
 "max supply 5,000. Every token draws a 24×24 on-chain pixel sprite as an SVG data URI. Its nine sealed traits are "
 "committed as a merkle root **before the first mint**; they are only revealed by paid scans.",
 "**GEM lives on ApeChain (33139).** GEM is an ERC-20. Burning GEM on ApeChain runs an *activation*: MissionControl "
 "takes the GEM, asks the native vRNG for entropy when the action needs it, and sends a CCIP (or relayer) message to the "
 "MissionReceiver on Robinhood. The receiver credits the Alien's energy and records (or lets anyone settle) the trait "
 "change.",
 "**Dynamic layers** (Background, Hat, Accessory) are a separate, owner-managed catalogue on Robinhood: AlienWardrobe. "
 "A holder can equip one per layer by paying the item price or by meeting its energy gate. AlienRendererV2 paints the "
 "image and adds the attribute to the metadata.",
 "**Premint** is an owner-managed address whitelist on the collection. An ApeChain registry (PremintRegistry) lets "
 "anyone burn GEM to join its address list; the owner mirrors that list with NemesisAlien.addWhitelist(address[]) — "
 "no cross-chain message is involved in the whitelist path.",
 "A RedemptionVault on ApeChain refunds GEM when an Alien is burned on Robinhood through NemesisAlien.redeem()."
])
P("The previous test deployment (still live on chain) used placeholder traits; a fresh deployment with the real Alien "
  "Nemesis traits is pending. See section 3.")

# ---------------------------------------------------------------- 2
H1("2. Chains at a glance")
TABLE(["", "ApeChain", "Robinhood Chain"], [
 ["chain id", "33139", "4663"],
 ["CCIP chain selector", "14894068710063348487", "6180753054346818345"],
 ["RPC (in deployment.json)", "https://apechain.calderachain.xyz/http", "https://rpc.mainnet.chain.robinhood.com"],
 ["what lives here", "GEM, MissionControl, RedemptionVault, vRNG adapter, PremintRegistry", "NemesisAlien, AlienData, renderers, MissionReceiver, NemesisRedeemer, AlienWardrobe"],
 ["explorer", "https://apescan.io", "https://robinhoodchain.blockscout.com"],
], widths=[33*mm, 68*mm, 75*mm])
P("CCIP routers: ApeChain `0xe9c6945281028cb6530d43F998eE539dFE2a9191`, Robinhood `0x06fC836cf9839B1cd891C440A0a45242DA6Ae1c9`. No direct lane exists yet.")

# ---------------------------------------------------------------- 3
H1("3. Current addresses (previous deployment)")
P("These are the addresses of the **previous test deployment**. It has the old placeholder traits (Species, Armor, …) "
  "and is kept only as a test bed. After the new deployment, read addresses from `deployments/deployment.json` "
  "(the `apechain` and `robinhood` objects) and from the generated `.env.local`. **Do not hardcode the old addresses.**")
TABLE(["Contract", "Address", "Chain"], [
 ["MissionControl", "0xEd316E1701f75dB4C4753e71bECb66941eFB80Fa", "ApeChain"],
 ["RedemptionVault", "0xc79F751cd5D1775f287012Ae4D431B3e12089305", "ApeChain"],
 ["ApeChainVRNGAdapter", "0xa918adAf30295b33783CCe802Bf8314fCe254a0f", "ApeChain"],
 ["vRNG native provider proxy", "0xB9B0d73104BE5e286142258204AA497435a97415", "ApeChain"],
 ["GEM ERC-20", "0x3efd5dfE63975c30422b8E8aF788396cc5304257", "ApeChain"],
 ["burn sink", "0x000000000000000000000000000000000000dEaD", "ApeChain"],
 ["NemesisAlien (old SPORE-era collection)", "0x3efd5dfE63975c30422b8E8aF788396cc5304257", "Robinhood"],
 ["AlienData", "0xce38f99f0adAB93Bb5CD899C42f86bCb68B40DAd", "Robinhood"],
 ["AlienRenderer (v1)", "0xf9542da28654A5746aAed89E998AcE3A52831c59", "Robinhood"],
 ["MissionReceiver", "0x5615805CaC7A182F17B70C10d2384BdEABDafc17", "Robinhood"],
 ["NemesisRedeemer", "0x5615805CaC7A182F17B70C10d2384BdEABDafc17", "Robinhood"],
 ["transfer validator (ERC-721C)", "0xb0770122C024F19a9F19a94a14c4F60aBcbE95db", "Robinhood"],
], widths=[47*mm, 72*mm, 22*mm])
NOTE("Note: the old collection has the same hex address as GEM on ApeChain. They are different contracts on different "
     "chains; the frontend chooses the chain per call (section 12.2).")
P("The new deployment will also add **AlienWardrobe**, **AlienRendererV2**, and — on ApeChain — **PremintRegistry**. "
  "Their addresses are written to `deployment.json` as `robinhood.wardrobe`, `robinhood.rendererV2` and "
  "`apechain.registry`.")

# ---------------------------------------------------------------- 4
H1("4. Environment variables")
P("The Next.js app in `../frontend` reads addresses from `process.env.NEXT_PUBLIC_*` with **static** references "
  "(a dynamic `process.env[key]` is not inlined by Next.js and silently reads undefined). `make env` in the "
  "smart-contracts repo regenerates `frontend/.env.local` from `deployment.json`.")
TABLE(["Variable", "Meaning"], [
 ["NEXT_PUBLIC_CHAIN_ID", "Robinhood chain id — 4663 (the NFT)"],
 ["NEXT_PUBLIC_APE_CHAIN_ID", "ApeChain id — 33139 (GEM, control, vault)"],
 ["NEXT_PUBLIC_ALIEN", "NemesisAlien address"],
 ["NEXT_PUBLIC_ALIEN_DATA", "AlienData address (reads traits, pixels)"],
 ["NEXT_PUBLIC_MISSION_RECEIVER", "MissionReceiver address"],
 ["NEXT_PUBLIC_MISSION_CONTROL", "MissionControl address (activations)"],
 ["NEXT_PUBLIC_VAULT", "RedemptionVault address"],
 ["NEXT_PUBLIC_GEM", "GEM ERC-20 address on ApeChain"],
 ["NEXT_PUBLIC_VRNG", "ApeChainVRNGAdapter address"],
 ["NEXT_PUBLIC_VRNG_KIND", "native (or mock on test fixtures)"],
 ["NEXT_PUBLIC_BURN_SINK", "0x…dEaD — the GEM sink"],
 ["NEXT_PUBLIC_TRAIT_ROOT", "merkle root — must match traits.json"],
 ["NEXT_PUBLIC_APECHAIN_RPC", "RPC URL for ApeChain"],
 ["NEXT_PUBLIC_ROBINHOOD_RPC", "RPC URL for Robinhood"],
 ["NEXT_PUBLIC_WC_PROJECT_ID", "WalletConnect project id"],
 ["NEXT_PUBLIC_LOCAL_RPC", "anvil RPC (dev only) — http://127.0.0.1:8545"],
 ["NEXT_PUBLIC_CCIP_ROUTER", "the mock router address after make deploy-local"],
], widths=[55*mm, 123*mm], mono_cols={0})
NOTE("The wardrobe address and ApeCoin ERC-20 address are not yet in the env writer: add NEXT_PUBLIC_WARDROBE and "
     "NEXT_PUBLIC_APE_TOKEN when building the wardrobe / paid-mint UI. The ApeCoin ERC-20 on Robinhood is "
     "0x8f86a15EC17cb3369d8b3E666dAdBC11daA82b79 (name ApeCoin, symbol APE, 18 decimals).")

# ---------------------------------------------------------------- 5
H1("5. Contracts at a glance")
TABLE(["Contract", "Chain", "Role"], [
 ["NemesisAlien", "Robinhood", "ERC-721A collection. Ownership, energy counters, sealed trait root, mint paths, whitelist, redeem, wardrobe renderer."],
 ["AlienData", "Robinhood", "Trait-slot storage + 24×24 pixel data + the SVG + the attributes JSON. Its mutator is the collection."],
 ["AlienRenderer (v1)", "Robinhood", "tokenURI for the sealed pixel art only."],
 ["AlienRendererV2", "Robinhood", "tokenURI plus the wardrobe: SVG <image> layers and extra attributes."],
 ["MissionReceiver", "Robinhood", "CCIP or relayer receive. creditBurn, activations, settleIdentify/settleBreach/settleMutation/settleExtraction, dispatchRedemption, bondedTo."],
 ["NemesisRedeemer", "Robinhood", "Optional helper: sweep the ERC-6551 inventory then redeem."],
 ["MissionControl", "ApeChain", "quote, params, activate, requestActivation, dispatch, pendingByRequest, quoteDispatch. Burns GEM, calls vRNG, sends missions."],
 ["RedemptionVault", "ApeChain", "reserve(), fund(), release() — pays GEM on a redemption."],
 ["ApeChainVRNGAdapter", "ApeChain", "Adapter to the native vRNG provider (VRNG_KIND=native)."],
 ["AlienWardrobe", "Robinhood", "Dynamic layers: owner catalogue (addItem…), holder equip/unequip, payment + minEnergy gate."],
 ["PremintRegistry", "ApeChain", "Burn GEM → address[]; the owner mirrors the list to the whitelist on Robinhood."],
 ["OnchainTraits", "—", "Present in the repo but NOT wired to the collection. Ignore it for the frontend."],
], widths=[30*mm, 18*mm, 130*mm])
P("Key read-only links to check before a call: `NemesisAlien.renderer()` points at the tokenURI builder (after "
  "`deploy-wardrobe` it is AlienRendererV2); `NemesisAlien.alienData()`; `NemesisAlien.missionReceiver()`; "
  "`NemesisAlien.redemptionDispatcher()` (the receiver).")

# ---------------------------------------------------------------- 6
H1("6. The sealed trait system")
H2("6.1 Slots (sealed, merkle)")
TABLE(["slot", "trait_type", "category", "category id"], [
 ["0", "Body", "BODY", "1"],
 ["1", "Energy", "— derived, never sealed —", "0"],
 ["2", "Clothes", "GEAR", "2"],
 ["3", "Eyes", "BODY", "1"],
 ["4", "Head", "BODY", "1"],
 ["5", "Mouth", "BODY", "1"],
 ["6", "Neck", "GEAR", "2"],
 ["7", "Cape", "GEAR", "2"],
 ["8", "Ride", "RIDE", "3"],
 ["9", "Main", "FRAME", "4"],
], widths=[12*mm, 25*mm, 55*mm, 20*mm])
P("`SLOT_COUNT = 10`. Category ids: `NONE=0, BODY=1, GEAR=2, RIDE=3, FRAME=4` (`CAT_COUNT=5`). Slot 1 (Energy) is derived "
  "from the reactor and can never be written by a reveal — it is also used as the \"no slot chosen\" sentinel.")
H2("6.2 Values of the nine sealed layers")
P("Values are stored Title-cased exactly as below and are what the merkle leaf hashes. There is one leaf per "
  "(token, slot) in the current table.")
TABLE(["Layer", "Values"], [
 ["Body", "Green, Black, Ice, Yellow, Pink"],
 ["Clothes", "Battery, Battery low, Black shirt, Eye tattoo, Gear, Gold armor, Hoodie down, Hoodie up, Puffer, Scarf, Silver armor, Stripe, Vest, White shirt"],
 ["Eyes", "Fire, Laser, Left, Nerd glasses, Right, Squint, Third, Tri"],
 ["Head", "Crown"],
 ["Mouth", "Big teeth, Bloody, Ice breath, Wide"],
 ["Neck", "Bandana, Choker, Gold chain, Silver chain"],
 ["Cape", "Frost, Gold, Knight"],
 ["Ride", "Dino, Hyper, Spaceship"],
 ["Main", "Frame"],
], widths=[20*mm, 158*mm])
H2("6.3 How the proof works")
P("The leaf is `keccak256(bytes.concat(keccak256(abi.encode(alienId, slot, value, salt))))`, a double hash. The root is "
  "committed by `commitTraitRoot(bytes32)` before any token exists (`MintAlreadyStarted` afterwards) and is "
  "optionally frozen by `sealTraitRoot()`. A reveal submits `(value, salt, proof)`.")
P("`frontend/src/lib/traits.json` is the off-chain half: `{ root, tokens: { \"1\": [ {slot, name, value, salt, proof[]} … ] } }`. "
  "It covers tokens 1..12 of the current table. A token without an entry has no sealed table: the UI must say so "
  "and it cannot settle. `NEXT_PUBLIC_TRAIT_ROOT` and the file's `root` must agree.")
P("On-chain slot state (`AlienData.slotState(alienId, slot)`): `0 = Sealed`, `1 = Revealed`, `2 = Exposed` (temporary). "
  "`slotValue(alienId, slot)` returns \"\" while sealed.")
P("Metadata attributes from `AlienData.getTraits(alienId, energy)` list every non-Sealed slot, then optionally "
  "grafted traits, then always `Energy` and `Status` (Dormant / Awakened / Evolved). trait_type strings are the "
  "names in 6.1 (Title case).")

# ---------------------------------------------------------------- 7
H1("7. Energy, stage, category gates")
P("`energy(alienId) = totalBurned[alienId] / gemPerEnergy`; `stage(alienId)` is 0 Dormant, 1 Awakened, 2 Evolved. "
  "The deploy sets these values; the live deployment has `gemPerEnergy = 1e18` (1 GEM = 1 energy), "
  "`energyAwakened = 3`, `energyEvolved = 10`, `categoryUnlockThreshold = 10e18` (10 GEM). Read them: "
  "`gemPerEnergy()`, `energyAwakened()`, `energyEvolved()`, `categoryUnlockThreshold()`.")
P("`categoryUnlocked(alienId, categoryId)` tells whether enough GEM has been burned in that category for this Alien "
  "(threshold above, set by the deploy). An Identify in a locked category would revert — the UI must gate it. "
  "Breach bypasses the category gate. Energy itself is credited on every received activation.")
CODE("// read on Robinhood\nconst [energy, stage, unlocked] = await Promise.all([\n  readContract({ address: ALIEN, abi: alienAbi, functionName: 'energy', args: [id] }),\n  readContract({ address: ALIEN, abi: alienAbi, functionName: 'stage', args: [id] }),\n  readContract({ address: ALIEN, abi: alienAbi, functionName: 'categoryUnlocked', args: [id, 1] }),\n])")

# ---------------------------------------------------------------- 8
H1("8. Activations — the game loop")
H2("8.1 The six actions")
TABLE(["id", "name", "entropy?", "live price", "effect"], [
 ["1", "Identify", "yes", "1 GEM", "reveal one hidden trait (permanent); needs the category unlocked"],
 ["2", "Extract DNA", "yes", "1 GEM", "graft an authored trait; settlement is grafter-only"],
 ["3", "Breach", "yes", "2 GEM", "temporarily expose a trait (expires); bypasses the category gate"],
 ["4", "First Contact", "no", "1 GEM", "bond the Alien: bondedTo[alienId] = burner (no settlement)"],
 ["5", "Mutation", "yes", "1 GEM", "reroll a Revealed slot (see caveat in 8.6)"],
 ["6", "Feed", "no", "1 GEM", "energy only — no activation record, no settlement"],
], widths=[9*mm, 22*mm, 14*mm, 15*mm, 118*mm])
P("Values above are the live `MissionControl.params(activationId)` → `(price, enabled)` from the previous deployment; "
  "always read `params` and `quote` at runtime. `needsEntropy(id)` is true for 1, 2, 3, 5. Prices are in GEM wei (18 decimals).")
H2("8.2 ParamTiming")
P("`timing` is a uint8: `0 = PreAsk`, `1 = PostSolve`.")
B([
 "**PreAsk** — the target was committed on ApeChain before the entropy resolved. If you pass the sentinel slot "
 "`1` (`SLOT_ENERGY`), the vRNG output chooses the slot. A committed slot outside the burn's category is ignored "
 "and entropy chooses instead. Anyone may settle.",
 "**PostSolve** — the roll is public when the activation opens; the holder picks the target slot at settlement "
 "(the receiver leaves the slot unresolved and the sampler uses your call)."
])
H2("8.3 Flow for the entropy actions (1, 2, 3, 5)")
CODE("""ApeChain (GEM + control)                       Robinhood (receiver + alien)
-------------------------                       ------------------------
1. GEM.approve(control, gemPrice)
2. control.requestActivation(activationId, alienId, protagonistId,
                             categoryId, slot, timing)  -> uint requestId
   (burns the GEM price; needs the approval)
3. poll control.pendingByRequest(requestId).status
      1 AwaitingEntropy  ->  2 Ready   (vRNG callback arrived)
4. control.dispatch(requestId) { value: quoteDispatch(requestId) }  -> bytes32 guid
                                                                  5. poll receiver.activations(guid).status
                                                                       1 Pending
                                                                  6. settleIdentify(guid, slot, value, salt, proof)
                                                                     (or settleBreach / settleMutation)
                                                                       -> status 2 Settled""")
B([
 "`resolve`/`quote`: `control.quote(id)` returns `(gemPrice, nativeFee)`; `control.params(id)` returns `(price, enabled)`; "
 "`control.quoteDispatch(requestId)` returns the native fee for step 4.",
 "`requestActivation(...)` is non-payable (the vRNG fee is paid from the adapter's own balance). `dispatch(requestId)` "
 "is payable — send exactly `quoteDispatch(requestId)`.",
 "`protagonistId` is the PNINE companion id; pass 0 when the deployment has PNINE = zero address (the live one has "
 "no PNINE). `categoryId` matters for Identify; `slot` is the chosen target or 1 for the sentinel.",
 "The burner must be the owner of the Alien on Robinhood at delivery, otherwise the delivery reverts (retryable)."
])
H2("8.4 Flow for the non-entropy actions (4, 6)")
CODE("""GEM.approve(control, price)
control.activate(activationId, alienId, protagonistId, categoryId, slot, timing)
        { value: nativeFee from control.quote(id) }   -> bytes32 guid
wait for delivery...
  Feed (6):          energy(alienId) goes up. No activations[guid] record and no settlement.
  First Contact (4): bondedTo[alienId] == burner after delivery. No settlement.""")
P("`activate(...)` is payable and returns the guid. For Feed the UI should poll `energy()` and detect the increase "
  "(the activation record is not created).")
H2("8.5 Settle signatures")
CODE("""settleIdentify(bytes32 guid, uint8 slot, string value, bytes32 salt, bytes32[] proof)
settleBreach  (bytes32 guid, uint8 slot, string value, bytes32 salt, bytes32[] proof)
settleMutation(bytes32 guid, uint8 slot, string value, bytes32 salt, bytes32[] proof)
settleExtraction(bytes32 guid, string traitType, string value)   // grafter only
""")
P("Settlement is permissionless for Identify/Breach/Mutation (anyone can submit the proof). `value`, `salt` and "
  "`proof` come from `traits.json` for `(alienId, slot)`. If the activation's resolved slot differs (PreAsk with "
  "vRNG), read `activations(guid).slot` and use that slot's entry. Calling with the wrong slot reverts.")
H2("8.6 Status codes")
TABLE(["Where", "field", "values"], [
 ["MissionControl", "pendingByRequest(requestId).status", "0 None · 1 AwaitingEntropy · 2 Ready · 3 Sent"],
 ["MissionReceiver", "activations(guid).status", "0 None · 1 Pending · 2 Settled"],
], widths=[30*mm, 65*mm, 85*mm])
H2("8.7 Mutation caveat (important)")
P("`settleMutation` verifies the new value against the same merkle root. The current table has exactly one leaf per "
  "(token, slot) — there is no alternative value to reroll to. The contract comment in MissionReceiver flags this: "
  "alternates need a second commitment domain selected by vRNG randomness. Until that ships, do not expose the "
  "Mutation action as working.")

H2("8.8 Transport — CCIP or relayer (read this before wiring a call)")
P("Every message travels on one of two routes. `Route` is a uint8 enum: **0 = RELAYER** (emergency), "
  "**1 = CCIP** (primary). Each contract has a `defaultRoute()` that the *old* signatures use; a route only "
  "works when its flag is on (`ccipEnabled()` / `relayerEnabled()`).")
B([
 "**Signatures kept for the frontend:** `quote(id)`, `quoteDispatch(requestId)`, `activate(...6 args)`, "
 "`dispatch(requestId)`, `quoteRedemption(order, lzOptions)`, `dispatchRedemption(order, lzOptions)` and "
 "`redeem(alienId, declared, lzOptions)` all still exist and follow `defaultRoute`. **The `lzOptions` bytes "
 "are ignored.**",
 "**Route-specific overloads:** `quote(id, route)`, `quoteDispatch(requestId, route)`, `activate(..., timing, route)`, "
 "`dispatch(requestId, route)`, `quoteRedemption(order, route)`, `dispatchRedemption(order, route)`. "
 "Call these when the app lets the user pick a route.",
 "**The message id changed meaning.** `activate`/`dispatch` return `bytes32 messageId` = "
 "`keccak256(abi.encode(\"MISSION\", payload))` (or `\"REDEMPTION\"`). The `MissionSent` event keeps the same "
 "topic and the id is in topics[1], so existing `activations(guid)` polling still works. `processed[messageId]` "
 "blocks any replay, including Feed/First Contact.",
 "**Fees:** `quote(id, route)` returns `(gemPrice, nativeFee)`. CCIP nativeFee is `router.getFee(...)`; relayer "
 "nativeFee is the flat `relayFee`. Send that value as `msg.value` exactly (WrongFee otherwise).",
 "**Before the CCIP ApeChain↔Robinhood lane exists**, route CCIP is not available (no lane): use RELAYER or "
 "the local mock. Read `ccipEnabled()` / `relayerEnabled()` / `defaultRoute()` at runtime rather than assuming.",
])

# ---------------------------------------------------------------- 9
H1("9. Minting")
P("All mint functions are on NemesisAlien (Robinhood). Read these views first: `maxSupply()`, `totalMinted()`, "
  "`openMint()`, `openMintCap()`, `openMinted(addr)`, `whitelistMintOpen()`, `whitelistMintCap()`, "
  "`whitelistMinted(addr)`, `whitelisted(addr)`, `apeToken()`, `apeMintPrice()`, `ethMintPrice()`, "
  "`apeMintCap()`, `ethMintCap()`, `apeMinted(addr)`, `ethMinted(addr)`, `mintPaused()`.")
TABLE(["Path", "Call", "Condition / cost"], [
 ["free open", "batchMint(address to, uint256 qty)", "openMint == true; per-address cap openMinted[to] + qty <= openMintCap (free)"],
 ["whitelist", "mintWhitelist(uint256 qty)", "whitelistMintOpen && whitelisted[caller]; qty + whitelistMinted <= whitelistMintCap; free"],
 ["ApeCoin", "mintWithApe(uint256 qty)", "apeMintPrice > 0; approve the Alien for qty*apeMintPrice; apeMintCap (0 = unlimited) caps apeMinted[caller] per wallet"],
 ["native ETH", "mintWithEth(uint256 qty)", "ethMintPrice > 0; msg.value == qty*ethMintPrice exactly; ethMintCap (0 = unlimited) caps ethMinted[caller] per wallet"],
], widths=[18*mm, 44*mm, 117*mm])
P("Every paid path reverts when its price is 0 (ApeMintClosed / EthMintClosed) — 0 means closed, not free. All "
  "paths respect maxSupply and a per-call limit of 50. Whitelist and paid mints do not consume the free open-mint "
  "allowance (`openMinted`). `batchMint` is also the minter path: any address with `isMinter` can mint any quantity.")
P("**Owner levers:** `setMintPaused(true)` blocks ALL five mint paths (batchMint, whitelist, ApeCoin, native, "
  "attestation) in one call; every change defaults to closed: openMint=false, whitelistMintOpen=false, both paid "
  "prices 0. Per-wallet caps: setApeMintCap(n) / setEthMintCap(n); 0 = unlimited (default). Counters are per "
  "wallet and never reset within the deployment. The deploy Makefile defaults OPEN_MINT=false.")
P("Whitelist: `mintWhitelist` needs BOTH `whitelistMintOpen == true` and `whitelisted[msg.sender] == true`. An open "
  "whitelist with an empty list lets NOBODY mint (NotWhitelisted). Only the owner adds addresses with "
  "`addWhitelist(address[])`.")
CODE("""// paid ApeCoin path (approve first)
await writeContract({ address: GEM_APE, abi: erc20Abi, functionName: 'approve',
                      args: [ALIEN, qty * apeMintPrice] })
await writeContract({ address: ALIEN, abi: alienAbi, functionName: 'mintWithApe', args: [qty] })
// native path
await writeContract({ address: ALIEN, abi: alienAbi, functionName: 'mintWithEth',
                      args: [qty], value: qty * ethMintPrice })""")
H2("9.1 Whitelist, in two halves")
P("**ApeChain:** `PremintRegistry.register()` after `GEM.approve(registry, burnAmount)`. It transfers burnAmount GEM to "
  "the immutable sink and appends msg.sender to `members()`. Owner views: `memberCount()`, `members()`, `memberAt(i)`, "
  "`membersFrom(from,count)`. A re-register reverts AlreadyRegistered.")
P("**Robinhood:** the owner mirrors the list by calling `addWhitelist(address[])` (batched), then opens the premint "
  "with `setWhitelistMintOpen(true)` and `setWhitelistMintCap(n)`. That is all: no cross-chain message.")

# ---------------------------------------------------------------- 10
H1("10. Wardrobe — the dynamic layers")
P("Three dynamic layers exist in addition to the sealed slots: `0 Background`, `1 Hat`, `2 Accessory`. They are not in "
  "the merkle root; the owner maintains a catalogue and holders equip items.")
TABLE(["Item field", "meaning"], [
 ["layer", "0 Background, 1 Hat, 2 Accessory"],
 ["name", "the attribute value shown in metadata (trait_type = Background / Hat / Accessory)"],
 ["uri", "image URL (https, ipfs, data URI). The renderer emits an SVG <image href>"],
 ["price", "in the wardrobe payment token (ApeCoin on Robinhood) or native if paymentToken == 0"],
 ["minEnergy", "optional gate: alien.energy(tokenId) must be >= this"],
 ["x, y, width, height", "rectangle in the 24×24 SVG canvas (accessory bottom-right = x=18,y=18,w=6,h=6)"],
 ["enabled", "owner switch — a disabled item cannot be equipped"],
], widths=[28*mm, 151*mm])
P("Reads: `itemCount()`, `getItem(itemId)` (returns the Item tuple), `equipped(tokenId, layer)` (0 = none), "
  "`paymentToken()`. Writes by the Alien owner: `equip(tokenId, itemId)` (payable if native; otherwise approve the "
  "wardrobe for price first), `unequip(tokenId, layer)`. Owner writes: `addItem(...)`, `updateItem(...)`, "
  "`setItemEnabled`, `setItemPrice`, `setItemMinEnergy`, `gift(tokenId,itemId)`, `adminUnequip`, `setPaymentToken`, "
  "`setTreasury`.")
NOTE("An item must have price > 0 or minEnergy > 0 (the contract rejects NeedsGate). The SVG order is: Background "
     "goes under the sprite; Hat and Accessory go on top. Only the owner of the Alien (or an approved operator) can "
     "equip. The renderer reads the wardrobe live on every tokenURI call.")
CODE("""// wardrobe item read (tuple order)
// layer, enabled, minEnergy, x, y, width, height, price, name, uri
const item = await readContract({ address: WARDROBE, abi: wardrobeAbi,
                                   functionName: 'getItem', args: [itemId] })""")

# ---------------------------------------------------------------- 11
H1("11. Redemption (burn the Alien → get GEM on ApeChain)")
P("On Robinhood: `NemesisAlien.redeem(uint256 alienId, Asset[] declared, bytes lzOptions)` — payable. "
  "The `lzOptions` bytes are now ignored (kept for ABI compatibility); the route comes from "
  "`MissionReceiver.defaultRoute()`. For an explicit route call "
  "`MissionReceiver.dispatchRedemption(order, route)` (only the Alien may call it). "
  "`Asset` is the tuple `(uint8 kind, address token, uint256 id, uint256 amount)` and describes the ERC-6551 "
  "inventory the caller declares. The token is burned; the payout is `redemptionBase() + energy(alienId) * "
  "redemptionPerEnergy()` and is released by the vault on ApeChain.")
CODE("""// legacy form: the bytes argument is ignored and defaultRoute is used
await writeContract({ address: ALIEN, abi: alienAbi, functionName: 'redeem',
                      args: [alienId, [], '0x'], value: quoteNativeFee })
""")
P("Quote the native fee on the receiver: `quoteRedemption(order)` = `quoteRedemption(order, defaultRoute)` (also "
  "`quoteRedemption(order, route)`), where `order` is the RedemptionOrder tuple "
  "`(uint8 schemaVersion, uint256 redemptionAmount, uint256 alienId, address redeemer, uint64 srcNonce)`. "
  "`NemesisRedeemer.sweepAndRedeem(alienId, items, lzOptions)` is an optional helper that empties the token-bound "
  "account first. Settlement: the vault releases GEM on ApeChain — the frontend only needs to show the burn and the "
  "payout; no manual settle step exists for redemption.")

# ---------------------------------------------------------------- 12
H1("12. Reading the token")
H2("12.1 tokenURI")
P("`tokenURI(tokenId)` returns a `data:application/json;base64,` URI. Decode → JSON with: `name` (\"Alien Nemesis #N\"), "
  "`description`, `image` (a nested `data:image/svg+xml;base64,` URI), `attributes` (array of `{trait_type, value}`), "
  "and `nemesis: {energy, stage}`. Attributes include only revealed traits plus Energy and Status. Wardrobe layers "
  "add their own attributes (Background / Hat / Accessory) when equipped.")
P("The SVG is 24×24 (viewBox 0 0 24 24) — scale it with CSS (crisp, pixelated). The image is generated entirely "
  "on-chain (AlienData pixels; AlienRendererV2 adds <image> tags for wardrobe layers).")
H2("12.2 Which chain for which call")
B([
 "Robinhood: `ownerOf`, `energy`, `stage`, `tokenURI`, `categoryUnlocked`, `slotState`, `slotValue`, `activations`, "
 "`settle*`, `redeem`, wardrobe reads/writes, `whitelisted`, mint.",
 "ApeChain: `quote`, `params`, `requestActivation`, `dispatch`, `activate`, `pendingByRequest`, GEM `approve`, "
 "`PremintRegistry.register`, GEM balance."
])
P("Reads must be pinned to the right chain (viem `chainId` / wagmi's `useReadContract({ chainId })`); the wallet's "
  "current chain does not decide the read chain. The existing `src/lib/wagmi.ts` defines both chains and a chain "
  "switch helper; switching is done over EIP-1193 (wallet_switchEthereumChain), with chain-add fallback.")
H2("12.3 Polling")
P("The external legs are asynchronous: the vRNG callback and the cross-chain delivery can take seconds to minutes. "
  "The current UI polls every ~4 seconds and shows explicit states: awaiting entropy (pendingByRequest.status 1), "
  "ready to dispatch (2), dispatched (3), delivered (activations.status 1), settled (2).")

# ---------------------------------------------------------------- 13
H1("13. The existing frontend repository")
P("`nemesis/frontend` — Next.js App Router, TypeScript, Tailwind, wagmi + viem. It is a working base that already "
  "calls the contracts; the repo was rebranded to Alien Nemesis and already has the 9-slot vocabulary.")
TABLE(["File", "What it does"], [
 ["src/lib/contracts.ts", "ADDRESSES (from env), chain ids, all ABIs used, ACT ids, NEEDS_ENTROPY, ACTIVATION_LABELS, CATEGORY, SLOT, SLOT_NAMES"],
 ["src/lib/traits.ts + traits.json", "the sealed table + proofs, lookup by (alienId, slot)"],
 ["src/lib/wagmi.ts", "chains, transports, WagmiProvider config"],
 ["src/lib/switchChain.ts", "EIP-1193 wallet_switchEthereumChain / add chain"],
 ["src/lib/useTx.ts", "transaction state machine: pending → confirmed → toast"],
 ["src/components/operations-panel.tsx", "the activation flow UI: action select, category, slot, approve, request, dispatch, settle"],
 ["src/components/mint-panel.tsx", "current free/open mint"],
 ["src/components/token-card.tsx / token page", "token grid, token page, redeem"],
 ["src/components/wallet-stats.tsx", "balance cards (aliens + GEM)"],
 ["src/components/faucet-panel.tsx", "test GEM faucet (mock only)"],
], widths=[45*mm, 134*mm])
P("What is NOT built yet: **mintWithApe / mintWithEth / mintWhitelist UI**, the **whitelist state UI**, and the "
  "**wardrobe UI** (catalogue + equip/unequip). Those are the three additions a frontend task should make. "
  "The wardrobe is not in env yet (add NEXT_PUBLIC_WARDROBE).")

# ---------------------------------------------------------------- 14
H1("14. Pending and caveats (do not build against these yet)")
B([
 "**Fresh deployment pending.** The live deployment is the old placeholder-trait collection. After the new deploy, "
  "read addresses from deployment.json / env — not from this PDF.",
 "**Trait table covers 12 tokens** (build-trait-table.mjs COUNT=12) while maxSupply is 5,000. Tokens without a "
  "traits.json row cannot settle; the UI must handle this (the old collection's tokens 13+ have no table). The "
  "supply/table size is still an open decision.",
 "**Mutation (action 5)** has no alternate leaves in the current table — see 8.7; leave it disabled.",
 "**Paid mint prices / whitelist flags** are set by the owner at deploy time (env). Read them; a price of 0 means "
  "the path is closed. `APE_MINT_PRICE` / `ETH_MINT_PRICE` / `WHITELIST_MINT_OPEN` / `WHITELIST_MINT_CAP` are the "
  "deploy env names.",
 "**Wardrobe catalogue** is empty until the owner runs the items script (`make wardrobe-items` with "
  "script/data/wardrobe-items.json). The wardrobe address appears in deployment.json only after deploy-wardrobe.",
 "**Foundry only.** The Hardhat/TypeScript suite was removed; `forge test` (195 passing) is the gate.",
 "**Costs**: CCIP fees are quoted live with router.getFee; the relayer route has a flat relayFee. "
  "of testing; quote it fresh). Redemption goes the other way and is cheap (~0.0008 ETH at test time).",
 "Not audited externally. The repo is the source of truth; this PDF describes the code as of the commit above."
])

# ---------------------------------------------------------------- 15
H1("15. Command cheat-sheet")
CODE("""cd smart-contracts
forge build
forge test                       # the gate: 195 passing, 1 skipped

# deployment order after decisions:
make deploy-collection APE_MINT_PRICE=5ether ETH_MINT_PRICE=0.01ether WHITELIST_MINT_OPEN=true WHITELIST_MINT_CAP=2
make record SCRIPT=DeployCollection.s.sol
make transport                   # CCIP counterparties + route flags + relayer
make deploy-wardrobe             # AlienWardrobe + AlienRendererV2 + setRenderer
make deploy-premint BURN_AMOUNT=1000ether
make sync-whitelist              # PremintRegistry members -> Robinhood whitelist
make wardrobe-items              # upsert wardrobe catalogue from script/data/wardrobe-items.json
make client-art                  # write the clients' sprites over the collection
make vault-fund VAULT_ORE=1000ether
make env                         # regenerate frontend/.env.local
make verify                      # is the live deployment wired?

# --- local anvil: both sides + Chainlink CCIP mock (the fast way to try the frontend) ---
anvil --chain-id 31337           # if 8545 is busy: ANVIL_RPC=http://127.0.0.1:8547
make deploy-local                # deploys both halves + MockCCIPRouter + Tokenbound, writes frontend/.env.local
cd ../frontend && npm install && npm run dev

# The anvil account #0 is the deployer/owner: import its key in the wallet.
#   address 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
#   key     0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
# The deploy seeds 12 Aliens (#1..#12) and a 12-token trait root; the vault has 100k mock GEM.""")
GAP(8)
P("Everything a frontend needs that is not in this document is in the repository; the contracts are the source of "
  "truth. Read the ABIs from `frontend/src/lib/contracts.ts` and copy them rather than hand-writing signatures.")

# ---------------------------------------------------------------- build
def header_footer(canvas, doc):
    canvas.saveState()
    canvas.setFont("Helvetica", 7.5)
    canvas.setFillColor(colors.HexColor("#7A7A7A"))
    canvas.drawString(16*mm, 10*mm, "Alien Nemesis — frontend handoff")
    canvas.drawRightString(A4[0]-16*mm, 10*mm, str(doc.page))
    canvas.restoreState()

doc = SimpleDocTemplate(OUT, pagesize=A4, leftMargin=16*mm, rightMargin=16*mm, topMargin=15*mm, bottomMargin=18*mm,
                        title="Alien Nemesis — Frontend handoff", author="Alien Nemesis contracts", subject="Frontend integration guide")
doc.build(story, onFirstPage=header_footer, onLaterPages=header_footer)
print("wrote", OUT)
