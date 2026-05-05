/**
 * 05_public_decrypt.ts
 * Public Decryption — Three-Step Async Flow (Sepolia / production).
 *
 * PURPOSE
 * -------
 * Public decryption reveals an encrypted result to everyone — not just one
 * authorized address. Used for: auction winners, vote tallies, final prices,
 * any outcome that must be publicly verifiable.
 *
 * Unlike user decryption (which is private and requires FHE.allow for a
 * specific address), public decryption uses FHE.makePubliclyDecryptable and
 * lets any entity decrypt and submit the proof on-chain.
 *
 * SCOPE OF THIS FILE
 * ------------------
 * The Hardhat plugin's mock public-decrypt helper differs across plugin
 * versions. The CANONICAL (and stable) flow is the production Sepolia path
 * documented below as commented TypeScript. For your Hardhat tests, mark the
 * handles as publicly decryptable with FHE.makePubliclyDecryptable in the
 * contract under test, then exercise the on-chain checkSignatures path against
 * a known cleartext+proof captured from a Sepolia run, OR call
 * `await fhevm.awaitDecryptionOracle()` if your plugin version exposes it
 * (see https://docs.zama.org/protocol/solidity-guides/development-guide/hardhat).
 *
 * THE THREE-STEP FLOW
 * -------------------
 * Step 1 (on-chain):   Contract calls FHE.makePubliclyDecryptable(handle)
 * Step 2 (off-chain):  Client calls instance.publicDecrypt([handle1, handle2])
 *                      Returns { clearValues, abiEncodedClearValues, decryptionProof }
 * Step 3 (on-chain):   Client submits cleartext + proof to the contract
 *                      Contract calls FHE.checkSignatures(handles, abiEncoded, proof)
 *
 * CRITICAL ORDERING CONSTRAINT
 * ----------------------------
 * The decryption proof is cryptographically bound to the EXACT order of handles
 * passed to publicDecrypt. A proof for [handle_a, handle_b] is DIFFERENT from
 * the proof for [handle_b, handle_a]. The on-chain abi.encode(...) call inside
 * the contract MUST reconstruct cleartexts in the same order as the off-chain
 * publicDecrypt call. Mismatched order → checkSignatures reverts.
 */

import { fhevm } from "hardhat";
import { ethers } from "hardhat";
import { expect } from "chai";

// ─────────────────────────────────────────────────────────────────────────────
// HARDHAT TEST — Solidity-side flow only (auction setup + finalization marker)
// ─────────────────────────────────────────────────────────────────────────────

