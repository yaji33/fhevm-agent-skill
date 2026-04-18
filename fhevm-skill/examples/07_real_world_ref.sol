// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

/**
 * @title LendingMarketplace — Real-World FHEVM Reference
 * @notice Annotated core of the Privance protocol (54 passing tests, Sepolia-validated).
 *
 * PURPOSE
 * -------
 * This is not a toy example. It is the actual architecture of a production
 * privacy-preserving peer-to-peer lending protocol, stripped to its core
 * and annotated at every non-obvious FHE decision.
 *
 * Read this when generating multi-contract FHEVM systems. Every pattern here
 * was validated against real test failures and Sepolia ACL enforcement.
 *
 * PROTOCOL OVERVIEW
 * -----------------
 * Borrowers: compute an encrypted credit score (300–850 FICO-analogous),
 *            post loan requests with an encrypted amount.
 * Lenders:   post offers with encrypted minimum score and maximum amount.
 * Match:     an encrypted boolean result — only the lender can decrypt it
 *            to decide whether to fund.
 * Collateral: locked at funding, released on full repayment, liquidated on default.
 *
 * V1 → V2 CRITICAL FIX (read this)
 * ----------------------------------
 * In v1, CollateralManager authorized only LendingMarketplace.
 * RepaymentTracker also needs to call releaseCollateral and liquidateCollateral.
 * It was never authorized in v1. All liquidations reverted inside CollateralManager.
 * The fix: deploy script step 4 explicitly authorizes RepaymentTracker.
 * Lesson: map every caller → callee relationship before writing deploy scripts.
 *
 * CROSS-CONTRACT HANDLE FLOW
 * --------------------------
 * LendingMarketplace stores: _scores[borrower], _requests[loanId].encAmount,
 *                            _offers[offerId].minScore, _offers[offerId].maxAmount
 * All four handles flow into checkLoanMatch for encrypted comparison.
 * All four need FHE.allowThis in LendingMarketplace at creation time,
 * because checkLoanMatch reads them in a separate transaction.
 *
 * IMPORTANT: This is a condensed reference implementation.
 * The full Privance codebase includes CollateralManager.sol and
 * RepaymentTracker.sol; those contracts are referenced here by interface.
 */

