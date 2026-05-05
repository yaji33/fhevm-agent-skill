# FHEVM Frontend Integration Guide

This guide covers the complete client-side integration for FHEVM contracts: initializing the FHE instance, encrypting user inputs before submission, and decrypting encrypted values returned from the contract.

The Zama Relayer SDK (`@zama-fhe/relayer-sdk`) is the only supported client-side library for production use. Do not use the legacy `fhevmjs` package — it has been superseded.

> **Hardhat plugin API ≠ Relayer SDK API.** The Hardhat plugin (`fhevm.userDecryptEuint`, `fhevm.userDecryptEbool`, `fhevm.userDecryptEaddress`) exists only in tests and abstracts the EIP-712 step. In a real frontend you use the **Relayer SDK** which has a single `instance.userDecrypt(...)` method and requires manual keypair generation + EIP-712 signing. The two surfaces look similar but are not interchangeable. Mixing them is the #1 source of "my dApp works in tests but not on Sepolia" bugs.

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
  [Relayer SDK]  generateKeypair → createEIP712 → signTypedData → userDecrypt
        ↓
  User sees plaintext value (their own data only)
```

Key rules:
- **Encryption is always bound to a specific contract address and user address.** An encrypted input created for Contract A cannot be replayed against Contract B.
- **Decryption requires EIP-712 signing.** The user must sign a typed-data request in their wallet. This is a UX step that cannot be skipped.
- **Only the ACL-authorized address can decrypt.** If the contract called `FHE.allow(handle, userAddress)`, only that user can decrypt. If it called `FHE.makePubliclyDecryptable`, anyone can decrypt.

---

## Installation

```bash
npm install @zama-fhe/relayer-sdk ethers wagmi viem
# or
pnpm add @zama-fhe/relayer-sdk ethers wagmi viem
```

### Next.js setup (`next.config.ts`)

The Relayer SDK loads `tfhe` and `kms` WebAssembly modules. Next.js needs three things to bundle it correctly:

```typescript
import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // 1. Tell Next.js to compile the SDK rather than treat it as a pre-built ES module
  transpilePackages: ["@zama-fhe/relayer-sdk"],

  webpack: (config) => {
    // 2. Enable WebAssembly loading (the SDK is a WASM-backed library)
    config.experiments = {
      ...config.experiments,
      asyncWebAssembly: true,
      layers: true,
    };

    // 3. Stub Node.js-only modules that the SDK references conditionally
    config.resolve.fallback = {
      ...config.resolve.fallback,
      fs: false,
      net: false,
      tls: false,
    };

    return config;
  },
};

export default nextConfig;
```

If the SDK throws `Module not found: Can't resolve 'fs'` or `WebAssembly module is included in initial chunk` after this, also try:

```typescript
// Add to nextConfig.webpack callback before returning config:
config.module.rules.push({
  test: /\.wasm$/,
  type: "webassembly/async",
});
```

For non-Next.js bundlers (Vite, etc.), the SDK ships an alternate bundle: `import { createInstance, SepoliaConfig } from "@zama-fhe/relayer-sdk/bundle";` which inlines the WASM as base64.

---

## Step 1 — Initialize the FHE Instance

The instance must be created client-side because it needs an EIP-1193 provider (browser wallet) or RPC URL.

> **`SepoliaConfig` is a partial preset.** You **must** spread it and add `network`. Calling `createInstance(SepoliaConfig)` directly throws.

### Sepolia (testnet — open Relayer, no auth)

```typescript
import { createInstance, SepoliaConfig } from "@zama-fhe/relayer-sdk";

// Browser wallet (recommended)
const instance = await createInstance({
  ...SepoliaConfig,
  network: window.ethereum,
});

// Or a public RPC (Node / SSR)
const instance = await createInstance({
  ...SepoliaConfig,
  network: "https://ethereum-sepolia-rpc.publicnode.com",
});
```

### Mainnet (requires Zama API key)

```typescript
import { createInstance, MainnetConfig } from "@zama-fhe/relayer-sdk";

const instance = await createInstance({
  ...MainnetConfig,
  network: window.ethereum,
  auth: {
    __type: "ApiKeyHeader",
    value: process.env.NEXT_PUBLIC_ZAMA_API_KEY!,
  },
});
```

