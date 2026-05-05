// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

/**
 * @title ConfidentialToken — minimal end-to-end ERC-7984 reference
 * @notice An ownable confidential token built on `@openzeppelin/confidential-contracts ^0.4`.
 *
 * The matching test file demonstrates:
 *   - Owner mints a plaintext amount to a recipient
 *   - Recipient decrypts their own confidentialBalanceOf
 *   - Recipient confidentialTransfer to a third party
 *   - Recipient sets a time-bounded operator
 *   - Operator-driven confidentialTransferFrom
 *
 * IMPORTANT API CALLOUTS (vs ERC-20 priors)
 *   - Constructor: ERC7984(name, symbol, contractURI)  ← THREE strings
 *   - decimals = 6 (hardcoded, not 18)
 *   - confidentialBalanceOf / confidentialTransfer / confidentialTotalSupply
 *   - setOperator(operator, until) — there is no approve(spender, amount)
 *   - _mint takes euint64 — wrap plaintext via FHE.asEuint64 + FHE.allowThis first
 *   - Insufficient balance → silent transfer of 0 (FHESafeMath); no revert.
 *     Watch the ConfidentialTransfer event to see the actual amount moved.
 */

import { ERC7984 } from "@openzeppelin/confidential-contracts/token/ERC7984/ERC7984.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";
import { FHE, euint64 } from "@fhevm/solidity/lib/FHE.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

contract ConfidentialToken is ERC7984, ZamaEthereumConfig, Ownable {
    constructor(
        string memory name_,
        string memory symbol_,
        string memory contractURI_
    )
        ERC7984(name_, symbol_, contractURI_)
        Ownable(msg.sender)
    {}

    /// @notice Owner mints a plaintext amount to a recipient.
    function mint(address to, uint64 plainAmount) external onlyOwner {
        euint64 amount = FHE.asEuint64(plainAmount);
        FHE.allowThis(amount);
        _mint(to, amount);
    }

    /// @notice Owner burns a plaintext amount from a holder. Capped silently
    ///         at the holder's balance — see FHESafeMath.tryDecrease.
    function burn(address from, uint64 plainAmount) external onlyOwner {
        euint64 amount = FHE.asEuint64(plainAmount);
        FHE.allowThis(amount);
        _burn(from, amount);
    }
}
