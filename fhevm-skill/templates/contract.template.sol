// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

/**
 * @title {{ContractName}}
 * @notice {{One-line description of what this contract does}}
 *
 * FILL IN BEFORE WRITING ANY LOGIC
 * ---------------------------------
 * 1. Replace {{ContractName}} with your contract name.
 * 2. List every encrypted state variable and its type:
 *    - What is its value range? (determines which euintX to use)
 *    - Who can decrypt it? (determines FHE.allow recipients)
 *    - Which contracts read it in future txs? (determines FHE.allowThis callers)
 * 3. List every function that writes encrypted state.
 *    For each: who calls it, what does it store, who needs to decrypt the result?
 * 4. List every cross-contract FHE operation.
 *    For each: does the receiving contract store the handle? (allow vs allowTransient)
 * 5. Draw the caller graph for all sensitive functions before writing deploy scripts.
 *
 * TYPE SELECTION CHECKLIST
 * ------------------------
 * Before declaring any state variable, verify:
 * [ ] Is this actually sensitive? If not, use a plaintext uint.
 * [ ] What is the maximum possible value? → pick the smallest euintX that fits.
 * [ ] Does this value participate in arithmetic? → euint8 through euint128 support all ops.
 * [ ] Is this a flag / match result? → ebool (cheapest, 2 bits)
 * [ ] Is this an address? → eaddress (eq, ne, select only — no arithmetic)
 * [ ] If euint256: can it be any smaller type? (euint256 has no add/mul/compare)
 */

// ── IMPORTS — required ────────────────────────────────────────────────────────
// Always import both the types and the external input types.
// Add only the types you actually use — unused imports waste compilation time.
import { FHE, ebool, euint8, euint16, euint32, euint64, euint128, eaddress } from "@fhevm/solidity/lib/FHE.sol";
import { externalEbool, externalEuint8, externalEuint16, externalEuint32, externalEuint64, externalEuint128, externalEaddress } from "@fhevm/solidity/lib/FHE.sol";

// REQUIRED: Every FHEVM contract must inherit ZamaEthereumConfig.
// Without it, all FHE operations silently no-op on Sepolia.
// ZamaEthereumConfig.constructor() calls FHE.setCoprocessor() with the correct
// network addresses — you do not need to call anything extra in your constructor.
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

// Optional: OpenZeppelin for access control, reentrancy guard, etc.
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/security/ReentrancyGuard.sol";

