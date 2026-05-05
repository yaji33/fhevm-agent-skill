# FHEVM Antipatterns

> These are not hypothetical warnings pulled from documentation.  
> Every antipattern in this file was discovered while building FHEVM-driven apps like **Privance** —  
> a privacy-preserving peer-to-peer lending protocol with 54 passing tests on FHEVM.  
> Each entry records what broke, why it broke, and what it took to fix it.  
> Read this before writing a single line of encrypted Solidity.

---

## AP-01 — Missing `ZamaEthereumConfig` Inheritance

**Category:** Silent failure  
**Severity:** Fatal — all FHE operations silently produce garbage or no-op

### What Happened

The first draft of `LendingMarketplace.sol` did not inherit `ZamaEthereumConfig`. The contract compiled cleanly. Tests ran cleanly in Hardhat. Every `FHE.add`, `FHE.ge`, and `FHE.allow` call did nothing observable — the coprocessor was never wired, so no events were emitted. When we moved to Sepolia, every single transaction involving encrypted values failed silently. Handles were all `bytes32(0)`. Scores were uninitialized. The match result was always false.

### Why It Happens

`ZamaEthereumConfig` calls `FHE.setCoprocessor(...)` in its constructor, wiring the FHEVM Executor and the decryption oracle to the correct on-chain addresses for the target network. Without it, the `FHE` library has no coprocessor address and every symbolic operation is a no-op. The Hardhat mock coprocessor injects this configuration differently, which is why tests pass locally and the failure only surfaces on Sepolia.

### The Fix

```solidity
// Every FHEVM contract. No exceptions.
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract LendingMarketplace is ZamaEthereumConfig {
    // constructor does NOT need to call anything extra —
    // ZamaEthereumConfig.constructor() handles the wiring automatically
}
```

### Rule

If a contract uses any FHE operation and does not inherit `ZamaEthereumConfig`, treat it as broken until proven otherwise. There is no compiler warning. There is no runtime revert. It just silently fails on real networks.

---

## AP-02 — Missing `FHE.allowThis` After State Mutation

**Category:** ACL gap  
**Severity:** Fatal — next transaction touching the handle reverts

### What Happened

In Privance v1, `computeCreditScore()` computed a `euint64` score and stored it:

```solidity
// v1 — the bug
_scores[borrower] = computedScore;
FHE.allow(_scores[borrower], borrower); // only granted to borrower
// FHE.allowThis was missing
```

The borrower could decrypt their score correctly. But when `checkLoanMatch()` was called in a subsequent transaction, the contract itself tried to read `_scores[borrower]` and compare it against the lender's minimum — and it reverted. The contract had never granted itself persistent permission to its own stored handle.

### Why It Happens

`FHE.allow(handle, address)` grants a specific address decryption rights. It does not grant the contract itself permission to compute on the handle in a future transaction. `FHE.allowThis` is the separate call that does this. They serve different purposes and both are required in the standard write-and-reuse pattern.

The Hardhat mock does not enforce ACL checks with the same strictness as Sepolia. The bug was invisible in local tests. It only manifested when the mock was configured with strict ACL validation, or on Sepolia itself.

### The Fix

```solidity
// Always emit both, immediately after every state-mutating FHE operation
_scores[borrower] = computedScore;
FHE.allowThis(_scores[borrower]);       // contract can operate on this handle in future txs
FHE.allow(_scores[borrower], borrower); // borrower can decrypt their own score
```

### Rule

After every FHE operation that writes to state: `FHE.allowThis` is not optional. Write it on the very next line. If the stored handle will be used by a future transaction — which it almost always will — and `FHE.allowThis` is missing, that future transaction will revert. No amount of `FHE.allow` calls to external addresses compensates for a missing `FHE.allowThis`.

---

## AP-03 — Cross-Contract ACL Authorization Gap

**Category:** ACL gap  
**Severity:** Fatal — downstream contract calls silently pass then revert inside the callee

### What Happened

This is the canonical Privance v1 → v2 bug. The architecture had three contracts:

- `LendingMarketplace` — stores encrypted credit scores, calls `CollateralManager`
- `CollateralManager` — manages ETH collateral; authorized `LendingMarketplace` to call `lockCollateral`
- `RepaymentTracker` — handles repayment and defaults; calls `releaseCollateral` and `liquidateCollateral` on `CollateralManager`

In v1, `CollateralManager` only authorized `LendingMarketplace`. `RepaymentTracker` was never added to the authorized caller set. Every call to `liquidateCollateral` from `RepaymentTracker` reverted inside `CollateralManager` with an access control error. Defaults could never be processed. Collateral could never be liquidated. The entire repayment enforcement mechanism was broken — and it compiled, deployed, and appeared healthy.

