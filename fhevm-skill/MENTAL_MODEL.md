# FHEVM Mental Model

> This document exists for one reason: AI agents hallucinate FHEVM code because they
> think in standard Solidity and apply FHE syntax on top. That produces code that
> compiles, deploys, and fails silently at the worst possible moment — usually on Sepolia,
> usually in production, usually in a function that handles money.
>
> Read this before reading anything else. The mental model corrections here are not
> additive knowledge. They are **replacements** for wrong intuitions that are burned in
> from years of standard Solidity. Each section names the wrong model, explains why it
> breaks, and installs the correct one.

---

## Model 1 — What a `euint64` Actually Is

### The Wrong Model

> "A `euint64` is an encrypted 64-bit integer. When I write `FHE.add(a, b)`,
> the contract adds two encrypted numbers and gives me back an encrypted result."

### Why It Breaks

If this were true, the contract would need access to the plaintext values to compute with them — which would defeat the entire purpose of encryption. No computation happens on-chain at all. The contract has no idea what the numbers are.

### The Correct Model

A `euint64` is a **`bytes32` pointer**. It is a 32-byte handle that points to an encrypted value stored by a network of off-chain coprocessors. The contract never holds the actual ciphertext data. It holds a reference to it.

When you write `FHE.add(a, b)`, the contract does three things:

1. Derives a new deterministic `bytes32` handle representing the result of the addition.
2. Emits an event: "coprocessors, please compute `add(handle_a, handle_b)` and store the result under `handle_result`."
3. Returns `handle_result` immediately — before any computation has occurred.

The actual FHE computation happens asynchronously, off-chain, by a decentralized network of coprocessors running the TFHE-rs library. By the time the transaction is mined, the coprocessors have already processed the event and stored the resulting ciphertext.

```
Your contract (on-chain)
    │
    ├── euint64 result = FHE.add(a, b);
    │   // result = bytes32(0xabc...def)  ← a pointer, not a value
    │   // FHEVMExecutor emits: "compute add(0x111, 0x222) → 0xabc"
    │
    └── Coprocessors (off-chain)
            ├── Receive event
            ├── Fetch ciphertexts for 0x111 and 0x222
            ├── Execute TFHE.add() on the actual ciphertexts
            └── Store result ciphertext under handle 0xabc
```

### Consequences

- **You cannot branch on a `euint64`.** It is a pointer. Pointers are not numbers. You cannot compare two pointers and conclude anything about the values they represent.
- **Two contracts can hold the same `bytes32` handle** and both operate on the same underlying ciphertext — but only if both have been granted ACL permission.
- **`FHE.add(a, b)` always succeeds immediately**, regardless of whether the coprocessors have processed previous operations. Operations chain symbolically without waiting.
- **An uninitialized `euint64` is `bytes32(0)`.** The coprocessor treats it as an encrypted zero. `FHE.isInitialized` returns `false`. Operating on it produces silently wrong results.

---

## Model 2 — What "Decryption" Means

### The Wrong Model

> "To get the plaintext value of a `euint64`, I call something like `FHE.decrypt(handle)`
> inside my contract and use the result."

### Why It Breaks

There is no `FHE.decrypt()` in on-chain Solidity. If on-chain decryption existed, the decrypted value would be visible in the transaction trace and on every node in the network. That would completely eliminate privacy. The entire point of FHEVM is that plaintext never appears on-chain.

### The Correct Model

Decryption is always **off-chain** and always **permissioned**. There are two flows:

---

#### Flow A — User Decryption (private, authorized)

A specific address decrypts a ciphertext they have been granted access to. The contract never sees the plaintext.

```
1. Contract calls FHE.allow(handle, userAddress)
   → ACL records: userAddress has permission for handle

2. User runs the Relayer SDK userDecrypt flow (Sepolia / production):
      keypair = instance.generateKeypair()
      eip712  = instance.createEIP712(keypair.publicKey, [contractAddress], start, duration)
      sig     = signer.signTypedData(eip712.domain, eip712.types, eip712.message)
      result  = instance.userDecrypt([{handle, contractAddress}], keypair.privateKey,
                                     keypair.publicKey, sig.replace("0x", ""),
                                     [contractAddress], signer.address, start, duration)
   → Relayer verifies the EIP-712 signature and the on-chain ACL
   → Gateway verifies: does userAddress have permission for handle?
   → If yes, forwards to KMS
   → KMS nodes run threshold decryption (no single node holds the full key)
   → KMS re-encrypts the result under keypair.publicKey
   → SDK decrypts locally with keypair.privateKey
   → Plaintext returned only to this client; contract never sees it
```

