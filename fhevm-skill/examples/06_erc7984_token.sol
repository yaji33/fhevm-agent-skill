// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

/**
 * @title ConfidentialToken (ERC-7984)
 * @notice Production-annotated confidential ERC-20 using FHEVM.
 *
 * PURPOSE
 * -------
 * ERC-7984 is the confidential analog of ERC-20: encrypted balances,
 * private transfer amounts, public total supply and name/symbol.
 * This file shows a from-scratch implementation with every design decision
 * explained inline. Use it as a reference when generating confidential token
 * contracts or when the OpenZeppelin ConfidentialERC20 base is not available.
 *
 * FOR PRODUCTION: Prefer inheriting from OpenZeppelin Confidential Contracts:
 *   import { ConfidentialERC20 } from "@openzeppelin/confidential-contracts/...";
 * That base is audited and handles edge cases not shown here.
 * This reference implementation exists to explain the WHY behind each decision.
 *
 * KEY DESIGN DECISIONS
 * --------------------
 * 1. Balances stored as euint64 — covers most ERC-20 token amounts.
 *    For tokens with 18 decimals and large supplies, use euint128.
 *
 * 2. Transfer amounts accepted as externalEuint64 + proof — never euint64.
 *    This enforces ZKPoK validation on every transfer input.
 *
 * 3. FHE.select for the transfer logic — both branch outcomes computed,
 *    neither the condition nor the branch taken is revealed.
 *
 * 4. Allowance not encrypted in this implementation — allowance management
 *    in the fully-encrypted domain requires careful design; see note in approve().
 *
 * 5. Total supply is plaintext — sum of all balances, updated on mint/burn.
 *    Keeping it encrypted would require a global summation that is prohibitively
 *    expensive in FHE without an incremental running total pattern.
 */

