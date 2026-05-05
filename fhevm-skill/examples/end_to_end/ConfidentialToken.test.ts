/**
 * Hardhat tests for ConfidentialToken (OpenZeppelin ERC-7984 v0.4).
 *
 * These tests run against the @fhevm/hardhat-plugin mock chain. They validate
 * the four core ERC-7984 flows:
 *   1. Owner mint → recipient decrypts confidentialBalanceOf
 *   2. confidentialTransfer between holders
 *   3. setOperator (time-bounded) replaces approve()
 *   4. confidentialTransferFrom by an authorized operator
 */

import { expect } from "chai";
import { ethers, fhevm } from "hardhat";
import { FhevmType } from "@fhevm/hardhat-plugin";
import type { ConfidentialToken } from "../../typechain-types";
import type { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";

describe("ConfidentialToken (ERC-7984)", function () {
  let token: ConfidentialToken;
  let tokenAddress: string;
  let owner: HardhatEthersSigner;
  let alice: HardhatEthersSigner;
  let bob: HardhatEthersSigner;
  let carol: HardhatEthersSigner;

  before(async function () {
    [owner, alice, bob, carol] = await ethers.getSigners();
  });

  beforeEach(async function () {
    const factory = await ethers.getContractFactory("ConfidentialToken");
    token = (await factory.deploy(
      "Confidential Test Token",
      "CTT",
      "https://example.com/token-metadata.json",
    )) as unknown as ConfidentialToken;
    tokenAddress = await token.getAddress();
  });

  describe("metadata", function () {
    it("uses the (name, symbol, contractURI) constructor", async function () {
      expect(await token.name()).to.equal("Confidential Test Token");
      expect(await token.symbol()).to.equal("CTT");
    });

    it("hardcodes decimals to 6", async function () {
      expect(await token.decimals()).to.equal(6);
    });
  });

  describe("mint", function () {
    it("mints a plaintext amount and the recipient can decrypt", async function () {
      await (await token.connect(owner).mint(alice.address, 1_000_000n)).wait(); // 1 CTT (6 decimals)

      const handle = await token.confidentialBalanceOf(alice.address);
      expect(handle).to.not.equal(ethers.ZeroHash);

      const balance = await fhevm.userDecryptEuint(
        FhevmType.euint64,
        handle,
        tokenAddress,
        alice,
      );
      expect(balance).to.equal(1_000_000n);
    });

    it("reverts when called by a non-owner", async function () {
      await expect(token.connect(alice).mint(bob.address, 100n))
        .to.be.revertedWithCustomError(token, "OwnableUnauthorizedAccount");
    });
  });

  describe("confidentialTransfer", function () {
    beforeEach(async function () {
      await (await token.connect(owner).mint(alice.address, 1_000_000n)).wait();
    });

    it("moves an encrypted amount from sender to recipient", async function () {
      const enc = await fhevm
        .createEncryptedInput(tokenAddress, alice.address)
        .add64(400_000n)
        .encrypt();

      await (
        await token
          .connect(alice)
          ["confidentialTransfer(address,bytes32,bytes)"](bob.address, enc.handles[0], enc.inputProof)
      ).wait();

      const aliceHandle = await token.confidentialBalanceOf(alice.address);
      const bobHandle = await token.confidentialBalanceOf(bob.address);

      const aliceBalance = await fhevm.userDecryptEuint(
        FhevmType.euint64, aliceHandle, tokenAddress, alice,
      );
      const bobBalance = await fhevm.userDecryptEuint(
        FhevmType.euint64, bobHandle, tokenAddress, bob,
      );

      expect(aliceBalance).to.equal(600_000n);
      expect(bobBalance).to.equal(400_000n);
    });

    it("silently transfers 0 when sender is underfunded (FHESafeMath behavior)", async function () {
      // Alice has 1_000_000; tries to send 5_000_000.
      const enc = await fhevm
        .createEncryptedInput(tokenAddress, alice.address)
        .add64(5_000_000n)
        .encrypt();

      // No revert — the transfer succeeds at the EVM level.
      await (
        await token
          .connect(alice)
          ["confidentialTransfer(address,bytes32,bytes)"](bob.address, enc.handles[0], enc.inputProof)
      ).wait();

      const aliceBalance = await fhevm.userDecryptEuint(
        FhevmType.euint64,
        await token.confidentialBalanceOf(alice.address),
        tokenAddress,
        alice,
      );
      const bobBalance = await fhevm.userDecryptEuint(
        FhevmType.euint64,
        await token.confidentialBalanceOf(bob.address),
        tokenAddress,
        bob,
      );

      // Balances are unchanged — the actual transferred amount was 0.
      expect(aliceBalance).to.equal(1_000_000n);
      expect(bobBalance).to.equal(0n);
    });
  });

  describe("operator pattern (replaces approve)", function () {
    beforeEach(async function () {
      await (await token.connect(owner).mint(alice.address, 1_000_000n)).wait();
    });

    it("setOperator authorizes a spender for a bounded window", async function () {
      const until = Math.floor(Date.now() / 1000) + 86_400; // 24h
      await (await token.connect(alice).setOperator(bob.address, until)).wait();
      expect(await token.isOperator(alice.address, bob.address)).to.equal(true);
    });

    it("operator-driven confidentialTransferFrom moves alice → carol via bob", async function () {
      const until = Math.floor(Date.now() / 1000) + 86_400;
      await (await token.connect(alice).setOperator(bob.address, until)).wait();

      // The encrypted input is bound to (token, BOB) — the operator is the user
      // running the SDK encryption, not the holder.
      const enc = await fhevm
        .createEncryptedInput(tokenAddress, bob.address)
        .add64(250_000n)
        .encrypt();

      await (
        await token
          .connect(bob)
          ["confidentialTransferFrom(address,address,bytes32,bytes)"](
            alice.address,
            carol.address,
            enc.handles[0],
            enc.inputProof,
          )
      ).wait();

      const aliceBalance = await fhevm.userDecryptEuint(
        FhevmType.euint64,
        await token.confidentialBalanceOf(alice.address),
        tokenAddress,
        alice,
      );
      const carolBalance = await fhevm.userDecryptEuint(
        FhevmType.euint64,
        await token.confidentialBalanceOf(carol.address),
        tokenAddress,
        carol,
      );

      expect(aliceBalance).to.equal(750_000n);
      expect(carolBalance).to.equal(250_000n);
    });
  });
});
