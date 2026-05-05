# fhevm-agent-skill

An AI coding agent skill for building, testing, and deploying confidential smart contracts using Zama's FHEVM protocol. Equips agents with accurate, production-validated knowledge of the full FHEVM development stack — from encrypted Solidity contracts to TypeScript tests to React frontends.

---

## What This Skill Does

FHEVM (Fully Homomorphic Encryption Virtual Machine) is a fundamentally different programming model from standard Solidity. Encrypted types, ACL permissions, off-chain decryption flows, and symbolic execution don't map onto existing smart contract knowledge. Without specialized guidance, AI agents generate plausible-looking but broken FHEVM code — missing `ZamaEthereumConfig`, skipping `FHE.allowThis`, branching on `ebool` with `if` statements, testing without decrypting, or using fictional Relayer SDK calls.

This skill prevents those mistakes by providing:

- **Accurate conceptual grounding** — the mental model corrections that prevent the most common classes of bugs
- **Concrete, runnable code patterns** — Solidity contracts, Hardhat tests, and frontend SDK usage grounded in a 54-test production reference app
- **Antipattern catalog** — 13 documented failure modes with root causes, symptoms, and exact fixes
- **End-to-end starters** — copy-paste-deploy projects for the canonical FHEVM dApp shapes
- **Recipes** — prompt-to-code templates for the four most common confidential dApp asks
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
├── FRONTEND.md         ← Frontend integration: Relayer SDK, useFhevmInstance, useUserDecrypt.
├── RECIPES.md          ← 4 prompt-to-code recipes (counter, voting, sealed-bid auction, ERC-7984).
├── examples/
│   ├── 01_encrypted_types.sol     ← Type matrix and conversions
│   ├── 02_acl_patterns.sol        ← 7 ACL patterns
│   ├── 03_input_proof.ts          ← createEncryptedInput patterns
│   ├── 04_user_decrypt.ts         ← User decryption (Hardhat + Relayer SDK)
│   ├── 05_public_decrypt.ts       ← Public decryption three-step flow
│   ├── 06_erc7984_token.sol       ← Annotated ERC-7984 reference (OZ v0.4)
│   ├── 07_real_world_ref.sol      ← Privance multi-contract reference
│   └── end_to_end/                ← Drop-in working starter projects
│       ├── ConfidentialCounter.sol + test + deploy
│       ├── ConfidentialToken.sol  + test + deploy
│       ├── CounterUI.tsx, abi/, next.config.ts
│       └── README.md
└── templates/
    ├── contract.template.sol      ← Boilerplate FHEVM contract
    ├── test.template.ts           ← Boilerplate Hardhat test
    └── deploy.template.ts         ← Boilerplate hardhat-deploy with cross-contract ACL wiring
```

---

## How to Install in Your Coding Agent

This skill is a plain folder of Markdown + code files. Any agent that supports custom skills can use it. The frontmatter at the top of `SKILL.md` (`name`, `description`, `color`, `emoji`, `vibe`) is recognized by Cursor and Agency. Claude Code only requires `name` and `description`. Windsurf reads either skill folders or rules files. The supporting files (`MENTAL_MODEL.md`, `ANTIPATTERNS.md`, etc.) are referenced by `SKILL.md` and loaded on demand.

### Cursor

Cursor supports skills as folders inside `~/.cursor/skills/` (per-user) or `<workspace>/.cursor/skills/` (per-project). The frontmatter format used in `SKILL.md` is the canonical Cursor format.

```bash
# Per-user install (works in every project)
mkdir -p ~/.cursor/skills
cp -r fhevm-skill ~/.cursor/skills/

# Per-project install (committed to your repo)
mkdir -p .cursor/skills
cp -r fhevm-skill .cursor/skills/
```

Restart Cursor. The skill activates automatically when the agent encounters FHEVM-related prompts (the `description` field is what the model uses to decide).

### Claude Code

Claude Code reads skills from `~/.claude/skills/`. Only `name` and `description` are required in the frontmatter; the rest is ignored gracefully.

```bash
mkdir -p ~/.claude/skills
cp -r fhevm-skill ~/.claude/skills/
```

To force activation in a session, mention `fhevm` or `confidential smart contract` early in your prompt — Claude Code's auto-activation uses the `description` field.

### Windsurf

Windsurf supports either workspace rules (`.windsurfrules`) or skills folders. To use the skill as-is:

```bash
mkdir -p .windsurf/skills
cp -r fhevm-skill .windsurf/skills/
```

Or, for the rule-only path, copy `SKILL.md` content into `.windsurfrules` (single-file mode). The supporting files in `fhevm-skill/` will still be readable as repo files but won't auto-load.

### Agency

Agency uses the same frontmatter shape as Cursor (`name`, `description`). Skills live in `~/.agency/skills/`:

```bash
mkdir -p ~/.agency/skills
cp -r fhevm-skill ~/.agency/skills/
```

### Other agents (generic)

For any other agent that supports custom system prompts or context files, paste the contents of `SKILL.md` into the system prompt and add the supporting files (`MENTAL_MODEL.md`, `ANTIPATTERNS.md`, `FRONTEND.md`) as attached files.

---

## Quick Start for Agents

Load files in this order for a new FHEVM task:

1. `SKILL.md` — identity, critical rules, type reference, ACL patterns, testing patterns, frontend SDK
2. `MENTAL_MODEL.md` — before writing any contract code
3. `ANTIPATTERNS.md` — before writing deployment scripts or reviewing existing code
4. `RECIPES.md` — when matching the user's prompt to a known-good shape
5. `examples/end_to_end/` — when generating a complete project (counter or token starter)
6. `FRONTEND.md` — for any client-side integration work
7. `SETUP.md` — when setting up a new environment or debugging install issues

---

## Skill Stack

| Layer | Package | Version |
|-------|---------|---------|
| Solidity library | `@fhevm/solidity` | `^0.11.1` |
| Hardhat plugin | `@fhevm/hardhat-plugin` | `^0.4.2` |
| Mock utilities | `@fhevm/mock-utils` | `^0.4.2` |
| Frontend SDK | `@zama-fhe/relayer-sdk` | `^0.4.1` |
| OpenZeppelin Confidential | `@openzeppelin/confidential-contracts` | `^0.4.0` |
| Hardhat | `hardhat` | `^2.28.4` |
| Solidity compiler | — | `0.8.27` |
| Target networks | Sepolia, Ethereum Mainnet | `11155111`, `1` |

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
| User decrypt | Off-chain; user runs `generateKeypair → createEIP712 → signTypedData → userDecrypt` via Relayer SDK |
| Public decrypt | Off-chain; anyone decrypts, submits cleartexts + proof on-chain via `FHE.checkSignatures` |
| Hardhat vs Sepolia | Hardhat mocks ACL — gaps that hide locally will revert on Sepolia (AP-13) |
| HCU limits | 20M global per-tx + 5M sequential-depth per-tx; either reverts the tx (AP-09) |
| ERC-7984 | Confidential token standard; base contract is `ERC7984` (NOT `ConfidentialERC20`) |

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
| AP-09 | `euint256` by default + ignoring HCU depth | Medium |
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

*Validated against Zama Protocol `@fhevm/solidity ^0.11` · `@fhevm/hardhat-plugin ^0.4` · `@zama-fhe/relayer-sdk ^0.4` · `@openzeppelin/confidential-contracts ^0.4` · Sepolia + Mainnet · May 2026*
