# fhevm-agent-skill

An AI coding agent skill for building, testing, and deploying confidential smart contracts using Zama's FHEVM protocol. Equips agents with accurate, production-validated knowledge of the full FHEVM development stack — from encrypted Solidity contracts to TypeScript tests to React frontends.

---

## What This Skill Does

FHEVM (Fully Homomorphic Encryption Virtual Machine) is a fundamentally different programming model from standard Solidity. Encrypted types, ACL permissions, off-chain decryption flows, and symbolic execution don't map onto existing smart contract knowledge. Without specialized guidance, AI agents generate plausible-looking but broken FHEVM code — missing `ZamaEthereumConfig`, skipping `FHE.allowThis`, branching on `ebool` with `if` statements, testing without decrypting.

This skill prevents those mistakes by providing:

- **Accurate conceptual grounding** — the mental model corrections that prevent the most common classes of bugs
- **Concrete, runnable code patterns** — Solidity contracts, Hardhat tests, and frontend SDK usage grounded in a 54-test production reference app
- **Antipattern catalog** — 13 documented failure modes with root causes, symptoms, and exact fixes
- **Environment setup guidance** — including Windows-specific pitfalls that are easy to hit and hard to diagnose
- **Full-stack coverage** — contract → test → deploy → frontend in a single skill

---

## File Structure

```
fhevm-skill/
├── SKILL.md            ← Primary skill file. Load this first.
├── MENTAL_MODEL.md     ← 7 mental model corrections. Read before writing any contract.
├── ANTIPATTERNS.md     ← 13 antipatterns with failure stories and fixes.
├── SETUP.md            ← Environment setup guide (Windows-aware).
├── FRONTEND.md         ← Frontend integration guide (Relayer SDK, wagmi, React).
├── examples/
│   ├── 01_encrypted_types.sol    ← All encrypted type declarations and conversions
│   ├── 02_acl_patterns.sol       ← ACL permission patterns (allowThis, allow, transient, public)
│   ├── 03_input_proof.ts         ← Encrypting inputs with ZKPoK proofs (TypeScript)
│   ├── 04_user_decrypt.ts        ← User decryption flow (TypeScript / Hardhat)
│   ├── 05_public_decrypt.ts      ← Public decryption flow (TypeScript)
│   ├── 06_erc7984_token.sol      ← Confidential ERC-20 token (ERC-7984)
│   └── 07_real_world_ref.sol     ← Multi-contract reference: Privance lending protocol
└── templates/
    ├── contract.template.sol     ← Starting template for new FHEVM contracts
    └── test.template.ts          ← Starting template for FHEVM Hardhat tests
```

---

## Quick Start for Agents

Load files in this order for a new FHEVM task:

1. `SKILL.md` — identity, critical rules, type reference, ACL patterns, testing patterns
2. `MENTAL_MODEL.md` — before writing any contract code
3. `ANTIPATTERNS.md` — before writing deployment scripts or reviewing existing code
4. `examples/07_real_world_ref.sol` — for complex multi-contract ACL patterns
5. `FRONTEND.md` — for any client-side integration work
6. `SETUP.md` — when setting up a new environment or debugging install issues

---

## Skill Stack

| Layer | Package | Version |
|-------|---------|---------|
| Solidity library | `@fhevm/solidity` | `^0.11.1` |
| Hardhat plugin | `@fhevm/hardhat-plugin` | `^0.4.2` |
| Mock utilities | `@fhevm/mock-utils` | `^0.4.2` |
| Frontend SDK | `@zama-fhe/relayer-sdk` | `^0.4.1` |
| Hardhat | `hardhat` | `^2.28.4` |
| Solidity compiler | — | `0.8.27` |
| Target network | Sepolia | chainId `11155111` |

> **Version discipline**: `@fhevm/solidity`, `@fhevm/hardhat-plugin`, `@fhevm/mock-utils`, and `@zama-fhe/relayer-sdk` must all be from the same compatible series. Mixing versions causes silent decryption failures (AP-13).

---

## Key Concepts at a Glance

| Concept | One-line summary |
|---------|-----------------|
| `euint64` | A `bytes32` pointer to an off-chain ciphertext — not a number |
| `FHE.allowThis` | Required after every state-mutating FHE op — the contract's own permission for its stored handles |
| `FHE.allow` | Grants a specific address decryption rights for a handle |
| `FHE.fromExternal` | Validates user-submitted encrypted inputs with a ZKPoK proof — always required |
| `FHE.select` | Encrypted branching — the only way to branch on an `ebool` |
| User decrypt | Off-chain; user signs EIP-712 request via Relayer SDK |
| Public decrypt | Off-chain; anyone decrypts, submits proof on-chain via `FHE.checkSignatures` |
| Hardhat vs Sepolia | Hardhat mocks ACL — gaps that hide locally will revert on Sepolia |

---

## Antipattern Summary

| # | Antipattern | Severity |
|---|-------------|----------|
| AP-01 | Missing `ZamaEthereumConfig` | Fatal |
| AP-02 | Missing `FHE.allowThis` after state write | Fatal |
| AP-03 | Cross-contract ACL gap | Fatal |
| AP-04 | `if (ebool)` branching | Fatal |
| AP-05 | No `FHE.fromExternal` validation | Critical |
| AP-06 | Unchecked FHE arithmetic overflow | High |
| AP-07 | Encrypted divisor in `FHE.div` / `FHE.rem` | Fatal |
| AP-08 | Asserting on raw handles in tests | High |
| AP-09 | `euint256` by default | Medium |
| AP-10 | Operating on uninitialized encrypted state | High |
| AP-11 | `FHE.allowTransient` for persistent access | Medium |
| AP-12 | `hardhat vars set` in PowerShell on Windows | High |
| AP-13 | Mismatched FHEVM package versions | High |

Full detail in `ANTIPATTERNS.md`.

---

## Reference App: Privance

The examples and patterns in this skill are grounded in **Privance**, a production-tested confidential lending protocol with 54 passing Hardhat tests. Privance demonstrates:

- Encrypted credit scoring with `euint64` FHE arithmetic
- Multi-contract ACL across three interdependent contracts
- `FHE.isInitialized` guards on computed state
- Encrypted match results (`ebool`) stored for specific-address decryption
- Plaintext data from external protocols wrapped safely with `FHE.asEuint64`
- Full frontend integration with wagmi, ethers.js, and the Relayer SDK

The multi-contract reference is in `examples/07_real_world_ref.sol`.

---

## External Resources

| Resource | URL |
|----------|-----|
| FHEVM Solidity Docs | https://docs.zama.org/protocol/solidity-guides |
| Relayer SDK Docs | https://docs.zama.org/protocol/relayer-sdk-guides |
| Hardhat Template | https://github.com/zama-ai/fhevm-hardhat-template |
| OpenZeppelin Confidential Contracts | https://github.com/OpenZeppelin/openzeppelin-confidential-contracts |
| Zama Community Forum | https://community.zama.ai/c/fhevm/15 |
| Zama Developer Hub | https://www.zama.ai/developer-hub |

---

*Validated against Zama Protocol `@fhevm/solidity ^0.11` · `@fhevm/hardhat-plugin ^0.4` · `@zama-fhe/relayer-sdk ^0.4` · Sepolia testnet · April 2026*