```typescript
// In Hardhat tests (mock plugin — NOT the production SDK):
import { fhevm } from "hardhat";
import { FhevmType } from "@fhevm/hardhat-plugin";

const decrypted = await fhevm.userDecryptEuint(
    FhevmType.euint64,
    handle,           // the bytes32 pointer from the contract
    contractAddress,  // the contract that stored it
    signer            // must match the address in FHE.allow(handle, signer.address)
);
// decrypted is a BigInt — the plaintext value
```

> The Hardhat plugin (`fhevm.userDecryptEuint`) abstracts the keypair + EIP-712 step
> for testing speed. The production Relayer SDK does NOT have this shorthand —
> you must run the full 6-step flow above. See [`FRONTEND.md`](./FRONTEND.md) for the
> production code and a `useUserDecrypt` React hook that caches the signature.
```

---

#### Flow B — Public Decryption (reveal to everyone, three-step async)

A contract marks a result for public reveal (e.g., auction winner, vote tally). Anyone can then decrypt it and submit proof back on-chain.

```
Step 1 (on-chain): Contract calls FHE.makePubliclyDecryptable(handle)
                   → ACL marks handle as publicly decryptable

Step 2 (off-chain): Any client calls instance.publicDecrypt([handle])
                    → Gateway coordinates KMS decryption
                    → Returns { clearValues, decryptionProof }

Step 3 (on-chain): Client submits cleartext + proof to contract
                   Contract calls FHE.checkSignatures(handles, clearValues, proof)
                   → Verifies the proof is authentic
                   → Business logic proceeds with the now-verified plaintext
```

```solidity
// Step 1
function finalizeAuction() external onlyAfterEnd {
    FHE.makePubliclyDecryptable(_highestBid);
    FHE.makePubliclyDecryptable(_winner);
}

// Step 3 — anyone submits after off-chain decryption
function revealWinner(
    uint64 clearBid,
    address clearWinner,
    bytes calldata decryptionProof
) external {
    bytes32[] memory handles = new bytes32[](2);
    handles[0] = FHE.toBytes32(_highestBid);
    handles[1] = FHE.toBytes32(_winner);
    FHE.checkSignatures(handles, abi.encode(clearBid, clearWinner), decryptionProof);
    // now safe to use clearBid and clearWinner in business logic
}
```

### Consequences

- **No contract function returns a decrypted value in the same transaction it was computed.** If your design requires this, it is not implementable in FHEVM without a public decryption round-trip.
- **Moving from encrypted logic to plaintext logic is always async.** Design state machines that can pause, wait for decryption, and resume.
- **The KMS uses threshold MPC.** No single node holds the complete decryption key. Decryption requires quorum. This means it cannot be corrupted by a single party — but it also means it is not instantaneous.

---

## Model 3 — What the ACL Is and Why It Exists

### The Wrong Model

> "ACL calls are extra boilerplate. Once I store a ciphertext handle in my contract's state,
> the contract owns it and can use it whenever it wants."

### Why It Breaks

This is the most common source of production bugs in FHEVM. The contract does not automatically own its stored handles. Ownership must be explicitly granted with `FHE.allowThis`. Without it, the next transaction that touches the handle will revert — not because the data is gone, but because the contract has no ACL permission to operate on the handle it stored in its own state.

### The Correct Model

The ACL is a **global permission registry** — a smart contract deployed on each host chain that records exactly who is allowed to do what with each ciphertext handle.

There are three distinct parties that may need permission to a given handle:

| Party | Permission Call | Why |
|---|---|---|
| The contract itself | `FHE.allowThis(handle)` | To reuse the handle in any future transaction |
| A specific user | `FHE.allow(handle, userAddress)` | So that user can decrypt the value via the Relayer SDK |
| Another contract | `FHE.allow(handle, address(otherContract))` | So that contract can compute on the handle in future txs |
| Another contract (same tx only) | `FHE.allowTransient(handle, address(otherContract))` | For within-transaction pipelines; cleared after tx ends |

The coprocessors maintain a replica of the ACL. Before executing any FHE operation, they check the ACL to verify the calling contract has permission for every handle involved. If not, the operation is rejected.

**Every `FHE.allow*` call emits an event.** The coprocessors monitor these events and update their ACL replica accordingly. The ACL is not just an on-chain record — it is the authorization signal for the off-chain compute layer.

### The Standard ACL Pattern

Every FHE write to state requires at minimum two ACL calls. No exceptions.

```solidity
// The invariant: after every FHE write to state, call both
function deposit(externalEuint64 encryptedAmount, bytes calldata inputProof) external {
    euint64 amount = FHE.fromExternal(encryptedAmount, inputProof);

    _balances[msg.sender] = FHE.add(_balances[msg.sender], amount);

    FHE.allowThis(_balances[msg.sender]);        // contract can use this handle next tx
    FHE.allow(_balances[msg.sender], msg.sender); // user can decrypt their own balance
}
```

The method-chaining syntax is equivalent and preferred for readability:

```solidity
_balances[msg.sender]
    .allowThis()
    .allow(msg.sender);
