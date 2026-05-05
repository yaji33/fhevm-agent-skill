/**
 * hardhat-deploy script for ConfidentialCounter.
 *
 * Run:
 *   npx hardhat deploy --network sepolia --tags Counter
 *
 * Notes:
 *   - We do NOT pass any constructor args — the contract's only initializer
 *     is ZamaEthereumConfig, which auto-resolves coprocessor addresses by
 *     chainId at runtime. No env vars needed for the contract itself.
 *   - The deployer signer is configured via `hardhat vars set MNEMONIC`.
 *   - On Sepolia, deterministic deployments work because hardhat-deploy
 *     uses CREATE2 by default with the deployer's address as salt seed.
 */

import type { HardhatRuntimeEnvironment } from "hardhat/types";
import type { DeployFunction } from "hardhat-deploy/types";

const func: DeployFunction = async function (hre: HardhatRuntimeEnvironment) {
  const { deployments, getNamedAccounts } = hre;
  const { deploy, log } = deployments;
  const { deployer } = await getNamedAccounts();

  log(`\n🚀 Deploying ConfidentialCounter to ${hre.network.name}`);
  log(`   Deployer: ${deployer}`);

  const result = await deploy("ConfidentialCounter", {
    from: deployer,
    args: [],
    log: true,
    waitConfirmations: hre.network.name === "hardhat" ? 1 : 2,
  });

  log(`✅ ConfidentialCounter deployed at ${result.address}`);
  log(`   Tx: ${result.transactionHash}`);

  if (hre.network.name === "sepolia" && process.env.ETHERSCAN_API_KEY) {
    log("⏳ Verifying on Etherscan in 30s...");
    await new Promise((r) => setTimeout(r, 30_000));
    try {
      await hre.run("verify:verify", { address: result.address, constructorArguments: [] });
      log("✅ Verified");
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : String(err);
      if (msg.includes("Already Verified")) log("✅ Already verified");
      else log(`⚠️  Verification failed: ${msg}`);
    }
  }
};

func.tags = ["Counter", "ConfidentialCounter"];
func.id = "deploy_confidential_counter";

export default func;