### Manual config (custom networks / verifying contract addresses)

```typescript
import { createInstance } from "@zama-fhe/relayer-sdk";

// Sepolia values for reference; replace per network.
// All addresses verified at https://docs.zama.org/protocol/solidity-guides/smart-contract/configure/contract_addresses
const instance = await createInstance({
  aclContractAddress:                          "0xf0Ffdc93b7E186bC2f8CB3dAA75D86d1930A433D",
  kmsContractAddress:                          "0xbE0E383937d564D7FF0BC3b46c51f0bF8d5C311A",
  inputVerifierContractAddress:                "0xBBC1fFCdc7C316aAAd72E807D9b0272BE8F84DA0",
  verifyingContractAddressDecryption:          "0x5D8BD78e2ea6bbE41f26dFe9fdaEAa349e077478",
  verifyingContractAddressInputVerification:   "0x483b9dE06E4E4C7D35CCf5837A1668487406D955",
  chainId:        11155111, // Sepolia
  gatewayChainId: 10901,    // ← correct value; older docs sometimes show 55815
  network:        window.ethereum,
  relayerUrl:     "https://relayer.testnet.zama.org",
});
```

### React hook — `useFhevmInstance`

```typescript
"use client";
import { createInstance, SepoliaConfig, type FhevmInstance } from "@zama-fhe/relayer-sdk";
import { useEffect, useState } from "react";

type Status = "idle" | "loading" | "ready" | "error";

export function useFhevmInstance() {
  const [instance, setInstance] = useState<FhevmInstance>();
  const [status, setStatus] = useState<Status>("idle");
  const [error, setError] = useState<Error>();

  useEffect(() => {
    if (typeof window === "undefined" || !(window as any).ethereum) return;
    let cancelled = false;
    setStatus("loading");
    createInstance({ ...SepoliaConfig, network: (window as any).ethereum })
      .then((inst) => {
        if (cancelled) return;
        setInstance(inst);
        setStatus("ready");
      })
      .catch((err) => {
        if (cancelled) return;
        setError(err);
        setStatus("error");
      });
    return () => { cancelled = true; };
  }, []);

  return { instance, status, error };
}
```

---

## Step 2 — Encrypt User Inputs

Before sending encrypted values to a contract function, you must:
1. Create an input builder bound to the contract address + user address
2. Add values to the input (one per encrypted parameter, in the same order the function expects them)
3. Call `.encrypt()` to get handles + a single ZKPoK proof covering the whole batch

```typescript
const input = instance.createEncryptedInput(
  contractAddress,  // address of the contract this input is for
  userAddress       // address of the wallet submitting the tx
);

input.addBool(true);                          // → externalEbool
input.add8(200);                              // → externalEuint8
input.add16(1000);                            // → externalEuint16
input.add32(100_000);                         // → externalEuint32
input.add64(BigInt("1000000"));               // → externalEuint64
input.add128(BigInt("1000000000000000000"));  // → externalEuint128
input.addAddress("0xAbCd...1234");            // → externalEaddress

const { handles, inputProof } = await input.encrypt();
// handles[0] = first added value, handles[1] = second, etc.
// inputProof = single ZKPoK proof for ALL handles in this input
```

> **Batch limit reminder**: All handles produced by one `encrypt()` call share one proof. Keep batch sizes reasonable. The same 2048-bit cap applies indirectly — if a single contract call accepts 32 `euint64` inputs, you are at the practical batch ceiling.

### Sending to a contract (ethers.js)

```typescript
import { BrowserProvider, Contract } from "ethers";

const provider = new BrowserProvider(window.ethereum);
const signer = await provider.getSigner();
const contract = new Contract(contractAddress, contractABI, signer);

const input = instance.createEncryptedInput(contractAddress, userAddress);
input.add64(transferAmount);
const { handles, inputProof } = await input.encrypt();

const tx = await contract.transfer(recipientAddress, handles[0], inputProof);
await tx.wait();
```

### Sending to a contract (wagmi v2 + viem)

