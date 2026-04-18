// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

/**
 * @title ACLPatterns
 * @notice Every ACL pattern an agent needs to know, with inline explanation of why.
 *
 * PURPOSE
 * -------
 * ACL bugs are the single most common class of FHEVM production failure.
 * They compile. They deploy. They pass Hardhat tests. They fail on Sepolia
 * with opaque reverts that are hard to trace back to a missing FHE.allow call.
 *
 * This file is a reference for every ACL scenario. Read it before generating
 * any contract that involves ciphertext storage or cross-contract FHE calls.
 *
 * THE FOUR ACL CALLS
 * ------------------
 * FHE.allowThis(handle)              → contract grants itself persistent access
 * FHE.allow(handle, address)         → specific address gets persistent access
 * FHE.allowTransient(handle, addr)   → single-transaction access (transient storage)
 * FHE.makePubliclyDecryptable(handle)→ anyone can decrypt; permanent and global
 *
 * THE ACL INVARIANT
 * -----------------
 * After every FHE operation that writes to state:
 *   1. FHE.allowThis(result)         — so this contract can use it next tx
 *   2. FHE.allow(result, owner)      — so the data owner can decrypt it
 * These two calls are the minimum. Additional FHE.allow calls for other
 * contracts or addresses are added on top as required by the protocol.
 */

import { FHE, ebool, euint64, eaddress } from "@fhevm/solidity/lib/FHE.sol";
import { externalEuint64, externalEaddress } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 1 — Standard single-owner state mutation
// The most common pattern. One user writes encrypted state they own.
// ─────────────────────────────────────────────────────────────────────────────

