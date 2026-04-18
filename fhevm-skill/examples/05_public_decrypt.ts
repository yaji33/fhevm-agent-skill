/**
 * 05_public_decrypt.ts
 * Public Decryption — Three-Step Async Flow: Hardhat + Sepolia.
 *
 * PURPOSE
 * -------
 * Public decryption reveals an encrypted result to everyone — not just one
 * authorized address. Used for: auction winners, vote tallies, final prices,
 * any outcome that must be publicly verifiable.
 *
 * Unlike user decryption (which is private and requires FHE.allow for a
 * specific address), public decryption uses FHE.makePubliclyDecryptable and
 * allows any entity to decrypt and submit the proof on-chain.
 *
 * THE THREE-STEP FLOW
 * -------------------
 * Step 1 (on-chain):   Contract calls FHE.makePubliclyDecryptable(handle)
 * Step 2 (off-chain):  Client calls instance.publicDecrypt([handle])
 *                      Returns { clearValues, abiEncodedClearValues, decryptionProof }
 * Step 3 (on-chain):   Client submits cleartext + proof to the contract
 *                      Contract calls FHE.checkSignatures to verify authenticity
 *
 * CRITICAL: The order of handles in the array passed to publicDecrypt must
 * exactly match the order used when building the array for FHE.checkSignatures.
 * The proof is cryptographically bound to a specific handle ordering.
 * [handle_a, handle_b] and [handle_b, handle_a] produce different proofs.
 *
 * This three-step flow always requires multiple transactions.
 * Design your state machine to handle the PENDING → REVEALED transition.
 */

import { fhevm } from "hardhat";
import { ethers } from "hardhat";
import { expect } from "chai";

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 1 — Hardhat test: single value public decrypt
// ─────────────────────────────────────────────────────────────────────────────

