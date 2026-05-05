/**
 * 04_user_decrypt.ts
 * User Decryption — Every pattern: Hardhat tests, Sepolia frontend, EIP-712.
 *
 * PURPOSE
 * -------
 * User decryption is how a specific authorized address reads the plaintext
 * behind a ciphertext handle. It is always off-chain. > These are not hypothetical warnings pulled from documentation.  
> Every antipattern in this file was discovered while building FHEVM-driven apps like **Privance** —  
> a privacy-preserving peer-to-peer lending protocol with 54 passing tests on FHEVM.  
> Each entry records what broke, why it broke, and what it took to fix it.  
> Read this before writing a single line of encrypted Solidity.The contract never
 * sees the decrypted value. The flow differs between Hardhat (mock) and
 * Sepolia (real KMS). This file covers both.
 *
 * THE USER DECRYPT FLOW
 * ---------------------
 * 1. Contract stores a ciphertext handle and calls FHE.allow(handle, userAddr).
 * 2. User obtains the handle from the contract via a view function.
 * 3. User signs an EIP-712 request proving they are the authorized address.
 * 4. Relayer SDK sends the signed request to the Zama Gateway.
 * 5. Gateway checks the ACL: is userAddr allowed for this handle?
 * 6. If yes: KMS nodes run threshold decryption, return plaintext to user.
 * 7. User receives the BigInt plaintext. The chain never sees it.
 *
 * IN HARDHAT TESTS
 * ----------------
 * fhevm.userDecryptEuint() abstracts all of this. The mock coprocessor
 * handles decryption locally without EIP-712 signing. Use this in tests.
 *
 * IN SEPOLIA FRONTEND
 * -------------------
 * Use @zama-fhe/relayer-sdk. The instance.userDecryptEuint() method handles
 * the EIP-712 signing and Gateway communication. The user's browser wallet
 * signs the request — no private key exposure.
 */

import { fhevm } from "hardhat";
import { FhevmType } from "@fhevm/hardhat-plugin";
import { ethers } from "hardhat";
import { expect } from "chai";

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 1 — Hardhat test: basic user decrypt after state write
// The foundation. Every FHEVM test that writes encrypted state should
// follow this tx → decrypt → assert sequence.
// ─────────────────────────────────────────────────────────────────────────────

