# Alien Nemesis — ApeChain (33139) <-> Robinhood (4663)
#
# Transport: Chainlink CCIP direct (primary) + a trusted relayer (emergency).
# Every flow lives in a Solidity script. This file only picks one and hands it an account.
#
#   make                      # list the targets
#   make deploy-local         # anvil: both sides + mock CCIP + frontend/.env.local
#   make verify               # is the live deployment actually wired?
#   make transport            # set CCIP counterparties + route flags + relayer on both chains

ACCOUNT ?= k2-new
SENDER  := $(shell cast wallet address --account $(ACCOUNT) 2>/dev/null)

APE_RPC      ?= https://apechain.calderachain.xyz/http
RH_RPC       ?= https://rpc.mainnet.chain.robinhood.com

# Chainlink CCIP 2.0 (read from the directory at deploy time — do not trust these blindly)
APE_CCIP_ROUTER ?= 0xe9c6945281028cb6530d43F998eE539dFE2a9191
RH_CCIP_ROUTER  ?= 0x06fC836cf9839B1cd891C440A0a45242DA6Ae1c9
APE_SELECTOR    ?= 14894068710063348487
RH_SELECTOR     ?= 6180753054346818345

# Transport policy (0 = RELAYER, 1 = CCIP). Before the CCIP lane exists, use DEFAULT_ROUTE=0.
DEFAULT_ROUTE   ?= 1
CCIP_ENABLED    ?= true
RELAYER_ENABLED ?= false
RELAYER         ?=
RELAY_FEE       ?= 0
DELIVERY_WINDOW ?= 3600
DELIVERY_MAX    ?= 0

DEPLOY_FILE  ?= deployments/deployment.json
# ApeCoin (the LayerZero OFT) on Robinhood. The paid mint and the wardrobe price in it.
APE_TOKEN       ?= 0x8f86a15EC17cb3369d8b3E666dAdBC11daA82b79
APE_MINT_PRICE  ?= 0
ETH_MINT_PRICE  ?= 0
# per-wallet caps for the paid mints; 0 = unlimited
APE_MINT_CAP    ?= 0
ETH_MINT_CAP    ?= 0
WHITELIST_MINT_CAP ?= 0
# Limit Break transfer validator on Robinhood mainnet. Pass VALIDATOR=0 to deploy the mock instead.
VALIDATOR ?= 0xA000027A9B2802E1ddf7000061001e5c005A0000
# Start permissive: level 1 = no constraints. Tighten later (0/3 = operator whitelist).
TRANSFER_SECURITY_LEVEL ?= 1
BURN_AMOUNT ?= 1000ether
SYNC_BATCH  ?= 200
ITEMS_FILE  ?= script/data/wardrobe-items.json

# anvil: the deploy-local target uses the first anvil default account
ANVIL_RPC    ?= http://127.0.0.1:8545
ANVIL_KEY    ?= 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
ANVIL_SENDER ?= 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266

BROADCAST = forge script $(1) --account $(ACCOUNT) --sender $(SENDER) --broadcast --slow

.DEFAULT_GOAL := help
.PHONY: help build test table inspect verify transport env params deploy-local local-tokenbound \
        deploy-mocks deploy-apechain deploy-apechain-native client-art record \
        vault-fund fund-adapter deploy-collection deploy-wardrobe deploy-premint \
        sync-whitelist wardrobe-items

help: ## list every target
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) \
	  | awk -F':.*##' '{printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------- build and tests
build: ## compile
	@forge build

test: ## foundry suite
	@forge test

table: ## regenerate the sealed trait table used by the frontend
	@cd ../frontend && node scripts/build-trait-table.mjs 12

# ---------------------------------------------------------------- read only
inspect: ## addresses, balances, reserve and supply
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Inspect.s.sol

verify: ## code and CCIP wiring on both chains
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Verify.s.sol

env: ## regenerate frontend/.env.local from the deployment file
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) forge script script/Env.s.sol

# ---------------------------------------------------------------- transport
transport: ## set CCIP counterparties + route flags + relayer, both chains
	@DEPLOYMENT_FILE=$(DEPLOY_FILE) DEFAULT_ROUTE=$(DEFAULT_ROUTE) CCIP_ENABLED=$(CCIP_ENABLED) \
	  RELAYER_ENABLED=$(RELAYER_ENABLED) RELAYER=$(RELAYER) RELAY_FEE=$(RELAY_FEE) \
	  DELIVERY_WINDOW=$(DELIVERY_WINDOW) DELIVERY_MAX=$(DELIVERY_MAX) \
	  $(call BROADCAST,script/ConfigureTransport.s.sol)

