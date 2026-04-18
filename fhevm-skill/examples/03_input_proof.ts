/**
 * 03_input_proof.ts
 * Encrypted Input Construction — Every pattern an agent needs.
 *
 * PURPOSE
 * -------
 * This file is the reference for building encrypted inputs in tests and frontends.
 * It covers single inputs, multi-value inputs (multiple handles from one proof),
 * mixed-type inputs, and the most common mistakes that produce silent failures.
 *
 * THE INPUT PIPELINE
 * ------------------
 * 1. Client creates an EncryptedInput bound to a (contract, signer) pair.
 *    The binding is cryptographic — the proof is invalid for any other pair.
 * 2. Client adds values to the input and calls .encrypt().
 * 3. encrypt() returns { handles: bytes32[], inputProof: bytes }.
 *    handles[0] is the first added value, handles[1] is the second, etc.
 *    inputProof covers ALL handles in this input — one proof for the set.
 * 4. Client submits (handles[i], inputProof) to the contract function.
 * 5. Contract calls FHE.fromExternal(handles[i], inputProof) to validate.
 *
 * CRITICAL RULE: inputProof is bound to the (contract, signer) pair AND to the
 * full set of handles. You cannot mix handles from two different encrypt() calls
 * and use one of their proofs — the proof will fail validation.
 */

import { fhevm } from "hardhat";
import { FhevmType } from "@fhevm/hardhat-plugin";
import { ethers } from "hardhat";
import { expect } from "chai";

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 1 — Single encrypted value
// The simplest case. One value, one handle, one proof.
// ─────────────────────────────────────────────────────────────────────────────

