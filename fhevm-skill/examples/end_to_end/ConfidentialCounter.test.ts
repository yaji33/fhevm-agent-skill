/**
 * Hardhat test for ConfidentialCounter.
 *
 * Uses the @fhevm/hardhat-plugin mock chain. The plugin:
 *   - Replaces the Sepolia coprocessor with an in-process mock
 *   - Provides createEncryptedInput (mirrors the Relayer SDK shape)
 *   - Provides userDecryptEuint (abstracts EIP-712 signing — production
 *     code must use the full Relayer SDK flow, see FRONTEND.md)
 *
 * RUN
 *   npx hardhat test test/ConfidentialCounter.test.ts
 *
 * NOTE
 *   Hardhat plugin API ≠ Relayer SDK API.
 *   `fhevm.userDecryptEuint` exists ONLY in the Hardhat plugin — it is a test
 *   convenience. The production SDK has a single `instance.userDecrypt(...)`
 *   that requires manual EIP-712 signing. Don't paste this test code into a
 *   frontend.
 */

import { expect } from "chai";
import { ethers, fhevm } from "hardhat";
import { FhevmType } from "@fhevm/hardhat-plugin";
import type { ConfidentialCounter } from "../../typechain-types";
import type { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";

describe("ConfidentialCounter", function () {
  let counter: ConfidentialCounter;
  let counterAddress: string;
  let alice: HardhatEthersSigner;
  let bob: HardhatEthersSigner;

  before(async function () {
    [alice, bob] = await ethers.getSigners();
  });

  beforeEach(async function () {
    const factory = await ethers.getContractFactory("ConfidentialCounter");
    counter = (await factory.deploy()) as unknown as ConfidentialCounter;
    counterAddress = await counter.getAddress();
  });

  it("starts at zero (uninitialized handle)", async function () {
    const handle = await counter.getCount(alice.address);
    // Uninitialized → bytes32(0). The plugin returns 0n for this case.
    expect(handle).to.equal(ethers.ZeroHash);
  });

  it("increments by an encrypted amount and the user can decrypt their counter", async function () {
    // 1. Build the encrypted input (mirrors the SDK shape exactly)
    const enc = await fhevm
      .createEncryptedInput(counterAddress, alice.address)
      .add64(7n)
      .encrypt();

    // 2. Submit the encrypted increment
    await (await counter.connect(alice).increment(enc.handles[0], enc.inputProof)).wait();

    // 3. Read the handle back from the contract (a public view call)
    const handle = await counter.getCount(alice.address);
    expect(handle).to.not.equal(ethers.ZeroHash);

    // 4. Decrypt as Alice. This works because the contract called
    //    FHE.allow(handle, alice.address) inside increment().
    const value = await fhevm.userDecryptEuint(
      FhevmType.euint64,
      handle,
      counterAddress,
      alice,
    );
    expect(value).to.equal(7n);
  });

  it("accumulates across multiple increments", async function () {
    for (const delta of [3n, 5n, 11n]) {
      const enc = await fhevm
        .createEncryptedInput(counterAddress, alice.address)
        .add64(delta)
        .encrypt();
      await (await counter.connect(alice).increment(enc.handles[0], enc.inputProof)).wait();
    }
    const handle = await counter.getCount(alice.address);
    const value = await fhevm.userDecryptEuint(
      FhevmType.euint64,
      handle,
      counterAddress,
      alice,
    );
    expect(value).to.equal(19n);
  });

  it("isolates per-user counters (Alice cannot decrypt Bob's handle)", async function () {
    // Bob increments by 42
    const enc = await fhevm
      .createEncryptedInput(counterAddress, bob.address)
      .add64(42n)
      .encrypt();
    await (await counter.connect(bob).increment(enc.handles[0], enc.inputProof)).wait();

    const bobHandle = await counter.getCount(bob.address);

    // Bob decrypts his own counter → 42
    const bobValue = await fhevm.userDecryptEuint(
      FhevmType.euint64,
      bobHandle,
      counterAddress,
      bob,
    );
    expect(bobValue).to.equal(42n);

    // Alice has no FHE.allow on Bob's handle — decryption MUST fail
    let aliceFailed = false;
    try {
      await fhevm.userDecryptEuint(FhevmType.euint64, bobHandle, counterAddress, alice);
    } catch {
      aliceFailed = true;
    }
    expect(aliceFailed, "Alice was able to decrypt Bob's counter — ACL is broken").to.be.true;
  });

  it("reset() returns the counter to zero and re-grants ACL", async function () {
    // Increment to 5
    const enc = await fhevm
      .createEncryptedInput(counterAddress, alice.address)
      .add64(5n)
      .encrypt();
    await (await counter.connect(alice).increment(enc.handles[0], enc.inputProof)).wait();

    // Reset
    await (await counter.connect(alice).reset()).wait();

    const handle = await counter.getCount(alice.address);
    const value = await fhevm.userDecryptEuint(
      FhevmType.euint64,
      handle,
      counterAddress,
      alice,
    );
    expect(value).to.equal(0n);
  });
});
