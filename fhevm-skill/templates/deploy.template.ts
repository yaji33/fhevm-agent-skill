/**
 * deploy.template.ts — hardhat-deploy template for multi-contract FHEVM systems.
 *
 * Purpose
 * -------
 * For a single-contract dApp (counter / token), one deploy script is enough.
 * For multi-contract systems where contracts call each other and pass
 * encrypted handles, you MUST wire ACL permissions AFTER all contracts are
 * deployed. This template shows that pattern, mirroring the pattern used in
 * the Privance lending protocol (CollateralManager + RepaymentTracker +
 * LendingMarketplace).
 *
 * The Cardinal Rule
 * -----------------
 * If contract A passes an encrypted handle to contract B, contract A must
 * call FHE.allow(handle, B_address) — usually inside the function that creates
 * the handle. But if B was deployed AFTER A, you need a post-deploy wiring
 * step to tell A who B is.
 *
 * Naming and Tag Convention
 * -------------------------
 * - One file per contract: `01_deploy_collateral.ts`, `02_deploy_repayment.ts`, etc.
 * - Number prefix controls execution order (hardhat-deploy sorts alphabetically).
 * - Each file exports a `tags` array; you can deploy individually with
 *   `--tags Collateral`, or all together with `--tags FullStack`.
 * - The dependency graph is declared via `func.dependencies = ["DependencyTag"]`.
 *
 * File Layout (mirrors Privance/packages/hardhat/deploy/)
 * -------------------------------------------------------
 *   deploy/
 *     01_deploy_collateral.ts          # Tags: Collateral, FullStack
 *     02_deploy_repayment.ts           # Tags: Repayment, FullStack
 *     03_deploy_marketplace.ts         # Tags: Marketplace, FullStack
 *     99_wire_authorizations.ts        # Tags: Wire, FullStack — runs LAST
 *
 * Usage
 * -----
 *   npx hardhat deploy --network sepolia --tags FullStack
 *
 * THIS FILE
 * ---------
 * The example below is `99_wire_authorizations.ts`. Adapt names + ABIs to
 * your project. The key idea is: read the addresses of your dependencies
 * from `deployments`, then call setter methods on each contract to wire up
 * cross-contract permissions.
 */

import type { HardhatRuntimeEnvironment } from "hardhat/types";
import type { DeployFunction } from "hardhat-deploy/types";

// ============================================================================
// Example: 01_deploy_collateral.ts
// ----------------------------------------------------------------------------
// const collateral: DeployFunction = async function (hre) {
//   const { deploy } = hre.deployments;
//   const { deployer } = await hre.getNamedAccounts();
//   await deploy("CollateralManager", {
//     from: deployer,
//     args: [],
//     log: true,
//   });
// };
// collateral.tags = ["Collateral", "FullStack"];
// collateral.id = "deploy_collateral";
// export default collateral;
// ============================================================================

// ============================================================================
// 99_wire_authorizations.ts — runs LAST and wires cross-contract permissions
// ============================================================================

const wire: DeployFunction = async function (hre: HardhatRuntimeEnvironment) {
  const { deployments, getNamedAccounts, ethers } = hre;
  const { log, get } = deployments;
  const { deployer } = await getNamedAccounts();
  const signer = await ethers.getSigner(deployer);

  log(`\n🔗 Wiring cross-contract authorizations on ${hre.network.name}`);

  // ─── 1. Resolve the deployed addresses ──────────────────────────────────
  const collateral = await get("CollateralManager");
  const repayment = await get("RepaymentTracker");
  const marketplace = await get("LendingMarketplace");

  log(`   CollateralManager:  ${collateral.address}`);
  log(`   RepaymentTracker:   ${repayment.address}`);
  log(`   LendingMarketplace: ${marketplace.address}`);

  // ─── 2. Tell CollateralManager about LendingMarketplace ─────────────────
  // The marketplace will read the borrower's encrypted credit score from
  // CollateralManager. The CollateralManager must call FHE.allow on its
  // score handles so the marketplace can decrypt them.
  //
  // The standard pattern: CollateralManager exposes a setter
  // `updateMarketplace(address)` that records the marketplace address and
  // (if the score has already been computed) re-runs FHE.allow to grant
  // the marketplace access to existing handles.
  const collateralContract = await ethers.getContractAt(
    "CollateralManager",
    collateral.address,
    signer,
  );
  log(`   → CollateralManager.updateMarketplace(${marketplace.address})`);
  const tx1 = await collateralContract.updateMarketplace(marketplace.address);
  await tx1.wait();

  // ─── 3. Tell RepaymentTracker about LendingMarketplace ──────────────────
  const repaymentContract = await ethers.getContractAt(
    "RepaymentTracker",
    repayment.address,
    signer,
  );
  log(`   → RepaymentTracker.updateMarketplace(${marketplace.address})`);
  const tx2 = await repaymentContract.updateMarketplace(marketplace.address);
  await tx2.wait();

  // ─── 4. Tell LendingMarketplace about its dependencies ──────────────────
  // The marketplace needs to know where to call to read encrypted state.
  const marketplaceContract = await ethers.getContractAt(
    "LendingMarketplace",
    marketplace.address,
    signer,
  );
  log(`   → LendingMarketplace.setCollateralManager(${collateral.address})`);
  const tx3 = await marketplaceContract.setCollateralManager(collateral.address);
  await tx3.wait();
  log(`   → LendingMarketplace.setRepaymentTracker(${repayment.address})`);
  const tx4 = await marketplaceContract.setRepaymentTracker(repayment.address);
  await tx4.wait();

  log(`✅ All authorizations wired`);
};

wire.tags = ["Wire", "FullStack"];
wire.dependencies = ["Collateral", "Repayment", "Marketplace"]; // ensure order
wire.id = "wire_authorizations";

export default wire;

/* ============================================================================
 * IN-CONTRACT IMPLEMENTATION SKETCH
 * ----------------------------------------------------------------------------
 * The setter functions on each contract should look roughly like this:
 *
 *   contract CollateralManager is ZamaEthereumConfig, Ownable {
 *       address public marketplace;
 *
 *       function updateMarketplace(address newMarketplace) external onlyOwner {
 *           marketplace = newMarketplace;
 *           // Note: existing handles created BEFORE this call do not
 *           // automatically get FHE.allow for the new marketplace. If you
 *           // need to retroactively grant, store the score handles in a
 *           // map and iterate; if your design only forward-grants (e.g.
 *           // borrowers must compute score AFTER deploy), no iteration
 *           // is needed.
 *       }
 *
 *       function computeScore(externalEuint64 e, bytes calldata p) external {
 *           euint64 score = FHE.fromExternal(e, p);
 *           _scores[msg.sender] = score;
 *           FHE.allowThis(score);
 *           FHE.allow(score, msg.sender);
 *           if (marketplace != address(0)) {
 *               FHE.allow(score, marketplace); // ← cross-contract grant
 *           }
 *       }
 *   }
 * ============================================================================ */