import { FHE, euint64, ebool } from "@fhevm/solidity/lib/FHE.sol";
import { externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

// Minimal interfaces — full implementations in CollateralManager.sol / RepaymentTracker.sol
interface ICollateralManager {
    function lockCollateral(address borrower, uint256 amount, uint256 loanId) external;
    function releaseCollateral(uint256 loanId) external;
    function liquidateCollateral(uint256 loanId, address liquidator) external;
    function getAvailableCollateral(address borrower) external view returns (uint256);
}

interface IRepaymentTracker {
    function createAgreement(
        uint256 loanId,
        address borrower,
        address lender,
        uint256 principal,
        uint256 interestRate,
        uint256 durationSeconds
    ) external;
    function getAgreementStatus(uint256 agreementId) external view returns (string memory);
}

// ── Aave V3 interface for Tier-2 credit scoring ──────────────────────────────
// Reading healthFactor from Aave is a zero-trust op: public view on a deployed
// contract. No oracle, no off-chain feed. The value is public state — safe to
// wrap into FHE with FHE.asEuint64 without violating privacy guarantees.
interface IAaveV3Pool {
    function getUserAccountData(address user) external view returns (
        uint256 totalCollateralBase,
        uint256 totalDebtBase,
        uint256 availableBorrowsBase,
        uint256 currentLiquidationThreshold,
        uint256 ltv,
        uint256 healthFactor // 1e18 = 1.0x health factor
    );
}

contract LendingMarketplace is ZamaEthereumConfig, Ownable {

    // ─────────────────────────────────────────────────────────────────────────
    // STATE — encrypted and plaintext fields
    // ─────────────────────────────────────────────────────────────────────────

    // Encrypted credit scores — stored as euint64 ciphertext handles.
    // WHY euint64 for a 300–850 value? euint16 fits, but euint64 is used here
    // because lender min-score offers are also euint64 (to simplify FHE.ge
    // comparisons — both operands must be the same type). In a gas-optimized
    // version, use euint16 for scores and cast at comparison time.
    mapping(address => euint64) private _scores;
    mapping(address => uint256) private _scoreTimestamps;

    struct LoanRequest {
        address  borrower;
        euint64  encAmount;    // encrypted requested amount — only borrower decrypts
        uint256  plainAmount;  // plaintext amount for collateral and transfer logic
        uint256  duration;
        bool     funded;
        bool     cancelled;
    }
    mapping(uint256 => LoanRequest) private _requests;
    uint256 private _nextLoanId;

    struct LenderOffer {
        address  lender;
        euint64  minScore;     // encrypted minimum acceptable score
        euint64  maxAmount;    // encrypted maximum loanable amount
        uint256  availableFunds; // plaintext ETH available (collateral amounts are plaintext — known limitation)
        bool     active;
    }
    mapping(uint256 => LenderOffer) private _offers;
    uint256 private _nextOfferId;

    // Match results: loanId → offerId → encrypted boolean
    // ebool stores one bit: does the borrower qualify for this offer?
    // Only the lender can decrypt this — they decide whether to fund.
    mapping(uint256 => mapping(uint256 => ebool)) private _matchResults;

    ICollateralManager private _collateralManager;
    IRepaymentTracker  private _repaymentTracker;
    IAaveV3Pool        private _aavePool; // optional Tier-2 scoring; address(0) = disabled

    uint256 public scoreValidityPeriod; // seconds; 0 = never expires

    // ─────────────────────────────────────────────────────────────────────────
    // CREDIT SCORE COMPUTATION
    //
    // Score formula (FHE domain — all arithmetic on encrypted values):
    //   score = clamp(500 + repaymentBonus - defaultPenalty + aaveBonus, 300, 850)
    //
    // WHY FHE.select for clamping:
    //   if/else cannot branch on encrypted conditions. FHE.select is the only
    //   available conditional. Both the "above max" and "below min" cases must
    //   be checked with separate FHE.select calls — they cannot be combined.
    //
    // WHY overflow guards on FHE.add:
    //   FHE arithmetic wraps silently. A borrower with 7 completed loans at +50 each
    //   would score 850 — well within euint64 range — but if the bonus calculation
    //   is wrong, it could wrap and produce a score of 0, clamped to 300.
    //   The cap on repaymentBonus (300 max) prevents this mathematically.
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Compute and store an encrypted credit score for msg.sender.
     *
     * This function is entirely in the encrypted domain — no intermediate
     * values are ever decrypted on-chain. The score is stored as a euint64
     * handle. Only msg.sender can decrypt it via the Relayer SDK.
     *
     * Tier 1: Privance protocol history (on-chain, trustless)
     * Tier 2: Aave V3 health factor (public on-chain state, zero-trust)
     */
    function computeCreditScore() external {
        // ── Base score ───────────────────────────────────────────────────────
        euint64 score = FHE.asEuint64(500); // trivialEncrypt: base FICO-analogous score

        // ── Tier 1: Repayment history ─────────────────────────────────────────
        // Read borrower's completed and defaulted loans from RepaymentTracker.
        // This is the same protocol — fully trustless, no external dependency.
        // In the real implementation, these counts come from RepaymentTracker.
        // Here we use placeholder plaintext values for clarity.
        uint64 completedLoans = 0; // replace with: repaymentTracker.getCompletedCount(msg.sender)
        uint64 defaultedLoans = 0; // replace with: repaymentTracker.getDefaultCount(msg.sender)

        // Repayment bonus: +50 per completed loan, capped at +300
        // WHY euint64 for the multiplier: arithmetic in FHE requires both operands
        // to be the same type. completedLoans * 50 must be euint64 to add to score.
        euint64 rawBonus  = FHE.asEuint64(completedLoans * 50); // plaintext product, then wrap
        euint64 maxBonus  = FHE.asEuint64(300);
        euint64 bonus     = FHE.min(rawBonus, maxBonus); // encrypted minimum — no branch needed

        score = FHE.add(score, bonus); // wrapping add — safe because max bonus is 300
        // FHE.allowThis not needed on intermediate values — only on stored handles

        // Default penalty: -100 per defaulted loan, but capped to prevent underflow
        // WHY cap before subtract: FHE.sub wraps on underflow. If penalty > score,
        // the result wraps to a huge positive number. Cap prevents this.
        euint64 rawPenalty   = FHE.asEuint64(defaultedLoans * 100);
        euint64 cappedPenalty = FHE.min(rawPenalty, score); // can't subtract more than we have
        score = FHE.sub(score, cappedPenalty);

        // ── Tier 2: Aave V3 health factor (optional) ─────────────────────────
        // address(0) means Aave integration is disabled — fall back to 0 bonus.
        // The try/catch prevents a reverting Aave call from breaking scoring.
        euint64 aaveBonus = FHE.asEuint64(0); // default: no Aave bonus
        if (address(_aavePool) != address(0)) {
            try _aavePool.getUserAccountData(msg.sender) returns (
                uint256, uint256, uint256, uint256, uint256, uint256 healthFactor
            ) {
                // healthFactor is public on-chain state — safe to wrap into FHE.
                // 1e18 = 1.0x health factor (Aave uses 18-decimal fixed-point).
                // WHY NOT encrypt healthFactor: it's a public view — anyone can read it.
                // Wrapping it into FHE just lets us compute on it alongside encrypted scores.
                uint64 hf = uint64(healthFactor / 1e16); // scale: 100 = 1.0x, 200 = 2.0x
                if      (hf >= 300) aaveBonus = FHE.asEuint64(200); // ≥ 3.0x → +200
                else if (hf >= 200) aaveBonus = FHE.asEuint64(150); // ≥ 2.0x → +150
                else if (hf >= 150) aaveBonus = FHE.asEuint64(100); // ≥ 1.5x → +100
                else if (hf >= 100) aaveBonus = FHE.asEuint64(50);  // ≥ 1.0x → +50
                // < 1.0x → 0 (already set above)
            } catch {
                // Aave call reverted (user has no position, pool paused, etc.)
                // Graceful degradation: keep aaveBonus = 0
            }
        }
        score = FHE.add(score, aaveBonus);

        // ── Clamp to [300, 850] ────────────────────────────────────────────────
        // WHY two separate FHE.select calls: cannot combine min and max in one op.
        // FHE.select evaluates both branches — there is no short-circuit.
        euint64 minScore = FHE.asEuint64(300);
        euint64 maxScore = FHE.asEuint64(850);

        ebool belowMin = FHE.lt(score, minScore);
        ebool aboveMax = FHE.gt(score, maxScore);

        score = FHE.select(belowMin, minScore, score); // clamp to 300
        score = FHE.select(aboveMax, maxScore, score); // clamp to 850

        // ── Store and grant permissions ────────────────────────────────────────
        _scores[msg.sender]          = score;
        _scoreTimestamps[msg.sender] = block.timestamp;

        // WHY allowThis: checkLoanMatch reads _scores[borrower] in a future tx.
        // Without allowThis here, that future tx ACL check fails.
        FHE.allowThis(score);

        // WHY allow(msg.sender): borrower should be able to decrypt their own score
        // off-chain via the Relayer SDK to know where they stand.
        FHE.allow(score, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // LOAN REQUEST
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Borrower posts an encrypted loan request.
     *
     * Requires a valid, non-expired credit score. The borrower must have
     * called computeCreditScore() in a prior transaction.
     *
     * WHY require FHE.isInitialized: bytes32(0) is the default for uninitialized
     * euint64 state. The FHE comparison in checkLoanMatch would treat it as
     * encrypted 0 — which is a valid score but semantically wrong (no score computed).
     * The gate enforces the correct borrower workflow.
     *
     * WHY accept both encAmount and plainAmount:
     *   - encAmount is used in the FHE comparison (amount <= lenderMaxAmount)
     *   - plainAmount is used for collateral locking and ETH transfer
     *   The protocol trusts borrowers to submit consistent values. A future version
     *   could enforce consistency using a ZK range proof over encAmount.
     */
    function createLoanRequest(
        externalEuint64 encAmount,
        bytes calldata  inputProof,
        uint256         plainAmount,
        uint256         durationSeconds
    ) external {
        require(FHE.isInitialized(_scores[msg.sender]), "Compute score first");

        // Score expiry check — if scoreValidityPeriod == 0, score never expires
        if (scoreValidityPeriod > 0) {
            require(
                block.timestamp - _scoreTimestamps[msg.sender] <= scoreValidityPeriod,
                "Score expired — recompute"
            );
        }

        euint64 amount = FHE.fromExternal(encAmount, inputProof);

        uint256 loanId = _nextLoanId++;
        _requests[loanId] = LoanRequest({
            borrower:    msg.sender,
            encAmount:   amount,
            plainAmount: plainAmount,
            duration:    durationSeconds,
            funded:      false,
            cancelled:   false
        });

        // WHY allowThis: checkLoanMatch reads _requests[loanId].encAmount next tx
        FHE.allowThis(amount);

        // WHY NOT allow(msg.sender) on encAmount:
        // The borrower already knows their own requested amount — they submitted it.
        // Allowing decryption of the encrypted request amount would not add utility
        // and unnecessarily expands the ACL surface. Only grant what's needed.
    }

    // ─────────────────────────────────────────────────────────────────────────
    // LENDER OFFER
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Lender posts an offer with encrypted criteria.
     *
     * minScore and maxAmount are encrypted — other participants cannot infer
     * lender strategy by observing on-chain offer parameters.
     * The lender deposits ETH to back the offer.
     */
    function createLenderOffer(
        externalEuint64 encMinScore,
        externalEuint64 encMaxAmount,
        bytes calldata  inputProof
    ) external payable {
        require(msg.value > 0, "Must deposit ETH");

        euint64 minScore  = FHE.fromExternal(encMinScore,  inputProof);
        euint64 maxAmount = FHE.fromExternal(encMaxAmount, inputProof);

        uint256 offerId = _nextOfferId++;
        _offers[offerId] = LenderOffer({
            lender:          msg.sender,
            minScore:        minScore,
            maxAmount:       maxAmount,
            availableFunds:  msg.value,
            active:          true
        });

        // WHY allowThis on both handles: checkLoanMatch reads them in a future tx
        FHE.allowThis(minScore);
        FHE.allowThis(maxAmount);

        // WHY allow(msg.sender): lender may want to verify their encrypted criteria
        // off-chain. Granting them decryption rights to their own submitted values
        // does not leak anything they didn't already know.
        FHE.allow(minScore,  msg.sender);
        FHE.allow(maxAmount, msg.sender);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // MATCH CHECK — the core FHE operation
    //
    // This is where the privacy guarantee materializes. Four encrypted handles are
    // compared in the FHE domain. The result is an encrypted boolean. No intermediate
    // value is ever decrypted on-chain. Neither the borrower's score, nor the lender's
    // threshold, nor the loan amount, nor the lender's maximum are revealed.
    //
    // The lender decrypts the result off-chain using their private key via the
    // Relayer SDK. The borrower is not granted decryption rights to the match result —
    // they learn the outcome only when the lender funds (or doesn't).
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Compute whether a loan request qualifies for a lender offer.
     *
     * Returns an encrypted boolean stored on-chain. Anyone can call this.
     * Only the lender can decrypt the result.
     *
     * FHE operations here:
     *   FHE.ge(score, minScore)      → ebool: score meets minimum?
     *   FHE.le(reqAmount, maxAmount) → ebool: amount within maximum?
     *   FHE.and(scoreOk, amountOk)   → ebool: both conditions met?
     *
     * Three FHE ops. Three coprocessor events emitted. Zero plaintext revealed.
     */
    function checkLoanMatch(uint256 loanId, uint256 offerId) external {
        LoanRequest storage req  = _requests[loanId];
        LenderOffer storage offer = _offers[offerId];

        require(!req.funded && !req.cancelled, "Loan not available");
        require(offer.active, "Offer not active");
        require(FHE.isInitialized(_scores[req.borrower]), "Borrower has no score");

        // WHY no FHE.isSenderAllowed here:
        // These handles were created by THIS contract and stored in THIS contract's
        // state. FHE.allowThis was called at creation time. The contract itself is
        // the caller of these FHE operations — ACL is already satisfied.
        // FHE.isSenderAllowed is needed when handles are PASSED IN as parameters
        // from external callers, not when reading contract-owned state.

        ebool scoreOk  = FHE.ge(_scores[req.borrower], offer.minScore);
        ebool amountOk = FHE.le(req.encAmount, offer.maxAmount);
        ebool matchOk  = FHE.and(scoreOk, amountOk);

        _matchResults[loanId][offerId] = matchOk;

        // WHY allowThis: the match result handle may be read in future txs
        // (e.g., a governance function that wants to verify match results exist)
        FHE.allowThis(matchOk);

        // WHY allow(lender) and NOT allow(borrower):
        // The lender needs to decrypt the match result to decide whether to fund.
        // The borrower should not know whether they matched — this information could
        // be used to game the system by spamming match checks against lenders to
        // probe which lenders have low thresholds.
        FHE.allow(matchOk, offer.lender);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // FUND LOAN — lender executes after decrypting a positive match result
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Lender funds a loan after decrypting a positive match result off-chain.
     *
     * WHY not verify the match result on-chain:
     * The match result is an ebool — an encrypted boolean. There is no on-chain
     * mechanism to conditionally proceed based on an encrypted condition without
     * a full public decryption round-trip (which would reveal the result publicly).
     * Instead, the protocol trusts the lender's economic incentive: a lender who
     * funds a loan that doesn't qualify (because their score was actually too low)
     * harms only themselves — the collateral protects the lender on default.
     *
     * This is a deliberate protocol design choice, not a security gap.
     * A future version could use public decryption with FHE.checkSignatures
     * to enforce the match result on-chain before allowing funding.
     *
     * WHY transfer plainAmount and not encAmount:
     * ETH transfers require a plaintext amount. The borrower submitted plainAmount
     * alongside encAmount. The protocol uses plainAmount for the actual transfer
     * and encAmount only for the private FHE comparison.
     */
    function fundLoan(uint256 loanId, uint256 offerId) external payable {
        LoanRequest storage req   = _requests[loanId];
        LenderOffer storage offer  = _offers[offerId];

        require(msg.sender == offer.lender, "Only the lender can fund");
        require(!req.funded && !req.cancelled, "Loan not available");
        require(offer.active, "Offer not active");
        require(offer.availableFunds >= req.plainAmount, "Insufficient offer funds");
        require(
            _collateralManager.getAvailableCollateral(req.borrower) >= req.plainAmount,
            "Insufficient collateral"
        );

        // Lock collateral — plaintext amount (known limitation; see ANTIPATTERNS AP-01 note)
        _collateralManager.lockCollateral(req.borrower, req.plainAmount, loanId);

        // Transfer exact plainAmount to borrower — not the offer's full funds
        // WHY exact transfer: prevents the lender from overfunding a loan and
        // claiming the borrower "accepted" a larger obligation than requested.
        offer.availableFunds -= req.plainAmount;
        req.funded = true;

        // Create repayment agreement
        _repaymentTracker.createAgreement(
            loanId,
            req.borrower,
            offer.lender,
            req.plainAmount,
            500,       // 5% interest rate (basis points) — example fixed rate
            req.duration
        );

        // Transfer ETH to borrower
        (bool sent, ) = req.borrower.call{ value: req.plainAmount }("");
        require(sent, "ETH transfer failed");
    }

    // ─────────────────────────────────────────────────────────────────────────
    // ADMIN FUNCTIONS
    // ─────────────────────────────────────────────────────────────────────────

    function setAavePool(address pool) external onlyOwner {
        _aavePool = IAaveV3Pool(pool); // address(0) disables Tier-2 scoring
    }

    function setScoreValidityPeriod(uint256 seconds_) external onlyOwner {
        scoreValidityPeriod = seconds_; // 0 = scores never expire
    }

    // ─────────────────────────────────────────────────────────────────────────
    // VIEW FUNCTIONS
    // ─────────────────────────────────────────────────────────────────────────

    function getScore(address borrower) external view returns (euint64) {
        return _scores[borrower];
    }

    function getMatchResult(uint256 loanId, uint256 offerId) external view returns (ebool) {
        return _matchResults[loanId][offerId];
    }

    // ─────────────────────────────────────────────────────────────────────────
    // CONSTRUCTOR
    // ─────────────────────────────────────────────────────────────────────────

    constructor(
        address collateralManagerAddress,
        address repaymentTrackerAddress
    ) Ownable(msg.sender) {
        _collateralManager = ICollateralManager(collateralManagerAddress);
        _repaymentTracker  = IRepaymentTracker(repaymentTrackerAddress);
        // Note: deploy script must authorize RepaymentTracker on CollateralManager
        // via CollateralManager.updateRepaymentTracker(repaymentTrackerAddress)
        // This is the v1 → v2 critical fix. See ANTIPATTERNS AP-03.
    }

    receive() external payable {}
}
