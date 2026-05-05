# FHEVM Development Environment Setup

This guide covers everything needed to get a working FHEVM Hardhat environment from scratch, including common errors and Windows-specific gotchas. Follow the steps in order.

---

## Step 1 — Install Prerequisites

### Node.js

FHEVM requires **Node.js v18 or v20 LTS** (even-numbered versions only).

- **Hardhat rejects odd-numbered versions**: v21, v23, v25 will throw an error during install or test.
- Recommended: v20 LTS. Download from [nodejs.org](https://nodejs.org) or use [nvm](https://github.com/nvm-sh/nvm).

```bash
node --version  # should be v18.x or v20.x
npm --version   # should be 9+
```

**Windows note**: Use [nvm-windows](https://github.com/coreybutler/nvm-windows) to manage Node versions on Windows. Do NOT use Chocolatey or Scoop — they sometimes install to paths with spaces which breaks Hardhat.

### Git and Shell

- **macOS/Linux**: Any terminal. Git Bash is fine.
- **Windows**: Install [Git for Windows](https://gitforwindows.org/). Always use **Git Bash** (not PowerShell, not CMD, not VS Code's integrated terminal) for all FHEVM-related commands.

> **Why Git Bash on Windows?** The npm postinstall scripts in FHEVM packages use Unix shell syntax (`#!/bin/sh`). PowerShell cannot execute them. They will fail silently — no error, no output, nothing set — and you will waste hours debugging phantom issues.

---

## Step 2 — Create a Project from the Official Template

**Do not start from scratch.** The Zama Hardhat template pre-configures the FHEVM plugin, network settings, and test infrastructure.

1. Go to [github.com/zama-ai/fhevm-hardhat-template](https://github.com/zama-ai/fhevm-hardhat-template)
2. Click **"Use this template"** → **"Create a new repository"**
3. Name your repo and clone it locally

```bash
git clone https://github.com/<your-username>/<your-repo>
cd <your-repo>
```

---

## Step 3 — Install Dependencies

```bash
# In Git Bash (Windows) or any terminal (macOS/Linux)
npm install
```

### If npm install fails on Windows

**Problem**: `ENOENT` or `script not found` errors during postinstall.

**Cause**: You ran `npm install` in PowerShell. Some npm scripts use `sh` shell syntax.

**Fix**: Open Git Bash and run `npm install` there.

```bash
# In Git Bash:
npm install
```

### If you see peer dependency warnings

The FHEVM packages pin specific versions. These warnings are expected — they do not indicate a broken install. The `overrides` block in `package.json` handles known conflicts:

```json
"overrides": {
  "ws@>=7.0.0 <7.5.10": ">=7.5.10",
  "axios@>=1.3.2 <=1.7.3": ">=1.7.4",
  "elliptic@>=4.0.0 <=6.5.6": ">=6.5.7",
  "undici@>=6.0.0 <6.21.1": ">=6.21.1 <7.0.0"
}
```

If you add new packages that conflict, add them to `overrides` rather than downgrading FHEVM packages.

---

## Step 4 — Set Environment Variables

FHEVM uses Hardhat's encrypted variable store (not `.env` files) for secrets.

### macOS / Linux / Git Bash:

```bash
npx hardhat vars set MNEMONIC
# Paste your 12-word BIP-39 seed phrase and press Enter

npx hardhat vars set INFURA_API_KEY
# Paste your Infura project ID and press Enter

npx hardhat vars set ETHERSCAN_API_KEY
# Optional — needed only for contract verification
```

### Windows — CRITICAL

**Always run these commands in Git Bash, not PowerShell.**

In PowerShell, `npx hardhat vars set` appears to work but the values are NOT persisted. Hardhat stores vars in a platform-specific config directory using a Node.js API that the PowerShell environment cannot correctly resolve. There is no error message — it silently fails.

**Symptom if you used PowerShell**: Later commands fail with:
```
Error HH1203: There's no HH variable with name "MNEMONIC".
```

**Fix**: Open Git Bash and re-run the `npx hardhat vars set` commands there.

### Verify variables are set:

```bash
npx hardhat vars list
# Should show: MNEMONIC, INFURA_API_KEY (and ETHERSCAN_API_KEY if set)

npx hardhat vars get MNEMONIC
# Should print your mnemonic (confirms it was stored correctly)
```

---

## Step 5 — Clean Template Boilerplate (Optional)

The template ships with example contracts, tests, and deployment scripts. Remove them before writing your own contracts:

```bash
# Remove example contracts, tests, and deploys — keep all tooling
npx hardhat clean
rm -rf contracts/* test/* deploy/* deployments/
```

If using PowerShell for this step, use `Remove-Item` instead of `rm`:
```powershell
Remove-Item -Recurse -Force contracts\*, test\*, deploy\*
```

---

## Step 6 — Verify the Installation

Run the template's built-in tests to confirm everything works:

```bash
npx hardhat test
```

Expected output (the exact contract name depends on the template you cloned —
recent templates ship a counter or `ERC7984`-based example):
```
  FHECounter
    ✓ should be deployed (XXXms)
    ✓ should increment the counter (XXXms)
    ...

  X passing (Xs)
```

If all tests pass, your environment is working correctly.

---

## Step 7 — Configure hardhat.config.ts

The template ships with a pre-configured `hardhat.config.ts`. Key things to verify:

```typescript
import "@fhevm/hardhat-plugin"; // must be first import
import "hardhat-deploy";
import "@nomicfoundation/hardhat-toolbox";

const MNEMONIC = vars.get("MNEMONIC", "test test test test test test test test test test test junk");
const INFURA_API_KEY = vars.get("INFURA_API_KEY", "");

const config: HardhatUserConfig = {
  solidity: {
    version: "0.8.27",
    settings: {
      optimizer: { enabled: true, runs: 200 },
      evmVersion: "cancun",    // required for FHEVM
      viaIR: true,             // required for complex FHE contracts
    },
  },
  networks: {
    hardhat: {
      chainId: 31337,
    },
    sepolia: {
      url: `https://sepolia.infura.io/v3/${INFURA_API_KEY}`,
      chainId: 11155111,
      accounts: { mnemonic: MNEMONIC },
    },
  },
};
```

**Required settings:**
- `evmVersion: "cancun"` — FHEVM uses EIP-4844 transient storage opcodes
- `viaIR: true` — needed when contracts exceed the EVM stack depth limit (common with FHE)
- `@fhevm/hardhat-plugin` must be the first import in `hardhat.config.ts`

---

## Step 8 — Package Versions Reference

Use these exact version ranges — mixing versions from different minor series causes silent encryption/decryption failures:

```json
{
  "dependencies": {
    "@fhevm/solidity": "^0.11.1",
    "@fhevm/mock-utils": "^0.4.2"
  },
  "devDependencies": {
    "@fhevm/hardhat-plugin": "^0.4.2",
    "@zama-fhe/relayer-sdk": "^0.4.1",
    "hardhat": "^2.28.4"
  }
}
```

**Rule**: `@fhevm/solidity`, `@fhevm/hardhat-plugin`, and `@fhevm/mock-utils` must all be from the same major series (`^0.11.x`, `^0.4.x`). The `@zama-fhe/relayer-sdk` version must match the plugin series.

### Diagnosing version conflicts

If you see errors like `Cannot read properties of undefined (reading 'encrypt')` or `FhevmInstance is undefined` at runtime, it's almost always a version mismatch. Run:

```bash
npm ls @fhevm/solidity @fhevm/hardhat-plugin @fhevm/mock-utils @zama-fhe/relayer-sdk
```

If any packages show a different major.minor than expected, check for transitive dependencies pulling in older versions and add them to `overrides` in `package.json`.

---

## Three Testing Modes

| Mode | How to run | FHE behavior | Use when |
|------|-----------|-------------|----------|
| **Hardhat in-memory** | `npx hardhat test` | Mock — FHE ops are no-ops that return deterministic handles | Day-to-day development, CI |
| **Local Hardhat node** | `npx hardhat node` (separate terminal) → `npx hardhat test --network localhost` | Mock — same as above but node persists between runs | Testing frontend against live contract |
| **Sepolia testnet** | `npx hardhat test --network sepolia` | Real FHE — actual coprocessor, real ACL enforcement | Final validation, pre-mainnet |

### Important: Hardhat vs Sepolia behavior differences

The Hardhat in-memory mode **does not enforce ACL permissions**. A contract that skips `FHE.allowThis` will appear to work in Hardhat tests but will revert on Sepolia. Always run your full test suite on Sepolia before a production deploy.

---

## Common First-Run Errors

### `Error HH1203: There's no HH variable with name "MNEMONIC"`

**Cause**: Ran `npx hardhat vars set` in PowerShell on Windows.

**Fix**: Open Git Bash and re-run `npx hardhat vars set MNEMONIC`.

### `Error: Cannot find module '@fhevm/hardhat-plugin'`

**Cause**: `npm install` did not complete successfully.

**Fix**: Delete `node_modules` and reinstall in Git Bash:
```bash
rm -rf node_modules package-lock.json
npm install
```

### `Error: The Solidity version X is not supported`

**Cause**: Using a Solidity version below `0.8.24`. FHEVM requires `^0.8.24`.

**Fix**: Update `hardhat.config.ts`:
```typescript
solidity: { version: "0.8.27" }
```

### `RangeError: Maximum call stack size exceeded` during compile

**Cause**: Complex FHE contract exceeds Solidity's stack depth without IR.

**Fix**: Enable `viaIR: true` in `hardhat.config.ts` compiler settings.

### Tests time out on Sepolia

**Cause**: Sepolia has 12-second block times. Default Mocha timeout (2000ms) is too short.

**Fix**: Add a timeout override to your test file:
```typescript
this.timeout(120000); // 2 minutes per test
```

Or in `hardhat.config.ts`:
```typescript
mocha: { timeout: 120000 }
```

### `AssertionError: expected 0n to equal 42n` when handles are uninitialized

**Cause**: The contract never called `FHE.allowThis` on the handle, so the test's `userDecryptEuint` call failed silently and returned `0n`.

**Fix**: Add `FHE.allowThis` and `FHE.allow` after every FHE state mutation. See AP-02 in `ANTIPATTERNS.md`.

---

## Getting Sepolia ETH

You need Sepolia ETH to deploy and run transactions. Free faucets:

- [sepoliafaucet.com](https://sepoliafaucet.com) — requires Alchemy account
- [faucet.quicknode.com/ethereum/sepolia](https://faucet.quicknode.com/ethereum/sepolia) — requires QuickNode account
- [faucets.chain.link](https://faucets.chain.link) — requires Chainlink account

Each faucet dispenses 0.1–0.5 ETH per day. Request from multiple faucets if needed.

---

## Verified Working Stack

This setup is verified against the Privance project (54 tests, all passing on Hardhat and Sepolia):

| Package | Version |
|---------|---------|
| Node.js | v20.18.x |
| `@fhevm/solidity` | 0.11.1 |
| `@fhevm/hardhat-plugin` | 0.4.2 |
| `@fhevm/mock-utils` | 0.4.2 |
| `@zama-fhe/relayer-sdk` | 0.4.1 |
| `hardhat` | 2.28.4 |
| Solidity | 0.8.27 |
| Network | Sepolia (chainId 11155111) |
