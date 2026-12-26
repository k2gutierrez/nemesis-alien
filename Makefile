# Alien Nemesis — ApeChain (33139) <-> Robinhood (4663)
#
# Every flow lives in a Solidity script. This file only picks one and hands it an account, so the
# deployment can be read and reviewed in `script/` instead of being assembled by shell.
#
#   make                      # list the targets
#   make verify               # is the live deployment actually wired?
#   make status               # DVN quorum and message fee
#
# Read-only targets never prompt. The ones that send prompt once per transaction.

ACCOUNT ?= k2-new
SENDER  := $(shell cast wallet address --account $(ACCOUNT) 2>/dev/null)
# Only the first deploy needs these; afterwards the addresses live in deployments/deployment.json
APE_RPC      ?= https://apechain.calderachain.xyz/http
RH_RPC       ?= https://rpc.mainnet.chain.robinhood.com
APE_ENDPOINT ?= 0x6f475642a6e85809b1c36fa62763669b1b48dd5b
RH_ENDPOINT  ?= 0x6f475642a6e85809b1c36fa62763669b1b48dd5b
RH_EID       ?= 30416
APE_EID      ?= 30312
DEPLOY_FILE  ?= deployments/deployment.json
# ApeCoin (the LayerZero OFT) on Robinhood. The paid mint and the wardrobe price in it.
APE_TOKEN       ?= 0x8f86a15EC17cb3369d8b3E666dAdBC11daA82b79
APE_MINT_PRICE  ?= 0
ETH_MINT_PRICE  ?= 0
WHITELIST_MINT_CAP ?= 0
BURN_AMOUNT ?= 1000ether
SYNC_BATCH  ?= 200
ITEMS_FILE  ?= script/data/wardrobe-items.json

BROADCAST = forge script $(1) --account $(ACCOUNT) --sender $(SENDER) --broadcast --slow

.DEFAULT_GOAL := help
.PHONY: help build test test-ts table inspect verify status quote env wire \
        crosschain recover params deploy-mocks deploy-apechain deploy-apechain-native client-art record vault-fund fund-adapter deploy-collection deploy-wardrobe deploy-premint sync-whitelist wardrobe-items

help: ## list every target
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) \
	  | awk -F':.*##' '{printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------- build and tests
build: ## compile
	@forge build

test: ## foundry suite
	@forge test

test-ts: ## legacy hardhat suite
	@npm test

table: ## regenerate the sealed trait table used by the frontend
	@cd ../frontend && node scripts/build-trait-table.mjs 12

# ---------------------------------------------------------------- read only
inspect: ## addresses, balances, reserve and supply
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Inspect.s.sol

verify: ## code, peers and wiring on both chains
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Verify.s.sol

status: ## LayerZero quorum and fee, both directions
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Status.s.sol

quote: ## what one Feed costs right now
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) CHAIN=apechain forge script script/Status.s.sol

env: ## regenerate frontend/.env.local from the deployment file
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Env.s.sol

# ---------------------------------------------------------------- sends
crosschain: ## send one Feed end to end (ALIEN_ID=13)
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) ALIEN_ID=$(or $(ALIEN_ID),1) \
	  $(call BROADCAST,script/CrossChain.s.sol)

recover: ## deliver a verified message stuck behind dead nonces
	@test -n "$(ALIEN_ID)" -a -n "$(NONCE)" -a -n "$(SRC_NONCE)" \
	  -a -n "$(BURNER)" -a -n "$(AMOUNT)" -a -n "$(ACTIVATION_ID)" \
	  || { echo "need ALIEN_ID NONCE SRC_NONCE BURNER AMOUNT ACTIVATION_ID"; exit 1; }
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) \
	  ALIEN_ID=$(ALIEN_ID) NONCE=$(NONCE) SRC_NONCE=$(SRC_NONCE) \
	  BURNER=$(BURNER) AMOUNT=$(AMOUNT) ACTIVATION_ID=$(ACTIVATION_ID) \
	  $(call BROADCAST,script/Recover.s.sol)

wire: ## set peers and copy the executor + DVN config, both directions
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) $(call BROADCAST,script/Wire.s.sol)

params: ## price every activation at 1-2 ORE
	@CONTROL=$(shell python3 -c "import json;print(json.load(open('$(DEPLOY_FILE)'))['apechain']['control'])") \
	  SENDER=$(SENDER) forge script script/CollectionParams.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

# ---------------------------------------------------------------- first deploy
deploy-mocks: ## deploy the ORE and vRNG stand-ins on ApeChain
	@SENDER=$(SENDER) forge script script/DeployTestnetMocks.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

deploy-apechain: ## deploy the vault and the control (needs VRNG; ore comes from the file)
	@test -n "$(VRNG)" || { echo "need VRNG address"; exit 1; }
	@PNINE_ADDRESS=0x0000000000000000000000000000000000000000 \
	  VRNG_ADDRESS=$(VRNG) BURN_SINK=$(or $(SINK),0x000000000000000000000000000000000000dEaD) \
	  LAYERZERO_ENDPOINT=$(APE_ENDPOINT) ROBINHOOD_EID=$(RH_EID) SENDER=$(SENDER) \
	  forge script script/DeployApechain.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