params: ## price every activation (1-2 GEM by default)
	@CONTROL=$(shell python3 -c "import json;print(json.load(open('$(DEPLOY_FILE)'))['apechain']['control'])") \
	  SENDER=$(SENDER) forge script script/CollectionParams.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

# ---------------------------------------------------------------- local anvil
deploy-local: ## anvil: deploy BOTH sides + mock CCIP router + mock vRNG, write frontend/.env.local
	@SENDER=$(ANVIL_SENDER) LOCAL_RPC=$(ANVIL_RPC) forge script script/DeployLocal.s.sol \
	  --private-key $(ANVIL_KEY) --rpc-url $(ANVIL_RPC) --broadcast
	@python3 script/install_tokenbound.py $(ANVIL_RPC)

local-tokenbound: ## anvil: install canonical ERC-6551 Tokenbound bytecode (needed for redeem)
	@python3 script/install_tokenbound.py $(ANVIL_RPC)

# ---------------------------------------------------------------- first deploy
deploy-mocks: ## deploy the GEM and vRNG stand-ins on ApeChain
	@SENDER=$(SENDER) forge script script/DeployTestnetMocks.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

deploy-apechain: ## deploy the vault and the control (needs VRNG; ore comes from the file)
	@test -n "$(VRNG)" || { echo "need VRNG address"; exit 1; }
	@PNINE_ADDRESS=0x0000000000000000000000000000000000000000 \
	  VRNG_ADDRESS=$(VRNG) BURN_SINK=$(or $(SINK),0x000000000000000000000000000000000000dEaD) \
	  CCIP_ROUTER=$(APE_CCIP_ROUTER) ROBINHOOD_SELECTOR=$(RH_SELECTOR) SENDER=$(SENDER) \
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
	@RECORD_SCRIPT=$(or $(SCRIPT),DeployApechain.s.sol) \
	  CCIP_ROUTER=$(APE_CCIP_ROUTER) RH_CCIP_ROUTER=$(RH_CCIP_ROUTER) \
	  APE_SELECTOR=$(APE_SELECTOR) RH_SELECTOR=$(RH_SELECTOR) \
	  APE_RPC=$(APE_RPC) RH_RPC=$(RH_RPC) NATIVE_VRNG=$(NATIVE_VRNG) SENDER=$(SENDER) \
	  forge script script/Record.s.sol --rpc-url $(APE_RPC)

VAULT_ORE ?= 1000ether

vault-fund: ## put GEM in the redemption vault (VAULT_ORE=1000ether)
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
	  CCIP_ROUTER=$(APE_CCIP_ROUTER) ROBINHOOD_SELECTOR=$(RH_SELECTOR) \
	  APE_RPC=$(APE_RPC) SENDER=$(SENDER) forge script script/DeployApechain.s.sol \
	  --account $(ACCOUNT) --sender $(SENDER) --rpc-url $(APE_RPC) --broadcast --slow

deploy-collection: ## deploy the collection on Robinhood (APE_TOKEN, APE_MINT_PRICE)
	@RH_CCIP_ROUTER=$(RH_CCIP_ROUTER) APECHAIN_SELECTOR=$(APE_SELECTOR) VALIDATOR=$(VALIDATOR) \
	  $(if $(TRANSFER_SECURITY_LEVEL),TRANSFER_SECURITY_LEVEL=$(TRANSFER_SECURITY_LEVEL),) \
	  $(if $(OPERATOR_LIST_ID),OPERATOR_LIST_ID=$(OPERATOR_LIST_ID),) \
	  TRAIT_ROOT=$$(cd ../frontend && node scripts/build-trait-table.mjs 12) \
	  OPEN_MINT=$(or $(OPEN_MINT),false) OPEN_MINT_CAP=$(or $(OPEN_MINT_CAP),2) \
	  APE_TOKEN=$(APE_TOKEN) APE_MINT_PRICE=$(APE_MINT_PRICE) ETH_MINT_PRICE=$(ETH_MINT_PRICE) \
	  APE_MINT_CAP=$(APE_MINT_CAP) ETH_MINT_CAP=$(ETH_MINT_CAP) \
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