describe("Public Decryption — Hardhat Patterns (Solidity-side)", function () {

  it("Pattern 1: bid + finalizeAuction marks handles as publicly decryptable", async function () {
    const [deployer, bidder1, bidder2] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("Pattern5_PublicDecryption");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    // Run two encrypted bids
    const bid1 = await fhevm
      .createEncryptedInput(contractAddress, bidder1.address)
      .add64(ethers.parseEther("2"))
      .encrypt();
    await (await contract.connect(bidder1).bid(bid1.handles[0], bid1.inputProof)).wait();

    const bid2 = await fhevm
      .createEncryptedInput(contractAddress, bidder2.address)
      .add64(ethers.parseEther("3"))
      .encrypt();
    await (await contract.connect(bidder2).bid(bid2.handles[0], bid2.inputProof)).wait();

    // Step 1 (on-chain): mark for public decrypt.
    // After this, anyone can decrypt _highestBid and _winner off-chain.
    // This is permanent and irreversible — only call when ready to reveal.
    const tx1 = await contract.connect(deployer).finalizeAuction();
    const receipt1 = await tx1.wait();
    expect(receipt1?.status).to.eq(1);

    // Step 2 + 3 (off-chain + finalize): see the Sepolia frontend block below.
    // For Hardhat-only test coverage of the verification path, capture a real
    // (cleartext, proof) pair from a Sepolia run and replay it here, OR use
    // your @fhevm/hardhat-plugin's awaitDecryptionOracle helper if available.
  });

  it("Pattern 2: ordering invariant — handle order in publicDecrypt MUST match abi.encode order", async function () {
    // This test exists to document the constraint, not to execute the off-chain decrypt.
    // The proof returned by publicDecrypt([handleA, handleB]) is DIFFERENT from
    // the proof for publicDecrypt([handleB, handleA]). Using the wrong order on-chain
    // will cause FHE.checkSignatures to revert with an opaque error.
    //
    // Defense:
    //   1. The contract function that calls FHE.checkSignatures should fix the
    //      handle order in code (e.g. always [foo, bar]).
    //   2. The off-chain client must call publicDecrypt with the SAME order.
    //   3. The client submits cleartexts to the contract in that SAME order.
    //
    // The Solidity contract for FooBar (from Zama oracle docs):
    //
    //   function finalizeClearFooBar(bool clearFoo, uint8 clearBar, bytes calldata proof) {
    //       require(!_isFinalized, "already revealed"); // replay protection
    //       bytes32[] memory handles = new bytes32[](2);
    //       handles[0] = FHE.toBytes32(_encryptedFoo);  // FIRST
    //       handles[1] = FHE.toBytes32(_encryptedBar);  // SECOND
    //       FHE.checkSignatures(handles, abi.encode(clearFoo, clearBar), proof);
    //                                       //         ↑ same order ↑
    //       _isFinalized = true;
    //   }
    expect(true).to.be.true; // placeholder — see Sepolia block for full execution
  });

  it("Pattern 3: replay protection is your responsibility", async function () {
    // FHE.checkSignatures verifies the proof but does NOT prevent replay.
    // The same valid (cleartext, proof) tuple can be resubmitted unless the
    // contract gates it with a one-shot flag.
    //
    //   function finalizeClearFooBar(...) {
    //       require(!_isFinalized, "already revealed");  // ← required guard
    //       FHE.checkSignatures(handles, abiEncoded, proof);
    //       _isFinalized = true;
    //       _runBusinessLogic();
    //   }
    //
    // Without the require, an attacker can re-trigger the post-reveal logic
    // arbitrarily, draining funds or re-firing one-shot effects.
    expect(true).to.be.true;
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// FRONTEND (SEPOLIA) — Full three-step implementation
// This is the canonical production path. The Hardhat mock helper varies by
// plugin version; this code is stable and lifted from the Zama oracle docs.
// ─────────────────────────────────────────────────────────────────────────────

/*
import { createInstance, SepoliaConfig, type FhevmInstance } from "@zama-fhe/relayer-sdk";
import { Contract, type Signer } from "ethers";

async function runPublicDecryptFlow(
  contract: Contract,
  signer: Signer,
  eFoo: string,  // bytes32 handle from on-chain event (ebool)
  eBar: string,  // bytes32 handle from on-chain event (euint8)
) {
  // ── Step 1: already done on-chain ─────────────────────────────────────────
  // The contract has already called:
  //   FHE.makePubliclyDecryptable(_encryptedFoo);
  //   FHE.makePubliclyDecryptable(_encryptedBar);
  // (typically inside a `requestClearFooBar()` function that emits the handles
  //  in an event so the off-chain client knows what to decrypt)

  // ── Step 2: Off-chain decryption via Relayer SDK ──────────────────────────
  // SepoliaConfig is a PARTIAL preset — `network` is required.
  const instance: FhevmInstance = await createInstance({
    ...SepoliaConfig,
    network: (window as any).ethereum,
  });

  // ⚠️ ORDERING CONSTRAINT: The order [eFoo, eBar] here MUST match the order in
  // the contract's bytes32[] handles array AND the abi.encode(...) ordering.
  // The proof is cryptographically bound to this exact order.
  const result = await instance.publicDecrypt([eFoo, eBar]);

  // result.clearValues is a Record<handle, bigint | boolean | hex string>.
  // Type narrowing happens automatically per handle:
  //   - ebool   → boolean
  //   - euintXX → bigint
  //   - eaddress → 0x-prefixed hex string
  const clearFoo = result.clearValues[eFoo] as boolean;
  const clearBar = result.clearValues[eBar] as bigint;

  // result also exposes:
  //   - abiEncodedClearValues: 0x-string of abi.encode(clearFoo, clearBar)
  //                            in exactly the order matching the input handles.
  //                            The contract REBUILDS this internally with
  //                            abi.encode(...) — you do NOT pass it directly.
  //                            Useful for debugging: if your tx reverts at
  //                            checkSignatures, log abiEncodedClearValues and
  //                            compare against your contract's abi.encode result.
  //   - decryptionProof:       the bytes blob to pass to FHE.checkSignatures.
  console.log("Decrypted foo:", clearFoo);
  console.log("Decrypted bar:", clearBar);
  console.log("Expected abi-encoded (for checkSignatures):", result.abiEncodedClearValues);

  // ── Step 3: Submit cleartext + proof on-chain ─────────────────────────────
  // The contract's finalizeClearFooBar function rebuilds:
  //   bytes32[] memory handles = [FHE.toBytes32(_encryptedFoo), FHE.toBytes32(_encryptedBar)];
  //   bytes memory abiEncoded  = abi.encode(clearFoo, clearBar);
  //   FHE.checkSignatures(handles, abiEncoded, proof);
  //
  // ⚠️ ABI encoding order MUST match handle array order — (clearFoo, clearBar)
  // not (clearBar, clearFoo). The Zama KMS proof verification will revert
  // immediately if the order is wrong.
  //
  // ⚠️ uint8 in Solidity expects a Number, not a BigInt. Convert per type.
  const tx = await contract.connect(signer).finalizeClearFooBar(
    clearFoo,
    Number(clearBar), // ebool → bool, euint8 → uint8 (Number)
    result.decryptionProof,
  );
  await tx.wait();
  console.log("Finalized on-chain");
}
*/

export {};