```typescript
import { useWriteContract } from "wagmi";

const { writeContractAsync } = useWriteContract();

const input = instance.createEncryptedInput(contractAddress, userAddress);
input.add64(transferAmount);
const { handles, inputProof } = await input.encrypt();

await writeContractAsync({
  address: contractAddress as `0x${string}`,
  abi: tokenAbi,
  functionName: "transfer",
  args: [recipientAddress, handles[0] as `0x${string}`, inputProof as `0x${string}`],
});
```

---

## Step 3 — User Decryption (Private Values)

User decryption is for values the contract has granted to a specific address via `FHE.allow(handle, userAddress)`. The user must sign a typed-data request (EIP-712) in their wallet. The KMS threshold-decrypts and re-encrypts the result under an ephemeral keypair the SDK generates — only the requesting user can read the plaintext.

> **There is no `instance.userDecryptEuint({...})` shorthand.** The SDK has a single `instance.userDecrypt(...)` method that takes a list of `(handle, contractAddress)` pairs and returns a `Record<handle, bigint | boolean | hex>`. Type narrowing happens automatically from the handle's metadata.

### Six-step Sepolia flow

```typescript
import { type FhevmInstance } from "@zama-fhe/relayer-sdk";
import { type Signer } from "ethers";

async function userDecrypt(
  instance: FhevmInstance,
  signer: Signer,                           // ethers signer from the browser wallet
  handle: string,                           // bytes32 handle from the contract
  contractAddress: string,                  // contract that issued FHE.allow(handle, signer)
): Promise<bigint | boolean | string> {
  // 1. Generate an ephemeral keypair for this decryption session.
  //    The KMS will re-encrypt the result under this public key — only this client can read it.
  const keypair = instance.generateKeypair();

  // 2. Build the (handle, contract) pair list. You can decrypt multiple at once.
  const handleContractPairs = [{ handle, contractAddress }];

  // 3. Bound the authorization in time. EIP-712 carries (start, duration) so
  //    the same signature can authorize multiple decryptions within the window.
  const startTimeStamp = Math.floor(Date.now() / 1000).toString();
  const durationDays = "10";
  const contractAddresses = [contractAddress];

  // 4. Build the EIP-712 typed-data payload.
  const eip712 = instance.createEIP712(
    keypair.publicKey,
    contractAddresses,
    startTimeStamp,
    durationDays,
  );

  // 5. User signs in their wallet. This is the only UX prompt.
  const signature = await signer.signTypedData(
    eip712.domain,
    { UserDecryptRequestVerification: eip712.types.UserDecryptRequestVerification },
    eip712.message,
  );

  // 6. Submit to the Relayer. Note: the SDK expects the signature WITHOUT the 0x prefix.
  const result = await instance.userDecrypt(
    handleContractPairs,
    keypair.privateKey,
    keypair.publicKey,
    signature.replace("0x", ""),
    contractAddresses,
    await signer.getAddress(),
    startTimeStamp,
    durationDays,
  );

  return result[handle];
}
```

### React hook — `useUserDecrypt` (with caching)

EIP-712 signing prompts every call unless you cache. This hook caches the signature for `durationDays` so the user signs once per session.