contract {{ContractName}} is ZamaEthereumConfig, Ownable, ReentrancyGuard {

    // ── EVENTS ───────────────────────────────────────────────────────────────
    // Do NOT emit encrypted values in events — they reveal ciphertext handles
    // publicly, which is acceptable (handles are pointers, not values), but
    // think carefully about what metadata is useful vs. what leaks information.
    // Example: emitting `from` and `to` in a transfer event is a metadata leak
    // even without the amount. Design event schemas with privacy in mind.
    event {{EventName}}(address indexed {{param}});

    // ── STATE — ENCRYPTED ─────────────────────────────────────────────────────
    // Encrypted state variables are bytes32 handles under the hood.
    // They start as bytes32(0) (uninitialized). Always check FHE.isInitialized
    // before operating on stored handles in functions other than the one that
    // first initializes them.
    //
    // ACL REQUIREMENT: Every handle stored here needs FHE.allowThis called
    // after the FHE operation that produces it, in the same transaction.
    // Add FHE.allow(handle, userAddress) for each address that must decrypt it.

    // mapping(address => euint64) private _{{fieldName}};      // per-user encrypted state
    // euint64 private _{{globalField}};                         // contract-level encrypted state
    // mapping(uint256 => ebool) private _{{resultField}};       // indexed encrypted results

    // ── STATE — PLAINTEXT ─────────────────────────────────────────────────────
    // Keep plaintext only when the value is not sensitive.
    // Collateral amounts, IDs, timestamps, status flags — often fine as plaintext.
    // If in doubt: if the value appears in a transaction receipt and leaks
    // meaningful information, it should be encrypted.

    // uint256 private _nextId;
    // mapping(address => uint256) private _plainValue;

    // ── CONSTRUCTOR ──────────────────────────────────────────────────────────
    // ZamaEthereumConfig's constructor runs first (C3 linearization).
    // You do not need to call FHE.setCoprocessor() — ZamaEthereumConfig does it.
    // Initialize any encrypted state variables to explicit values here if
    // they will be read before the first user write (prevents uninitialized reads).

    constructor() Ownable(msg.sender) {
        // Example: explicitly initialize a contract-level counter
        // _globalCounter = FHE.asEuint64(0);
        // FHE.allowThis(_globalCounter);
        // Do NOT leave encrypted state that will be read before first write
        // as bytes32(0) — FHE.isInitialized will return false, which is the
        // correct guard, but it requires every reader to check initialization.
    }

    // ── WRITE FUNCTIONS ──────────────────────────────────────────────────────
    // Every write function that touches encrypted state must follow this pattern:
    //
    // 1. Validate input: FHE.fromExternal(externalInput, inputProof)
    // 2. Check initialization if reading existing state: FHE.isInitialized(handle)
    // 3. Perform FHE operations: FHE.add, FHE.select, FHE.ge, etc.
    // 4. Store result: _state[key] = result
    // 5. Grant permissions immediately after — do not defer:
    //    FHE.allowThis(result)              ← required for future tx reads
    //    FHE.allow(result, authorizedAddr)  ← for each address that decrypts
    //
    // Never skip step 5. Never defer step 5 to another function.

    /**
     * @notice {{Describe what this function does and who calls it}}
     * @param encInput  Encrypted input from msg.sender (validated by FHE.fromExternal)
     * @param inputProof  ZKPoK proving msg.sender knows the plaintext
     */
    function {{writeFunctionName}}(
        externalEuint64 encInput,
        bytes calldata  inputProof
    ) external nonReentrant {
        // ── Input validation ─────────────────────────────────────────────────
        // Always use FHE.fromExternal — never accept raw euint64 as a parameter.
        // fromExternal validates the ZKPoK, rejecting ciphertext replay attacks.
        euint64 input = FHE.fromExternal(encInput, inputProof);

        // ── Initialization guard ──────────────────────────────────────────────
        // if (!FHE.isInitialized(_state[msg.sender])) {
        //     _state[msg.sender] = FHE.asEuint64(0);
        //     FHE.allowThis(_state[msg.sender]);
        // }

        // ── FHE operation ─────────────────────────────────────────────────────
        // Replace with your actual logic.
        // Remember:
        //   - No if/else on ebool — use FHE.select
        //   - No FHE.decrypt — decryption is always off-chain
        //   - FHE.div/rem require plaintext rhs
        //   - FHE arithmetic wraps on overflow — guard with FHE.select if needed
        euint64 result = input; // placeholder — replace with actual FHE logic

        // ── Store and grant permissions ────────────────────────────────────────
        // _state[msg.sender] = result;
        // FHE.allowThis(_state[msg.sender]);        // ← REQUIRED: future tx access
        // FHE.allow(_state[msg.sender], msg.sender); // ← for user decryption

        // Emit event — no encrypted values in event args
        // emit {{EventName}}(msg.sender);
    }

    // ── READ FUNCTIONS ────────────────────────────────────────────────────────
    // View functions return ciphertext handles (bytes32 pointers).
    // The caller can only decrypt the returned handle if FHE.allow was
    // previously called for their address. Returning a handle does NOT
    // grant decryption rights — ACL grants happen in write functions.
    //
    // Document which addresses can decrypt each return value.

    /**
     * @notice Returns the encrypted {{fieldName}} for an address.
     * @dev Caller can decrypt only if FHE.allow was called for their address
     *      in a prior {{writeFunctionName}} transaction.
     */
    function get{{FieldName}}(address owner) external view returns (euint64) {
        return _{{fieldName}}[owner]; // replace with actual state
    }

    // ── CROSS-CONTRACT CALLS ──────────────────────────────────────────────────
    // When passing encrypted handles to another contract:
    //
    // If the receiving contract STORES the handle for later txs:
    //   FHE.allow(handle, address(otherContract));   // persistent
    //   otherContract.process(handle);
    //
    // If the receiving contract USES and DISCARDS the handle in this tx:
    //   FHE.allowTransient(handle, address(otherContract));  // single-tx only
    //   otherContract.process(handle);
    //
    // The distinction: does the callee's code write the handle to state?
    //   → Yes → FHE.allow (persistent)
    //   → No  → FHE.allowTransient (transient, cheaper)

    // ── ADMIN ─────────────────────────────────────────────────────────────────

    // function {{adminSetter}}({{params}}) external onlyOwner {
    //     {{adminField}} = {{value}};
    // }

}