```

### Consequences

- **ACL calls must happen in the same transaction as the FHE operation.** You cannot retroactively grant permission after the fact in a separate transaction and expect past handles to become accessible. Grant permissions immediately, before the function returns.
- **`FHE.allowThis` is not optional "best practice."** It is required for the contract to function across multiple transactions. Omitting it is a fatal bug.
- **Cross-contract authorization is directional.** Contract A storing a handle and calling `FHE.allow(handle, address(contractB))` grants B permission to operate on that handle. B does not automatically gain permission just because A calls it.

---

## Model 4 — What Happens When You Call an FHE Operation

### The Wrong Model

> "When `FHE.add(a, b)` executes, the EVM computes the addition on the encrypted values
> and returns the encrypted result, like a precompile."

### Why It Breaks

The EVM performs no FHE computation. It cannot — FHE operations are computationally intensive and would require special hardware. A single FHE multiplication on 64-bit values would take orders of magnitude longer than any existing EVM operation budget allows.

### The Correct Model: Symbolic Execution

When `FHE.add(a, b)` executes, the following happens **on-chain**:

1. The `FHE` library calls into the `FHEVMExecutor` contract.
2. `FHEVMExecutor` derives a new deterministic handle for the result: `handle_result = keccak(op, handle_a, handle_b, ...)`.
3. `FHEVMExecutor` emits a structured event: `ComputeAdd(handle_a, handle_b, handle_result)`.
4. `handle_result` is returned to your contract immediately.
5. Your contract stores `handle_result` in state, emits ACL events, and the transaction ends.

Then, **off-chain**:

6. Coprocessors monitoring the host chain pick up the `ComputeAdd` event.
7. Each coprocessor fetches the actual ciphertexts for `handle_a` and `handle_b` from its local store.
8. Each coprocessor executes the actual TFHE-rs addition on the real ciphertext data.
9. The resulting ciphertext is stored under `handle_result`.
10. Coprocessors commit a digest of the result to the Gateway for consensus verification.

By the time the next transaction runs, the result ciphertext is ready. The chain of operations appears synchronous from the contract's perspective, but the actual FHE compute is asynchronous and parallel.

```
Transaction N                     Coprocessors (off-chain, parallel)
──────────────────────────────    ──────────────────────────────────
FHE.add(a, b) → handle_c   ───►  Process add event
FHE.mul(c, d) → handle_e   ───►  Process mul event (can run in parallel with add)
FHE.gt(e, f)  → handle_g   ───►  Process gt event (waits for mul result)
store(handle_g)
ACL: allowThis(handle_g)
ACL: allow(handle_g, lender)
                                  Results stored; ready for next tx
Transaction N+1
──────────────────────────────
read handle_g → valid ciphertext ✓
```

### Consequences

- **HCU (Homomorphic Complexity Units) is the on-chain metering system** for FHE operations. It does not measure actual compute time — it measures the symbolic complexity emitted per transaction, preventing DoS attacks by rate-limiting how many symbolic operation events a single transaction can emit. If your transaction hits the HCU limit (20,000,000 per tx), it reverts. Split complex logic across multiple transactions.
- **FHE operations always return valid handles**, even if the inputs are uninitialized. The coprocessor will compute on whatever ciphertext data exists under those handles, including zero-value defaults. This is why initialization guards matter.
- **You can chain FHE operations freely** within a single transaction — `FHE.add(FHE.mul(a, b), c)` is valid. Each step derives a new handle. The coprocessors process the chain in dependency order.

---

## Model 5 — How Encrypted Branching Works

### The Wrong Model

> "I compare two encrypted values, get an `ebool`, and use it in an `if` statement to
> choose which branch to execute."

### Why It Breaks

An `ebool` is a `bytes32` pointer, exactly like `euint64`. Its value — whether the encrypted condition is true or false — is known only to the coprocessors and only after decryption. The on-chain contract has no idea which way the comparison went. Solidity's `if` requires a plaintext `bool`. An `ebool` is not a `bool`. The compiler will reject the direct case; a forced cast produces garbage.

### The Correct Model

FHEVM branching **always evaluates both paths**. The contract computes both the "true" outcome and the "false" outcome in the encrypted domain, then uses `FHE.select` to return one of them based on the encrypted condition — without ever revealing which branch was taken.

```solidity
// Standard Solidity — reveals the comparison result
if (score >= minScore) {
    result = approved;
} else {
    result = rejected;
}

