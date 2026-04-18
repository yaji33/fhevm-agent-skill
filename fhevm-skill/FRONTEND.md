# FHEVM Frontend Integration Guide

This guide covers the complete client-side integration for FHEVM contracts: initializing the FHE instance, encrypting user inputs before submission, and decrypting encrypted values returned from the contract.

The Zama Relayer SDK (`@zama-fhe/relayer-sdk`) is the only supported client-side library for production use. Do not use `fhevmjs` directly — it has been superseded.

---

## Architecture Overview

```
User Input (plaintext)
        ↓
  [Relayer SDK]  createEncryptedInput()
        ↓
 Encrypted input + ZKPoK proof
        ↓
  [Smart Contract]  FHE.fromExternal(input, proof)
        ↓
  Encrypted state stored on-chain (bytes32 handle)
        ↓
  [User fetches handle from contract view function]
        ↓
  [Relayer SDK]  userDecryptEuint()
        ↓
  User sees plaintext value (their own data only)
```

Key rules:
- **Encryption is always bound to a specific contract address and user address.** An encrypted input created for Contract A cannot be replayed against Contract B.
- **Decryption requires EIP-712 signing.** The user must sign a request in their wallet. This is a UX step that cannot be skipped.
- **Only the ACL-authorized address can decrypt.** If the contract called `FHE.allow(handle, userAddress)`, only that user can decrypt. If it called `FHE.makePubliclyDecryptable`, anyone can decrypt.

---

## Installation

```bash
npm install @zama-fhe/relayer-sdk
# or
pnpm add @zama-fhe/relayer-sdk
```

**Next.js note**: Add the following to `next.config.ts` to prevent server-side bundle errors:

```typescript
const nextConfig = {
  webpack: (config: any) => {
    config.resolve.fallback = {
      ...config.resolve.fallback,
      fs: false,
      net: false,
      tls: false,
    };
    return config;
  },
};
```

---

## Step 1 — Initialize the FHE Instance

The instance must be created client-side (in the browser) because it needs access to the network provider.

### Simplest setup (Sepolia)

```typescript
import { createInstance, SepoliaConfig } from "@zama-fhe/relayer-sdk";

// Use Zama's pre-built Sepolia config — no manual contract addresses needed
const instance = await createInstance(SepoliaConfig);
```

### Manual config (custom networks)

```typescript
import { createInstance } from "@zama-fhe/relayer-sdk";
import { BrowserProvider } from "ethers";

const provider = new BrowserProvider(window.ethereum);

const instance = await createInstance({
  aclContractAddress: "0x...",
  kmsContractAddress: "0x...",
  inputVerifierContractAddress: "0x...",
  verifyingContractAddressDecryption: "0x...",
  verifyingContractAddressInputVerification: "0x...",
  chainId: 11155111,
  gatewayChainId: 55815,
  network: provider,
});
```

### React hook pattern

```typescript
"use client";
import { createInstance, SepoliaConfig, FhevmInstance } from "@zama-fhe/relayer-sdk";
import { useEffect, useState } from "react";
import { usePublicClient } from "wagmi";

export function useFhevmInstance() {
  const [instance, setInstance] = useState<FhevmInstance | undefined>();
  const [status, setStatus] = useState<"idle" | "loading" | "ready" | "error">("idle");
  const publicClient = usePublicClient();

  useEffect(() => {
    if (!publicClient) return;
    setStatus("loading");
    createInstance(SepoliaConfig)
      .then((inst) => {
        setInstance(inst);
        setStatus("ready");
      })
      .catch((err) => {
        console.error("FHEVM init failed:", err);
        setStatus("error");
      });
  }, [publicClient]);

  return { instance, status };
}
```

---

## Step 2 — Encrypt User Inputs

Before sending encrypted values to a contract function, you must:
1. Create an input builder bound to the contract address + user address
2. Add values to the input (one per encrypted parameter)
3. Call `.encrypt()` to get handles + ZKPoK proof

