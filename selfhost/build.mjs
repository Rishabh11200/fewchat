// Build step for the Docker image: bundles the Worker exactly like `wrangler deploy` would (without uploading
// anything), and writes dist/worker.json with the settings server.mjs needs at runtime.
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { unstable_readConfig } from "wrangler";

const config = unstable_readConfig({ config: "wrangler.jsonc" });
const origin = readFileSync("src/brand.ts", "utf8").match(/export const ORIGIN = "([^"]+)"/)?.[1] ?? "";

if (!origin || origin.includes("REPLACE")) {
  console.error('\nfewchat.config.json has no "url". Set it to your public HTTPS address (e.g. "https://dm.example.com") and build again.\n');
  process.exit(1);
}

mkdirSync("dist", { recursive: true });
execFileSync("npx", ["wrangler", "deploy", "--dry-run", "--outdir", "dist"], {
  stdio: "inherit",
  env: { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "1" },
});

writeFileSync(
  "dist/worker.json",
  JSON.stringify(
    {
      origin,
      compatibilityDate: config.compatibility_date,
      compatibilityFlags: config.compatibility_flags,
      vars: config.vars,
      crons: config.triggers?.crons ?? [],
      queue: config.queues?.producers?.[0]?.queue ?? "fewchat-send",
      queueConsumer: config.queues?.consumers?.[0] ?? {},
    },
    null,
    2,
  ),
);
console.log(`\nBuilt dist/ for ${origin}`);