// FHEVM equivalent — hides the comparison result
ebool isEligible = FHE.ge(score, minScore);
euint64 result = FHE.select(isEligible, approved, rejected);
// Both `approved` and `rejected` were computed.
// `result` holds one of them — but no one on-chain knows which.
```

`FHE.select(condition, ifTrue, ifFalse)` is the encrypted ternary operator. It takes an encrypted boolean and two encrypted values of the same type, and returns an encrypted value corresponding to the appropriate branch — all in the encrypted domain.

### What This Means for Architecture

**Every conditional must be restructured into `FHE.select`.** This has implications beyond syntax:

**You must compute both branches unconditionally.** If one branch is expensive (many FHE ops), that cost is paid regardless of the condition. There is no short-circuit evaluation in the encrypted domain.

**Nested conditionals multiply.** Three nested `if/else` in standard Solidity become three levels of `FHE.select`, each computing both paths. Design your encrypted logic to minimize branching depth.

**Moving from encrypted to plaintext logic requires async decryption.** If your control flow needs to actually fork — execute genuinely different code paths based on an encrypted condition — you must use public decryption (Flow B above), which requires a full async round-trip. There is no way to branch on an encrypted condition within a single transaction.

```
Encrypted domain (synchronous, within one tx)
    ├── FHE.select → choose between two encrypted values
    └── All results remain encrypted

Plaintext domain (async, requires multiple txs)
    ├── tx N:   FHE.makePubliclyDecryptable(handle)
    ├── off-chain: client calls publicDecrypt([handle])
    └── tx N+1: FHE.checkSignatures(...) → now use cleartext in if/else