```typescript
// Create an encrypted input bound to this contract and this user
const input = instance.createEncryptedInput(
  contractAddress,  // address of the contract this input is for
  userAddress       // address of the wallet submitting the tx
);

// Add values — use the method matching your Solidity type
input.addBool(true);           // → externalEbool
input.add8(200);               // → externalEuint8
input.add16(1000);             // → externalEuint16
input.add32(100000);           // → externalEuint32
input.add64(BigInt("1000000")); // → externalEuint64
input.add128(BigInt("1000000000000000000")); // → externalEuint128

// Encrypt — returns handles (one per value) + a single inputProof
const { handles, inputProof } = await input.encrypt();
// handles[0] = first value, handles[1] = second, etc.
// inputProof = ZKPoK proof for all handles in this batch
```

### Sending to a contract (ethers.js)

```typescript
import { BrowserProvider, Contract } from "ethers";

const provider = new BrowserProvider(window.ethereum);
const signer = await provider.getSigner();
const contract = new Contract(contractAddress, contractABI, signer);

// Encrypt a single uint64 value
const input = instance.createEncryptedInput(contractAddress, userAddress);
input.add64(transferAmount);
const { handles, inputProof } = await input.encrypt();

// Pass handle[0] as externalEuint64, inputProof as bytes
const tx = await contract.transfer(recipientAddress, handles[0], inputProof);
await tx.wait();
```

### Sending to a contract (wagmi v2 + viem)

```typescript
import { useWriteContract } from "wagmi";
import { parseAbi } from "viem";

const { writeContractAsync } = useWriteContract();

// Encrypt
const input = instance.createEncryptedInput(contractAddress, userAddress);
input.add64(transferAmount);
const { handles, inputProof } = await input.encrypt();

// Submit
await writeContractAsync({
  address: contractAddress,
  abi: parseAbi(["function transfer(address to, bytes32 handle, bytes calldata proof)"]),
  functionName: "transfer",
  args: [recipientAddress, handles[0], inputProof],
});
```

---

## Step 3 — User Decryption (Private Values)

User decryption is for values that the contract has granted to a specific address via `FHE.allow(handle, userAddress)`. The user must sign a decryption request in their wallet (EIP-712).

### Simple decryption

```typescript
// Get the encrypted handle from the contract
const handle = await contract.getEncryptedBalance(userAddress); // returns bytes32

if (handle === ethers.ZeroHash) {
  // Handle is uninitialized — no value to decrypt
  return;
}

// Decrypt — triggers EIP-712 wallet signature prompt
const clearValue: bigint = await instance.userDecryptEuint({
  handle,           // bytes32 handle from the contract
  contractAddress,  // the contract that issued FHE.allow
  userAddress,      // the address that was granted access
  signer,           // ethers Signer (browser wallet)
});

console.log("Balance:", clearValue); // bigint
```

### React hook pattern (full flow)

```typescript
"use client";
import { useState, useCallback } from "react";
import { FhevmInstance } from "@zama-fhe/relayer-sdk";
import { useEthersSigner } from "./useEthersSigner"; // wagmi → ethers adapter

export function useDecryptBalance(
  instance: FhevmInstance | undefined,
  contractAddress: string
) {
  const [balance, setBalance] = useState<bigint | undefined>();
  const [isDecrypting, setIsDecrypting] = useState(false);
  const [error, setError] = useState<string | undefined>();
  const signer = useEthersSigner();

  const decrypt = useCallback(
    async (handle: string, userAddress: string) => {
      if (!instance || !signer) return;
      if (handle === "0x" + "0".repeat(64)) {
        setBalance(0n);
        return;
      }
      setIsDecrypting(true);
      setError(undefined);
      try {
        const value = await instance.userDecryptEuint({
          handle,
          contractAddress,
          userAddress,
          signer,
        });
        setBalance(value);
      } catch (err: any) {
        setError(err.message ?? "Decryption failed");
      } finally {
        setIsDecrypting(false);
      }
    },
    [instance, signer, contractAddress]
  );

  return { balance, isDecrypting, error, decrypt };
}
```

### Decrypting ebool and eaddress

```typescript
// ebool
const flag: boolean = await instance.userDecryptEbool({
  handle,
  contractAddress,
  userAddress,
  signer,
});

// eaddress
const addr: string = await instance.userDecryptEaddress({
  handle,
  contractAddress,
  userAddress,
  signer,
});
```