```typescript
"use client";
import { useCallback, useRef, useState } from "react";
import { type FhevmInstance } from "@zama-fhe/relayer-sdk";
import { type Signer } from "ethers";

type DecryptedValue = bigint | boolean | string;

type Cache = {
  keypair: { privateKey: string; publicKey: string };
  signature: string; // already stripped of 0x
  startTimeStamp: string;
  durationDays: string;
  contractAddresses: string[];
  signerAddress: string;
};

export function useUserDecrypt(instance: FhevmInstance | undefined, signer: Signer | undefined) {
  const cacheRef = useRef<Cache | undefined>(undefined);
  const [isDecrypting, setIsDecrypting] = useState(false);
  const [error, setError] = useState<string | undefined>();

  const ensureSession = useCallback(
    async (contractAddresses: string[]): Promise<Cache> => {
      if (!instance || !signer) throw new Error("FHEVM instance or signer not ready");

      // Reuse cached session if it covers all requested contracts and is still in the validity window
      const now = Math.floor(Date.now() / 1000);
      const c = cacheRef.current;
      if (
        c &&
        contractAddresses.every((addr) => c.contractAddresses.includes(addr)) &&
        now - Number(c.startTimeStamp) < Number(c.durationDays) * 86_400
      ) {
        return c;
      }

      const keypair = instance.generateKeypair();
      const startTimeStamp = now.toString();
      const durationDays = "10";

      const eip712 = instance.createEIP712(
        keypair.publicKey,
        contractAddresses,
        startTimeStamp,
        durationDays,
      );
      const signature = await signer.signTypedData(
        eip712.domain,
        { UserDecryptRequestVerification: eip712.types.UserDecryptRequestVerification },
        eip712.message,
      );
      const signerAddress = await signer.getAddress();

      const session: Cache = {
        keypair,
        signature: signature.replace("0x", ""),
        startTimeStamp,
        durationDays,
        contractAddresses,
        signerAddress,
      };
      cacheRef.current = session;
      return session;
    },
    [instance, signer],
  );

  const decrypt = useCallback(
    async (
      handle: string,
      contractAddress: string,
    ): Promise<DecryptedValue | undefined> => {
      if (!instance || !signer) return undefined;
      // bytes32(0) means uninitialized — short-circuit, do not prompt the user.
      if (
        handle === "0x" + "0".repeat(64) ||
        handle === "0x0000000000000000000000000000000000000000000000000000000000000000"
      ) {
        return 0n;
      }
      setIsDecrypting(true);
      setError(undefined);
      try {
        const session = await ensureSession([contractAddress]);
        const result = await instance.userDecrypt(
          [{ handle, contractAddress }],
          session.keypair.privateKey,
          session.keypair.publicKey,
          session.signature,
          session.contractAddresses,
          session.signerAddress,
          session.startTimeStamp,
          session.durationDays,
        );
        return result[handle];
      } catch (err: unknown) {
        const msg = err instanceof Error ? err.message : "Decryption failed";
        setError(msg);
        return undefined;
      } finally {
        setIsDecrypting(false);
      }
    },
    [instance, signer, ensureSession],
  );

  const decryptMany = useCallback(
    async (
      pairs: { handle: string; contractAddress: string }[],
    ): Promise<Record<string, DecryptedValue> | undefined> => {
      if (!instance || !signer || pairs.length === 0) return undefined;
      setIsDecrypting(true);
      setError(undefined);
      try {
        const contractAddresses = Array.from(new Set(pairs.map((p) => p.contractAddress)));
        const session = await ensureSession(contractAddresses);
        return await instance.userDecrypt(
          pairs,
          session.keypair.privateKey,
          session.keypair.publicKey,
          session.signature,
          session.contractAddresses,
          session.signerAddress,
          session.startTimeStamp,
          session.durationDays,
        );
      } catch (err: unknown) {
        const msg = err instanceof Error ? err.message : "Decryption failed";
        setError(msg);
        return undefined;
      } finally {
        setIsDecrypting(false);
      }
    },
    [instance, signer, ensureSession],
  );

  return { decrypt, decryptMany, isDecrypting, error };
}
```

---

## Step 4 — Public Decryption (Shared Values)

Public decryption is for values the contract has marked with `FHE.makePubliclyDecryptable(handle)`. Anyone can decrypt them — no wallet signature required. The decrypted values must be submitted back on-chain together with the KMS proof.

### Three-step flow

```typescript
// Step 1: Contract called FHE.makePubliclyDecryptable(handle1) and (handle2) in a prior tx.

// Step 2: Off-chain — any client can decrypt
const result = await instance.publicDecrypt([handle1, handle2]);
// result = {
//   clearValues:           { [handle1]: bigint|boolean|string, [handle2]: ... },
//   abiEncodedClearValues: "0x...",
//   decryptionProof:       "0x...",
// }

// Step 3: On-chain — submit the cleartext values + proof.
// Pass cleartext values in the order your contract function expects.
// The contract internally rebuilds abiEncoded with abi.encode(...) and calls
// FHE.checkSignatures(handles, abiEncoded, proof).
//
// CRITICAL: Order in publicDecrypt([h1, h2]) must match order in your
// contract's abi.encode(value1, value2). The proof is bound to the order.
const tx = await contract.finalize(
  result.clearValues[handle1],
  result.clearValues[handle2],
  result.decryptionProof,
);
await tx.wait();
```

### On-chain proof verification (Solidity)