contract Pattern1_SingleOwner is ZamaEthereumConfig {
    mapping(address => euint64) private _balances;

    /**
     * @notice User deposits an encrypted amount into their balance.
     *
     * After FHE.add, the new handle for _balances[msg.sender] must be:
     *   - allowed for the contract (so future txs can read/compute on it)
     *   - allowed for msg.sender  (so they can decrypt their own balance)
     *
     * If FHE.allowThis is skipped: the next call to any function that reads
     * _balances[msg.sender] will revert with an ACL error. The contract has
     * no persistent permission to a handle it computed but didn't allowThis.
     */
    function deposit(externalEuint64 encryptedAmount, bytes calldata inputProof) external {
        euint64 amount = FHE.fromExternal(encryptedAmount, inputProof);

        if (!FHE.isInitialized(_balances[msg.sender])) {
            _balances[msg.sender] = FHE.asEuint64(0);
        }

        _balances[msg.sender] = FHE.add(_balances[msg.sender], amount);

        // ✅ Required: grant contract persistent access to operate on this handle
        FHE.allowThis(_balances[msg.sender]);

        // ✅ Required: grant the depositor decryption rights
        FHE.allow(_balances[msg.sender], msg.sender);
    }

    /**
     * @notice Transfer from sender to recipient.
     *
     * Both the sender's new balance and the recipient's new balance are
     * new handles after FHE.sub and FHE.add. Each handle needs its own
     * ACL grants. Do not reuse grants from a previous handle — handles
     * change every time an FHE operation produces a new result.
     *
     * The transfer uses FHE.select to avoid revealing the branch:
     * if canTransfer is true → deduct from sender and add to recipient
     * if canTransfer is false → both balances stay unchanged (add zero)
     * Both paths are computed; neither is revealed.
     */
    function transfer(address to, externalEuint64 encryptedAmount, bytes calldata inputProof) external {
        require(FHE.isInitialized(_balances[msg.sender]), "No balance");

        euint64 amount     = FHE.fromExternal(encryptedAmount, inputProof);
        ebool   canTransfer = FHE.le(amount, _balances[msg.sender]); // encrypted comparison

        // Sender's new balance: if canTransfer → subtract, else → keep
        euint64 senderNew = FHE.select(
            canTransfer,
            FHE.sub(_balances[msg.sender], amount),
            _balances[msg.sender]
        );
        _balances[msg.sender] = senderNew;
        FHE.allowThis(_balances[msg.sender]); // ← new handle, new allowThis required
        FHE.allow(_balances[msg.sender], msg.sender);

        // Recipient's new balance: if canTransfer → add, else → keep (add zero)
        if (!FHE.isInitialized(_balances[to])) {
            _balances[to] = FHE.asEuint64(0);
            FHE.allowThis(_balances[to]);
        }
        euint64 recipientNew = FHE.select(
            canTransfer,
            FHE.add(_balances[to], amount),
            _balances[to]
        );
        _balances[to] = recipientNew;
        FHE.allowThis(_balances[to]); // ← different handle from sender's
        FHE.allow(_balances[to], to);
    }

    function getBalance(address owner) external view returns (euint64) {
        // Returns bytes32 handle. Only owner (or anyone FHE.allow'd) can decrypt.
        return _balances[owner];
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 2 — Third-party result: one contract computes, another party decrypts
// The producer stores the result and grants decryption to a specific address
// who was not the function caller.
// ─────────────────────────────────────────────────────────────────────────────

contract Pattern2_ThirdPartyDecryption is ZamaEthereumConfig {
    // Stored match result — computed from borrower + lender data.
    // Lender decrypts it off-chain to decide whether to fund the loan.
    mapping(uint256 => mapping(uint256 => ebool)) private _matchResults;

    /**
     * @notice Compute whether a borrower's score meets a lender's minimum threshold.
     *
     * The result is an ebool — encrypted. Neither party learns whether the match
     * succeeded until the lender decrypts off-chain using their private key.
     *
     * ACL grants:
     *   FHE.allowThis → so this contract can verify the match in a future tx (if needed)
     *   FHE.allow(lender) → so the lender can decrypt the result off-chain
     *   NOT granting to borrower — borrower should not know if they passed
     */
    function checkLoanMatch(
        uint256 loanId,
        uint256 offerId,
        euint64 borrowerScore,   // handle from a previous computeScore tx
        euint64 lenderMinScore,  // handle from a previous createOffer tx
        euint64 requestedAmount, // handle from a previous createRequest tx
        euint64 lenderMaxAmount, // handle from a previous createOffer tx
        address lender
    ) external {
        // Verify this contract has ACL permission for all input handles.
        // isSenderAllowed checks that msg.sender (this contract or caller) is allowed.
        // For handles passed between functions within the same contract, allowThis
        // on creation is sufficient — no need for isSenderAllowed here.

        ebool scoreOk  = FHE.ge(borrowerScore, lenderMinScore);
        ebool amountOk = FHE.le(requestedAmount, lenderMaxAmount);
        ebool matchOk  = FHE.and(scoreOk, amountOk);

        _matchResults[loanId][offerId] = matchOk;

        FHE.allowThis(matchOk);       // contract can reference this in future
        FHE.allow(matchOk, lender);   // lender decrypts off-chain to decide funding
        // Deliberately NOT: FHE.allow(matchOk, borrower)
        // The borrower learns the outcome when the lender funds (or doesn't).
    }

    function getMatchResult(uint256 loanId, uint256 offerId) external view returns (ebool) {
        return _matchResults[loanId][offerId];
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 3 — Cross-contract: persistent authorization
// Contract A stores a handle. Contract B must compute on it in a future tx.
// Use FHE.allow(handle, address(contractB)) — permanent, survives across txs.
// ─────────────────────────────────────────────────────────────────────────────

interface IRepaymentTracker {
    function recordScore(address borrower, euint64 scoreHandle) external;
}

contract Pattern3_CrossContractPermanent is ZamaEthereumConfig {
    mapping(address => euint64) private _scores;
    IRepaymentTracker private _tracker;

    constructor(address trackerAddress) {
        _tracker = IRepaymentTracker(trackerAddress);
    }

    /**
     * @notice Compute a score and authorize RepaymentTracker to use it in future txs.
     *
     * RepaymentTracker.recordScore stores the handle in its own state and uses it
     * in subsequent transactions. That requires FHE.allow (persistent), not
     * FHE.allowTransient (single-tx only).
     *
     * If FHE.allow(address(_tracker)) is replaced with FHE.allowTransient here,
     * the call to _tracker.recordScore succeeds (within the same tx) but the next
     * time RepaymentTracker tries to use the stored handle, it reverts — the
     * transient permission was cleared when this transaction ended.
     */
    function computeScoreAndShare(address borrower, uint64 rawScore) external {
        euint64 score = FHE.asEuint64(rawScore); // trivialEncrypt from plaintext

        _scores[borrower] = score;

        FHE.allowThis(score);               // Marketplace can use it across txs
        FHE.allow(score, borrower);         // Borrower can decrypt their score
        FHE.allow(score, address(_tracker)); // ✅ PERSISTENT — Tracker needs it across txs

        // Now safe to pass to RepaymentTracker — it will store and use the handle
        _tracker.recordScore(borrower, score);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 4 — Cross-contract: transient authorization
// Contract A passes a handle to Contract B for use within the same transaction.
// Contract B does NOT store the handle. Use FHE.allowTransient — cheaper.
// ─────────────────────────────────────────────────────────────────────────────

interface IScoreVerifier {
    function verify(euint64 score, euint64 threshold) external returns (ebool);
}

contract Pattern4_CrossContractTransient is ZamaEthereumConfig {
    mapping(address => euint64) private _scores;
    IScoreVerifier private _verifier;
    mapping(address => ebool) private _verifiedFlags;

    constructor(address verifierAddress) {
        _verifier = IScoreVerifier(verifierAddress);
    }

    /**
     * @notice Verify a borrower's score against a threshold in a single tx.
     *
     * _verifier.verify reads the score handle in this transaction and returns
     * an ebool result. It does NOT store the score handle — it is consumed
     * and discarded within this transaction.
     *
     * FHE.allowTransient is correct here:
     *   - cheaper than FHE.allow (uses transient storage, cleared after tx)
     *   - sufficient because the verifier uses and discards the handle same-tx
     *
     * FHE.allow would also work, but wastes persistent storage gas.
     * The key distinction: does the downstream contract STORE the handle?
     *   → Yes → FHE.allow (persistent)
     *   → No  → FHE.allowTransient (transient)
     */
    function verifyBorrower(address borrower, uint64 thresholdPlain) external {
        require(FHE.isInitialized(_scores[borrower]), "No score computed");

        euint64 threshold = FHE.asEuint64(thresholdPlain);

        // Grant transient access — same-tx only, verifier will not store the handle
        FHE.allowTransient(_scores[borrower], address(_verifier));

        ebool result = _verifier.verify(_scores[borrower], threshold);

        _verifiedFlags[borrower] = result;
        FHE.allowThis(result);
        FHE.allow(result, borrower);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 5 — Public decryption (reveal to all)
// Used when a final encrypted result must be made public:
// auction winner, vote tally, final price reveal.
// Requires a three-step async process. This contract shows the on-chain steps.
// ─────────────────────────────────────────────────────────────────────────────

contract Pattern5_PublicDecryption is ZamaEthereumConfig {
    euint64  private _highestBid;
    eaddress private _winner;
    bool     public  isFinalized;
    uint64   public  clearHighestBid;
    address  public  clearWinner;

    // ── Step 1 (on-chain): Mark for public decryption ──────────────────────
    /**
     * @notice Signal that the auction is over and the result should be revealed.
     *
     * FHE.makePubliclyDecryptable is permanent and global — after this call,
     * any entity can decrypt these handles off-chain via the Relayer SDK.
     * There is no reverting this. Only call it when the reveal is intentional.
     *
     * The contract must have ACL permission for these handles (via allowThis)
     * before calling makePubliclyDecryptable.
     */
    function finalizeAuction() external {
        require(!isFinalized, "Already finalized");
        require(FHE.isInitialized(_highestBid), "No bids");

        FHE.makePubliclyDecryptable(_highestBid);
        FHE.makePubliclyDecryptable(_winner);
    }

    // ── Step 2 (off-chain): Client calls instance.publicDecrypt([bid, winner])
    //    This is TypeScript — see 05_public_decrypt.ts
    //    Returns { clearValues, decryptionProof }

    // ── Step 3 (on-chain): Submit proof and execute business logic ──────────
    /**
     * @notice Receive the decrypted result + KMS proof and finalize.
     *
     * FHE.checkSignatures verifies that the submitted cleartext values are the
     * authentic decryption of the handles, produced by the legitimate Zama KMS.
     * If the proof is invalid or the values don't match the handles, it reverts.
     *
     * ORDERING IS CRITICAL: the handles array and the abi.encode arguments
     * must be in the same order. A proof computed for [bid, winner] is
     * cryptographically different from [winner, bid]. They are not interchangeable.
     */
    function revealAuctionResult(
        uint64  clearBid,
        address clearWinnerAddr,
        bytes calldata decryptionProof
    ) external {
        require(!isFinalized, "Already finalized");

        bytes32[] memory handles = new bytes32[](2);
        handles[0] = FHE.toBytes32(_highestBid); // must match order used in publicDecrypt
        handles[1] = FHE.toBytes32(_winner);

        // abi.encode order must match handles order exactly
        FHE.checkSignatures(handles, abi.encode(clearBid, clearWinnerAddr), decryptionProof);

        // Proof verified — safe to use cleartext values in business logic
        isFinalized    = true;
        clearHighestBid = clearBid;
        clearWinner    = clearWinnerAddr;
        // → transfer prize to clearWinnerAddr, emit event, etc.
    }

    // Helper for building the auction state — simplified for reference
    function bid(externalEuint64 encryptedBid, bytes calldata inputProof) external {
        euint64 newBid = FHE.fromExternal(encryptedBid, inputProof);

        if (!FHE.isInitialized(_highestBid)) {
            _highestBid = FHE.asEuint64(0);
            _winner     = FHE.asEaddress(address(0));
            FHE.allowThis(_highestBid);
            FHE.allowThis(_winner);
        }

        ebool isHigher = FHE.gt(newBid, _highestBid);

        _highestBid = FHE.select(isHigher, newBid, _highestBid);
        _winner     = FHE.select(isHigher, FHE.asEaddress(msg.sender), _winner);

        FHE.allowThis(_highestBid);
        FHE.allowThis(_winner);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 6 — isSenderAllowed: defend against ciphertext replay
// When a function accepts a handle as parameter (not externalEuintXX),
// validate the caller has ACL permission before operating on it.
// ─────────────────────────────────────────────────────────────────────────────

contract Pattern6_SenderAllowedGuard is ZamaEthereumConfig {
    mapping(address => euint64) private _balances;

    /**
     * @notice Transfer using a pre-existing handle (not a fresh external input).
     *
     * If a function accepts a euint64 handle directly (as opposed to an
     * externalEuint64 + inputProof pair), it MUST call FHE.isSenderAllowed
     * to verify the caller has ACL permission for that handle.
     *
     * Without this check, an attacker can:
     *   1. Observe another user's ciphertext handle on-chain
     *   2. Pass that handle as their own encrypted value
     *   3. Attempt to learn information about the underlying plaintext
     *      by observing transaction outcomes (inference attack)
     *
     * isSenderAllowed checks the ACL registry: does msg.sender have
     * permission for this handle? If not → revert.
     */
    function transferExistingHandle(address to, euint64 amountHandle) external {
        // ✅ Validate the caller is authorized to use this handle
        require(
            FHE.isSenderAllowed(amountHandle),
            "Caller does not have ACL permission for this ciphertext"
        );

        require(FHE.isInitialized(_balances[msg.sender]), "No balance");

        ebool   canTransfer = FHE.le(amountHandle, _balances[msg.sender]);
        euint64 senderNew   = FHE.select(canTransfer, FHE.sub(_balances[msg.sender], amountHandle), _balances[msg.sender]);

        _balances[msg.sender] = senderNew;
        FHE.allowThis(_balances[msg.sender]);
        FHE.allow(_balances[msg.sender], msg.sender);

        if (!FHE.isInitialized(_balances[to])) {
            _balances[to] = FHE.asEuint64(0);
        }
        euint64 recipientNew = FHE.select(canTransfer, FHE.add(_balances[to], amountHandle), _balances[to]);
        _balances[to] = recipientNew;
        FHE.allowThis(_balances[to]);
        FHE.allow(_balances[to], to);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// PATTERN 7 — Method chaining (syntactic sugar)
// FHE is a Solidity library with using-for support.
// Chaining is equivalent to sequential FHE.allow* calls.
// Prefer chaining for readability when granting multiple permissions.
// ─────────────────────────────────────────────────────────────────────────────

contract Pattern7_MethodChaining is ZamaEthereumConfig {
    using FHE for euint64;
    using FHE for ebool;

    euint64 private _value;
    ebool   private _flag;

    function store(externalEuint64 input, bytes calldata inputProof, address coOwner) external {
        euint64 val = FHE.fromExternal(input, inputProof);
        _value = val;

        // Method chaining: equivalent to three separate FHE.allow* calls
        _value
            .allowThis()            // → FHE.allow(_value, address(this))
            .allow(msg.sender)      // → FHE.allow(_value, msg.sender)
            .allow(coOwner);        // → FHE.allow(_value, coOwner)
    }

    function compareAndStore(externalEuint64 other, bytes calldata inputProof) external {
        euint64 otherVal = FHE.fromExternal(other, inputProof);
        require(FHE.isInitialized(_value), "No value stored");

        _flag = FHE.gt(_value, otherVal);

        // Single-line chaining with transient + permanent mix
        _flag
            .allowThis()
            .allow(msg.sender);
    }
}