describe("User Decrypt — Hardhat Patterns", function () {

  it("Pattern 1: write encrypted state, decrypt, assert plaintext", async function () {
    const [, alice] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("Pattern1_SingleOwner");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    const clearDeposit = 750_000_000_000_000_000n; // 0.75 ETH in wei

    // ── Transaction: write encrypted state ────────────────────────────────
    const input = await fhevm
      .createEncryptedInput(contractAddress, alice.address)
      .add64(clearDeposit)
      .encrypt();

    await (await contract.connect(alice).deposit(input.handles[0], input.inputProof)).wait();

    // ── Decrypt: get the handle then decrypt ──────────────────────────────
    // getBalance returns a bytes32 handle (euint64 in Solidity).
    // The handle itself reveals nothing — it's a pointer.
    const handle = await contract.getBalance(alice.address);

    // Verify the handle is initialized before decrypting.
    // bytes32(0) = uninitialized; decrypting it would return 0n, not an error.
    expect(handle).to.not.eq(ethers.ZeroHash);

    // Decrypt using the signer that was FHE.allow'd in the contract.
    // fhevm.userDecryptEuint is the Hardhat test helper — not available in production.
    const decrypted = await fhevm.userDecryptEuint(
      FhevmType.euint64, // must match the Solidity type that was stored
      handle,
      contractAddress,   // the contract that issued FHE.allow
      alice              // must be the address in FHE.allow(handle, alice.address)
    );

    expect(decrypted).to.eq(clearDeposit);
  });

  // ─────────────────────────────────────────────────────────────────────────
  // PATTERN 2 — Multi-transaction sequence decrypt
  // Decrypt at every checkpoint in a multi-tx flow.
  // This is the test pattern that catches ACL gaps before Sepolia does.
  // ─────────────────────────────────────────────────────────────────────────

  it("Pattern 2: multi-tx flow — decrypt at each checkpoint", async function () {
    const [, borrower, lender] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("LendingMarketplace");
    const contract = await factory.deploy(/* ...args */);
    const contractAddress = await contract.getAddress();

    // ── tx 1: Borrower computes credit score ─────────────────────────────
    await (await contract.connect(borrower).computeCreditScore()).wait();

    // Decrypt score immediately — verify the tx wrote correct state
    const scoreHandle = await contract.getScore(borrower.address);
    expect(scoreHandle).to.not.eq(ethers.ZeroHash); // initialized
    const score = await fhevm.userDecryptEuint(
      FhevmType.euint64, scoreHandle, contractAddress, borrower
    );
    expect(score).to.be.gte(300n);
    expect(score).to.be.lte(850n);
    console.log(`Borrower score: ${score}`);

    // ── tx 2: Borrower creates loan request ──────────────────────────────
    const loanInput = await fhevm
      .createEncryptedInput(contractAddress, borrower.address)
      .add64(1_000_000_000_000_000_000n) // 1 ETH requested
      .encrypt();

    await (await contract.connect(borrower).createLoanRequest(
      loanInput.handles[0],
      loanInput.inputProof,
      ethers.parseEther("1") // plain amount
    )).wait();

    // ── tx 3: Lender creates offer ───────────────────────────────────────
    const offerInput = await fhevm
      .createEncryptedInput(contractAddress, lender.address)
      .add64(600n)                         // minScore (euint64 — matches contract)
      .add64(5_000_000_000_000_000_000n)   // maxAmount 5 ETH
      .encrypt();

    await (await contract.connect(lender).createLenderOffer(
      offerInput.handles[0], // minScore
      offerInput.handles[1], // maxAmount
      offerInput.inputProof,
      { value: ethers.parseEther("5") }
    )).wait();

    // ── tx 4: Check match ─────────────────────────────────────────────────
    await (await contract.checkLoanMatch(0, 0)).wait();

    // Lender decrypts the match result
    const matchHandle = await contract.getMatchResult(0, 0);
    const matchResult = await fhevm.userDecryptEbool(
      matchHandle, contractAddress, lender
    );
    console.log(`Match result for lender: ${matchResult}`);
    expect(typeof matchResult).to.eq("boolean");
  });

  // ─────────────────────────────────────────────────────────────────────────
  // PATTERN 3 — Decrypt ebool
  // ─────────────────────────────────────────────────────────────────────────

  it("Pattern 3: decrypt an encrypted boolean", async function () {
    const [, alice] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("Pattern2_ThirdPartyDecryption");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    // ... set up and run checkLoanMatch ...

    const matchHandle = await contract.getMatchResult(0, 0);
    if (matchHandle === BigInt(ethers.ZeroHash)) {
      console.log("No match computed yet");
      return;
    }

    // userDecryptEbool returns a boolean (true | false), not a BigInt
    const isMatch: boolean = await fhevm.userDecryptEbool(
      matchHandle,
      contractAddress,
      alice // must have been FHE.allow'd for this handle
    );

    expect(isMatch).to.be.a("boolean");
  });

  // ─────────────────────────────────────────────────────────────────────────
  // PATTERN 4 — Decrypt eaddress
  // ─────────────────────────────────────────────────────────────────────────

  it("Pattern 4: decrypt an encrypted address", async function () {
    const [, alice] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("Pattern5_PublicDecryption");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    // ... run auction, record winner as eaddress ...

    const winnerHandle = await contract.getWinner();
    if (winnerHandle === BigInt(ethers.ZeroHash)) return;

    // userDecryptEaddress returns a string (checksummed Ethereum address)
    const clearWinner: string = await fhevm.userDecryptEaddress(
      winnerHandle,
      contractAddress,
      alice
    );

    expect(ethers.isAddress(clearWinner)).to.be.true;
    console.log(`Auction winner: ${clearWinner}`);
  });

  // ─────────────────────────────────────────────────────────────────────────
  // PATTERN 5 — Unauthorized decrypt attempt
  // Attempting to decrypt a handle without FHE.allow for that address.
  // In tests, this should throw. Use this pattern to test access control.
  // ─────────────────────────────────────────────────────────────────────────

  it("Pattern 5: unauthorized decrypt throws", async function () {
    const [, alice, bob] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("Pattern1_SingleOwner");
    const contract = await factory.deploy();
    const contractAddress = await contract.getAddress();

    // Alice deposits — only alice gets FHE.allow in the contract
    const input = await fhevm
      .createEncryptedInput(contractAddress, alice.address)
      .add64(100n)
      .encrypt();
    await (await contract.connect(alice).deposit(input.handles[0], input.inputProof)).wait();

    const handle = await contract.getBalance(alice.address);

    // Bob has no FHE.allow for this handle — decrypt attempt should throw
    await expect(
      fhevm.userDecryptEuint(FhevmType.euint64, handle, contractAddress, bob)
    ).to.be.rejectedWith(/not allowed|permission/i);
  });
});

// ─────────────────────────────────────────────────────────────────────────────
// FRONTEND (SEPOLIA) — @zama-fhe/relayer-sdk user decryption
//
// CRITICAL: The Relayer SDK is NOT the same surface as the Hardhat plugin.
// The Hardhat plugin exposes typed shorthands (fhevm.userDecryptEuint, etc).
// The Relayer SDK exposes ONE method — instance.userDecrypt(...) — that takes
// a list of (handle, contractAddress) pairs and returns Record<handle, value>.
// The value is automatically typed: bigint for euintXXX, boolean for ebool,
// hex string for eaddress.
//
// Do NOT write `instance.userDecryptEuint({ handle, contractAddress, ... })`
// in production frontend code — that method does not exist.
// ─────────────────────────────────────────────────────────────────────────────

