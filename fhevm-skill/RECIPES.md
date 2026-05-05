# FHEVM Recipes — Prompt-to-Code Templates

Four canonical confidential dApp shapes. Each recipe maps a typical user prompt to a known-good contract pattern with the full ACL + decryption story baked in. Use these as starting templates when an agent encounters a new prompt that resembles one of these shapes.

> Every recipe assumes `pragma solidity ^0.8.27;` and inherits `ZamaEthereumConfig`. Imports are abbreviated for readability — see `examples/end_to_end/` and `examples/01..06_*.sol` for full files.

---

## Recipe 1 — Confidential Counter

**Prompt match**: "Build a confidential counter / private tally / encrypted vote counter."

**Pattern**: Per-user encrypted accumulator. The simplest possible dApp. Use as a learning anchor.

```solidity
import { FHE, euint64, externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract ConfidentialCounter is ZamaEthereumConfig {
    mapping(address => euint64) private _counts;

    function increment(externalEuint64 amount, bytes calldata proof) external {
        euint64 delta = FHE.fromExternal(amount, proof);
        if (!FHE.isInitialized(_counts[msg.sender])) {
            _counts[msg.sender] = FHE.asEuint64(0);
        }
        _counts[msg.sender] = FHE.add(_counts[msg.sender], delta);
        FHE.allowThis(_counts[msg.sender]);
        FHE.allow(_counts[msg.sender], msg.sender);
    }

    function getCount(address owner) external view returns (euint64) {
        return _counts[owner];
    }
}
```

Frontend (Sepolia, Relayer SDK):

```typescript
const input = instance.createEncryptedInput(contractAddress, userAddress);
input.add64(1n);
const { handles, inputProof } = await input.encrypt();
await contract.increment(handles[0], inputProof);

// Read back via the useUserDecrypt hook in FRONTEND.md
const handle = await contract.getCount(userAddress);
const value = await decrypt(handle, contractAddress);
```

Full project: [`examples/end_to_end/`](./examples/end_to_end/).

---

## Recipe 2 — Confidential Voting

**Prompt match**: "Confidential voting / private polling / yes-no vote where individual choices are hidden but the tally is revealed at the end."

**Pattern**: Each voter submits an encrypted ballot (1-bit). Yes/no totals are encrypted accumulators. At the deadline, the contract calls `FHE.makePubliclyDecryptable` on both totals; any client decrypts off-chain and submits the cleartexts back via `FHE.checkSignatures`.

```solidity
import { FHE, ebool, euint64, externalEbool } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract ConfidentialVoting is ZamaEthereumConfig {
    enum Phase { Voting, Tallied, Revealed }

    Phase public phase;
    uint256 public immutable endTime;
    euint64 private _yesVotes;
    euint64 private _noVotes;
    mapping(address => bool) public hasVoted;

    uint64 public clearYes;
    uint64 public clearNo;

    constructor(uint256 votingDuration) {
        endTime = block.timestamp + votingDuration;
        _yesVotes = FHE.asEuint64(0);
        _noVotes = FHE.asEuint64(0);
        FHE.allowThis(_yesVotes);
        FHE.allowThis(_noVotes);
    }

    /// @notice Submit a 1-bit encrypted ballot.
    function vote(externalEbool ballot, bytes calldata proof) external {
        require(phase == Phase.Voting, "voting closed");
        require(block.timestamp < endTime, "voting expired");
        require(!hasVoted[msg.sender], "already voted");

        ebool yes = FHE.fromExternal(ballot, proof);
        // yes == true → +1 to yesVotes, else +1 to noVotes.
        // Branchless: convert ebool → euint64(0|1) and add.
        euint64 yesInc = FHE.asEuint64(yes);
        euint64 noInc = FHE.asEuint64(FHE.not(yes));
        _yesVotes = FHE.add(_yesVotes, yesInc);
        _noVotes = FHE.add(_noVotes, noInc);

        FHE.allowThis(_yesVotes);
        FHE.allowThis(_noVotes);
        hasVoted[msg.sender] = true;
    }

    /// @notice Step 1 of public-decrypt: mark totals as publicly decryptable.
    function endVoting() external {
        require(block.timestamp >= endTime, "voting still open");
        require(phase == Phase.Voting, "already ended");
        FHE.makePubliclyDecryptable(_yesVotes);
        FHE.makePubliclyDecryptable(_noVotes);
        phase = Phase.Tallied;
    }

    /// @notice Step 3 of public-decrypt: anyone submits cleartexts + KMS proof.
    /// The cleartexts are verified against the KMS-signed proof; replay is
    /// blocked by the phase check.
    function revealResult(uint64 _clearYes, uint64 _clearNo, bytes calldata proof) external {
        require(phase == Phase.Tallied, "not tallied yet");
        bytes32[] memory handles = new bytes32[](2);
        handles[0] = FHE.toBytes32(_yesVotes);
        handles[1] = FHE.toBytes32(_noVotes);
        FHE.checkSignatures(handles, abi.encode(_clearYes, _clearNo), proof);
        clearYes = _clearYes;
        clearNo = _clearNo;
        phase = Phase.Revealed;
    }
}
```

Frontend reveal step (Relayer SDK):

```typescript
const yesHandle = await contract.toBytes32YesVotes(); // or read via getter
const noHandle  = await contract.toBytes32NoVotes();
const result = await instance.publicDecrypt([yesHandle, noHandle]);
const yes = result.clearValues[yesHandle] as bigint;
const no  = result.clearValues[noHandle]  as bigint;
await contract.revealResult(yes, no, result.decryptionProof);
```

ACL story: each voter sees nothing about other voters. The contract owns the running totals. The public-decrypt at the end is a deliberate, finalized reveal.

