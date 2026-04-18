/**
 * test.template.ts
 * FHEVM Hardhat Test Template — Production-Ready
 *
 * FILL IN BEFORE WRITING ANY TESTS
 * ---------------------------------
 * 1. Replace {{ContractName}} with your contract name.
 * 2. Replace {{contractName}} with the camelCase version.
 * 3. For every encrypted state variable, add a decrypt-and-assert test.
 * 4. Write at least one multi-transaction test that exercises the full flow.
 *    ACL gaps are only caught in multi-tx tests — single-tx tests pass even
 *    when FHE.allowThis is missing.
 * 5. Write at least one unauthorized-decrypt test to verify access control.
 *
 * NEVER DO IN TESTS
 * -----------------
 * ❌ expect(handle).to.eq(expectedHandle)    — handles are not reproducible
 * ❌ expect(handle).to.not.eq(ethers.ZeroHash) — proves only initialization, not value
 * ❌ Skip decryption to save time            — you are not testing the encrypted value
 *
 * ALWAYS DO IN TESTS
 * ------------------
 * ✅ fhevm.userDecryptEuint(FhevmType.euintXX, handle, contractAddress, signer)
 * ✅ Assert on the decrypted BigInt value — not the handle
 * ✅ Write the full multi-tx sequence: action → decrypt → assert at each step
 * ✅ Test unauthorized access: expect decrypt to throw for non-allowed addresses
 */

