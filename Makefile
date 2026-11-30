# NEMESIS — contracts
#
# Everything that touches a chain goes through the Foundry keystore. No private key is read from
# the environment; `--account` asks for the password when it needs it.
SHELL := /bin/bash
.DEFAULT_GOAL := help

ACCOUNT       ?= k2-new
# MAINNET=1 swaps every endpoint, EID and RPC to production in one go.
MAINNET ?= 0
ifeq ($(MAINNET),1)
CURTIS_RPC      ?= https://apechain.calderachain.xyz/http
RH_RPC          ?= https://rpc.mainnet.chain.robinhood.com
CURTIS_ENDPOINT := 0x6f475642a6e85809b1c36fa62763669b1b48dd5b
RH_ENDPOINT     := 0x6f475642a6e85809b1c36fa62763669b1b48dd5b
CURTIS_EID      := 30312
RH_EID          := 30416
else
CURTIS_RPC    ?= https://curtis.rpc.caldera.xyz/http

# The collection can live on either testnet. Read the chain id the deploy wrote and follow it, so
# `make art`, `make peers` and `make verify` target the lane that is actually deployed.
LANE_CHAIN := $(shell grep -h '^NEXT_PUBLIC_CHAIN_ID=' deployments/*.env 2>/dev/null | head -1 | cut -d= -f2)
RH_RPC        ?= $(if $(filter 84532,$(LANE_CHAIN)),https://sepolia.base.org,https://rpc.testnet.chain.robinhood.com)

CURTIS_ENDPOINT := 0x6c7ab2202c98c4227c5c46f1417d81144da716ff
RH_ENDPOINT     := 0x3acaaf60502791d199a5a5f0b173d78229ebfe32
CURTIS_EID      := 40306
RH_EID          ?= $(if $(filter 84532,$(LANE_CHAIN)),40245,40451)
endif
BURN_SINK       := 0x000000000000000000000000000000000000dEaD
# Public WalletConnect project id: it ships in the client bundle, so it is not a secret.
WC_PROJECT_ID   ?= e51166754b3faef1714e5f0d8b7f437b

# Reads a value written by the deploy scripts. The active build wins: spore.env describes the
# current collection, apechain.env the current ApeChain side, and robinhood.env is only a fallback
# for the older testnet lane. Glob order is not good enough — a stale file silently wins otherwise.
DEPLOY_FILES := deployments/spore.env deployments/apechain.env deployments/robinhood.env
env = $(shell for f in $(DEPLOY_FILES); do \
        v=$$(grep -h '^NEXT_PUBLIC_$(1)=' $$f 2>/dev/null | head -1 | cut -d= -f2); \
        if [ -n "$$v" ]; then echo $$v; break; fi; done)

.PHONY: help wallet balances gas build test test-ts table deploy deploy-mocks deploy-apechain \
        deploy-robinhood peers delegate dvn fund-vault quote fulfill addresses verify env art crosschain deploy-spore spore-params spore-env lz-send lz-recv lz-uln-send lz-uln-recv lz-status lz-gas lz-recover recover lz-send-rh redeem-policy vault-fund deploy-base peers-base verify-base clean
.PHONY: $(shell seq 1 6 | sed 's/^/activate-/')

help:
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

## ---------------------------------------------------------------- setup

wallet: ## show the deployer address for ACCOUNT
	@cast wallet address --account $(ACCOUNT)

balances: ## APE on Curtis, ETH on Robinhood testnet, GEM in the sink
	@ADDR=$$(cast wallet address --account $(ACCOUNT)); \
	echo "deployer $$ADDR"; \
	echo "curtis   $$(cast balance $$ADDR --rpc-url $(CURTIS_RPC) --ether) APE"; \
	echo "robinhood $$(cast balance $$ADDR --rpc-url $(RH_RPC) --ether) ETH"; \
	if [ -n "$(call env,ORE)" ]; then echo "gem sink $$(cast call $(call env,ORE) 'balanceOf(address)(uint256)' $(BURN_SINK) --rpc-url $(CURTIS_RPC))"; fi

gas: ## current gas price on both chains
	@echo "curtis    $$(cast gas-price --rpc-url $(CURTIS_RPC))"
	@echo "robinhood $$(cast gas-price --rpc-url $(RH_RPC))"

addresses: ## print every deployed address
	@cat deployments/*.env 2>/dev/null || echo "nothing deployed yet"

build: ## compile contracts
	@forge build

test: ## foundry suite
	@forge test -vv

test-ts: ## hardhat suite
	@npx hardhat test

table: ## regenerate the sealed trait table (writes frontend/src/lib/traits.json)
	@cd ../frontend && node scripts/build-trait-table.mjs 12

## ---------------------------------------------------------------- deploy

deploy: ## full testnet deploy: mocks, MissionControl, collection, env file
	@ACCOUNT=$(ACCOUNT) CURTIS_RPC=$(CURTIS_RPC) RH_RPC=$(RH_RPC) bash scripts/deploy-testnet.sh

deploy-mocks: ## only the Curtis stand-in GEM + vRNG
	@S=$$(cast wallet address --account $(ACCOUNT)); SENDER=$$S forge script script/DeployTestnetMocks.s.sol \
	--account $(ACCOUNT) --sender $$S --rpc-url $(CURTIS_RPC) --broadcast

deploy-apechain: ## only MissionControl + vault (needs GEM_ADDRESS, VRNG_ADDRESS)
	@test -n "$(GEM_ADDRESS)" || { echo "set GEM_ADDRESS and VRNG_ADDRESS"; exit 1; }; \
	GEM_ADDRESS=$(GEM_ADDRESS) PNINE_ADDRESS=0x0000000000000000000000000000000000000000 \
	VRNG_ADDRESS=$(VRNG_ADDRESS) LAYERZERO_ENDPOINT=$(CURTIS_ENDPOINT) ROBINHOOD_EID=$(RH_EID) \
	BURN_SINK=$(BURN_SINK) SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/DeployApechain.s.sol --account $(ACCOUNT) --sender $$(cast wallet address --account $(ACCOUNT)) \
	--rpc-url $(CURTIS_RPC) --broadcast

deploy-robinhood: ## only the collection
	@TRAIT_ROOT=$$(cd ../frontend && node scripts/build-trait-table.mjs 12) OPEN_MINT=true OPEN_MINT_CAP=2 \
	LAYERZERO_ENDPOINT=$(RH_ENDPOINT) APECHAIN_EID=$(CURTIS_EID) SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/DeployLocal.s.sol --account $(ACCOUNT) --sender $$(cast wallet address --account $(ACCOUNT)) \
	--rpc-url $(RH_RPC) --broadcast --slow

## ---------------------------------------------------------------- wiring

peers: ## set the LayerZero peer on both sides (run once, after deploy)
	@CONTROL=$(call env,MISSION_CONTROL); RECEIVER=$(call env,MISSION_RECEIVER); \
	test -n "$$CONTROL" && test -n "$$RECEIVER" || { echo "deploy first: missing addresses"; exit 1; }; \
	check_code() { name=$$1; addr=$$2; rpc=$$3; code=""; \
	  for i in 1 2 3 4 5; do code=$$(cast code $$addr --rpc-url $$rpc 2>/dev/null); \
	    [ "$${#code}" -gt 10 ] && return 0; sleep 2; done; \
	  echo "  $$name $$addr has no code on $$rpc"; exit 1; }; \
	check_code control "$$CONTROL" "$(CURTIS_RPC)"; \
	check_code receiver "$$RECEIVER" "$(RH_RPC)"; \
	echo "control $$CONTROL  receiver $$RECEIVER"; \
	cast send $$CONTROL "setRobinhoodPeer(address)" $$RECEIVER --account $(ACCOUNT) --rpc-url $(CURTIS_RPC); \
	cast send $$RECEIVER "setApechainPeer(address)" $$CONTROL --account $(ACCOUNT) --rpc-url $(RH_RPC); \
	echo "--- verify ---"; \
	cast call $$CONTROL "peers(uint32)(bytes32)" $(RH_EID) --rpc-url $(CURTIS_RPC); \
	cast call $$RECEIVER "peers(uint32)(bytes32)" $(CURTIS_EID) --rpc-url $(RH_RPC)

delegate: ## who may change the LayerZero config, on both endpoints
	@CONTROL=$(call env,MISSION_CONTROL); RECEIVER=$(call env,MISSION_RECEIVER); \
	echo "control  delegate $$(cast call $(CURTIS_ENDPOINT) 'getDelegate(address)(address)' $$CONTROL --rpc-url $(CURTIS_RPC))"; \
	echo "receiver delegate $$(cast call $(RH_ENDPOINT) 'getDelegate(address)(address)' $$RECEIVER --rpc-url $(RH_RPC))"

dvn: ## LayerZero config currently applied to both paths
	@echo "curtis endpoint  $(CURTIS_ENDPOINT)  eid $(CURTIS_EID)"
	@echo "robinhood endpoint $(RH_ENDPOINT)  eid $(RH_EID)"
	@echo "check the applied DVN set on layerzeroscan before assuming the default works"

## ---------------------------------------------------------------- operations

quote: ## price of an activation, e.g. make quote ID=6
	@ID=$(or $(ID),6); \
	cast call $(call env,MISSION_CONTROL) "quote(uint8)(uint256,uint256)" $$ID --rpc-url $(CURTIS_RPC)

fund-vault: ## move GEM into the vault so redemption can pay out (AMOUNT in GEM)
	@AMOUNT=$(or $(AMOUNT),100000); GEM=$(call env,ORE); VAULT=$(call env,VAULT); \
	cast send $$GEM "approve(address,uint256)" $$VAULT $$AMOUNT"ether" --account $(ACCOUNT) --rpc-url $(CURTIS_RPC); \
	cast send $$VAULT "fund(uint256)" $$AMOUNT"ether" --account $(ACCOUNT) --rpc-url $(CURTIS_RPC)

fulfill: ## roll the mock vRNG by hand, e.g. make fulfill ID=1
	@cast send $(call env,VRNG) "fulfill(uint256,uint256)" $(or $(ID),1) $(or $(RAND),12345) \
	--account $(ACCOUNT) --rpc-url $(CURTIS_RPC)

verify: ## check every deployed address really has code (catches a silent broadcast failure)
	@CURTIS_RPC=$(CURTIS_RPC) RH_RPC=$(RH_RPC) RH_EID=$(RH_EID) APECHAIN_EID_VAL=$(CURTIS_EID) bash scripts/verify-deploy.sh

deploy-base: ## deploy the collection on Base Sepolia (a lane LayerZero actually bridges)
	@$(MAKE) deploy-robinhood RH_RPC=https://sepolia.base.org \
	  RH_ENDPOINT=0x6EDCE65403992e310A62460808c4b910D972f10f RH_EID=40245

peers-base: ## wire the Curtis <-> Base Sepolia lane
	@$(MAKE) peers RH_RPC=https://sepolia.base.org RH_EID=40245

verify-base: ## verify the Base Sepolia lane
	@$(MAKE) verify RH_RPC=https://sepolia.base.org RH_EID=40245

env: ## regenerate ../frontend/.env.local from whatever is in deployments/
	@{ echo "# generated by make env"; cat deployments/apechain.env deployments/robinhood.env; \
	   echo "NEXT_PUBLIC_CURTIS_RPC=$(CURTIS_RPC)"; \
	   echo "NEXT_PUBLIC_BASE_SEPOLIA_RPC=https://sepolia.base.org"; \
	   echo "NEXT_PUBLIC_WC_PROJECT_ID=$(WC_PROJECT_ID)"; \
	   echo "NEXT_PUBLIC_ROBINHOOD_TESTNET_RPC=https://rpc.testnet.chain.robinhood.com"; } > ../frontend/.env.local
	@echo "wrote ../frontend/.env.local"
	@grep CHAIN_ID ../frontend/.env.local

art: ## seed pixel art for Aliens after the deploy (FROM=13 TO=<pre-seed up to>)
	@ART_FROM=$(or $(FROM),13) ART_TO=$(or $(TO),0) ALIEN=$(call env,ALIEN) ALIEN_DATA=$(call env,ALIEN_DATA) \
	SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/SeedArt.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(RH_RPC) --broadcast --slow

crosschain: ## send one Feed end to end and wait for delivery (ALIEN_ID=1)
	@ALIEN_ID=$(or $(ALIEN),1) ACCOUNT=$(ACCOUNT) CURTIS_RPC=$(CURTIS_RPC) RH_RPC=$(RH_RPC) bash scripts/crosschain-test.sh

deploy-spore: ## deploy the SPORE test collection (cheap economics, own name)
	@TRAIT_ROOT=$$(cd ../frontend && node scripts/build-trait-table.mjs 12) OPEN_MINT=true OPEN_MINT_CAP=2 \
	LAYERZERO_ENDPOINT=$(RH_ENDPOINT) APECHAIN_EID=$(CURTIS_EID) SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/DeploySpore.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(RH_RPC) --broadcast --slow

spore-params: ## price every SPORE activation at 1-2 GEM (one prompt, six transactions)
	@CONTROL=$(call env,MISSION_CONTROL) SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/SporeParams.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(CURTIS_RPC) --broadcast --slow

spore-env: ## point the frontend at the SPORE collection
	@{ echo "# generated by make spore-env"; cat deployments/apechain.env deployments/spore.env; \
	   echo "NEXT_PUBLIC_APECHAIN_RPC=https://apechain.calderachain.xyz/http"; \
	   echo "NEXT_PUBLIC_ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com"; \
	   echo "NEXT_PUBLIC_CURTIS_RPC=https://curtis.rpc.caldera.xyz/http"; \
	   echo "NEXT_PUBLIC_BASE_SEPOLIA_RPC=https://sepolia.base.org"; \
	   echo "NEXT_PUBLIC_WC_PROJECT_ID=$(WC_PROJECT_ID)"; } > ../frontend/.env.local
	@echo "wrote ../frontend/.env.local"
	@grep CHAIN_ID ../frontend/.env.local

# LayerZero per-OApp configuration. Copied from an OApp already running the same pathway.
APECHAIN_SENDLIB := 0xc39161c743d0307eb9bcc9fef03eeb9dc4802de7
RH_RECVLIB       := 0xe1844c5d63a9543023008d332bd3d2e6f1fe1043
REF_APECHAIN     := 0xe4103e80c967f58591a1d7ca443ed7e392fed862
REF_ROBINHOOD    := 0x8f86a15ec17cb3369d8b3e666dadbc11daa82b79

lz-send: ## declare executor + DVNs on the ApeChain OApp
	@LZ_ENDPOINT=$(CURTIS_ENDPOINT) REF_OAPP=$(REF_APECHAIN) OAPP=$(call env,MISSION_CONTROL) \
	LIB=$(APECHAIN_SENDLIB) EID=$(RH_EID) COPY_EXECUTOR=true COPY_ULN=true \
	SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/CopyLzConfig.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(CURTIS_RPC) --broadcast

lz-recv: ## declare DVNs on the collection OApp
	@LZ_ENDPOINT=$(RH_ENDPOINT) REF_OAPP=$(REF_ROBINHOOD) OAPP=$(call env,MISSION_RECEIVER) \
	LIB=$(RH_RECVLIB) EID=$(CURTIS_EID) COPY_EXECUTOR=false COPY_ULN=true \
	SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/CopyLzConfig.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(RH_RPC) --broadcast

# One real DVN (LayerZero Labs) instead of three: same pathway, a fraction of the fee.
# DVNs that actually attest the ApeChain -> Robinhood pathway. The ones below are taken from
# ApeCoin's working config; other DVN addresses on those chains reject 30416 with
# DVN_EidNotSupported. Second choice is the Horizen pair.
DVN_APECHAIN  ?= 0x6788f52439aca6bff597d3eec2dc9a44b8fee842
DVN_ROBINHOOD ?= 0xd01ae6905d48315f7be10c7330aecf8360ef5b12
# fallback: 0xdd7b5e1db4aafd5c8ec3b764efb8ed265aa5445b / 0x1258a278519c7f4bd997a9c3bfd4aa802a028d89
ULN_APE_1DVN := 0x000000000000000000000000000000000000000000000000000000000000001400000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000c000000000000000000000000000000000000000000000000000000000000001000000000000000000000000000000000000000000000000000000000000000001000000000000000000000000965a80dc87cec5848310e612dead84b543aef8740000000000000000000000000000000000000000000000000000000000000000
ULN_RH_1DVN  := 0x000000000000000000000000000000000000000000000000000000000000001400000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000c000000000000000000000000000000000000000000000000000000000000001000000000000000000000000000000000000000000000000000000000000000001000000000000000000000000d01ae6905d48315f7be10c7330aecf8360ef5b120000000000000000000000000000000000000000000000000000000000000000

lz-uln-send: ## set a 1-DVN ULN config on the ApeChain OApp
	@LZ_ENDPOINT=$(CURTIS_ENDPOINT) OAPP=$(call env,MISSION_CONTROL) LIB=$(APECHAIN_SENDLIB) EID=$(RH_EID) \
	DVN=$(DVN_APECHAIN) SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/SetLzUln.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(CURTIS_RPC) --broadcast

lz-uln-recv: ## set a 1-DVN ULN config on the collection OApp
	@LZ_ENDPOINT=$(RH_ENDPOINT) OAPP=$(call env,MISSION_RECEIVER) LIB=$(RH_RECVLIB) EID=$(CURTIS_EID) \
	DVN=$(DVN_ROBINHOOD) SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/SetLzUln.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(RH_RPC) --broadcast

GAS ?= 500000

lz-gas: ## set the gas the executor is given on the destination (GAS=500000)
	@CTRL=$(call env,MISSION_CONTROL); \
	test -n "$$CTRL" || { echo "no MissionControl in deployments/"; exit 1; }; \
	echo "  control    $$CTRL"; \
	echo "  gas antes  $$(cast call $$CTRL 'lzReceiveGas()(uint128)' --rpc-url $(CURTIS_RPC) | awk '{print $$1}')"; \
	cast send $$CTRL "setLzReceiveGas(uint128)" $(GAS) --account $(ACCOUNT) --rpc-url $(CURTIS_RPC) >/dev/null; \
	echo "  gas ahora  $$(cast call $$CTRL 'lzReceiveGas()(uint128)' --rpc-url $(CURTIS_RPC) | awk '{print $$1}')"

# The message that is verified but stuck behind two dead nonces. Reconstructed and hash-checked
# against inboundPayloadHash, so the recovery script refuses to send if it stops matching.
STUCK_GUID  := 0x43e59dff5a6dc9ed14633cc931d130b05a4263796086d70a3a6c7b1b7cd5460e
STUCK_NONCE := 3
STUCK_MSG   := 0x00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000006000000000000000000000000000000000000000000000000000000000000000d0000000000000000000000000000000000000000000000000000000000000001000000000000000000000000051d3f8840a437ef2c43b2fa05e797db0176a0ce0000000000000000000000000000000000000000000000000de0b6b3a764000000000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000004

lz-send-rh: ## declare the DVNs the collection uses to SEND back to ApeChain
	@LZ_ENDPOINT=$(RH_ENDPOINT) REF_OAPP=$(REF_ROBINHOOD) OAPP=$(call env,MISSION_RECEIVER) \
	LIB=$(APECHAIN_SENDLIB) EID=$(CURTIS_EID) COPY_EXECUTOR=true COPY_ULN=true \
	SENDER=$$(cast wallet address --account $(ACCOUNT)) \
	forge script script/CopyLzConfig.s.sol --account $(ACCOUNT) \
	--sender $$(cast wallet address --account $(ACCOUNT)) --rpc-url $(RH_RPC) --broadcast

REDEEM_BASE ?= 100ether
REDEEM_PER  ?= 10ether

redeem-policy: ## price the redemption on the collection (REDEEM_BASE, REDEEM_PER)
	@ALIEN=$(call env,ALIEN); test -n "$$ALIEN" || { echo "no collection in deployments/"; exit 1; }; \
	echo "  alien $$ALIEN"; \
	cast send $$ALIEN "setRedemptionPolicy(uint256,uint256)" $(REDEEM_BASE) $(REDEEM_PER) \
	  --account $(ACCOUNT) --rpc-url $(RH_RPC) >/dev/null; \
	echo "  base $(REDEEM_BASE) + $(REDEEM_PER) por energía"

VAULT_ORE ?= 1000ether

vault-fund: ## put ORE in the vault so redemptions can be paid (VAULT_ORE=1000ether)
	@VAULT=$(call env,VAULT); ORE=$(call env,ORE); \
	test -n "$$VAULT" && test -n "$$ORE" || { echo "no vault in deployments/"; exit 1; }; \
	cast send $$ORE "approve(address,uint256)" $$VAULT $(VAULT_ORE) --account $(ACCOUNT) --rpc-url $(CURTIS_RPC) >/dev/null; \
	cast send $$VAULT "fund(uint256)" $(VAULT_ORE) --account $(ACCOUNT) --rpc-url $(CURTIS_RPC) >/dev/null; \
	echo "  vault $$VAULT ahora tiene $$(cast call $$VAULT 'reserve()(uint256)' --rpc-url $(CURTIS_RPC) | awk '{print $$1}') wei de ORE"

recover: ## deliver the message stuck behind dead nonces (three tiny Robinhood transactions)
	@GUID=$(STUCK_GUID) NONCE=$(STUCK_NONCE) MESSAGE=$(STUCK_MSG) ACCOUNT=$(ACCOUNT) \
	RH_RPC=$(RH_RPC) RH_ENDPOINT=$(RH_ENDPOINT) SRC_EID=$(CURTIS_EID) \
	bash scripts/lz-recover.sh

lz-recover: ## deliver a verified message stuck behind unverified nonces (GUID= NONCE= MESSAGE=)
	@GUID=$(GUID) NONCE=$(NONCE) MESSAGE=$(MESSAGE) ACCOUNT=$(ACCOUNT) RH_RPC=$(RH_RPC) RH_ENDPOINT=$(RH_ENDPOINT) SRC_EID=$(CURTIS_EID) \
	bash scripts/lz-recover.sh

lz-status: ## show the active DVN set on both sides and the current message fee
	@CURTIS_RPC=$(CURTIS_RPC) RH_RPC=$(RH_RPC) RH_EID=$(RH_EID) CURTIS_EID=$(CURTIS_EID) \
	CURTIS_ENDPOINT=$(CURTIS_ENDPOINT) RH_ENDPOINT=$(RH_ENDPOINT) bash scripts/lz-status.sh

clean: ## remove build output
	@rm -rf out cache cache_foundry broadcast artifacts typechain-types
