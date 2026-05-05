// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

/**
 * @title ConfidentialToken — ERC-7984 reference using OpenZeppelin
 * @notice Production-ready confidential token built on the OpenZeppelin
 *         Confidential Contracts library (`@openzeppelin/confidential-contracts`).
 *
 * VERSION COMPATIBILITY
 * ---------------------
 * This file targets `@openzeppelin/confidential-contracts ^0.4.0`. If you see
 * tutorials or older skills that import `ConfidentialERC20` from
 * `token/ERC20/ConfidentialERC20.sol` — that name was used pre-0.3 and has been
 * REPLACED by the `ERC7984` base contract (named after EIP-7984, the
 * confidential token standard).
 *
 * KEY DIFFERENCES vs ERC-20
 * --------------------------
 * 1. Base contract is `ERC7984` (abstract).
 *    Constructor signature: (name, symbol, contractURI) — THREE strings.
 * 2. `decimals` is hardcoded to `6`. Override only if you have a strong reason.
 * 3. Method names are prefixed with `confidential`:
 *      - confidentialBalanceOf(address) → euint64
 *      - confidentialTotalSupply()       → euint64
 *      - confidentialTransfer(to, externalEuint64, inputProof) → euint64
 *      - confidentialTransferFrom(from, to, ...)
 *      - confidentialTransferAndCall(to, ..., data) — fires onConfidentialTransferReceived
 *    There is no plain `transfer` / `balanceOf` / `totalSupply`.
 * 4. Approval uses TIME-BOUNDED OPERATORS, not amount allowances:
 *      - setOperator(address operator, uint48 until)
 *      - isOperator(holder, spender) → bool
 *    There is no `approve(spender, amount)` and no `allowance` mapping.
 * 5. `_mint` and `_burn` take an `euint64`, NOT a plaintext uint64. To mint a
 *    plaintext amount, wrap with FHE.asEuint64(plain) and FHE.allowThis(amount).
 * 6. Internally uses `FHESafeMath.tryIncrease` / `tryDecrease`, which return
 *    (ebool success, euint64 result). When the source balance is insufficient,
 *    the transfer SILENTLY transfers 0 instead of reverting — a deliberate
 *    privacy choice (a revert would leak that the sender is below threshold).
 * 7. Public disclosure is built in:
 *      - requestDiscloseEncryptedAmount(euint64): calls FHE.makePubliclyDecryptable
 *      - discloseEncryptedAmount(encrypted, cleartext, proof): finalizes via
 *        FHE.checkSignatures; emits AmountDisclosed
 *
 * AGENT GUIDANCE
 * --------------
 * When generating a confidential token contract:
 *   - Inherit ERC7984 + ZamaEthereumConfig + (optionally) Ownable / AccessControl
 *   - Always call FHE.allowThis on a freshly wrapped euint before passing to _mint
 *   - Use Ownable / AccessControl from @openzeppelin/contracts for admin gating
 *   - Prefer `_mint` over manual balance writes — it handles ACL + safe-add
 *   - Do NOT write a custom `transfer` — override `_update` instead if you
 *     need hooks (the parent's `_update` is the central balance-mutation point)
 */