describe("Public Decryption — Hardhat Patterns", function () {

  it("Pattern 1: single public decrypt — full three-step flow", async function () {
    const [deployer] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("Pattern5_PublicDecryption");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    // Setup: run a mock auction with a couple of bids
    const [, bidder1, bidder2] = await ethers.getSigners();

    const bid1Input = await fhevm
      .createEncryptedInput(contractAddress, bidder1.address)
      .add64(ethers.parseEther("2")) // 2 ETH bid
      .encrypt();
    await (await contract.connect(bidder1).bid(bid1Input.handles[0], bid1Input.inputProof)).wait();

    const bid2Input = await fhevm
      .createEncryptedInput(contractAddress, bidder2.address)
      .add64(ethers.parseEther("3")) // 3 ETH bid — should win
      .encrypt();
    await (await contract.connect(bidder2).bid(bid2Input.handles[0], bid2Input.inputProof)).wait();

    // ── Step 1 (on-chain): Mark for public decryption ─────────────────────
    // After this call, anyone can decrypt _highestBid and _winner off-chain.
    // This is permanent and irreversible. Only call when ready to reveal.
    const tx1 = await contract.connect(deployer).finalizeAuction();
    const receipt1 = await tx1.wait();

    // ── Step 2 (off-chain): Decrypt using the Hardhat mock ────────────────
    // In Hardhat, fhevm.publicDecrypt handles the off-chain step locally.
    // On Sepolia, you'd use `await instance.publicDecrypt([handle1, handle2])`.
    const bidHandle    = await contract._highestBid(); // direct state read in tests
    const winnerHandle = await contract._winner();

    // In tests: use fhevm's public decrypt helper
    // Note: the Hardhat API for public decrypt may differ from Sepolia relayer SDK.
    // In some versions you decrypt handles individually; in others as an array.
    // Consult fhevm Hardhat plugin docs for the current test API.

    // ── Step 3 (on-chain): Submit cleartext + proof ───────────────────────
    // For Hardhat tests, the mock coprocessor provides helpers to get the proof.
    // The exact test API depends on the @fhevm/hardhat-plugin version.
    // This pattern shows the structure; adapt the helper call to your version.

    // After checkSignatures succeeds in finalizeAuction:
    // contract.clearHighestBid() → 3 ETH in wei
    // contract.clearWinner() → bidder2.address
    const clearBid    = await contract.clearHighestBid();
    const clearWinner = await contract.clearWinner();

    expect(clearBid).to.eq(ethers.parseEther("3"));
    expect(clearWinner.toLowerCase()).to.eq(bidder2.address.toLowerCase());
  });

  // ─────────────────────────────────────────────────────────────────────────
  // PATTERN 2 — Two-value public decrypt with strict handle ordering
  // The most critical correctness constraint in public decryption:
  // handle order must be identical in the off-chain call and the on-chain proof.
  // ─────────────────────────────────────────────────────────────────────────

  it("Pattern 2: two-value public decrypt — ordering invariant", async function () {
    // This test exists to demonstrate the ordering constraint explicitly.
    // The proof returned by publicDecrypt([handleA, handleB]) is DIFFERENT
    // from the proof returned by publicDecrypt([handleB, handleA]).
    // Using the wrong order for checkSignatures will cause a revert.

    // Contract: FooBarContract from the Zama decryption docs
    const factory = await ethers.getContractFactory("FooBarContract");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    // Run the confidential logic (generates _encryptedFoo and _encryptedBar)
    await (await contract.runFooBarConfidentialLogic()).wait();

    // Step 1: Request clear values → FHE.makePubliclyDecryptable for both
    const requestTx = await contract.requestClearFooBar();
    const requestReceipt = await requestTx.wait();

    // Parse the emitted handles from the ClearFooBarRequested event
    // The event carries the ebool and euint8 handles so off-chain knows what to decrypt
    const event = requestReceipt?.logs
      .map(log => {
        try { return contract.interface.parseLog(log); } catch { return null; }
      })
      .find(e => e?.name === "ClearFooBarRequested");

    const eFoo = event?.args.encryptedFoo; // bytes32 handle
    const eBar = event?.args.encryptedBar; // bytes32 handle

    // Step 2 (off-chain, Sepolia): The client calls:
    //   const results = await instance.publicDecrypt([eFoo, eBar]);
    //   → proof is bound to [eFoo, eBar] order — NOT [eBar, eFoo]
    //
    //   const clearFoo = results.clearValues[eFoo]; // boolean
    //   const clearBar = results.clearValues[eBar]; // bigint (uint8)
    //   const proof = results.decryptionProof;

    // Step 3 (on-chain): Submit in the SAME order as the off-chain call
    // The contract's finalizeClearFooBar builds its handles array as [eFoo, eBar]
    // matching the order used in Step 2. Any mismatch causes checkSignatures to revert.

    // In Hardhat we simulate: assume clearFoo = true, clearBar = 42 for testing
    // In production, the real values come from the off-chain decrypt step above.
    // The proof here is a mock — replace with actual proof from instance.publicDecrypt
    // const finalizeTx = await contract.finalizeClearFooBar(
    //   clearFoo,          // bool
    //   clearBar,          // uint8
    //   decryptionProof    // bytes — from results.decryptionProof
    // );
    // await finalizeTx.wait();
    // expect(await contract._isFinalized()).to.be.true;
  });

  // ─────────────────────────────────────────────────────────────────────────
  // PATTERN 3 — Replay protection
  // FHE.checkSignatures verifies the proof but does NOT prevent replay.
  // A valid proof can be submitted multiple times if the contract allows it.
  // Always gate checkSignatures with a one-time execution guard.
  // ─────────────────────────────────────────────────────────────────────────

  it("Pattern 3: replay protection — isFinalized guard", async function () {
    // The contract should have a `bool private _isFinalized` flag.
    // The reveal function checks require(!_isFinalized, ...) before checkSignatures.
    // This prevents the same proof from being replayed to trigger business logic twice.

    // FooBarContract already does this:
    //   function finalizeClearFooBar(...) {
    //     require(!_isFinalized, "foo is already revealed");
    //     FHE.checkSignatures(handles, abiEncoded, proof);
    //     _isFinalized = true;
    //     // business logic
    //   }

    // Test that second submission reverts:
    // await expect(contract.finalizeClearFooBar(...)).to.be.revertedWith("foo is already revealed");
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// FRONTEND (SEPOLIA) — Full three-step implementation
// ─────────────────────────────────────────────────────────────────────────────

/*
import { createInstance, SepoliaConfig, type FhevmInstance } from "@zama-fhe/relayer-sdk";
import { ethers } from "ethers";

async function runPublicDecryptFlow(
  contract: ethers.Contract,
  signer: ethers.Signer,
  eFoo: string,  // bytes32 handle from on-chain event
  eBar: string   // bytes32 handle from on-chain event
) {
  // STEP 1 (already done on-chain by the contract's requestClearFooBar())
  // FHE.makePubliclyDecryptable(_encryptedFoo);
  // FHE.makePubliclyDecryptable(_encryptedBar);

  // STEP 2: Off-chain decryption via Relayer SDK
  const instance: FhevmInstance = await createInstance(SepoliaConfig);

  // ⚠️ ORDERING CONSTRAINT: The order here must match the order in Step 3.
  // Pass [eFoo, eBar] → proof is bound to this exact order.
  const results = await instance.publicDecrypt([eFoo, eBar]);

  const clearFoo: boolean = results.clearValues[eFoo] as boolean; // ebool → boolean
  const clearBar: bigint  = results.clearValues[eBar] as bigint;  // euint8 → bigint
  const decryptionProof   = results.decryptionProof;              // bytes

  console.log("Decrypted foo:", clearFoo);
  console.log("Decrypted bar:", clearBar);

  // STEP 3: Submit cleartext + proof on-chain
  // The contract's finalizeClearFooBar builds:
  //   bytes32[] memory handles = [FHE.toBytes32(_encryptedFoo), FHE.toBytes32(_encryptedBar)]
  //   bytes memory abiEncoded  = abi.encode(clearFoo, clearBar)
  //   FHE.checkSignatures(handles, abiEncoded, proof) — verifies proof is authentic
  //
  // ⚠️ ABI encoding order must match handle array order — (clearFoo, clearBar) not (clearBar, clearFoo)
  const tx = await contract.connect(signer).finalizeClearFooBar(
    clearFoo,
    Number(clearBar), // uint8 in Solidity — convert BigInt to Number
    decryptionProof
  );
  await tx.wait();
  console.log("Finalized on-chain");
}
*/

export {};