```solidity
function finalize(uint64 clearBid, address clearWinner, bytes calldata decryptionProof) external {
    require(!_isFinalized, "already finalized"); // replay protection — required

    bytes32[] memory handles = new bytes32[](2);
    handles[0] = FHE.toBytes32(_highestBid);   // must match order used off-chain
    handles[1] = FHE.toBytes32(_winner);

    // abi.encode order must mirror handles array order
    FHE.checkSignatures(handles, abi.encode(clearBid, clearWinner), decryptionProof);

    _isFinalized = true;
    // safe to use cleartext values now
}
```

> **Replay protection is your responsibility.** `FHE.checkSignatures` only verifies that the proof matches the (handles, cleartexts) tuple — it does not prevent the same proof from being submitted twice. Always gate `checkSignatures` with a `_isFinalized` flag (or per-id flag for parameterized reveals).

---

## Wagmi + ethers Adapter

The Relayer SDK expects an ethers.js `Signer`. Wagmi v2 uses viem internally. Use this adapter:

```typescript
// hooks/useEthersSigner.ts
import { useMemo } from "react";
import { useConnectorClient, type Config } from "wagmi";
import { BrowserProvider, JsonRpcSigner } from "ethers";
import type { Account, Chain, Client, Transport } from "viem";

function clientToSigner(client: Client<Transport, Chain, Account>) {
  const { account, chain, transport } = client;
  const network = {
    chainId: chain.id,
    name: chain.name,
    ensAddress: chain.contracts?.ensRegistry?.address,
  };
  const provider = new BrowserProvider(transport, network);
  return new JsonRpcSigner(provider, account.address);
}

export function useEthersSigner({ chainId }: { chainId?: number } = {}) {
  const { data: client } = useConnectorClient<Config>({ chainId });
  return useMemo(() => (client ? clientToSigner(client) : undefined), [client]);
}
```

---

## Full Example — Confidential Counter

### Contract (`ConfidentialCounter.sol`)

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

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

### React component

```typescript
"use client";
import { useState } from "react";
import { useAccount } from "wagmi";
import { Contract, ZeroHash } from "ethers";
import { useFhevmInstance } from "../hooks/useFhevmInstance";
import { useEthersSigner } from "../hooks/useEthersSigner";
import { useUserDecrypt } from "../hooks/useUserDecrypt";
import COUNTER_ABI from "../abi/ConfidentialCounter.json";

const CONTRACT_ADDRESS = "0x..."; // your deployed address

export function ConfidentialCounterUI() {
  const { address } = useAccount();
  const { instance, status } = useFhevmInstance();
  const signer = useEthersSigner();
  const { decrypt, isDecrypting } = useUserDecrypt(instance, signer);
  const [count, setCount] = useState<bigint>();
  const [busy, setBusy] = useState(false);

  async function handleIncrement() {
    if (!instance || !signer || !address) return;
    setBusy(true);
    try {
      const contract = new Contract(CONTRACT_ADDRESS, COUNTER_ABI, signer);

      const input = instance.createEncryptedInput(CONTRACT_ADDRESS, address);
      input.add64(1n);
      const { handles, inputProof } = await input.encrypt();

      const tx = await contract.increment(handles[0], inputProof);
      await tx.wait();
    } finally {
      setBusy(false);
    }
  }

  async function handleReveal() {
    if (!instance || !signer || !address) return;
    const contract = new Contract(CONTRACT_ADDRESS, COUNTER_ABI, signer);
    const handle: string = await contract.getCount(address);
    if (handle === ZeroHash) {
      setCount(0n);
      return;
    }
    const value = await decrypt(handle, CONTRACT_ADDRESS);
    if (typeof value === "bigint") setCount(value);
  }

  if (status !== "ready") return <p>Initializing FHEVM…</p>;

  return (
    <div>
      <button onClick={handleIncrement} disabled={busy}>Increment (encrypted)</button>
      <button onClick={handleReveal} disabled={busy || isDecrypting}>Reveal my count</button>
      {count !== undefined && <p>Your count: {count.toString()}</p>}
    </div>
  );
}
```

A complete drop-in version of this example (contract + test + deploy script + Next.js page) lives at [`examples/end_to_end/`](./examples/end_to_end/).

---

## Common Frontend Errors

### `FhevmInstance is undefined`