The same logic applies to FHE handle permissions. If `LendingMarketplace` stores an encrypted score and `RepaymentTracker` needs to operate on that handle in a future call, `LendingMarketplace` must call `FHE.allow(handle, address(repaymentTracker))` — or the coprocessor will reject the operation.

### Why It Happens

Developers map one-to-one: "Contract A calls Contract B, so authorize A for B." They forget that authorization is a directed relationship and that additional callers require explicit entries. Every new contract added to the system needs a fresh authorization audit for every resource it touches.

### The Fix

Before writing the first deploy script, draw the full caller graph:

```
LendingMarketplace → CollateralManager (lockCollateral)
RepaymentTracker   → CollateralManager (releaseCollateral, liquidateCollateral)
LendingMarketplace → RepaymentTracker  (createAgreement)
```

Then authorize every arrow explicitly in the deploy scripts, not scattered across contract constructors:

```typescript
// 03_deploy_marketplace.ts
await collateralManager.updateMarketplace(marketplaceAddress);
await repaymentTracker.updateMarketplace(marketplaceAddress);
await collateralManager.updateRepaymentTracker(repaymentAddress); // ← v2 fix
```

For FHE handle cross-contract authorization:

```solidity
// In LendingMarketplace, before passing a handle to RepaymentTracker
FHE.allow(scoreHandle, address(repaymentTracker));
repaymentTracker.useScore(scoreHandle);

// Or for transient access (cheaper — single transaction only):
FHE.allowTransient(scoreHandle, address(repaymentTracker));
repaymentTracker.useScore(scoreHandle);
```

### Rule

When a new contract is added to a multi-contract system, audit every function it calls on every other contract. For each call: does the callee restrict callers? If yes, add the new contract to the authorized set. Draw the graph first. Code second.

---

## AP-04 — Branching on `ebool` With `if`

**Category:** Compilation failure / logic error  
**Severity:** Fatal — will not compile, or if somehow bypassed, produces wrong results

### What Happened

The first implementation of score clamping used standard Solidity conditionals:

```solidity
// Does not compile — ebool is not bool
ebool isAboveMin = FHE.ge(score, FHE.asEuint64(300));
if (isAboveMin) {
    score = FHE.asEuint64(300); // clamp to minimum
}
```

This fails at compilation. `ebool` is a user-defined value type wrapping `bytes32`. It is a ciphertext handle. Solidity's `if` statement requires a `bool` — a plaintext boolean. `ebool` is not a `bool`. They are entirely different types.

The subtler version of this antipattern is casting an `ebool` to `bool` to force compilation. This compiles but produces garbage — it treats the `bytes32` handle as a numeric value and evaluates truthiness based on whether the handle itself is non-zero, not based on the encrypted value it represents.

### Why It Happens

Developers porting standard Solidity to FHEVM pattern-match on familiar syntax. Comparison produces a boolean, so they reach for `if`. The type system catches the direct case but not the cast case.

### The Fix

All conditional logic on encrypted values uses `FHE.select`:

```solidity
// Encrypted conditional: if score < 300, use 300; else use score
euint64 minScore = FHE.asEuint64(300);
euint64 maxScore = FHE.asEuint64(850);

ebool belowMin = FHE.lt(score, minScore);
ebool aboveMax = FHE.gt(score, maxScore);

score = FHE.select(belowMin, minScore, score);  // clamp to 300
score = FHE.select(aboveMax, maxScore, score);  // clamp to 850
```

`FHE.select(condition, ifTrue, ifFalse)` is the encrypted ternary operator. It evaluates both branches in the encrypted domain and returns the encrypted result of the appropriate branch — without ever decrypting the condition or either branch.

### Rule

`ebool` cannot appear in an `if` statement. If you find yourself writing `if (someEbool)` or `bool result = bool(someEbool)`, stop. Rewrite the logic using `FHE.select`. There is no other way to branch on an encrypted condition.

---

## AP-05 — Skipping `FHE.fromExternal` Input Validation

**Category:** Security vulnerability  
**Severity:** Critical — enables ciphertext replay and inference attacks

### What Happened

An early prototype of `createLoanRequest` accepted raw `euint64` handles directly as parameters:

```solidity
// Vulnerable — accepts any handle without proof validation
function createLoanRequest(euint64 encryptedAmount, uint256 plainAmount) external {
    _requests[msg.sender].amount = encryptedAmount; // trusts the handle blindly
    FHE.allowThis(_requests[msg.sender].amount);
    FHE.allow(_requests[msg.sender].amount, msg.sender);
}
```

