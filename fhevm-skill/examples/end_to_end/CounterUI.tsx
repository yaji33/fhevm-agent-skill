/**
 * CounterUI — end-to-end React component for ConfidentialCounter.
 *
 * Demonstrates the canonical FHEVM frontend flow:
 *   1. Initialize the Relayer SDK instance (createInstance + SepoliaConfig + network)
 *   2. Encrypt a plaintext increment with createEncryptedInput → add64 → encrypt
 *   3. Submit the encrypted call (handle + inputProof) via ethers
 *   4. Read the encrypted handle back from the contract (public view)
 *   5. User-decrypt via the full EIP-712 flow (generateKeypair → createEIP712
 *      → signTypedData → userDecrypt) — cached per session
 *
 * The decryption signature is cached with the `useUserDecrypt` hook so the
 * user signs ONCE per page load (not once per decrypt call).
 *
 * Stack: Next.js (App Router) + wagmi v2 + viem + ethers v6 + Relayer SDK.
 */

"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { useAccount } from "wagmi";
import { BrowserProvider, Contract, ZeroHash, type Signer } from "ethers";
import {
  createInstance,
  SepoliaConfig,
  type FhevmInstance,
} from "@zama-fhe/relayer-sdk";
import COUNTER_ABI from "./abi/ConfidentialCounter.json";

const CONTRACT_ADDRESS = "0x0000000000000000000000000000000000000000"; // only mock, replace with your deployed address

function useFhevmInstance() {
  const [instance, setInstance] = useState<FhevmInstance>();
  const [error, setError] = useState<Error>();

  useEffect(() => {
    if (typeof window === "undefined") return;
    const eth = (window as unknown as { ethereum?: unknown }).ethereum;
    if (!eth) return;
    let cancelled = false;
    createInstance({ ...SepoliaConfig, network: eth })
      .then((inst) => {
        if (!cancelled) setInstance(inst);
      })
      .catch((err) => {
        if (!cancelled) setError(err);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  return { instance, error };
}

function useBrowserSigner() {
  const { isConnected } = useAccount();
  const [signer, setSigner] = useState<Signer>();

  useEffect(() => {
    if (!isConnected) {
      setSigner(undefined);
      return;
    }
    const eth = (window as unknown as { ethereum?: unknown }).ethereum;
    if (!eth) return;
    const provider = new BrowserProvider(eth as never);
    provider.getSigner().then(setSigner);
  }, [isConnected]);

  return signer;
}

type Cache = {
  keypair: { privateKey: string; publicKey: string };
  signature: string;
  startTimeStamp: string;
  durationDays: string;
  contractAddresses: string[];
  signerAddress: string;
};

function useUserDecrypt(instance: FhevmInstance | undefined, signer: Signer | undefined) {
  const cacheRef = useRef<Cache | undefined>(undefined);

  async function ensureSession(contractAddresses: string[]): Promise<Cache> {
    if (!instance || !signer) throw new Error("FHEVM instance / signer not ready");
    const c = cacheRef.current;
    const now = Math.floor(Date.now() / 1000);
    if (
      c &&
      contractAddresses.every((a) => c.contractAddresses.includes(a)) &&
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
    const session: Cache = {
      keypair,
      signature: signature.replace("0x", ""),
      startTimeStamp,
      durationDays,
      contractAddresses,
      signerAddress: await signer.getAddress(),
    };
    cacheRef.current = session;
    return session;
  }

  async function decrypt(handle: string, contractAddress: string) {
    if (!instance || !signer) return undefined;
    if (handle === ZeroHash) return 0n;
    const s = await ensureSession([contractAddress]);
    const result = await instance.userDecrypt(
      [{ handle, contractAddress }],
      s.keypair.privateKey,
      s.keypair.publicKey,
      s.signature,
      s.contractAddresses,
      s.signerAddress,
      s.startTimeStamp,
      s.durationDays,
    );
    return result[handle];
  }

  return { decrypt };
}

export function CounterUI() {
  const { address } = useAccount();
  const { instance } = useFhevmInstance();
  const signer = useBrowserSigner();
  const { decrypt } = useUserDecrypt(instance, signer);

  const [count, setCount] = useState<bigint>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();

  const contract = useMemo(() => {
    if (!signer) return undefined;
    return new Contract(CONTRACT_ADDRESS, COUNTER_ABI as never, signer);
  }, [signer]);

  async function handleIncrement() {
    if (!instance || !contract || !address) return;
    setBusy(true);
    setError(undefined);
    try {
      const input = instance.createEncryptedInput(CONTRACT_ADDRESS, address);
      input.add64(1n);
      const { handles, inputProof } = await input.encrypt();
      const tx = await contract.increment(handles[0], inputProof);
      await tx.wait();
    } catch (e: unknown) {
      setError(e instanceof Error ? e.message : "increment failed");
    } finally {
      setBusy(false);
    }
  }

  async function handleReveal() {
    if (!contract || !address) return;
    setBusy(true);
    setError(undefined);
    try {
      const handle: string = await contract.getCount(address);
      const value = await decrypt(handle, CONTRACT_ADDRESS);
      if (typeof value === "bigint") setCount(value);
    } catch (e: unknown) {
      setError(e instanceof Error ? e.message : "decrypt failed");
    } finally {
      setBusy(false);
    }
  }

  if (!instance) return <p>Initializing FHEVM…</p>;
  if (!address) return <p>Connect your wallet to use the counter.</p>;

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 12, maxWidth: 360 }}>
      <h2>Confidential Counter</h2>
      <p style={{ fontSize: 12, opacity: 0.7 }}>
        Contract: <code>{CONTRACT_ADDRESS}</code>
      </p>
      <div style={{ display: "flex", gap: 8 }}>
        <button onClick={handleIncrement} disabled={busy}>
          {busy ? "…" : "Increment (encrypted)"}
        </button>
        <button onClick={handleReveal} disabled={busy}>
          Reveal my count
        </button>
      </div>
      {count !== undefined && <p>Your count: <strong>{count.toString()}</strong></p>}
      {error && <p style={{ color: "crimson" }}>{error}</p>}
    </div>
  );
}
