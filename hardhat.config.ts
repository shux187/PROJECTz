// Plugins and networks are added when the project is built.
import { defineConfig } from "hardhat/config";

export default defineConfig({
  solidity: {
    version: "0.8.34",
    settings: { evmVersion: "prague", optimizer: { enabled: true, runs: 200 } },
  },
});