This is a ciphertext replay attack surface. An attacker can take a ciphertext handle observed from another user's transaction and submit it as their own. Since the handle is never validated against a ZKPoK (zero-knowledge proof of plaintext knowledge), the contract has no way to verify that the caller actually knows the plaintext behind the handle they submitted. The attacker can then attempt to decrypt it using their own address after the `FHE.allow` is emitted.

### Why It Happens

The `external` input type system for FHEVM (`externalEuint64`) looks unfamiliar. Developers fall back to the native type. The ACL does not automatically prevent this — it manages who can use a handle, not whether the caller legitimately created it.

### The Fix

Every encrypted input from an external caller must use the `externalEuintXX` type and must be validated with `FHE.fromExternal` before use:

```solidity
// Validated — the ZKPoK proves the caller knows the plaintext
function createLoanRequest(
    externalEuint64 encryptedAmount,
    bytes calldata inputProof,
    uint256 plainAmount
) external {
    euint64 amount = FHE.fromExternal(encryptedAmount, inputProof);
    _requests[msg.sender].amount = amount;
    FHE.allowThis(_requests[msg.sender].amount);
    FHE.allow(_requests[msg.sender].amount, msg.sender);
}
```

`FHE.fromExternal` verifies the accompanying ZKPoK proof and returns a validated handle. If the proof is invalid — because the caller does not know the plaintext behind the handle — the transaction reverts.

Additionally, before operating on handles passed between contracts, call `FHE.isSenderAllowed(handle)` to verify the caller has ACL permission for that handle:

```solidity
require(FHE.isSenderAllowed(encryptedAmount), "Unauthorized ciphertext access");
```

### Rule

Never accept `euintXX` as an external function parameter. Always use `externalEuintXX` paired with `bytes calldata inputProof`. Always call `FHE.fromExternal` before any FHE operation on external inputs. This is not optional hardening — it is the security boundary of the entire input pipeline.

---

## AP-06 — Silent FHE Arithmetic Overflow

**Category:** Logic error  
**Severity:** High — produces silently wrong results; no revert, no error

### What Happened

The Privance credit score computation adds bonuses and subtracts penalties. The first implementation did this naively:

```solidity
// Dangerous — FHE.add wraps on overflow with no revert
euint64 score = FHE.asEuint64(500);
score = FHE.add(score, repaymentBonus); // if bonus pushes past euint64 max, wraps to near-zero
score = FHE.add(score, aaveBonus);
```

FHE arithmetic is unchecked. `FHE.add` wraps on overflow exactly like unchecked Solidity arithmetic — silently, without reverting. For a credit score bounded between 300 and 850, an overflow would produce a score of 0 or some small number near `0`, which would then be clamped to 300. A borrower who should have an 850 score gets a 300 score, qualifies for no loans, and has no idea why. The contract never reverts. There is no indication anything went wrong.

### Why It Happens

Standard Solidity `^0.8.0` has built-in overflow protection via `SafeMath`-equivalent semantics. Developers assume this carries over to FHE arithmetic. It does not. FHE arithmetic operates in the encrypted domain; the runtime cannot detect overflow without decrypting, which it never does on-chain.

### The Fix

Guard every addition that could overflow using `FHE.select` with an explicit overflow check:

```solidity
// Overflow-safe addition
euint64 newScore = FHE.add(score, bonus);
ebool isOverflow = FHE.lt(newScore, score); // if newScore < score, overflow occurred
score = FHE.select(isOverflow, score, newScore); // on overflow, keep the pre-addition value
```

For bounded values like scores, apply clamping after arithmetic:

```solidity
// Clamp to valid range after all additions
euint64 minScore = FHE.asEuint64(300);
euint64 maxScore = FHE.asEuint64(850);
score = FHE.select(FHE.lt(score, minScore), minScore, score);
score = FHE.select(FHE.gt(score, maxScore), maxScore, score);
```

For underflow in subtraction, use `FHE.select` to cap the penalty to the amount of available gain before subtracting:

```solidity
// Underflow-safe subtraction for penalty capping
euint64 cappedPenalty = FHE.select(FHE.gt(penalty, score), score, penalty);
score = FHE.sub(score, cappedPenalty);
```

### Rule

FHE arithmetic never reverts on overflow or underflow. Treat every `FHE.add` and `FHE.sub` as unchecked. Add explicit guards using `FHE.select` for any value with meaningful bounds. Double-check every formula end-to-end for the worst-case input, because in the encrypted domain, worst cases are invisible until you're debugging wrong outputs.

---

## AP-07 — Encrypted Divisor in `FHE.div` or `FHE.rem`

**Category:** Runtime panic  
**Severity:** Fatal — transaction reverts at runtime