---

## Step 4 — Public Decryption (Shared Values)

Public decryption is for values the contract has marked with `FHE.makePubliclyDecryptable(handle)`. Anyone can decrypt them — no wallet signature required from the viewer. However, the decrypted value must be submitted back on-chain with a proof.

### Three-step flow

```typescript
// Step 1: Contract marks handle(s) as publicly decryptable
// (This is done on-chain in your Solidity contract)
// FHE.makePubliclyDecryptable(_winningBid);

// Step 2: Off-chain — any client decrypts
const result = await instance.publicDecrypt([handle1, handle2]);
/*
result = {
  clearValues: {
    [handle1]: bigint,
    [handle2]: bigint,
  },
  decryptionProof: "0x..."
}
*/
const winningBid = result.clearValues[handle1];
const proof = result.decryptionProof;

// Step 3: On-chain — submit decrypted values + proof to the contract
const tx = await contract.finalizeAuction(winningBid, proof);
await tx.wait();
```

### On-chain proof verification (Solidity)

```solidity
function finalizeAuction(uint64 winningBid, bytes calldata decryptionProof) external {
    bytes32[] memory handles = new bytes32[](1);
    handles[0] = FHE.toBytes32(_winningBid);

    // Verifies the decrypted values match the handles signed by the KMS
    FHE.checkSignatures(handles, abi.encode(winningBid), decryptionProof);

    _winner = address(highestBidder);
    _finalPrice = winningBid;
    emit AuctionFinalized(_winner, _finalPrice);
}
```

---

## Wagmi + ethers Adapter

The Relayer SDK expects an ethers.js `Signer`. Wagmi v2 uses viem internally. Use this adapter:

```typescript
// hooks/useEthersSigner.ts
import { useMemo } from "react";
import { useConnectorClient, Config } from "wagmi";
import { providers } from "ethers";
import type { Client, Chain, Transport, Account } from "viem";

function clientToSigner(client: Client<Transport, Chain, Account>) {
  const { account, chain, transport } = client;
  const network = {
    chainId: chain.id,
    name: chain.name,
    ensAddress: chain.contracts?.ensRegistry?.address,
  };
  const provider = new providers.Web3Provider(transport, network);
  return provider.getSigner(account.address);
}

export function useEthersSigner({ chainId }: { chainId?: number } = {}) {
  const { data: client } = useConnectorClient<Config>({ chainId });
  return useMemo(
    () => (client ? clientToSigner(client) : undefined),
    [client]
  );
}
```

---

## Full Example — Confidential Counter

