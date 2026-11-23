import { HardhatUserConfig } from "hardhat/config";
import "@nomicfoundation/hardhat-toolbox";
import * as dotenv from "dotenv";

dotenv.config();

// Keys come from the environment, never from source. See .env.example.
const accounts = process.env.DEPLOYER_KEY ? [process.env.DEPLOYER_KEY] : [];

const config: HardhatUserConfig = {
  solidity: {
    version: "0.8.28",
    settings: {
      optimizer: { enabled: true, runs: 200 },
      // The renderer builds large SVG strings in memory; viaIR keeps stack depth manageable.
      viaIR: true,
      // MCOPY/TSTORE probed live against ApeChain, Curtis, Robinhood and Robinhood testnet —
      // all four accept Cancun opcodes, which OpenZeppelin 5.x emits from utils/Bytes.sol.
      evmVersion: "cancun",
    },
  },
  networks: {
    hardhat: {
      allowUnlimitedContractSize: true,
    },
    // ---- ApeChain: where GEM lives and burns ----
    apechain: {
      url: process.env.APECHAIN_RPC ?? "https://apechain.calderachain.xyz/http",
      chainId: 33139,
      accounts,
    },
    curtis: {
      url: process.env.CURTIS_RPC ?? "https://curtis.rpc.caldera.xyz/http",
      chainId: 33111,
      accounts,
    },
    // ---- Robinhood Chain: where the Alien lives ----
    robinhood: {
      url: process.env.ROBINHOOD_RPC ?? "https://rpc.mainnet.chain.robinhood.com",
      chainId: 4663,
      accounts,
    },
    robinhoodTestnet: {
      url: process.env.ROBINHOOD_TESTNET_RPC ?? "https://rpc.testnet.chain.robinhood.com",
      chainId: 46630,
      accounts,
    },
  },
  etherscan: {
    // Both chains use Blockscout, which accepts any non-empty API key.
    apiKey: {
      robinhood: "blockscout",
      robinhoodTestnet: "blockscout",
      apechain: process.env.APECHAIN_ETHERSCAN_KEY ?? "blockscout",
      curtis: process.env.APECHAIN_ETHERSCAN_KEY ?? "blockscout",
    },
    customChains: [
      {
        network: "robinhood",
        chainId: 4663,
        urls: {
          apiURL: "https://robinhoodchain.blockscout.com/api",
          browserURL: "https://robinhoodchain.blockscout.com",
        },
      },
      {
        network: "robinhoodTestnet",
        chainId: 46630,
        urls: {
          apiURL: "https://explorer.testnet.chain.robinhood.com/api",
          browserURL: "https://explorer.testnet.chain.robinhood.com",
        },
      },
      {
        network: "apechain",
        chainId: 33139,
        urls: {
          apiURL: "https://apechain.calderaexplorer.xyz/api",
          browserURL: "https://apechain.calderaexplorer.xyz",
        },
      },
      {
        network: "curtis",
        chainId: 33111,
        urls: {
          apiURL: "https://curtis.explorer.caldera.xyz/api",
          browserURL: "https://curtis.explorer.caldera.xyz",
        },
      },
    ],
  },
  gasReporter: {
    enabled: process.env.REPORT_GAS === "true",
  },
};

export default config;