### What Happened

An early version of the interest rate calculation attempted to divide an encrypted principal by an encrypted duration:

```solidity
// Panics at runtime — right-hand side must be plaintext
euint64 periodicPayment = FHE.div(encryptedPrincipal, encryptedDuration);
```

The transaction compiled. It deployed. It reverted at runtime when `FHE.div` received an encrypted right-hand side operand. The FHEVM library does not support division with an encrypted divisor. Only plaintext scalar divisors are permitted.

### Why It Happens

`FHE.add(a, b)` works with two encrypted operands. Developers assume all FHE operations follow the same pattern. `FHE.div` and `FHE.rem` are the exceptions.

### The Fix

Redesign any formula that requires an encrypted divisor. Options include:

**Option 1 — Use a plaintext divisor where the value can be fixed:**
```solidity
// Duration is a plaintext uint64 passed as a parameter
uint64 plainDuration = 12; // plaintext value
euint64 periodicPayment = FHE.div(encryptedPrincipal, plainDuration);
```

**Option 2 — Restructure the calculation to avoid division entirely:**
```solidity
// Multiply instead of divide where the relationship allows
// Instead of payment = principal / duration,
// store the total and validate each payment on receipt:
// remaining = total - amountPaid
euint64 remaining = FHE.sub(encryptedTotal, amountPaid);
```

**Option 3 — Keep division terms in plaintext if the value is not sensitive:**
```solidity
// If duration is not sensitive data, don't encrypt it
uint256 public loanDuration; // plaintext — not a privacy leak
euint64 periodicPayment = FHE.div(encryptedPrincipal, uint64(loanDuration));
```

### Rule

`FHE.div` and `FHE.rem` only accept plaintext divisors. If your contract logic requires division by an encrypted value, that logic must be restructured. There is no workaround. Design the data model so that any divisors are either plaintext or can be derived from plaintext values.

---

## AP-08 — Asserting on Raw Ciphertext Handles in Tests

**Category:** Testing error  
**Severity:** High — tests pass on incorrect behavior; bugs reach production

### What Happened

Tests for `computeCreditScore` originally asserted directly on the returned handle:

```typescript
// Wrong — asserts that a handle was emitted, not that the score is correct
const handle = await marketplace.getScore(borrower.address);
expect(handle).to.not.eq(ethers.ZeroHash); // only proves initialization
expect(handle).to.eq(expectedHandle);      // meaningless — handles are not reproducible
```

This test pattern proves that a ciphertext handle was stored. It does not prove anything about the encrypted value behind that handle. The score could be 0, 850, or garbage — the test would still pass as long as a non-zero handle was emitted. We shipped a scoring formula bug into a test suite with 100% "passing" tests because we never decrypted anything.

### Why It Happens

Decryption in tests requires two extra steps: calling `fhevm.userDecryptEuint` and awaiting the result. Developers skip it because the handle comparison pattern compiles and gives green checkmarks.

### The Fix

Every encrypted value tested must be decrypted before assertion. No exceptions.

```typescript
// Correct — decrypt the handle, assert the plaintext value
const handle = await marketplace.getScore(borrower.address);
const decryptedScore = await fhevm.userDecryptEuint(
    FhevmType.euint64,
    handle,
    marketplaceAddress,
    borrower // the signer with FHE.allow permission
);
expect(decryptedScore).to.be.gte(300n);
expect(decryptedScore).to.be.lte(850n);
expect(decryptedScore).to.eq(expectedScore); // concrete value assertion
```

The only legitimate use of a raw handle assertion is checking initialization state:

```typescript
// Acceptable — testing that a score has not yet been computed
const handle = await marketplace.getScore(borrower.address);
expect(handle).to.eq(ethers.ZeroHash); // FHE.isInitialized returns false
```

### Rule

If you are not decrypting before asserting, you are not testing the encrypted value. You are testing that a pointer exists. Write a decryption step for every encrypted state variable your tests cover. A test suite with 100% passing handles and 0% decryption calls is a false safety net.

---

## AP-09 — Using `euint256` When a Smaller Type Fits (and Hitting HCU Depth)

**Category:** Gas waste / HCU exhaustion  
**Severity:** Medium — higher HCU cost per operation; can hit per-transaction HCU limits

### What Happened

Several fields in the first Privance implementation used `euint64` correctly, but early prototypes of the collateral manager used `euint256` everywhere because developers defaulted to "maximum precision, no chance of overflow." A single loan matching function that performed four FHE comparisons hit the per-transaction HCU limit on Sepolia and reverted.