### Contract (`ConfidentialCounter.sol`)

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { FHE, euint64, externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
import { ZamaEthereumConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

contract ConfidentialCounter is ZamaEthereumConfig {
    mapping(address => euint64) private _counts;

    function increment(externalEuint64 amount, bytes calldata proof) external {
        euint64 delta = FHE.fromExternal(amount, proof);
        _counts[msg.sender] = FHE.add(_counts[msg.sender], delta);
        FHE.allowThis(_counts[msg.sender]);
        FHE.allow(_counts[msg.sender], msg.sender);
    }

    function getCount() external view returns (euint64) {
        return _counts[msg.sender];
    }
}
```

### React Component

```typescript
"use client";
import { useState } from "react";
import { useAccount } from "wagmi";
import { useFhevmInstance } from "../hooks/useFhevmInstance";
import { useEthersSigner } from "../hooks/useEthersSigner";
import { Contract } from "ethers";
import COUNTER_ABI from "../abi/ConfidentialCounter.json";

const CONTRACT_ADDRESS = "0x..."; // your deployed contract

export function ConfidentialCounterUI() {
  const { address } = useAccount();
  const { instance, status } = useFhevmInstance();
  const signer = useEthersSigner();
  const [displayCount, setDisplayCount] = useState<bigint | undefined>();
  const [isLoading, setIsLoading] = useState(false);

  async function handleIncrement() {
    if (!instance || !signer || !address) return;
    setIsLoading(true);
    try {
      const contract = new Contract(CONTRACT_ADDRESS, COUNTER_ABI, signer);

      // Encrypt the increment amount
      const input = instance.createEncryptedInput(CONTRACT_ADDRESS, address);
      input.add64(1n);
      const { handles, inputProof } = await input.encrypt();

      // Submit
      const tx = await contract.increment(handles[0], inputProof);
      await tx.wait();
    } finally {
      setIsLoading(false);
    }
  }

  async function handleReveal() {
    if (!instance || !signer || !address) return;
    setIsLoading(true);
    try {
      const contract = new Contract(CONTRACT_ADDRESS, COUNTER_ABI, signer);
      const handle = await contract.getCount();

      // Decrypt — triggers wallet signature
      const value = await instance.userDecryptEuint({
        handle,
        contractAddress: CONTRACT_ADDRESS,
        userAddress: address,
        signer,
      });
      setDisplayCount(value);
    } finally {
      setIsLoading(false);
    }
  }

  if (status !== "ready") return <p>Initializing FHEVM...</p>;

  return (
    <div>
      <button onClick={handleIncrement} disabled={isLoading}>
        Increment (encrypted)
      </button>
      <button onClick={handleReveal} disabled={isLoading}>
        Reveal my count
      </button>
      {displayCount !== undefined && <p>Your count: {displayCount.toString()}</p>}
    </div>
  );
}
```

---

## Common Frontend Errors

### `FhevmInstance is undefined`

**Cause**: Component renders before `createInstance()` resolves. The SDK init is async.

**Fix**: Gate all SDK usage behind `status === "ready"` or `instance !== undefined`.

### `Error: handle is not in ACL for caller`

**Cause**: The contract called `FHE.allowThis` but not `FHE.allow(handle, userAddress)`, so the user has no decryption rights.

**Fix**: In the contract, add `FHE.allow(handle, userAddress)` after every state write that the user needs to decrypt.

### `userDecryptEuint returns 0n`

**Cause 1**: Handle is `bytes32(0)` — the encrypted state was never written (uninitialized).  
**Cause 2**: `FHE.allow(handle, userAddress)` was never called for this user.

**Fix**: Check if the handle is `ZeroHash` before decrypting. Verify the contract calls `FHE.allow` in the right transaction.

### `Error: user rejected the request`

**Cause**: The user cancelled the EIP-712 wallet signature required for decryption.

**Fix**: This is expected UX. Explain to the user that they must sign the decryption request in their wallet to view their private data. Add clear UI messaging before triggering `userDecryptEuint`.

### `Cannot read properties of undefined (reading 'encrypt')`

**Cause**: SDK version mismatch between `@zama-fhe/relayer-sdk` and `@fhevm/hardhat-plugin`.

**Fix**: Ensure both packages are from the same compatible series. Check `SETUP.md` for verified version combinations.

### Next.js `Module not found: Can't resolve 'fs'`

**Cause**: The SDK tries to use Node.js built-ins in a client-side bundle.

**Fix**: Add the `webpack` fallback config to `next.config.ts` (shown in the Installation section above).

---

## Security Considerations

### Input binding prevents replay attacks

Inputs created for Contract A cannot be submitted to Contract B. This is enforced by the ZKPoK — the proof binds the encrypted handle to the specific `(contractAddress, userAddress)` pair. Never reuse handles across contracts.

### ACL is the privacy boundary

The contract controls who can decrypt what. If a contract calls `FHE.makePubliclyDecryptable(handle)`, the value becomes permanently public. There is no way to un-publish it. Design public decryption for finalized, non-sensitive aggregates only (e.g., final vote tally, auction winner).

### Signature phishing

`userDecryptEuint` triggers an EIP-712 signature. Users should always verify the signing domain (contract name, chain ID, contract address) matches what they expect before signing. Display this context in your dApp UI.

### No sensitive data in events

Events are public. Never emit encrypted handles alongside any plaintext that could correlate to the encrypted value. Emit only what is needed for indexing.

---

## Reference Implementation

See `useMarketplace.ts` in the Privance project for a production example using wagmi + ethers + the Relayer SDK with:
- Multiple encrypted inputs in a single transaction
- User decryption of a `euint64` credit score
- User decryption of an `ebool` loan match result
- Conditional UI rendering based on decryption status
- Error handling for all SDK failure modes