**Cause**: Component renders before `createInstance()` resolves. The SDK init is async.

**Fix**: Gate all SDK usage behind `status === "ready"` or `instance !== undefined`.

### `Error: Network not provided` / `network is required`

**Cause**: You called `createInstance(SepoliaConfig)` directly. `SepoliaConfig` is a partial preset.

**Fix**: Use `createInstance({ ...SepoliaConfig, network: window.ethereum })`.

### `Error: handle is not in ACL for caller`

**Cause**: The contract called `FHE.allowThis` but not `FHE.allow(handle, userAddress)`, so the user has no decryption rights.

**Fix**: In the contract, add `FHE.allow(handle, userAddress)` after every state write that the user needs to decrypt.

### `userDecrypt returns 0n` or wrong value

**Cause 1**: Handle is `bytes32(0)` — the encrypted state was never written (uninitialized).
**Cause 2**: `FHE.allow(handle, userAddress)` was never called for this user.
**Cause 3**: SDK / plugin version mismatch (see AP-13 in [`ANTIPATTERNS.md`](./ANTIPATTERNS.md)).

**Fix**: Check `handle === ethers.ZeroHash` before decrypting. Verify the contract calls `FHE.allow` in the correct transaction. Run `npm ls @fhevm/solidity @fhevm/hardhat-plugin @fhevm/mock-utils @zama-fhe/relayer-sdk`.

### `Error: user rejected the request`

**Cause**: The user cancelled the EIP-712 wallet signature.

**Fix**: Expected UX. Cache the signature with the `useUserDecrypt` hook above so the user only signs once per `durationDays` window.

### `TypeError: instance.userDecryptEuint is not a function`

**Cause**: You're using the Hardhat plugin API in production frontend code. There is no such method on the Relayer SDK.

**Fix**: Use the full 6-step flow above (`generateKeypair → createEIP712 → signTypedData → userDecrypt`).

### `Cannot read properties of undefined (reading 'encrypt')`

**Cause**: SDK version mismatch between `@zama-fhe/relayer-sdk` and `@fhevm/hardhat-plugin`.

**Fix**: Ensure both packages are from the same compatible series. See [`SETUP.md`](./SETUP.md) for verified version combinations.

### Next.js: `Module not found: Can't resolve 'fs'` / `WebAssembly module is included in initial chunk`

**Cause**: Next.js webpack does not enable WASM or stub Node built-ins by default for client bundles.

**Fix**: Apply the full `next.config.ts` from the Installation section above (`asyncWebAssembly`, `transpilePackages`, fallbacks).

---

## Security Considerations

### Input binding prevents replay attacks

Inputs created for Contract A cannot be submitted to Contract B. This is enforced by the ZKPoK — the proof binds the encrypted handle to the specific `(contractAddress, userAddress)` pair. Never reuse handles across contracts.

### ACL is the privacy boundary

The contract controls who can decrypt what. If a contract calls `FHE.makePubliclyDecryptable(handle)`, the value becomes permanently public. There is no way to un-publish it. Design public decryption for finalized, non-sensitive aggregates only (e.g., final vote tally, auction winner).

### Signature phishing

`signer.signTypedData(...)` for the user-decrypt EIP-712 request shows the contract addresses and validity window in the wallet UI. Users should always verify these match what they expect before signing. Display this context in your dApp UI before triggering the prompt.

### No sensitive data in events

Events are public. Never emit encrypted handles alongside any plaintext that could correlate to the encrypted value. Emit only what is needed for indexing.

### Public decryption must have replay protection

`FHE.checkSignatures` does not prevent the same proof from being submitted twice. Always gate it with a one-shot flag (`_isFinalized` for global reveals, or per-id flags for parameterized reveals). Otherwise an attacker can re-trigger the post-reveal business logic indefinitely.

---

## Reference Implementation

See [`examples/end_to_end/`](./examples/end_to_end/) for a complete confidential counter dApp (contract + tests + deploy + Next.js component) and the Privance project for a production multi-contract example using wagmi + ethers + the Relayer SDK with:

- Multiple encrypted inputs in a single transaction
- User decryption of a `euint64` credit score
- User decryption of an `ebool` loan match result
- Conditional UI rendering based on decryption status
- Error handling for all SDK failure modes
