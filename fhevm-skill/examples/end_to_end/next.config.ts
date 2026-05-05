/**
 * Next.js config required for the Zama Relayer SDK.
 *
 * The SDK ships TFHE / KMS WebAssembly modules. Without these three things
 * the dev server runs but the SDK throws at runtime:
 *
 *   1. transpilePackages: ["@zama-fhe/relayer-sdk"]
 *      Tells Next to compile the SDK source rather than treating it as a
 *      pre-built ESM module. Required because the SDK uses top-level await.
 *
 *   2. webpack experiments.asyncWebAssembly = true
 *      Enables async loading of .wasm modules. Without this, you get:
 *      "WebAssembly module is included in initial chunk."
 *
 *   3. webpack resolve.fallback for fs/net/tls
 *      The SDK conditionally references Node built-ins for SSR paths.
 *      In a browser bundle they must be stubbed, otherwise:
 *      "Module not found: Can't resolve 'fs'"
 *
 * Drop this file into your Next.js project root (or merge into your existing
 * next.config.ts).
 */

import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  transpilePackages: ["@zama-fhe/relayer-sdk"],

  webpack: (config) => {
    config.experiments = {
      ...config.experiments,
      asyncWebAssembly: true,
      layers: true,
    };

    config.resolve.fallback = {
      ...config.resolve.fallback,
      fs: false,
      net: false,
      tls: false,
    };

    config.module.rules.push({
      test: /\.wasm$/,
      type: "webassembly/async",
    });

    return config;
  },
};

export default nextConfig;