import { ERC7984 } from "@openzeppelin/confidential-contracts/token/ERC7984/ERC7984.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";
import { FHE, euint64, externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

contract ConfidentialToken is ERC7984, ZamaEthereumConfig, Ownable {
    constructor(
        string memory name_,
        string memory symbol_,
        string memory contractURI_
    )
        ERC7984(name_, symbol_, contractURI_) // ← three strings, not two
        Ownable(msg.sender)
    {}

    // ─────────────────────────────────────────────────────────────────────────
    // MINT — owner creates encrypted tokens for a recipient
    //
    // _mint takes an euint64. Two valid input shapes:
    //
    //   (A) Mint a plaintext amount controlled by the owner — wrap it:
    //         function mint(address to, uint64 plainAmount) external onlyOwner {
    //             euint64 amount = FHE.asEuint64(plainAmount);
    //             FHE.allowThis(amount);
    //             _mint(to, amount);
    //         }
    //
    //   (B) Mint an encrypted amount the user submitted — accept it externally:
    //         function mintEncrypted(
    //             address to, externalEuint64 encAmount, bytes calldata inputProof
    //         ) external onlyOwner {
    //             euint64 amount = FHE.fromExternal(encAmount, inputProof);
    //             _mint(to, amount);
    //         }
    //     (FHE.fromExternal already grants the contract ACL access internally.)
    //
    // The parent's `_mint` calls `_update(address(0), to, amount)` which:
    //   - Uses FHESafeMath.tryIncrease on _totalSupply (overflow-safe)
    //   - Uses FHESafeMath.tryIncrease on _balances[to]
    //   - Calls FHE.allowThis on the new balance handle
    //   - Calls FHE.allow(transferred, to)  so `to` can decrypt their balance
    //   - Emits ConfidentialTransfer(address(0), to, transferred)
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Owner mints a plaintext amount to a recipient.
    /// @dev `plainAmount` is wrapped into a euint64 via trivialEncrypt. The amount
    ///      is technically known to anyone observing this tx (calldata is public),
    ///      but the recipient's running balance remains encrypted.
    function mint(address to, uint64 plainAmount) external onlyOwner {
        euint64 amount = FHE.asEuint64(plainAmount);
        FHE.allowThis(amount);
        _mint(to, amount);
    }

    /// @notice Owner mints a fully-encrypted amount the user submitted.
    /// @dev Use this when the mint amount must remain confidential
    ///      (e.g. a vesting drop with private allocations).
    function mintEncrypted(
        address to,
        bytes32 externalEncAmount,
        bytes calldata inputProof
    ) external onlyOwner {
        euint64 amount = FHE.fromExternal(externalEuint64.wrap(externalEncAmount), inputProof);
        _mint(to, amount);
    }

    /// @notice Owner burns a plaintext amount from any holder.
    /// @dev `_burn` calls `_update(from, address(0), amount)` which uses
    ///      FHESafeMath.tryDecrease — silently caps to the holder's balance
    ///      if insufficient, rather than reverting.
    function burn(address from, uint64 plainAmount) external onlyOwner {
        euint64 amount = FHE.asEuint64(plainAmount);
        FHE.allowThis(amount);
        _burn(from, amount);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // PUBLIC DISCLOSURE
    //
    // The parent contract already exposes:
    //   - requestDiscloseEncryptedAmount(euint64) — marks an amount as publicly
    //     decryptable; emits AmountDiscloseRequested
    //   - discloseEncryptedAmount(encrypted, cleartext, proof) — finalizes via
    //     FHE.checkSignatures; emits AmountDisclosed
    //
    // No additional code needed in this contract for that flow.
    // Callers must have ACL access to the encrypted amount being disclosed.
    // ─────────────────────────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────────
// USAGE NOTES — Frontend integration
// ─────────────────────────────────────────────────────────────────────────────

/*
// Calling confidentialTransfer from a frontend:
//
//   const input = instance.createEncryptedInput(tokenAddress, userAddress);
//   input.add64(amount); // amount as bigint, in token base units (6 decimals)
//   const { handles, inputProof } = await input.encrypt();
//   await token.confidentialTransfer(recipientAddress, handles[0], inputProof);
//
// Reading your encrypted balance:
//
//   const handle = await token.confidentialBalanceOf(userAddress);
//   // ... use the userDecrypt flow (see FRONTEND.md / examples/04_user_decrypt.ts)
//   const balance = result[handle]; // bigint, 6 decimals
//
// Setting an operator (replaces approve):
//
//   const until = Math.floor(Date.now() / 1000) + 86400; // 24h from now
//   await token.setOperator(spenderAddress, until);
//
// Operator-driven transfer (replaces transferFrom):
//
//   const input = instance.createEncryptedInput(tokenAddress, spenderAddress);
//   input.add64(amount);
//   const { handles, inputProof } = await input.encrypt();
//   await token.connect(spender).confidentialTransferFrom(
//       holderAddress, recipientAddress, handles[0], inputProof
//   );
*/

// ─────────────────────────────────────────────────────────────────────────────
// WRAPPING ERC-20 → ERC-7984
//
// The library ships `ERC7984ERC20Wrapper` (current path:
// `@openzeppelin/confidential-contracts/token/ERC7984/extensions/ERC7984ERC20Wrapper.sol`).
// Always confirm the exact extension path against your installed version with
// `npx hardhat compile` — extensions sometimes move between minor versions.
//
// Sketch (verify against your installed version):
//
//   import { ERC7984ERC20Wrapper }
//       from "@openzeppelin/confidential-contracts/token/ERC7984/extensions/ERC7984ERC20Wrapper.sol";
//   import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
//
//   contract WrappedUSDC is ERC7984ERC20Wrapper, ZamaEthereumConfig {
//       constructor(IERC20 underlying)
//           ERC7984ERC20Wrapper(underlying)
//           ERC7984("Confidential USDC", "cUSDC", "")
//       {}
//   }
//
// User flow:
//   wrap(plainAmount):     pulls ERC-20 from user, mints encrypted ERC-7984 balance.
//   unwrap(plain, enc, proof): user proves the encrypted amount equals the plaintext;
//                              contract burns encrypted balance, returns ERC-20.
// ─────────────────────────────────────────────────────────────────────────────