# ApeChain's own randomness provider (NativeVRNG, UUPS proxy).
NATIVE_VRNG ?= 0xB9B0d73104BE5e286142258204AA497435a97415
# 0 keeps the deploy cheap; top the adapter up separately once the roll price is confirmed.
ADAPTER_FUND ?= 0

client-art: ## write the client's composed sprites over the collection (LOCK=true to seal)
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) LOCK=$(or $(LOCK),false) \
	  forge script script/SetClientArt.s.sol \
	  --account $(ACCOUNT) --rpc-url $(RH_RPC) --broadcast --slow

record: ## write the deployment file from what the last broadcast deployed
	@RECORD_SCRIPT=$(or $(SCRIPT),DeployApechain.s.sol) LAYERZERO_ENDPOINT=$(APE_ENDPOINT) \
	  APE_RPC=$(APE_RPC) RH_RPC=$(RH_RPC) APE_EID=$(APE_EID) RH_EID=$(RH_EID) \
	  NATIVE_VRNG=$(NATIVE_VRNG) SENDER=$(SENDER) \
	  forge script script/Record.s.sol --rpc-url $(APE_RPC)

VAULT_ORE ?= 1000ether

vault-fund: ## put ORE in the redemption vault (VAULT_ORE=1000ether)
	@VAULT_ORE=$(VAULT_ORE) SENDER=$(SENDER) \
	  forge script script/FundVault.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

fund-adapter: ## put APE in the vRNG adapter (AMOUNT=2ether, 0.1 APE per roll)
	@test -n "$(AMOUNT)" || { echo "need AMOUNT, e.g. AMOUNT=2ether"; exit 1; }
	@VRNG=$(shell python3 -c "import json;print(json.load(open('$(DEPLOY_FILE)'))['apechain']['vrng'])") \
	  SENDER=$(SENDER) forge script script/FundAdapter.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

deploy-apechain-native: ## vault + control behind the real ApeChain vRNG adapter
	@NATIVE_VRNG=$(NATIVE_VRNG) ADAPTER_FUND=$(ADAPTER_FUND) \
	  PNINE_ADDRESS=0x0000000000000000000000000000000000000000 \
	  VRNG_ADDRESS=0x0000000000000000000000000000000000000000 \
	  BURN_SINK=$(or $(SINK),0x000000000000000000000000000000000000dEaD) \
	  LAYERZERO_ENDPOINT=$(APE_ENDPOINT) ROBINHOOD_EID=$(RH_EID) APE_EID=$(APE_EID) APE_RPC=$(APE_RPC) \
	  SENDER=$(SENDER) forge script script/DeployApechain.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

deploy-collection: ## deploy the collection on Robinhood (APE_TOKEN, APE_MINT_PRICE)
	@LAYERZERO_ENDPOINT=$(RH_ENDPOINT) APECHAIN_EID=$(APE_EID) \
	  TRAIT_ROOT=$$(cd ../frontend && node scripts/build-trait-table.mjs 12) \
	  OPEN_MINT=$(or $(OPEN_MINT),true) OPEN_MINT_CAP=$(or $(OPEN_MINT_CAP),2) \
	  APE_TOKEN=$(APE_TOKEN) APE_MINT_PRICE=$(APE_MINT_PRICE) ETH_MINT_PRICE=$(ETH_MINT_PRICE) \
	  WHITELIST_MINT_OPEN=$(WHITELIST_MINT_OPEN) WHITELIST_MINT_CAP=$(WHITELIST_MINT_CAP) \
	  MINT_TREASURY=$(or $(MINT_TREASURY),$(SENDER)) \
	  SENDER=$(SENDER) \
	  forge script script/DeployCollection.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(RH_RPC) --broadcast --slow

wardrobe-items: ## upsert wardrobe items from script/data/wardrobe-items.json (ITEMS_FILE)
	@ITEMS_FILE=$(ITEMS_FILE) SENDER=$(SENDER) \
	  forge script script/SetWardrobeItems.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(RH_RPC) --broadcast --slow

sync-whitelist: ## copy ApeChain premint members into the Robinhood whitelist (SYNC_BATCH=200)
	@SYNC_BATCH=$(SYNC_BATCH) SENDER=$(SENDER) \
	  forge script script/SyncWhitelist.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(RH_RPC) --broadcast --slow

deploy-premint: ## ApeChain premint registry: burn GEM -> address list (BURN_AMOUNT=1000ether)
	@BURN_AMOUNT=$(BURN_AMOUNT) OPEN_REGISTRY=$(or $(OPEN_REGISTRY),false) SENDER=$(SENDER) \
	  forge script script/DeployPremintRegistry.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

deploy-wardrobe: ## deploy the dynamic-layer wardrobe + renderer v2 and swap the renderer
	@APE_TOKEN=$(APE_TOKEN) MINT_TREASURY=$(or $(MINT_TREASURY),$(SENDER)) SENDER=$(SENDER) \
	  forge script script/DeployWardrobe.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(RH_RPC) --broadcast --slow