async function singleEncryptedValue() {
  const [deployer, alice] = await ethers.getSigners();

  // Deploy your contract (example — replace with your factory)
  const factory = await ethers.getContractFactory("EncryptedTypesReference");
  const contract = await factory.deploy();
  const contractAddress = await contract.getAddress();

  const clearAmount = 1000n; // the plaintext value we want to encrypt

  // Step 1: Create an EncryptedInput bound to this contract AND this signer.
  //   - contractAddress: the contract that will receive and validate the input.
  //   - alice.address: the signer submitting the tx. The ZKPoK proves alice
  //     knows the plaintext without revealing it. The proof is invalid if used
  //     by any other address.
  const input = await fhevm
    .createEncryptedInput(contractAddress, alice.address)
    .add64(clearAmount)   // add a euint64 value → handle at index [0]
    .encrypt();           // produces { handles, inputProof }

  // Step 2: Submit to contract.
  //   handles[0] = the externalEuint64 for the first (and only) added value
  //   input.inputProof = the ZKPoK covering this handle
  const tx = await contract
    .connect(alice)
    .deposit(input.handles[0], input.inputProof);
  await tx.wait();

  // Step 3: Decrypt and assert — NEVER assert on the raw handle.
  //   The handle is a bytes32 pointer. Asserting on handles proves nothing
  //   about the encrypted value. Always decrypt before asserting.
  const handle = await contract.getBalance(alice.address);
  const decrypted = await fhevm.userDecryptEuint(
    FhevmType.euint64,
    handle,
    contractAddress,
    alice  // must be the address that was FHE.allow'd in the contract
  );

  expect(decrypted).to.eq(clearAmount);
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 2 — Multiple values in one input (shared proof)
// When a contract function accepts multiple encrypted parameters,
// add all of them to a single EncryptedInput and use the single inputProof.
// One proof covers the entire set.
// ─────────────────────────────────────────────────────────────────────────────

async function multipleEncryptedValues() {
  const [, alice] = await ethers.getSigners();
  const factory = await ethers.getContractFactory("YourMultiParamContract");
  const contract = await factory.deploy();
  const contractAddress = await contract.getAddress();

  const clearMinScore  = 650n;
  const clearMaxAmount = 5_000_000_000_000_000_000n; // 5 ETH in wei

  // Both values in one EncryptedInput → one shared proof
  const input = await fhevm
    .createEncryptedInput(contractAddress, alice.address)
    .add16(clearMinScore)     // euint16 → handles[0]
    .add64(clearMaxAmount)    // euint64 → handles[1]
    .encrypt();

  // Contract receives both handles and the single proof that covers both
  await contract
    .connect(alice)
    .createLenderOffer(
      input.handles[0],   // externalEuint16 minScore
      input.handles[1],   // externalEuint64 maxAmount
      input.inputProof    // one proof for the pair
    );

  // Decrypt each handle separately — each has its own FhevmType
  const minScoreHandle  = await contract.getMinScore(alice.address);
  const maxAmountHandle = await contract.getMaxAmount(alice.address);

  const decryptedMin = await fhevm.userDecryptEuint(
    FhevmType.euint16, minScoreHandle, contractAddress, alice
  );
  const decryptedMax = await fhevm.userDecryptEuint(
    FhevmType.euint64, maxAmountHandle, contractAddress, alice
  );

  expect(decryptedMin).to.eq(clearMinScore);
  expect(decryptedMax).to.eq(clearMaxAmount);
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 3 — Mixed types in one input
// euint8, euint16, euint32, euint64, ebool, eaddress can be mixed.
// Each has its own add method. Handles are indexed in insertion order.
// ─────────────────────────────────────────────────────────────────────────────

async function mixedTypeInput() {
  const [, alice] = await ethers.getSigners();
  const factory = await ethers.getContractFactory("YourMixedContract");
  const contract = await factory.deploy();
  const contractAddress = await contract.getAddress();

  const input = await fhevm
    .createEncryptedInput(contractAddress, alice.address)
    .addBool(true)                                   // externalEbool → handles[0]
    .add8(42)                                        // externalEuint8 → handles[1]
    .add16(850)                                      // externalEuint16 → handles[2]
    .add32(100_000)                                  // externalEuint32 → handles[3]
    .add64(1_000_000_000_000_000_000n)               // externalEuint64 → handles[4]
    .add128(BigInt("1000000000000000000000000000"))  // externalEuint128 → handles[5]
    .addAddress("0xAbCd...1234")                     // externalEaddress → handles[6]
    .encrypt();

  // Submit — contract function must accept (externalEbool, externalEuint8, ..., bytes)
  // in the same order as they were added to the input.
  await contract
    .connect(alice)
    .storeAll(
      input.handles[0], // externalEbool
      input.handles[1], // externalEuint8
      input.handles[2], // externalEuint16
      input.handles[3], // externalEuint32
      input.handles[4], // externalEuint64
      input.handles[5], // externalEuint128
      input.handles[6], // externalEaddress
      input.inputProof  // one proof for all seven
    );
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 4 — Decrypt each encrypted type
// Every FhevmType decryption method shown for reference.
// Always check that the signer was FHE.allow'd in the contract for this handle.
// ─────────────────────────────────────────────────────────────────────────────

async function decryptAllTypes(
  contractAddress: string,
  signer: Awaited<ReturnType<typeof ethers.getSigner>>
) {
  // These handles would come from reading contract state (contract.getX())
  // Placeholders here for reference — replace with actual contract calls.
  const eboolHandle:   bigint = 0n; // from contract.getFlag()
  const euint8Handle:  bigint = 0n; // from contract.getCounter()
  const euint16Handle: bigint = 0n; // from contract.getScore()
  const euint32Handle: bigint = 0n; // from contract.getNonce()
  const euint64Handle: bigint = 0n; // from contract.getBalance()
  const euint128Handle:bigint = 0n; // from contract.getLargeAmount()

  // Decrypt ebool → boolean
  const clearBool = await fhevm.userDecryptEbool(
    eboolHandle,
    contractAddress,
    signer
  );
  console.log("ebool:", clearBool); // true | false

  // Decrypt euint8 → bigint (0n–255n)
  const clearU8 = await fhevm.userDecryptEuint(
    FhevmType.euint8, euint8Handle, contractAddress, signer
  );

  // Decrypt euint16 → bigint
  const clearU16 = await fhevm.userDecryptEuint(
    FhevmType.euint16, euint16Handle, contractAddress, signer
  );

  // Decrypt euint32 → bigint
  const clearU32 = await fhevm.userDecryptEuint(
    FhevmType.euint32, euint32Handle, contractAddress, signer
  );

  // Decrypt euint64 → bigint
  const clearU64 = await fhevm.userDecryptEuint(
    FhevmType.euint64, euint64Handle, contractAddress, signer
  );

  // Decrypt euint128 → bigint
  const clearU128 = await fhevm.userDecryptEuint(
    FhevmType.euint128, euint128Handle, contractAddress, signer
  );

  // Decrypt eaddress → string (checksummed address)
  const eaddressHandle: bigint = 0n;
  const clearAddress = await fhevm.userDecryptEaddress(
    eaddressHandle, contractAddress, signer
  );

  return { clearBool, clearU8, clearU16, clearU32, clearU64, clearU128, clearAddress };
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 5 — Initialization state check before decrypt
// Decrypting bytes32(0) (uninitialized handle) will throw or return 0n.
// Always check initialization state before attempting decryption in tests.
// ─────────────────────────────────────────────────────────────────────────────

async function safeDecrypt(
  contract: Awaited<ReturnType<typeof ethers.getContractAt>>,
  contractAddress: string,
  signer: Awaited<ReturnType<typeof ethers.getSigner>>
) {
  const handle = await contract.getBalance(signer.address);

  // bytes32(0) means FHE.isInitialized returned false in Solidity.
  // In TypeScript, the handle comes back as 0n (BigInt zero) or ethers.ZeroHash.
  if (handle === 0n || handle === BigInt(ethers.ZeroHash)) {
    console.log("Balance not yet initialized — skipping decrypt");
    return null;
  }

  const balance = await fhevm.userDecryptEuint(
    FhevmType.euint64, handle, contractAddress, signer
  );
  return balance;
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 6 — Generating encrypted inputs for a different signer (delegation)
// In some architectures, Contract A prepares an encrypted value that Contract B
// or another address will submit. The input must be bound to the address that
// will CALL the contract function — not the address that owns the data.
// ─────────────────────────────────────────────────────────────────────────────

async function inputBoundToCallerNotOwner(
  contractAddress: string,
  dataOwner: Awaited<ReturnType<typeof ethers.getSigner>>,
  caller: Awaited<ReturnType<typeof ethers.getSigner>>
) {
  const clearValue = 500n;

  // The input is bound to `caller.address` because `caller` will submit the tx.
  // Even though dataOwner conceptually "owns" the value, the ZKPoK must match
  // the address that calls FHE.fromExternal inside the contract.
  const input = await fhevm
    .createEncryptedInput(contractAddress, caller.address) // ← bound to CALLER
    .add64(clearValue)
    .encrypt();

  // Caller submits — the proof validates against caller.address
  const factory = await ethers.getContractFactory("YourContract");
  const contract = factory.attach(contractAddress);
  await contract.connect(caller).submit(input.handles[0], input.inputProof);
}

// ─────────────────────────────────────────────────────────────────────────────
// COMMON MISTAKES — These fail at the FHE.fromExternal validation step.
// ─────────────────────────────────────────────────────────────────────────────

async function commonInputMistakes() {
  const [, alice, bob] = await ethers.getSigners();
  const contractAddress = "0x...";

  // ❌ MISTAKE 1: Wrong signer in createEncryptedInput
  // The proof is bound to alice.address but bob submits the tx.
  // FHE.fromExternal will revert — proof/caller mismatch.
  const aliceInput = await fhevm
    .createEncryptedInput(contractAddress, alice.address) // bound to alice
    .add64(100n)
    .encrypt();
  // await contract.connect(bob).deposit(aliceInput.handles[0], aliceInput.inputProof);
  // ↑ WILL REVERT — bob is not alice

  // ❌ MISTAKE 2: Mixing handles from two separate encrypt() calls.
  // Each encrypt() call generates its own proof. You cannot take handle[0]
  // from one call and proof from another — the proof is invalid for that handle.
  const inputA = await fhevm
    .createEncryptedInput(contractAddress, alice.address)
    .add64(100n)
    .encrypt();
  const inputB = await fhevm
    .createEncryptedInput(contractAddress, alice.address)
    .add64(200n)
    .encrypt();
  // await contract.connect(alice).twoParams(
  //   inputA.handles[0],   // ← from inputA
  //   inputB.inputProof    // ← from inputB — WRONG. Proof doesn't cover inputA's handle.
  // );

  // ✅ CORRECT: Both values in one encrypt() call → one shared proof
  const inputCorrect = await fhevm
    .createEncryptedInput(contractAddress, alice.address)
    .add64(100n) // handles[0]
    .add64(200n) // handles[1]
    .encrypt();
  // await contract.connect(alice).twoParams(
  //   inputCorrect.handles[0],
  //   inputCorrect.handles[1],
  //   inputCorrect.inputProof // ✅ covers both handles
  // );
}

export {
  singleEncryptedValue,
  multipleEncryptedValues,
  mixedTypeInput,
  decryptAllTypes,
  safeDecrypt,
  inputBoundToCallerNotOwner,
};