A second variant of this bug surfaced in a voting prototype that ran 12 sequential `FHE.select` calls on the same accumulator (each one depending on the previous result). The transaction stayed well under the global 20M HCU per-tx limit, but tripped the **5,000,000 HCU sequential-depth limit** — the longest dependency chain in the transaction. The error looked identical at the EVM level (a generic revert), which made it hard to diagnose.

### Why It Happens

HCU (Homomorphic Complexity Units) is FHEVM's gas analog for FHE operations. Unlike EVM gas, HCU costs scale non-linearly with the bit-width of the encrypted type. A `euint256` comparison costs dramatically more HCU than a `euint64` comparison. Developers who do not understand HCU treat `euint256` the way they treat `uint256` in standard Solidity: as the safe default.

There are **two HCU limits**, and either being exceeded reverts the tx:

| Limit | Cap | What triggers it |
|---|---|---|
| Global per-tx | **20,000,000 HCU** | Total complexity of all parallelizable ops in a single tx |
| Sequential depth per-tx | **5,000,000 HCU** | The longest chain of dependent ops where each consumes the previous result |

Wide & shallow (many independent ops on different handles) is fine. Narrow & deep (one handle being repeatedly fed into ops that depend on the prior result) hits the depth limit fast. `FHE.select` over a long if-else chain and `FHE.add` running totals are the most common offenders.

### The Fix

Match the encrypted type to the actual data range. This is not micro-optimization — it is correctness for contracts with complex FHE logic:

```solidity
// Wasteful — euint256 for a value that fits in euint8
euint256 encryptedVoteChoice = FHE.fromExternal(input, proof); // 0 or 1

// Correct — euint8 is sufficient and far cheaper in HCU
euint8 encryptedVoteChoice = FHE.fromExternal(input, proof);
```

Type selection guide for Privance's domain:

| Value | Range | Type |
|---|---|---|
| FICO-analogous score | 300–850 | `euint16` (fits in 10 bits; `euint16` is the next available) |
| ETH loan amounts (wei) | 0–`~10^21` | `euint64` (safely fits amounts up to 9.2 ETH in wei; larger loans need `euint128`) |
| Repayment count | 0–100 | `euint8` |
| Match result flag | 0 or 1 | `ebool` |
| Lender min score threshold | 300–850 | `euint16` |

When a transaction performs many FHE operations, split across multiple transactions if HCU limits are hit. The HCU limit is a per-transaction ceiling, not a block ceiling.

To avoid the **depth** limit specifically:
- Replace `FHE.select` chains with a single `FHE.select` that takes a precomputed boolean mask, when expressible.
- Use `FHE.min` / `FHE.max` instead of `FHE.select` over a comparison — same logical result, more readable, similar cost, and the compiler / coprocessor can sometimes parallelize.
- Break long running totals into smaller batches and persist the partial total between transactions (e.g. process 32 votes per tx, finalize at the end).
- Prefer scalar operands (constants) over ciphertext-to-ciphertext ops — scalar ops are cheaper AND have lower depth contribution.

### Rule

Never use `euint256` by default. Profile the actual range of each value and use the smallest type that accommodates it. `euint64` is the correct default for most financial values in ETH-denominated systems. `euint8` for counters. `ebool` for flags. `euint256` is a last resort for values that genuinely require it.

