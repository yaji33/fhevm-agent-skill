// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

/**
 * @title ConfidentialCounter
 * @notice Smallest possible end-to-end FHEVM contract. Each user has a private
 *         counter that they alone can decrypt. Increments are encrypted and
 *         submitted with a ZKPoK proof from the Relayer SDK.
 *
 * @dev This contract demonstrates the FOUR mandatory FHEVM patterns. If any of
 *      these are missing in derived contracts, decryption will fail silently:
 *
 *      1. Inherit ZamaEthereumConfig — wires up coprocessor, gateway, and
 *         input verifier addresses for both Sepolia and Mainnet automatically.
 *      2. Convert externalEuintXX → euintXX with FHE.fromExternal(input, proof)
 *         on every external write path. Never store externalEuintXX directly.
 *      3. After EVERY write to encrypted state:
 *           - FHE.allowThis(handle)        — keep the contract able to read it
 *           - FHE.allow(handle, msg.sender) — let the user decrypt their value
 *      4. Initialize encrypted storage with FHE.asEuint64(0) on first use,
 *         OR check FHE.isInitialized before reading.
 */

import { FHE, euint64, externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract ConfidentialCounter is ZamaEthereumConfig {
    /// @dev Per-address encrypted counter. The bytes32 handle persists across
    ///      txs; the underlying ciphertext lives in the coprocessor.
    mapping(address => euint64) private _counts;

    event Incremented(address indexed user);

    /**
     * @notice Increment the caller's counter by an encrypted amount.
     * @param amount The encrypted increment delta (externalEuint64 from the SDK).
     * @param proof  The ZKPoK proof binding (amount, this contract, msg.sender).
     */
    function increment(externalEuint64 amount, bytes calldata proof) external {
        // 1. Validate + import the encrypted input.
        //    fromExternal verifies the proof binds to (this, msg.sender) and
        //    grants the contract transient ACL access to the imported handle.
        euint64 delta = FHE.fromExternal(amount, proof);

        // 2. Initialize the user's counter on first use. Without this, the
        //    handle is bytes32(0) and FHE.add reverts with "ciphertext not initialized".
        if (!FHE.isInitialized(_counts[msg.sender])) {
            _counts[msg.sender] = FHE.asEuint64(0);
        }

        // 3. Compute the new value. Result is a freshly minted handle that
        //    has NO acl entries until we add them — see step 4.
        _counts[msg.sender] = FHE.add(_counts[msg.sender], delta);

        // 4. Authorize the contract (so subsequent calls can read the handle)
        //    and the user (so they can call userDecrypt off-chain).
        FHE.allowThis(_counts[msg.sender]);
        FHE.allow(_counts[msg.sender], msg.sender);

        emit Incremented(msg.sender);
    }

    /// @notice Returns the caller's encrypted counter handle. Public view —
    /// returning the handle leaks nothing; the cipher is decryptable only by
    /// addresses authorized via FHE.allow.
    function getCount(address owner) external view returns (euint64) {
        return _counts[owner];
    }

    /// @notice Reset to zero. Demonstrates the "always re-grant ACL after a
    ///         write" rule — even when the value is just `FHE.asEuint64(0)`,
    ///         it is a fresh handle with no ACL entries.
    function reset() external {
        _counts[msg.sender] = FHE.asEuint64(0);
        FHE.allowThis(_counts[msg.sender]);
        FHE.allow(_counts[msg.sender], msg.sender);
    }
}