```

---

## Model 6 — What `FHE.fromExternal` Is Actually Doing

### The Wrong Model

> "`externalEuint64` is just a different name for `euint64`. `FHE.fromExternal` is a
> type cast."

### Why It Breaks

`externalEuint64` is a user-submitted ciphertext accompanied by a **zero-knowledge proof of plaintext knowledge (ZKPoK)**. Without the proof, there is no guarantee the caller legitimately encrypted the value they claim — they could be replaying a ciphertext they observed from another transaction, submitting a handle they found on-chain, or attempting to forge an input.

### The Correct Model

When a user encrypts a value client-side using the Relayer SDK, the SDK does two things:

1. Encrypts the value under the FHEVM public key, producing a ciphertext.
2. Generates a ZKPoK: a zero-knowledge proof that the user knows the plaintext behind the ciphertext, without revealing what that plaintext is.

Both the ciphertext and the proof are submitted to the contract:

```solidity
function createLoanRequest(
    externalEuint64 encryptedAmount,  // the ciphertext
    bytes calldata inputProof,        // the ZKPoK
    uint256 plainAmount
) external {
    // FHE.fromExternal:
    //   1. Calls FHEVMExecutor.verifyInput(encryptedAmount, inputProof)
    //   2. Verifies the ZKPoK — confirms caller knows the plaintext
    //   3. Validates the ciphertext is well-formed for FHEVM
    //   4. Returns a trusted euint64 handle
    //   If any step fails → transaction reverts
    euint64 amount = FHE.fromExternal(encryptedAmount, inputProof);

    _requests[msg.sender].amount = amount;
    FHE.allowThis(_requests[msg.sender].amount);
    FHE.allow(_requests[msg.sender].amount, msg.sender);
}
```

Without `FHE.fromExternal`, the contract has no way to verify the ciphertext is legitimate. An attacker could reuse any `bytes32` handle they observed on-chain — including handles belonging to other users — and pass it as their own encrypted input.

### Consequences

- **Every external encrypted input must use `externalEuintXX` as the parameter type**, never `euintXX`.
- **Always pair with `bytes calldata inputProof`** as a co-parameter.
- **Always call `FHE.fromExternal(input, proof)` as the first operation** on that input before any FHE computation.
- **Additionally, call `FHE.isSenderAllowed(handle)`** before operating on handles passed between contracts, to verify the calling contract has ACL permission for that handle.

---

## Model 7 — The Hardhat Mock vs. Sepolia Reality

### The Wrong Model

> "My tests pass on Hardhat. The contract is correct."

### Why It Breaks

The Hardhat mock coprocessor does not enforce all ACL checks with the same strictness as the Sepolia coprocessors. Missing `FHE.allowThis` calls, incorrect cross-contract ACL authorization, and some edge cases with uninitialized handles may pass silently in mock mode and fail on Sepolia.

This is not a bug in the mock — it is a deliberate tradeoff for development speed. The mock simulates FHE semantics for correctness testing. The Sepolia coprocessors enforce the full production security model.

### The Correct Model

There are three distinct environments with different trust levels:

| Environment | Encryption | ACL Enforcement | Use For |
|---|---|---|---|
| `npx hardhat test` (in-memory) | Mock — instant | Partial | Logic correctness, iteration speed |
| `npx hardhat node` + localhost | Mock — instant | Partial | Frontend integration, persistent state |
| Sepolia testnet | Real FHE | Full production | Final validation before mainnet |

**Bugs that appear only on Sepolia and not in Hardhat** are almost always ACL gaps: missing `FHE.allowThis`, missing cross-contract `FHE.allow`, or `FHE.allowTransient` used where `FHE.allow` was needed.

The diagnostic pattern: if a transaction succeeds in Hardhat and reverts on Sepolia with no other differences, suspect an ACL gap. Walk the full ACL chain: every handle that is read in the failing transaction must have an `FHE.allow` or `FHE.allowThis` call in a previous transaction that granted the calling contract permission.

### Test discipline that closes the gap

Write at least one end-to-end test that exercises the full multi-transaction flow:

```typescript
// tx 1: borrower computes score → FHE.allowThis(score) + FHE.allow(score, borrower)
await marketplace.connect(borrower).computeCreditScore();

// tx 2: borrower creates loan request — reads the score computed in tx 1
await marketplace.connect(borrower).createLoanRequest(encryptedAmount, inputProof, plainAmount);

// tx 3: lender creates offer
await marketplace.connect(lender).createLenderOffer(encryptedMinScore, encryptedMaxAmount, inputProof);

// tx 4: check match — reads score from tx 1, compares with offer from tx 3
await marketplace.connect(anyone).checkLoanMatch(loanId, offerId);

// tx 5: lender funds — reads the match result from tx 4
await marketplace.connect(lender).fundLoan(loanId, offerId);

// Decrypt and assert after every encrypted write
const scoreHandle = await marketplace.getScore(borrower.address);
const score = await fhevm.userDecryptEuint(FhevmType.euint64, scoreHandle, marketplaceAddress, borrower);
expect(score).to.be.gte(300n).and.lte(850n);
```

If this five-transaction sequence passes in Hardhat, it will almost certainly pass on Sepolia. ACL gaps are revealed by cross-transaction handle access, which multi-tx tests exercise.

---

## The Seven Corrections at a Glance

| Wrong Model | Correct Model |
|---|---|
| `euint64` is an encrypted integer | `euint64` is a `bytes32` pointer to an off-chain ciphertext |
| `FHE.decrypt()` exists on-chain | Decryption is always off-chain; two async flows exist |
| The contract owns its stored handles automatically | Permission must be explicitly granted with `FHE.allowThis` |
| FHE operations compute on-chain like precompiles | Symbolic execution: on-chain emits events; coprocessors compute off-chain |
| `ebool` works in `if` statements | `ebool` is a pointer; use `FHE.select` for all encrypted branching |
| `externalEuint64` is a type alias for `euint64` | It carries a ZKPoK proof; `FHE.fromExternal` validates it |
| Passing Hardhat tests means the contract is correct | Hardhat mocks partial ACL enforcement; Sepolia enforces the full model |

---

*This document should be re-read at the start of every new FHEVM contract. The wrong models are sticky. The correct ones require active reinforcement.*

*Maintained by the Privance engineering team.*  
*Validated against Zama Protocol v0.11, Sepolia testnet — April 2026.*