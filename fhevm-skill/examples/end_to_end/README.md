# End-to-End Starter — Confidential Counter

A complete, copy-pasteable FHEVM dApp: contract, Hardhat test, hardhat-deploy script, and a Next.js page using the corrected Relayer SDK flow.

This is the smallest possible working confidential dApp. Read it as a unit before scaling up to multi-contract patterns.

## Files

### Confidential Counter (smallest possible dApp)

| File | Purpose |
|---|---|
| [`ConfidentialCounter.sol`](./ConfidentialCounter.sol) | Per-user encrypted counter contract |
| [`ConfidentialCounter.test.ts`](./ConfidentialCounter.test.ts) | Hardhat test using the FHEVM mock plugin |
| [`deploy_counter.ts`](./deploy_counter.ts) | hardhat-deploy script with `Counter` tag |
| [`CounterUI.tsx`](./CounterUI.tsx) | React component (Next.js + wagmi + Relayer SDK) |
| [`next.config.ts`](./next.config.ts) | Webpack config required for the Relayer SDK WASM |
| [`abi/ConfidentialCounter.json`](./abi/ConfidentialCounter.json) | Minimal ABI for the frontend |

### Confidential Token (OpenZeppelin ERC-7984 v0.4)

| File | Purpose |
|---|---|
| [`ConfidentialToken.sol`](./ConfidentialToken.sol) | Owner-mintable ERC-7984 confidential token |
| [`ConfidentialToken.test.ts`](./ConfidentialToken.test.ts) | Tests for mint, transfer, setOperator, transferFrom |
| [`deploy_token.ts`](./deploy_token.ts) | hardhat-deploy script with `Token` tag |

## How the pieces fit together

```
┌──────────────────┐     deploy_counter.ts      ┌────────────────────────┐
│ Hardhat config   │ ────hardhat deploy────▶    │ ConfidentialCounter    │
│ (ZamaEthereum)   │                            │ on Sepolia              │
└──────────────────┘                            └────────────────────────┘
        │                                                    ▲
        │ ConfidentialCounter.test.ts                        │
        │ (mock chain, instant decrypt)                      │
        ▼                                                    │
   passes locally          ────────promote─────────▶  CounterUI.tsx
                                                       (creates real Relayer
                                                        SDK instance, signs
                                                        EIP-712, decrypts)
```

## Run locally

```bash
# 1. Install
cd packages/hardhat
npm install

# 2. Test (uses the FHEVM mock plugin — no Sepolia needed)
npx hardhat test test/ConfidentialCounter.test.ts

# 3. Deploy to Sepolia
npx hardhat vars set MNEMONIC          # set wallet
npx hardhat vars set INFURA_API_KEY    # set RPC
npx hardhat deploy --network sepolia --tags Counter
```

## Frontend — drop-in for Next.js

```bash
cd packages/nextjs
npm install @zama-fhe/relayer-sdk ethers wagmi viem @tanstack/react-query
# copy CounterUI.tsx into app/components/
# copy next.config.ts into the project root (or merge with existing)
# copy abi/ConfidentialCounter.json
# update CONTRACT_ADDRESS in CounterUI.tsx to your deployed address
```

## Common issues

| Symptom | Fix |
|---|---|
| `WebAssembly module is included in initial chunk` | The `next.config.ts` here enables `asyncWebAssembly` — make sure your project actually picks it up |
| `Module not found: Can't resolve 'fs'` | The `next.config.ts` stubs `fs`/`net`/`tls` |
| `Network not provided` from `createInstance` | Use `{ ...SepoliaConfig, network: window.ethereum }`, never bare `SepoliaConfig` |
| `userDecrypt returns 0n` | Handle is uninitialized — call `increment` first; check `handle === ZeroHash` |
| User must sign EIP-712 every click | Use the `useUserDecrypt` hook from [`../../FRONTEND.md`](../../FRONTEND.md) which caches per session |