/*
import { createInstance, SepoliaConfig, type FhevmInstance } from "@zama-fhe/relayer-sdk";
import { type Signer, ZeroHash, Contract } from "ethers";

// Step 1: Create the instance ONCE per page load and cache it.
// SepoliaConfig is a PARTIAL preset — `network` MUST be supplied.
async function getInstance(): Promise<FhevmInstance> {
  return createInstance({
    ...SepoliaConfig,
    network: (window as any).ethereum, // EIP-1193 provider; or pass an RPC URL string
  });
}

// Step 2: User-decrypt a single handle. The user signs ONE EIP-712 request.
async function decryptBalanceOnSepolia(
  contractAddress: string,
  signer: Signer,
  contractAbi: any
): Promise<bigint | undefined> {
  const instance = await getInstance();

  // Read the handle from the contract — a public view call, no signing needed.
  const contract = new Contract(contractAddress, contractAbi, signer);
  const handle: string = await contract.getBalance(await signer.getAddress());

  // bytes32(0) means the encrypted state was never written. Short-circuit.
  if (handle === ZeroHash) return 0n;

  // Step 2a: Generate an ephemeral keypair. The KMS will re-encrypt the result
  // under keypair.publicKey so only this client can decrypt the response.
  const keypair = instance.generateKeypair();

  // Step 2b: Build the (handle, contract) pair list.
  // Multiple pairs can be batched in a single call (subject to the 2048-bit cap).
  const handleContractPairs = [{ handle, contractAddress }];

  // Step 2c: Bound the authorization in time. Caching this signature for the
  // full window (durationDays) is the standard UX optimization — see the
  // useUserDecrypt hook in FRONTEND.md.
  const startTimeStamp = Math.floor(Date.now() / 1000).toString();
  const durationDays = "10";
  const contractAddresses = [contractAddress];

  // Step 2d: Build the EIP-712 typed-data payload.
  const eip712 = instance.createEIP712(
    keypair.publicKey,
    contractAddresses,
    startTimeStamp,
    durationDays,
  );

  // Step 2e: User signs the typed data in their wallet (the only UX prompt).
  const signature = await signer.signTypedData(
    eip712.domain,
    {
      UserDecryptRequestVerification:
        eip712.types.UserDecryptRequestVerification,
    },
    eip712.message,
  );

  // Step 2f: Submit. Note: the SDK expects the signature WITHOUT the 0x prefix.
  // The flow under the hood:
  //   - SDK posts (handles, signature, ephemeral pubkey, time bounds) to the Relayer.
  //   - Relayer verifies the EIP-712 signature and the ACL on-chain.
  //   - KMS nodes perform threshold decryption (no single node holds the full key).
  //   - KMS re-encrypts each result under keypair.publicKey.
  //   - Relayer returns the re-encrypted blobs; SDK decrypts locally with privateKey.
  //   - Return value is keyed by handle and typed automatically.
  const result = await instance.userDecrypt(
    handleContractPairs,
    keypair.privateKey,
    keypair.publicKey,
    signature.replace("0x", ""),
    contractAddresses,
    await signer.getAddress(),
    startTimeStamp,
    durationDays,
  );

  // result[handle] is bigint | boolean | string depending on the original type.
  // We know this handle is a euint64 → value is bigint.
  return result[handle] as bigint;
}

// BATCHING: To decrypt multiple handles with ONE signature, build a longer
// handleContractPairs array and pass the same signature/time bounds. This is
// far cheaper UX than prompting the user once per handle.
async function decryptManyOnSepolia(
  pairs: { handle: string; contractAddress: string }[],
  signer: Signer,
): Promise<Record<string, bigint | boolean | string>> {
  const instance = await getInstance();
  const keypair = instance.generateKeypair();
  const startTimeStamp = Math.floor(Date.now() / 1000).toString();
  const durationDays = "10";
  const contractAddresses = Array.from(new Set(pairs.map((p) => p.contractAddress)));

  const eip712 = instance.createEIP712(
    keypair.publicKey, contractAddresses, startTimeStamp, durationDays,
  );
  const signature = await signer.signTypedData(
    eip712.domain,
    { UserDecryptRequestVerification: eip712.types.UserDecryptRequestVerification },
    eip712.message,
  );

  return instance.userDecrypt(
    pairs,
    keypair.privateKey,
    keypair.publicKey,
    signature.replace("0x", ""),
    contractAddresses,
    await signer.getAddress(),
    startTimeStamp,
    durationDays,
  );
}
*/

export {};