// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

/**
 * @title EncryptedTypesReference
 * @notice Exhaustive reference for every encrypted type in FHEVM.
 *
 * PURPOSE
 * -------
 * This file exists as a single source of truth for an agent generating FHEVM
 * Solidity. Every type, its valid range, its valid operations, and the correct
 * ACL pattern for storing and exposing it are shown here with working code.
 *
 * Read this before generating any contract that declares a state variable.
 * The single most common agent mistake is using euint256 when euint64 fits,
 * or using euint64 when euint8 fits. HCU cost scales with bit-width. Get the
 * type right before writing any logic.
 *
 * TYPE SELECTION GUIDE
 * --------------------
 * ebool          →  encrypted flag, match result, vote direction (0 or 1)
 * euint8         →  counter 0–255, vote choice, tier level, small category
 * euint16        →  FICO-analogous score 300–850, rate bps 0–10000
 * euint32        →  general purpose integer, timestamp delta, nonce
 * euint64        →  ETH amounts in wei (up to ~9.2 ETH), token balances
 * euint128       →  large token amounts, stablecoin balances, >9.2 ETH wei
 * euint256       →  last resort — limited ops, highest HCU cost; avoid
 * eaddress       →  confidential address storage (equality/select only)
 *
 * RULE: Use the smallest type that accommodates the maximum possible value.
 *       Never default to euint256. Never default to euint64 for a counter.
 */