For HCU debugging: when a tx reverts at FHE-op time, check both limits with [`hardhat-fhevm`'s HCU profiler](https://docs.zama.org/protocol/solidity-guides/development-guide/hcu) before assuming it's the global cap. Depth limits are far more common in practice.

---

## AP-10 — Operating on Uninitialized Encrypted State

**Category:** Logic error  
**Severity:** High — produces silently wrong computation from a zero handle

### What Happened

`createLoanRequest` in v1 did not guard against borrowers who had never called `computeCreditScore`. An uninitialized `euint64` handle is `bytes32(0)`. When `checkLoanMatch` called `FHE.ge(score, minScore)` on a borrower's uninitialized score handle, the coprocessor treated `bytes32(0)` as an encrypted zero — which it is, by convention. A borrower with no computed score appeared to have a score of 0, was compared against lender thresholds, and correctly failed to match. This seemed like correct behavior. But it masked the real bug: the borrower should have been blocked from creating a loan request entirely until they computed a score.

### Why It Happens

`bytes32(0)` is a valid handle in the sense that the FHEVM coprocessor will operate on it. The coprocessor treats an uninitialized handle as an encrypted zero. This produces numerically plausible results that are semantically wrong for the application.

### The Fix

Always gate encrypted operations on initialization checks:

```solidity
// Block loan requests before score is computed
function createLoanRequest(...) external {
    require(
        FHE.isInitialized(_scores[msg.sender]),
        "Score not computed. Call computeCreditScore() first."
    );
    // ... rest of the function
}
```

Add initialization guards at every entry point that depends on a previously computed encrypted value. Initialize compound state values explicitly in the constructor or in a dedicated initialization function:

```solidity
// Explicit initialization to a meaningful default (not zero)
constructor() {
    // In the voting example: start vote counts at 0 explicitly
    encryptedYesVotes = FHE.asEuint64(0);
    encryptedNoVotes  = FHE.asEuint64(0);
    FHE.allowThis(encryptedYesVotes);
    FHE.allowThis(encryptedNoVotes);
}
```

### Rule

`FHE.isInitialized(handle)` returns `false` when the handle is `bytes32(0)`. Any FHE operation on an uninitialized handle silently proceeds, treating the value as encrypted zero. Gate every function that depends on previously computed encrypted state behind an `FHE.isInitialized` check. The coprocessor will not protect you from this. You must protect yourself.

---

## AP-11 — Confusing `FHE.allowTransient` Scope

**Category:** ACL gap  
**Severity:** Medium — cross-contract FHE operations revert in multi-transaction flows

### What Happened

A cross-contract refactor in Privance used `FHE.allowTransient` to pass encrypted score handles from `LendingMarketplace` to `RepaymentTracker`. This worked correctly for calls within the same transaction — `allowTransient` grants permission for the duration of the current transaction using transient storage. It worked for every test.

It failed when `RepaymentTracker` tried to store the handle in its own state and use it in a later transaction. Transient permissions do not persist to the next block. The stored handle had no persistent ACL entry for `RepaymentTracker`. The next transaction that tried to use it reverted.

### Why It Happens

The gas savings from `FHE.allowTransient` are real — transient storage is much cheaper than persistent storage. Developers use it everywhere. They do not notice the failure mode until a multi-transaction test sequence fails.

### When to Use Each

```solidity
// FHE.allowTransient — use when the permission is consumed in the same transaction
// Typical: passing a handle from Contract A to Contract B within a single call chain
FHE.allowTransient(scoreHandle, address(repaymentTracker));
repaymentTracker.processNow(scoreHandle); // same transaction — works

// FHE.allow — use when Contract B needs to store and use the handle in a future transaction
FHE.allow(scoreHandle, address(repaymentTracker));
repaymentTracker.store(scoreHandle); // Contract B can use this in any future tx
```

Decision rule: if the receiving contract stores the handle to state, use `FHE.allow`. If it uses the handle and discards it in the same call, use `FHE.allowTransient`.

### Rule

`FHE.allowTransient` is single-transaction scoped. It uses transient storage, which is cleared after every transaction. If a handle granted with `allowTransient` is stored in state and referenced in a subsequent transaction, that subsequent transaction will revert with an ACL error. Use `FHE.allow` when persistent cross-transaction access is needed. Use `FHE.allowTransient` only for within-transaction pipelines where the handle is consumed and not stored.

---

## AP-12 — Running `hardhat vars set` in PowerShell on Windows

**Category:** Environment setup  
**Severity:** High — variables never stored; silent failure

### What happened

Developer sets environment variables on Windows:

```powershell
# In PowerShell (WRONG)
npx hardhat vars set MNEMONIC
npx hardhat vars set INFURA_API_KEY
```

The commands appear to complete without errors. But on the next `npx hardhat test` or `npx hardhat deploy`:

```
Error HH1203: There's no HH variable with name "MNEMONIC".
Please run "npx hardhat vars set MNEMONIC".
```

Developer runs the command again in PowerShell, same result. The variable is never actually stored.

### Why it happens

Hardhat stores environment variables using the Node.js `os.homedir()` API combined with a platform-specific path. The `npx hardhat vars set` command invokes a postinstall shell script that uses POSIX shell syntax (`#!/bin/sh`). PowerShell cannot execute this script — it silently skips it and exits with code 0 (success), meaning there is no error message, no warning, nothing. The variable is not written.

The same issue applies to some npm postinstall scripts in FHEVM packages that use Unix shell syntax.

### Fix

Always run Hardhat CLI commands and npm scripts in **Git Bash** or **WSL** on Windows:

```bash
# In Git Bash — CORRECT
npx hardhat vars set MNEMONIC
npx hardhat vars set INFURA_API_KEY
npx hardhat vars set ETHERSCAN_API_KEY
```

Verify variables are actually stored:

```bash
npx hardhat vars list
# Expected output:
# MNEMONIC
# INFURA_API_KEY
```

If `npx hardhat vars list` returns an empty list after setting variables, you ran the commands outside Git Bash. Switch to Git Bash and repeat.

### Rule

On Windows, all Hardhat CLI commands (`npx hardhat vars set`, `npx hardhat test`, `npx hardhat deploy`, `npm install`) must be run in **Git Bash** or **WSL**. Never use PowerShell or the VS Code integrated terminal (which defaults to PowerShell on Windows) for FHEVM development commands.

---

## AP-13 — Mismatched `@fhevm/solidity`, `@fhevm/hardhat-plugin`, and `@zama-fhe/relayer-sdk` versions

**Category:** Package versioning  
**Severity:** High — silent decryption failure or runtime errors

### What happened

Developer installs packages individually without checking version compatibility:

```bash
npm install @fhevm/solidity@latest
npm install @fhevm/hardhat-plugin@latest
npm install @zama-fhe/relayer-sdk@latest
```

Or upgrades one package while leaving others pinned to an older version. Tests run but produce strange results:

```
TypeError: Cannot read properties of undefined (reading 'encrypt')
# or
Error: FhevmInstance is undefined
# or
AssertionError: expected 0n to equal 42n   ← decryption silently returns 0
```

### Why it happens

The three FHEVM packages share internal data structures for ciphertext handles, proofs, and instance configuration. When the plugin and SDK are from different minor series, they use different handle formats or proof encoding schemes that are incompatible. Handles produced by one version cannot be correctly read or decrypted by another. The failure manifests as silent wrong values (returns `0n` instead of the expected value) or runtime errors during decryption.

Example of a broken combination:
- `@fhevm/solidity: 0.11.1`
- `@fhevm/hardhat-plugin: 0.3.x` ← old series
- `@zama-fhe/relayer-sdk: 0.3.x` ← old series

The Solidity library is `^0.11` but the plugin is `^0.3` — they are not compatible.

### Fix

Always install all three packages from the same compatible series. The verified working combination is:

```json
{
  "dependencies": {
    "@fhevm/solidity": "^0.11.1",
    "@fhevm/mock-utils": "^0.4.2"
  },
  "devDependencies": {
    "@fhevm/hardhat-plugin": "^0.4.2",
    "@zama-fhe/relayer-sdk": "^0.4.1"
  }
}
```

To diagnose a version mismatch:

```bash
npm ls @fhevm/solidity @fhevm/hardhat-plugin @fhevm/mock-utils @zama-fhe/relayer-sdk
```

If any package appears twice in the tree (once at the declared version and once as a transitive dependency at a different version), a conflict exists. Add the conflicting package to `overrides` in `package.json`:

```json
"overrides": {
  "@fhevm/mock-utils": "^0.4.2"
}
```

Then run `npm install` again (in Git Bash on Windows).

### Rule

`@fhevm/solidity`, `@fhevm/hardhat-plugin`, `@fhevm/mock-utils`, and `@zama-fhe/relayer-sdk` must all be from the same compatible version series. Never mix `^0.11` Solidity with `^0.3` plugin. When upgrading, upgrade all four packages together and run the full test suite before committing.

---

## Quick Reference — Antipatterns at a Glance

| # | Antipattern | Failure Mode | Severity |
|---|---|---|---|
| AP-01 | Missing `ZamaEthereumConfig` | FHE no-ops silently on Sepolia | Fatal |
| AP-02 | Missing `FHE.allowThis` | Next tx on the handle reverts | Fatal |
| AP-03 | Cross-contract ACL gap | Downstream calls revert inside callee | Fatal |
| AP-04 | `if (ebool)` branching | Does not compile or produces garbage | Fatal |
| AP-05 | Skipping `FHE.fromExternal` | Ciphertext replay attack surface | Critical |
| AP-06 | Unchecked FHE overflow | Silent wrong computation | High |
| AP-07 | Encrypted divisor in `FHE.div` | Runtime revert | Fatal |
| AP-08 | Asserting on raw handles in tests | Bugs invisible in test suite | High |
| AP-09 | `euint256` by default + HCU depth | HCU limit (global 20M / depth 5M) hit; transactions fail | Medium |
| AP-10 | Operating on uninitialized state | Semantically wrong silent computation | High |
| AP-11 | `allowTransient` for persistent access | Future-tx ACL revert | Medium |
| AP-12 | `hardhat vars set` in PowerShell (Windows) | Variables never stored; silent failure | High |
| AP-13 | Mismatched FHEVM package versions | Silent decryption failure or runtime errors | High |

---

## Sepolia Revert Debugging Runbook

When a transaction passes locally (Hardhat mock chain) but reverts on Sepolia, walk this checklist top-to-bottom. Each step rules out one entire class of failure. Stop at the first step that matches; it is almost certainly the cause.

### Step 1 — Did the contract inherit `ZamaEthereumConfig`?

```bash
rg "is .*ZamaEthereumConfig|is ZamaEthereumConfig" packages/hardhat/contracts/
```

The mock chain wires up coprocessor addresses for you in tests. Sepolia does not. **Without `ZamaEthereumConfig`, every FHE op silently no-ops and decryption returns 0 — the tx will not revert at this step but values will all be zero downstream.** This is AP-01.

### Step 2 — Is every state-mutating FHE op followed by `FHE.allowThis`?

```bash
rg -nU "(_\w+)\s*=\s*FHE\.(add|sub|mul|select|div|fromExternal|asEuint|asEbool)" packages/hardhat/contracts/
```

For each match, inspect the next 3-5 lines for an `FHE.allowThis(...)` and `FHE.allow(..., recipient)` call covering the freshly mutated handle. If the next transaction reverts on `FHE.add` / `FHE.select` / etc with the prior handle, this is the cause. AP-02.

### Step 3 — For cross-contract calls, does the calling contract grant access to the callee?

If contract A passes a handle to contract B's function, A must have called `FHE.allow(handle, address(B))` (persistent) or `FHE.allowTransient(handle, address(B))` (single-tx). A failure here typically reverts inside B's first FHE op on the imported handle, with a generic "ACL: not authorized" error from the coprocessor verifier. AP-03 + AP-11.

### Step 4 — Is the encrypted state actually initialized for this caller?

```solidity
require(FHE.isInitialized(_state[msg.sender]), "state not initialized");
```

`bytes32(0)` operates as an encrypted zero. If a function depends on a previously-computed value, gate it with `FHE.isInitialized`. Otherwise the contract proceeds with garbage and the bug is downstream. AP-10.

### Step 5 — Are package versions consistent?

```bash
npm ls @fhevm/solidity @fhevm/hardhat-plugin @fhevm/mock-utils @zama-fhe/relayer-sdk
```

All four must be from the same compatible series (`^0.11`/`^0.4`/`^0.4`/`^0.4` for the current Sepolia + Mainnet release). Mixing `^0.11` Solidity with an older plugin causes silent decryption failures. AP-13.

### Step 6 — Is `gatewayChainId` correct in the frontend?

For Sepolia, `gatewayChainId` is **`10901`**. (Older docs/tutorials sometimes show `55815` — wrong.) When wrong, `createInstance` succeeds but `userDecrypt` and `publicDecrypt` time out or return errors that look like network problems.

### Step 7 — Is `network` supplied to `createInstance`?

```typescript
const instance = await createInstance({ ...SepoliaConfig, network: window.ethereum }); // ← required
```

`createInstance(SepoliaConfig)` (no spread, no network) throws. The error message is generic — easy to misread as a wallet issue.

### Step 8 — HCU limits

If the revert message mentions "HCU" or the tx burns its gas budget without a clear revert reason on a function with many FHE ops, you've hit a limit. **Two limits exist**:

- Global per-tx: 20,000,000 HCU (total complexity)
- Sequential depth per-tx: 5,000,000 HCU (longest dependency chain)

The depth limit is the more common culprit on `FHE.select` chains and `FHE.add` running totals. See AP-09 for refactoring strategies.

### Step 9 — Order of `publicDecrypt` handles vs `abi.encode` order

If `FHE.checkSignatures` reverts, the most common cause is that the off-chain `instance.publicDecrypt([h1, h2])` handle order does not match the on-chain `abi.encode(value1, value2)` argument order. The proof is bound to the order. Fix: pin the order in code on both sides.

### Step 10 — Replay protection on `checkSignatures`

If post-reveal logic (refunds, payouts) is firing more than once, the cause is a missing `_isFinalized` guard around `FHE.checkSignatures`. The function alone does not prevent replay — your contract must.

### Decision Tree (one-liner)

```
revert on Sepolia
  ↓
AP-01? (config) → AP-02? (allowThis) → AP-03/AP-11? (cross-contract ACL)
  ↓
AP-10? (uninitialized) → AP-13? (versions) → frontend (gatewayChainId / network)
  ↓
AP-09? (HCU limits) → publicDecrypt order? → replay guard?
```

If you reach the bottom of this list and the tx still fails, capture the full revert reason with `await tx.wait().catch(e => console.error(e))` and grep the Zama community forum (https://community.zama.ai/c/fhevm/15) — a real edge case at this point.

---

*Maintained by the fhevm-agent-skill team.*  
*Validated against Zama Protocol `@fhevm/solidity ^0.11`, `@fhevm/hardhat-plugin ^0.4`, `@zama-fhe/relayer-sdk ^0.4`, Sepolia + Mainnet — May 2026.*