import { fhevm } from "hardhat";
import { FhevmType } from "@fhevm/hardhat-plugin";
import { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";
import { expect } from "chai";
import { ethers } from "hardhat";

// Import generated TypeChain types — regenerated on `npx hardhat compile`
import type { {{ContractName}}, {{ContractName}}__factory } from "../types";

// ── SIGNERS ──────────────────────────────────────────────────────────────────
// Define all signers your tests need. Fetch them once in `before`.
// Use named signers — `alice`, `bob` — not indexed — `signers[1]` — for clarity.
type Signers = {
  deployer: HardhatEthersSigner;
  alice:    HardhatEthersSigner;
  bob:      HardhatEthersSigner;
  // add more as needed: carol, mallory, etc.
};

// ── FIXTURE ──────────────────────────────────────────────────────────────────
// Deploy the contract fresh before each test.
// For multi-contract systems, deploy and wire all contracts here.
// Keep fixture focused — each describe block gets its own fixture state.

async function deploy{{ContractName}}Fixture() {
  const factory = (await ethers.getContractFactory("{{ContractName}}")) as {{ContractName}}__factory;

  // Replace with your actual constructor arguments
  const {{contractName}} = (await factory.deploy(/* constructorArgs */)) as {{ContractName}};
  await {{contractName}}.waitForDeployment();

  const contractAddress = await {{contractName}}.getAddress();

  return { {{contractName}}, contractAddress };
}

// ─────────────────────────────────────────────────────────────────────────────
// TEST SUITE
// ─────────────────────────────────────────────────────────────────────────────

describe("{{ContractName}}", function () {
  let signers:         Signers;
  let {{contractName}}: {{ContractName}};
  let contractAddress: string;

  // ── Setup ──────────────────────────────────────────────────────────────────
  before(async function () {
    const ethSigners = await ethers.getSigners();
    signers = {
      deployer: ethSigners[0],
      alice:    ethSigners[1],
      bob:      ethSigners[2],
    };
  });

  beforeEach(async function () {
    ({ {{contractName}}, contractAddress } = await deploy{{ContractName}}Fixture());
  });

  // ── Suite 1: Deployment ──────────────────────────────────────────────────────
  describe("Deployment", function () {

    it("deploys with correct initial state", async function () {
      // Verify plaintext initial state
      // expect(await {{contractName}}.owner()).to.eq(signers.deployer.address);

      // Verify encrypted state is uninitialized
      // const handle = await {{contractName}}.get{{FieldName}}(signers.alice.address);
      // expect(handle).to.eq(ethers.ZeroHash); // bytes32(0) = FHE.isInitialized false
    });

  });

  // ── Suite 2: {{WriteFunctionName}} ────────────────────────────────────────────
  describe("{{writeFunctionName}}", function () {

    it("stores encrypted value and caller can decrypt it", async function () {
      const clearValue = 42n; // the plaintext value to encrypt

      // ── Build encrypted input ──────────────────────────────────────────────
      // createEncryptedInput is bound to (contractAddress, signer.address).
      // The ZKPoK proof is only valid when alice calls the contract.
      // Using bob's address in createEncryptedInput and then calling with alice
      // will cause FHE.fromExternal to revert.
      const input = await fhevm
        .createEncryptedInput(contractAddress, signers.alice.address)
        .add64(clearValue) // match the Solidity type: add64 for euint64
        .encrypt();

      // ── Execute transaction ────────────────────────────────────────────────
      const tx = await {{contractName}}
        .connect(signers.alice)
        .{{writeFunctionName}}(input.handles[0], input.inputProof);
      await tx.wait();

      // ── Decrypt and assert ─────────────────────────────────────────────────
      // ALWAYS decrypt before asserting. Never assert on the raw handle.
      // The handle is a bytes32 pointer — it reveals nothing about the value.
      const handle = await {{contractName}}.get{{FieldName}}(signers.alice.address);

      // Initialization check: handle should not be bytes32(0)
      expect(handle).to.not.eq(ethers.ZeroHash);

      // Decrypt: signer must be the address that was FHE.allow'd in the contract
      const decrypted = await fhevm.userDecryptEuint(
        FhevmType.euint64, // must match the Solidity type
        handle,
        contractAddress,
        signers.alice      // must match FHE.allow(handle, alice.address) in contract
      );

      expect(decrypted).to.eq(clearValue);
    });

    it("reverts when called without a valid proof", async function () {
      // Test that FHE.fromExternal validates the proof — wrong signer fails
      const input = await fhevm
        .createEncryptedInput(contractAddress, signers.alice.address) // bound to alice
        .add64(100n)
        .encrypt();

      // Bob tries to submit alice's input — should revert (proof/signer mismatch)
      await expect(
        {{contractName}}
          .connect(signers.bob)
          .{{writeFunctionName}}(input.handles[0], input.inputProof)
      ).to.be.reverted;
    });

    // Add more revert cases:
    // - uninitialized prerequisite state
    // - zero amount
    // - caller-specific access restrictions

  });

  // ── Suite 3: Multi-transaction flow (catches ACL gaps) ────────────────────────
  // This is the most important test suite. Single-tx tests pass even when
  // FHE.allowThis is missing. Multi-tx tests catch ACL gaps that Hardhat's
  // partial ACL enforcement might otherwise mask.
  describe("Multi-transaction flow", function () {

    it("full flow: tx1 → tx2 → tx3 — handle accessible across transactions", async function () {
      // ── tx 1: Alice writes encrypted state ──────────────────────────────────
      const input1 = await fhevm
        .createEncryptedInput(contractAddress, signers.alice.address)
        .add64(500n)
        .encrypt();

      await (await {{contractName}}
        .connect(signers.alice)
        .{{writeFunctionName}}(input1.handles[0], input1.inputProof)
      ).wait();

      // Decrypt at checkpoint 1 — verify tx1 state is correct
      const handle1 = await {{contractName}}.get{{FieldName}}(signers.alice.address);
      const value1  = await fhevm.userDecryptEuint(
        FhevmType.euint64, handle1, contractAddress, signers.alice
      );
      expect(value1).to.eq(500n);

      // ── tx 2: Some action that reads the handle from tx 1 ─────────────────
      // This tx proves FHE.allowThis was called in tx 1 — if not, this reverts.
      // await (await {{contractName}}.connect(signers.alice).{{secondAction}}()).wait();

      // Decrypt at checkpoint 2
      // const handle2 = await {{contractName}}.get{{AnotherField}}(signers.alice.address);
      // const value2  = await fhevm.userDecryptEuint(FhevmType.euint64, handle2, contractAddress, signers.alice);
      // expect(value2).to.eq(expectedValue2);

      // ── tx 3: Final assertion ──────────────────────────────────────────────
      // ...
    });

  });

  // ── Suite 4: Access control ────────────────────────────────────────────────
  describe("Access control", function () {

    it("unauthorized address cannot decrypt protected handle", async function () {
      // Alice writes — only alice gets FHE.allow in the contract
      const input = await fhevm
        .createEncryptedInput(contractAddress, signers.alice.address)
        .add64(999n)
        .encrypt();
      await (await {{contractName}}
        .connect(signers.alice)
        .{{writeFunctionName}}(input.handles[0], input.inputProof)
      ).wait();

      const handle = await {{contractName}}.get{{FieldName}}(signers.alice.address);

      // Bob has no FHE.allow for this handle — expect the decrypt to fail
      await expect(
        fhevm.userDecryptEuint(FhevmType.euint64, handle, contractAddress, signers.bob)
      ).to.be.rejectedWith(/not allowed|permission|unauthorized/i);
    });

    it("only owner can call admin functions", async function () {
      await expect(
        {{contractName}}.connect(signers.alice).{{adminFunction}}(/* args */)
      ).to.be.revertedWithCustomError({{contractName}}, "OwnableUnauthorizedAccount");
    });

  });

  // ── Suite 5: Edge cases ────────────────────────────────────────────────────
  describe("Edge cases", function () {

    it("handles uninitialized state correctly", async function () {
      // Before any write, the handle should be bytes32(0)
      const handle = await {{contractName}}.get{{FieldName}}(signers.alice.address);
      expect(handle).to.eq(ethers.ZeroHash);
      // If the contract has a function that reads uninitialized state,
      // verify it reverts or returns a safe default — not garbage.
    });

    it("handles zero value input", async function () {
      const input = await fhevm
        .createEncryptedInput(contractAddress, signers.alice.address)
        .add64(0n) // zero is a valid encrypted value — not bytes32(0)
        .encrypt();

      // Depending on contract logic: may succeed (storing 0) or revert
      // Document the expected behavior and test it explicitly
    });

    // Add arithmetic boundary tests:
    // - maximum valid value (e.g., 850 for a score, type max for amounts)
    // - overflow protection (submit a value that would overflow and verify guard)
    // - underflow protection (subtract more than balance and verify no wrap)

  });

});