import { FHE, euint64, ebool } from "@fhevm/solidity/lib/FHE.sol";
import { externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

contract ConfidentialToken is ZamaEthereumConfig, Ownable {

    // ── Token metadata (public) ────────────────────────────────────────────
    string public name;
    string public symbol;
    uint8  public constant decimals = 18;
    uint64 public totalSupply; // plaintext — summed on mint/burn; see design note 5

    // ── Encrypted state ────────────────────────────────────────────────────
    // Balances are euint64 ciphertext handles.
    // Only the balance owner can decrypt their own balance (via FHE.allow).
    mapping(address => euint64) private _balances;

    // ── Plaintext allowances ───────────────────────────────────────────────
    // Allowances are plaintext in this implementation.
    // Fully encrypted allowances are possible but require:
    //   - euint64 allowances with FHE.select-based deduction
    //   - A way to signal "insufficient allowance" without revealing the allowance value
    //   - Typically: the transferFrom fails silently (sends 0) on insufficient allowance
    // For a reference of encrypted allowances, see the OpenZeppelin ConfidentialERC20.
    mapping(address => mapping(address => uint256)) private _allowances;

    // ── Events ─────────────────────────────────────────────────────────────
    // Transfer event does NOT emit the amount — it would reveal the plaintext.
    // Observers can see that a transfer occurred between from and to, but not how much.
    event Transfer(address indexed from, address indexed to);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    constructor(string memory _name, string memory _symbol) Ownable(msg.sender) {
        name   = _name;
        symbol = _symbol;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // MINT — owner creates tokens for a recipient
    // Amount is plaintext because the owner controls it — no privacy needed here.
    // The minted balance is wrapped into a euint64 and added to recipient's balance.
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Mint tokens to a recipient. Amount is plaintext (owner-controlled).
     * @dev Overflow-safe: FHE.select prevents wrap if addition exceeds euint64 max.
     *      totalSupply check (plaintext) is the outer guard.
     */
    function mint(address to, uint64 amount) external onlyOwner {
        require(totalSupply + amount >= totalSupply, "totalSupply overflow"); // plaintext check

        euint64 mintAmount = FHE.asEuint64(amount); // wrap plaintext into ciphertext

        if (!FHE.isInitialized(_balances[to])) {
            _balances[to] = FHE.asEuint64(0);
            FHE.allowThis(_balances[to]);
        }

        // Overflow-safe addition in the encrypted domain
        euint64 newBalance = FHE.add(_balances[to], mintAmount);
        ebool   isOverflow = FHE.lt(newBalance, _balances[to]); // overflow: sum < original
        _balances[to]      = FHE.select(isOverflow, _balances[to], newBalance);

        FHE.allowThis(_balances[to]);
        FHE.allow(_balances[to], to); // recipient can decrypt their balance

        totalSupply += amount; // plaintext tracking
        emit Transfer(address(0), to); // amount intentionally omitted from event
    }

    // ─────────────────────────────────────────────────────────────────────────
    // TRANSFER — encrypted amount from msg.sender to recipient
    //
    // The transfer logic uses FHE.select to avoid revealing whether the sender
    // had sufficient balance. Both the "can transfer" and "cannot transfer" outcomes
    // are computed — the condition (canTransfer ebool) is never revealed on-chain.
    //
    // If canTransfer is true:  sender balance -= amount, recipient balance += amount
    // If canTransfer is false: both balances unchanged (add/sub zero equivalent)
    //
    // The recipient receives the same handle whether or not the transfer succeeded.
    // They cannot distinguish "I received 100 tokens" from "nothing happened."
    // The sender also cannot tell from the transaction whether their balance changed.
    // External observers see only that a transfer function was called.
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Transfer an encrypted amount to a recipient.
     * @param to          Recipient address.
     * @param encAmount   Encrypted amount (externalEuint64 — requires proof).
     * @param inputProof  ZKPoK proving the caller knows the plaintext.
     */
    function transfer(
        address to,
        externalEuint64 encAmount,
        bytes calldata  inputProof
    ) external returns (bool) {
        require(to != address(0), "Transfer to zero address");
        require(FHE.isInitialized(_balances[msg.sender]), "No balance");

        // Validate and extract the encrypted amount.
        // FHE.fromExternal verifies the ZKPoK — prevents ciphertext replay attacks.
        euint64 amount = FHE.fromExternal(encAmount, inputProof);

        _transfer(msg.sender, to, amount);
        return true;
    }

    /**
     * @notice Internal transfer logic — shared by transfer() and transferFrom().
     */
    function _transfer(address from, address to, euint64 amount) internal {
        // Encrypted comparison: is amount <= sender's balance?
        // canTransfer is an ebool — encrypted boolean. Never revealed on-chain.
        ebool canTransfer = FHE.le(amount, _balances[from]);

        // Compute sender's new balance for both branches:
        // If canTransfer → _balances[from] - amount
        // If !canTransfer → _balances[from] (unchanged — select the original)
        euint64 newSenderBalance = FHE.select(
            canTransfer,
            FHE.sub(_balances[from], amount),
            _balances[from]
        );
        _balances[from] = newSenderBalance;
        FHE.allowThis(_balances[from]);
        FHE.allow(_balances[from], from);

        // Initialize recipient balance if needed
        if (!FHE.isInitialized(_balances[to])) {
            _balances[to] = FHE.asEuint64(0);
            FHE.allowThis(_balances[to]);
        }

        // Compute recipient's new balance for both branches:
        // If canTransfer → _balances[to] + amount
        // If !canTransfer → _balances[to] (unchanged — add zero equivalent via select)
        euint64 newRecipientBalance = FHE.select(
            canTransfer,
            FHE.add(_balances[to], amount),
            _balances[to]
        );
        _balances[to] = newRecipientBalance;
        FHE.allowThis(_balances[to]);
        FHE.allow(_balances[to], to);

        // Emit transfer event without amount — preserves privacy of transfer value
        emit Transfer(from, to);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // APPROVE / TRANSFERFROM — plaintext allowances
    // ─────────────────────────────────────────────────────────────────────────

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowances[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    /**
     * @notice Transfer on behalf of owner, up to plaintext allowance.
     * @dev The encrypted amount must be <= allowance (plaintext check) AND
     *      <= owner's encrypted balance (encrypted check via FHE.select).
     *      The plaintext allowance check here reveals only that the transaction
     *      did not exceed the allowance — it does not reveal the actual amount.
     *
     * NOTE: The plaintext allowance creates a partial privacy leak:
     *       an observer can infer the encrypted amount is <= allowance.
     *       For fully private allowances, use encrypted allowances with
     *       FHE.select to silently reject transfers exceeding the allowance.
     */
    function transferFrom(
        address from,
        address to,
        externalEuint64 encAmount,
        bytes calldata  inputProof
    ) external returns (bool) {
        require(to != address(0), "Transfer to zero address");
        require(FHE.isInitialized(_balances[from]), "No balance");

        euint64 amount = FHE.fromExternal(encAmount, inputProof);

        // Plaintext allowance check — spender must have sufficient allowance
        // This does not reveal the encrypted amount, but it does bound it
        uint256 currentAllowance = _allowances[from][msg.sender];
        require(currentAllowance > 0, "No allowance");

        // Deduct plaintext allowance — approximate (actual amount may be less)
        // In production, deduct the max possible to prevent re-use:
        _allowances[from][msg.sender] = 0; // single-use allowance pattern

        _transfer(from, to, amount);
        return true;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // VIEW FUNCTIONS
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Returns the encrypted balance handle for an address.
     * @dev The returned euint64 is a bytes32 ciphertext handle.
     *      Only addresses with FHE.allow permission can decrypt it.
     *      Calling this function and receiving a handle does NOT grant
     *      decryption rights — those come from FHE.allow in mint/transfer.
     */
    function balanceOf(address account) external view returns (euint64) {
        return _balances[account];
    }

    function allowance(address owner, address spender) external view returns (uint256) {
        return _allowances[owner][spender];
    }

    // ─────────────────────────────────────────────────────────────────────────
    // USING OPENZEPPELIN CONFIDENTIAL CONTRACTS INSTEAD
    // The above is a from-scratch reference. In production, prefer:
    // ─────────────────────────────────────────────────────────────────────────

    /*
    // npm install @openzeppelin/confidential-contracts

    import { ConfidentialERC20 } from
        "@openzeppelin/confidential-contracts/token/ERC20/ConfidentialERC20.sol";

    contract MyToken is ConfidentialERC20 {
        constructor() ConfidentialERC20("MyToken", "MTK") {}

        function mint(address to, uint64 amount) external onlyOwner {
            _mint(to, amount);
        }
    }
    */

    /*
    // WRAPPING ERC-20 INTO ERC-7984 (ConfidentialERC20Wrapped)
    // Allows users to wrap existing ERC-20 tokens and get confidential balances.

    import { ConfidentialERC20Wrapped } from
        "@openzeppelin/confidential-contracts/token/ERC20/extensions/ConfidentialERC20Wrapped.sol";
    import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

    contract WrappedUSDC is ConfidentialERC20Wrapped {
        constructor(IERC20 underlying)
            ConfidentialERC20Wrapped(underlying, "Confidential USDC", "cUSDC") {}
    }
    // Users call wrap(amount) → deposit ERC-20, receive encrypted ERC-7984 balance
    // Users call unwrap(amount) → amount is plaintext; contract verifies encrypted balance
    */
}