---

## Recipe 3 — Sealed-Bid Auction

**Prompt match**: "Sealed-bid auction / first-price auction / private auction where bids are revealed only at the end and only the winner / winning amount."

**Pattern**: Each bidder submits an encrypted bid. The contract maintains an encrypted `_highestBid` and `_winner` (eaddress) using `FHE.gt` + `FHE.select`. At the deadline, the winner + amount are made publicly decryptable. Losing bids are never revealed.

```solidity
import { FHE, eaddress, euint64, ebool, externalEuint64 }
    from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract SealedBidAuction is ZamaEthereumConfig {
    uint256 public immutable endTime;
    euint64 private _highestBid;
    eaddress private _winner;
    bool public settled;
    uint64 public clearHighestBid;
    address public clearWinner;

    constructor(uint256 duration) {
        endTime = block.timestamp + duration;
        _highestBid = FHE.asEuint64(0);
        _winner = FHE.asEaddress(address(0));
        FHE.allowThis(_highestBid);
        FHE.allowThis(_winner);
    }

    function bid(externalEuint64 encBid, bytes calldata proof) external {
        require(block.timestamp < endTime, "auction closed");
        euint64 b = FHE.fromExternal(encBid, proof);

        // beat = (b > _highestBid)  → ebool
        ebool beat = FHE.gt(b, _highestBid);

        // _highestBid = beat ? b : _highestBid  (encrypted conditional)
        _highestBid = FHE.select(beat, b, _highestBid);

        // _winner = beat ? msg.sender : _winner
        eaddress newAddr = FHE.asEaddress(msg.sender);
        _winner = FHE.select(beat, newAddr, _winner);

        FHE.allowThis(_highestBid);
        FHE.allowThis(_winner);
    }

    /// @notice Mark winner + amount as publicly decryptable.
    function endAuction() external {
        require(block.timestamp >= endTime, "still open");
        require(!settled, "already settled");
        FHE.makePubliclyDecryptable(_highestBid);
        FHE.makePubliclyDecryptable(_winner);
    }

    function settle(uint64 _bid, address _w, bytes calldata proof) external {
        require(!settled, "already settled");
        bytes32[] memory handles = new bytes32[](2);
        handles[0] = FHE.toBytes32(_highestBid);
        handles[1] = FHE.toBytes32(_winner);
        FHE.checkSignatures(handles, abi.encode(_bid, _w), proof);
        clearHighestBid = _bid;
        clearWinner = _w;
        settled = true;
    }
}
```

Notes:
- `eaddress` operations are more expensive in HCU than `euint64` — avoid using `FHE.select` on addresses inside hot paths if you can store an index instead.
- A single bidder sees only their own bid. Loser bids are never revealed — not even on chain.
- Replay protection on `settle` is the `settled` boolean. **Required.**

---

## Recipe 4 — Confidential ERC-7984 Token

**Prompt match**: "Confidential ERC-20 / encrypted balances / private token / ERC-7984."

**Pattern**: Use OpenZeppelin's `ERC7984` base. The base handles encrypted balances, `confidentialTransfer`, time-bounded operators, and `FHESafeMath` overflow guards. Your contract adds business logic (mint policy, fees, hooks).

```solidity
import { ERC7984 } from "@openzeppelin/confidential-contracts/token/ERC7984/ERC7984.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";
import { FHE, euint64 } from "@fhevm/solidity/lib/FHE.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

contract MyConfidentialToken is ERC7984, ZamaEthereumConfig, Ownable {
    constructor()
        ERC7984("My Token", "MTK", "https://my.token/metadata.json")
        Ownable(msg.sender)
    {}

    function mint(address to, uint64 plain) external onlyOwner {
        euint64 amount = FHE.asEuint64(plain);
        FHE.allowThis(amount);
        _mint(to, amount);
    }
}
```

Frontend transfer:

```typescript
const input = instance.createEncryptedInput(tokenAddress, userAddress);
input.add64(amountInBaseUnits); // 6 decimals
const { handles, inputProof } = await input.encrypt();
await token.confidentialTransfer(recipientAddress, handles[0], inputProof);
```

Frontend balance read:

```typescript
const handle = await token.confidentialBalanceOf(userAddress);
const balance = await decrypt(handle, tokenAddress); // useUserDecrypt hook
```

Notes:
- Constructor is `(name, symbol, contractURI)` — three strings.
- `decimals = 6`, hardcoded.
- Methods are `confidentialTransfer`, `confidentialBalanceOf`, `confidentialTransferFrom` — there is no plain `transfer`.
- Approval uses `setOperator(spender, until)` — there is no `approve`.
- Insufficient balance → silent transfer of 0 (deliberate — revert would leak info).

Full project + tests: [`examples/end_to_end/ConfidentialToken.sol`](./examples/end_to_end/ConfidentialToken.sol) + [`ConfidentialToken.test.ts`](./examples/end_to_end/ConfidentialToken.test.ts).

---

## Pattern → Recipe Cheat Sheet

| User prompt phrase | Recipe |
|---|---|
| "private counter / tally / accumulator" | Recipe 1 |
| "yes-no vote / referendum / private poll with public outcome" | Recipe 2 |
| "sealed-bid auction / first-price auction / blind auction" | Recipe 3 |
| "confidential token / private ERC-20 / encrypted balances" | Recipe 4 |
| "confidential lending / privacy-preserving DeFi" | Multi-contract — see `examples/07_real_world_ref.sol` (Privance) |
| "anything more complex" | Compose: counter pattern for accumulators, voting pattern for public reveal, auction pattern for max-tracking, token pattern for custodied value |
