# fhevm-agent-skill

An AI coding agent skill that enables Claude Code, Cursor, Windsurf, and any other AI coding assistant to write, test, and deploy confidential smart contracts on Zama's FHEVM — without hallucinating the API.

---

## The Problem

FHEVM is a fundamentally different programming model from standard Solidity. Encrypted types, ACL permission management, off-chain decryption flows, and symbolic execution don't map onto knowledge that AI models already have. Without a dedicated skill, agents generate code that looks correct but fails at the first Sepolia deployment — missing `ZamaEthereumConfig`, skipping `FHE.allowThis`, branching on `ebool` with `if` statements.

This skill closes that gap.

---

## What's Inside

```
fhevm-skill/
├── SKILL.md          Primary agent skill — rules, patterns, full API reference
├── MENTAL_MODEL.md   7 mental model corrections that prevent the most common bugs
├── ANTIPATTERNS.md   13 failure modes with root causes and exact fixes
├── SETUP.md          Environment setup guide (Windows-aware)
├── FRONTEND.md       Client-side integration (Relayer SDK, wagmi, React)
├── examples/         7 annotated Solidity + TypeScript examples
└── templates/        contract.template.sol · test.template.ts
```

---

## Quick Start

### Claude Code / Cursor / Windsurf

Add `fhevm-skill/SKILL.md` as a project rule or context file. The skill is self-contained — all critical rules, type references, and code patterns are in that single file.

For deeper tasks, also load:
- `MENTAL_MODEL.md` — when writing new contracts
- `ANTIPATTERNS.md` — when reviewing or debugging existing contracts
- `FRONTEND.md` — when building the client-side integration
- `SETUP.md` — when setting up a new environment

### Agency (agent.so)

Import the skill directly from this repository using the `fhevm-skill/SKILL.md` entry point.

---

## What the Skill Enforces

**8 critical rules** that silently break FHEVM contracts if violated:

| Rule | What it prevents |
|------|-----------------|
| Always inherit `ZamaEthereumConfig` | FHE ops no-op on Sepolia without it |
| Always call `FHE.allowThis` after state writes | Contract loses access to its own handles next tx |
| Validate inputs with `FHE.fromExternal` | Ciphertext replay attacks |
| Use `FHE.select` not `if (ebool)` | `ebool` is a ciphertext — cannot be branched on |
| Explicit cross-contract ACL authorization | Downstream contracts revert silently |
| Plaintext divisors only in `FHE.div` / `FHE.rem` | Encrypted divisors panic at runtime |
| Guard FHE arithmetic against overflow | Wraps silently without reverting |
| Decrypt before asserting in tests | Bugs invisible behind raw handle comparisons |

**13 documented antipatterns** (AP-01 → AP-13) with real failure stories, root causes, and exact fixes. Includes Windows-specific environment gotchas (AP-12) and SDK version conflict diagnosis (AP-13).

---

## Validated Stack

| Package | Version |
|---------|---------|
| `@fhevm/solidity` | `^0.11.1` |
| `@fhevm/hardhat-plugin` | `^0.4.2` |
| `@fhevm/mock-utils` | `^0.4.2` |
| `@zama-fhe/relayer-sdk` | `^0.4.1` |
| Solidity | `0.8.27` |
| Network | Sepolia (`11155111`) |

Patterns and examples are grounded in a production FHEVM application with 54 passing Hardhat tests, deployed on Sepolia.

---

## Resources

- [Zama FHEVM Docs](https://docs.zama.org/protocol/solidity-guides)
- [Hardhat Template](https://github.com/zama-ai/fhevm-hardhat-template)
- [OpenZeppelin Confidential Contracts](https://github.com/OpenZeppelin/openzeppelin-confidential-contracts)
- [Zama Community Forum](https://community.zama.ai/c/fhevm/15)

---

## License

MIT
