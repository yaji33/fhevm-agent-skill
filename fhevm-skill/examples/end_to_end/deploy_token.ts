/**
 * hardhat-deploy script for ConfidentialToken (ERC-7984).
 *
 * Run:
 *   npx hardhat deploy --network sepolia --tags Token
 *
 * The constructor takes (name, symbol, contractURI). contractURI is a string
 * pointing to off-chain metadata (image, description, etc.) — it can be empty
 * if you don't have one yet, but it is part of the ERC-7984 standard.
 */

import type { HardhatRuntimeEnvironment } from "hardhat/types";
import type { DeployFunction } from "hardhat-deploy/types";

const NAME = "Confidential Demo Token";
const SYMBOL = "CDT";
const CONTRACT_URI = "https://example.com/cdt-metadata.json";

const func: DeployFunction = async function (hre: HardhatRuntimeEnvironment) {
  const { deployments, getNamedAccounts } = hre;
  const { deploy, log } = deployments;
  const { deployer } = await getNamedAccounts();

  log(`\n🚀 Deploying ConfidentialToken to ${hre.network.name}`);
  log(`   Name:      ${NAME}`);
  log(`   Symbol:    ${SYMBOL}`);
  log(`   URI:       ${CONTRACT_URI}`);

  const result = await deploy("ConfidentialToken", {
    from: deployer,
    args: [NAME, SYMBOL, CONTRACT_URI],
    log: true,
    waitConfirmations: hre.network.name === "hardhat" ? 1 : 2,
  });

  log(`✅ ConfidentialToken deployed at ${result.address}`);

  if (hre.network.name === "sepolia" && process.env.ETHERSCAN_API_KEY) {
    log("⏳ Verifying on Etherscan in 30s...");
    await new Promise((r) => setTimeout(r, 30_000));
    try {
      await hre.run("verify:verify", {
        address: result.address,
        constructorArguments: [NAME, SYMBOL, CONTRACT_URI],
      });
      log("✅ Verified");
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : String(err);
      if (msg.includes("Already Verified")) log("✅ Already verified");
      else log(`⚠️  Verification failed: ${msg}`);
    }
  }
};

func.tags = ["Token", "ConfidentialToken"];
func.id = "deploy_confidential_token";

export default func;