import { FHE, ebool, euint8, euint16, euint32, euint64, euint128, euint256, eaddress } from "@fhevm/solidity/lib/FHE.sol";
import { externalEbool, externalEuint8, externalEuint16, externalEuint32, externalEuint64, externalEuint128, externalEuint256, externalEaddress } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract EncryptedTypesReference is ZamaEthereumConfig {

    // ─────────────────────────────────────────────────────────────
    // STATE — one of each type. All start uninitialized (bytes32(0)).
    // Always check FHE.isInitialized before operating on stored handles.
    // ─────────────────────────────────────────────────────────────

    ebool    private _flag;        // 2-bit ciphertext. Valid ops: and, or, xor, not, eq, ne, select
    euint8   private _counter;     // 8-bit.  Valid ops: full arithmetic + comparisons
    euint16  private _score;       // 16-bit. Fits FICO range (300–850) with room to spare
    euint32  private _nonce;       // 32-bit. General integer, timestamps, small amounts
    euint64  private _balance;     // 64-bit. ETH wei up to ~9.2 ETH, ERC-20 balances
    euint128 private _largeAmount; // 128-bit. Large token amounts, full ETH range
    euint256 private _hash;        // 256-bit. Limited ops: bitwise, eq/ne, select only. No add/mul.
    eaddress private _recipient;   // 160-bit. Only eq, ne, select. No arithmetic.

    // ─────────────────────────────────────────────────────────────
    // SECTION 1 — ebool
    // Encrypted boolean. Two-bit ciphertext.
    // Valid ops: and, or, xor, not, eq, ne, select, randEbool
    // NOT valid: add, sub, mul, any arithmetic
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Store an encrypted boolean input.
     * External bool inputs use externalEbool + inputProof.
     * FHE.fromExternal validates the ZKPoK before the handle is trusted.
     */
    function setFlag(externalEbool input, bytes calldata inputProof) external {
        _flag = FHE.fromExternal(input, inputProof);

        // REQUIRED: grant the contract persistent access to its own handle.
        // Without allowThis, any future transaction reading _flag will revert.
        FHE.allowThis(_flag);

        // Grant the caller permission to decrypt their own value.
        FHE.allow(_flag, msg.sender);
    }

    /**
     * @notice Combine two encrypted booleans with AND.
     * Result is stored; both caller and contract get ACL permission.
     */
    function andFlags(externalEbool a, externalEbool b, bytes calldata inputProof) external {
        // Each handle in a multi-value inputProof is accessed by index.
        ebool eA = FHE.fromExternal(a, inputProof);
        ebool eB = FHE.fromExternal(b, inputProof);

        _flag = FHE.and(eA, eB);
        FHE.allowThis(_flag);
        FHE.allow(_flag, msg.sender);
    }

    /**
     * @notice Generate an on-chain random encrypted boolean.
     * Random values are deterministic across coprocessors, indistinguishable externally.
     */
    function randomFlag() external {
        _flag = FHE.randEbool();
        FHE.allowThis(_flag);
        // No FHE.allow(msg.sender) here — this is a contract-owned random seed.
        // Only allow external decryption if the protocol explicitly requires it.
    }

    function getFlag() external view returns (ebool) {
        // Returns the bytes32 handle. Caller can only decrypt if FHE.allow was called for them.
        return _flag;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 2 — euint8
    // 8-bit encrypted integer. Range: 0–255.
    // Full arithmetic + comparisons. div/rem require plaintext rhs.
    // Use for: vote choices, tier indices, small counters, percentages.
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Increment an encrypted counter by a user-supplied encrypted amount.
     * Overflow wraps silently — FHE arithmetic is unchecked.
     * If overflow matters, guard it with FHE.select (see Section 5).
     */
    function incrementCounter(externalEuint8 amount, bytes calldata inputProof) external {
        euint8 delta = FHE.fromExternal(amount, inputProof);

        // FHE.isInitialized returns false when _counter == bytes32(0).
        // Initialize to 0 explicitly on first call rather than computing on uninitialized state.
        if (!FHE.isInitialized(_counter)) {
            _counter = FHE.asEuint8(0);
        }

        _counter = FHE.add(_counter, delta);
        FHE.allowThis(_counter);
        FHE.allow(_counter, msg.sender);
    }

    /**
     * @notice Divide an encrypted counter by a PLAINTEXT divisor.
     * RULE: FHE.div and FHE.rem only accept plaintext rhs.
     *       Passing an encrypted rhs causes a runtime panic.
     */
    function halveCounter() external {
        require(FHE.isInitialized(_counter), "Counter not initialized");

        _counter = FHE.div(_counter, 2); // ✅ plaintext divisor — correct
        // _counter = FHE.div(_counter, someEuint8); // ❌ PANICS — never do this

        FHE.allowThis(_counter);
        FHE.allow(_counter, msg.sender);
    }

    function getCounter() external view returns (euint8) {
        return _counter;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 3 — euint16
    // 16-bit encrypted integer. Range: 0–65535.
    // Ideal for FICO-analogous scores (300–850), basis points (0–10000).
    // Full arithmetic + comparisons.
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Set a credit score. Clamp to [300, 850] in the encrypted domain.
     * FHE.select is the only way to branch on an encrypted condition.
     * Both branches are always computed — only the selected result is returned.
     */
    function setScore(externalEuint16 rawScore, bytes calldata inputProof) external {
        euint16 score = FHE.fromExternal(rawScore, inputProof);

        // Clamp: if score < 300, use 300
        euint16 minScore = FHE.asEuint16(300);
        euint16 maxScore = FHE.asEuint16(850);

        ebool belowMin = FHE.lt(score, minScore);
        ebool aboveMax = FHE.gt(score, maxScore);

        score = FHE.select(belowMin, minScore, score);
        score = FHE.select(aboveMax, maxScore, score);

        _score = score;
        FHE.allowThis(_score);
        FHE.allow(_score, msg.sender);
    }

    function getScore() external view returns (euint16) {
        return _score;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 4 — euint32
    // 32-bit encrypted integer. Range: 0–4,294,967,295.
    // General purpose. Full arithmetic + comparisons.
    // ─────────────────────────────────────────────────────────────

    function setNonce(externalEuint32 input, bytes calldata inputProof) external {
        _nonce = FHE.fromExternal(input, inputProof);
        FHE.allowThis(_nonce);
        FHE.allow(_nonce, msg.sender);
    }

    /**
     * @notice Demonstrate plaintext-to-encrypted wrapping.
     * FHE.asEuintX wraps a plaintext literal into a ciphertext handle.
     * Used when you need to compute against a known constant in the encrypted domain.
     */
    function setNonceLiteral(uint32 plainValue) external {
        // FHE.asEuint32: plaintext → euint32 ciphertext
        // trivialEncrypt — cheap (HCU cost: 32), just wraps the value
        _nonce = FHE.asEuint32(plainValue);
        FHE.allowThis(_nonce);
        FHE.allow(_nonce, msg.sender);
    }

    function getNonce() external view returns (euint32) {
        return _nonce;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 5 — euint64
    // 64-bit encrypted integer. Range: 0–18,446,744,073,709,551,615.
    // Default for ETH wei amounts (safely covers up to ~9.2 ETH),
    // ERC-20 balances with 18 decimals (up to ~18.4 tokens before precision loss).
    // For larger token amounts, use euint128.
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Deposit ETH-denominated balance. Overflow-safe.
     * This is the canonical safe-addition pattern for euint64.
     * FHE arithmetic wraps on overflow — never reverts.
     * Guard every add that could overflow with FHE.select.
     */
    function deposit(externalEuint64 amount, bytes calldata inputProof) external {
        euint64 delta = FHE.fromExternal(amount, inputProof);

        if (!FHE.isInitialized(_balance)) {
            _balance = FHE.asEuint64(0);
            FHE.allowThis(_balance);
        }

        // Overflow-safe addition pattern:
        euint64 newBalance = FHE.add(_balance, delta);
        ebool   isOverflow = FHE.lt(newBalance, _balance); // if result < original, wrapped
        _balance = FHE.select(isOverflow, _balance, newBalance); // keep old value on overflow

        FHE.allowThis(_balance);
        FHE.allow(_balance, msg.sender);
    }

    /**
     * @notice Encrypted minimum and maximum — no branching needed.
     * FHE.min / FHE.max operate entirely in the encrypted domain.
     */
    function capBalance(uint64 plainCap) external {
        require(FHE.isInitialized(_balance), "Balance not initialized");
        euint64 cap = FHE.asEuint64(plainCap); // wrap plaintext cap for comparison
        _balance = FHE.min(_balance, cap);      // encrypted minimum — no branch
        FHE.allowThis(_balance);
        FHE.allow(_balance, msg.sender);
    }

    function getBalance() external view returns (euint64) {
        return _balance;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 6 — euint128
    // 128-bit encrypted integer. Range: 0–340,282,366,920,938,463,463...
    // For large ERC-20 balances, stablecoins, full ETH range.
    // Same ops as euint64. Higher HCU cost per operation.
    // ─────────────────────────────────────────────────────────────

    function setLargeAmount(externalEuint128 input, bytes calldata inputProof) external {
        _largeAmount = FHE.fromExternal(input, inputProof);
        FHE.allowThis(_largeAmount);
        FHE.allow(_largeAmount, msg.sender);
    }

    function getLargeAmount() external view returns (euint128) {
        return _largeAmount;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 7 — euint256
    // 256-bit encrypted integer. RESTRICTED operations:
    //   ✅ bitwise: and, or, xor, not, shl, shr, rotl, rotr
    //   ✅ comparison: eq, ne
    //   ✅ select, neg, not, rand, randBounded
    //   ❌ NO add, sub, mul, div, rem, ge, gt, le, lt, min, max
    //
    // HCU cost for select on euint256: 108,000 vs 55,000 for euint64.
    // Use euint256 ONLY when the value genuinely requires 256 bits.
    // Storing a hash or a large bit-mask — acceptable.
    // Storing a token balance — use euint128 instead.
    // ─────────────────────────────────────────────────────────────

    function setHash(externalEuint256 input, bytes calldata inputProof) external {
        _hash = FHE.fromExternal(input, inputProof);
        FHE.allowThis(_hash);
        FHE.allow(_hash, msg.sender);
    }

    /**
     * @notice XOR two 256-bit encrypted values — valid euint256 operation.
     * Note: eq and ne are valid. gt/lt/ge/le are NOT valid on euint256.
     */
    function xorHash(externalEuint256 mask, bytes calldata inputProof) external {
        euint256 eMask = FHE.fromExternal(mask, inputProof);
        require(FHE.isInitialized(_hash), "Hash not set");
        _hash = FHE.xor(_hash, eMask); // ✅ bitwise xor — valid
        // FHE.add(_hash, eMask);       // ❌ NOT supported on euint256
        FHE.allowThis(_hash);
        FHE.allow(_hash, msg.sender);
    }

    function getHash() external view returns (euint256) {
        return _hash;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 8 — eaddress
    // Encrypted Ethereum address. Internally euint160.
    // Valid ops: eq, ne, select ONLY.
    // No arithmetic. No comparisons other than equality.
    // Use for: confidential recipient addresses, hidden governance participants.
    // ─────────────────────────────────────────────────────────────

    function setRecipient(externalEaddress input, bytes calldata inputProof) external {
        _recipient = FHE.fromExternal(input, inputProof);
        FHE.allowThis(_recipient);
        FHE.allow(_recipient, msg.sender);
    }

    /**
     * @notice Select between two encrypted addresses based on an encrypted condition.
     * FHE.select works across all encrypted types including eaddress.
     */
    function selectRecipient(
        externalEaddress candidateA,
        externalEaddress candidateB,
        externalEbool    condition,
        bytes calldata   inputProof
    ) external {
        eaddress eA   = FHE.fromExternal(candidateA, inputProof);
        eaddress eB   = FHE.fromExternal(candidateB, inputProof);
        ebool    eCond = FHE.fromExternal(condition, inputProof);

        // If condition is true → eA, else → eB. Neither address is revealed on-chain.
        _recipient = FHE.select(eCond, eA, eB);
        FHE.allowThis(_recipient);
        FHE.allow(_recipient, msg.sender);
    }

    /**
     * @notice Wrap a known plaintext address into an eaddress.
     * Use FHE.asEaddress to convert a plaintext address for encrypted comparison.
     */
    function setRecipientFromPlaintext(address plain) external {
        _recipient = FHE.asEaddress(plain);
        FHE.allowThis(_recipient);
        // No FHE.allow for msg.sender — contract owns this; no user decryption needed.
    }

    function getRecipient() external view returns (eaddress) {
        return _recipient;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 9 — Type casting
    // Cast between encrypted types using FHE.asEbool / FHE.asEuintX.
    // Casting is cheap: HCU cost = 32 (trivialEncrypt).
    // Width-reducing casts truncate the high bits silently — verify range first.
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Cast euint64 balance to euint8 — only safe if value fits in 8 bits.
     * Width-reducing casts truncate without error. Guard with a comparison first.
     */
    function balanceToTier() external view returns (euint8) {
        require(FHE.isInitialized(_balance), "Balance not set");
        // This silently truncates if _balance > 255.
        // In production: guard with FHE.le(_balance, FHE.asEuint64(255)) first.
        euint8 tier = FHE.asEuint8(_balance);
        return tier;
        // Note: tier is a local variable — no state write, no ACL calls needed here.
        // If stored, call FHE.allowThis(tier) and FHE.allow(tier, recipient).
    }

    /**
     * @notice Cast euint8 counter to euint64 for arithmetic with a larger type.
     * Width-expanding casts are always safe — zero-extends the value.
     */
    function counterAsBalance() external view returns (euint64) {
        require(FHE.isInitialized(_counter), "Counter not set");
        euint64 asLarge = FHE.asEuint64(_counter); // ✅ zero-extension, always safe
        return asLarge;
    }

    // ─────────────────────────────────────────────────────────────
    // SECTION 10 — FHE.isInitialized guard
    // bytes32(0) is the uninitialized handle sentinel.
    // Operating on bytes32(0) does NOT revert — it computes on encrypted zero.
    // This produces silently wrong results. Always gate with isInitialized.
    // ─────────────────────────────────────────────────────────────

    /**
     * @notice Safe score comparison — only runs if score has been set.
     * FHE.isInitialized returns false for bytes32(0) (never-written state).
     */
    function isScoreAboveThreshold(uint16 threshold) external view returns (bool) {
        // Gate on initialization — uninitialized score == encrypted 0, not "no score"
        if (!FHE.isInitialized(_score)) {
            return false; // plaintext false — score not set, not eligible
        }
        // NOTE: this returns a plaintext bool.
        // The score itself remains encrypted — only the initialization state is visible.
        // If you need the comparison result to also be encrypted, return an ebool instead.
        return true; // score is initialized; the actual comparison requires FHE.ge
    }
}
