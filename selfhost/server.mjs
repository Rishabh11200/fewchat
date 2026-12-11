// FewChat on your own server: runs the Cloudflare Worker in workerd (Cloudflare's open-source runtime) through
// Miniflare, the same engine `wrangler dev` uses. D1 (SQLite), the send queue and the Live Inbox Durable Object
// all persist under DATA_DIR. The every-minute cron runs from here, so no endpoint is exposed for it.
import { Miniflare, Log, LogLevel, convertV4MiniflareOptions } from "miniflare";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

const ROOT = new URL("..", import.meta.url).pathname;
const at = (...p) => join(ROOT, ...p);
const DATA_DIR = process.env.DATA_DIR || "/data";
const PORT = Number(process.env.PORT || 8787);
const HOST = process.env.HOST || "0.0.0.0";

const worker = JSON.parse(readFileSync(at("dist", "worker.json"), "utf8"));

// Same names `npm run setup` stores as Worker secrets. Only the ones you set are passed in.
const SECRET_NAMES = ["INBOUND_SECRET", "ADMIN_PASSWORD", "META_VERIFY_TOKEN", "META_APP_SECRET", "ANTHROPIC_API_KEY", "REVIEW_PASSWORD", "SKOOL_AUTH_TOKEN", "ALERT_TOPIC", "MANYCHAT_API_KEY", "META_UNIFIED_APP_ID", "META_UNIFIED_APP_SECRET"];
const secrets = Object.fromEntries(SECRET_NAMES.filter((k) => process.env[k]).map((k) => [k, process.env[k]]));
for (const k of ["INBOUND_SECRET", "ADMIN_PASSWORD", "META_VERIFY_TOKEN"]) {
  if (!secrets[k]) {
    console.error(`[fewchat] ${k} is missing from .env. Run selfhost/init.sh (it fills these in) and start again.`);
    process.exit(1);
  }
}
if (!secrets.META_APP_SECRET) console.warn("[fewchat] META_APP_SECRET is empty: the console works, but Instagram login and webhooks won't until you add it.");

// Plain settings from wrangler.jsonc; any of them can be overridden from the environment (e.g. AUTOPILOT=true).
const vars = Object.fromEntries(Object.entries(worker.vars ?? {}).map(([k, v]) => [k, process.env[k] ?? v]));

// Workers AI (voice-note transcription) isn't available outside Cloudflare, so env.AI calls Cloudflare's REST API
// when CF_ACCOUNT_ID and CF_API_TOKEN are set, and fails cleanly (as on a missing binding) when they aren't.
const AI_SHIM = `
import { WorkerEntrypoint } from "cloudflare:workers";
export class Ai extends WorkerEntrypoint {
  async run(model, input) {
    const { CF_ACCOUNT_ID: account, CF_API_TOKEN: token } = this.env;
    if (!account || !token) throw new Error("Workers AI isn't configured on this server (set CF_ACCOUNT_ID and CF_API_TOKEN)");
    const url = "https://api.cloudflare.com/client/v4/accounts/" + account + "/ai/run/" + model;
    const auth = { Authorization: "Bearer " + token };
    let res;
    if (input && input.audio && typeof input.audio === "object" && input.audio.body) {
      const q = new URLSearchParams();
      for (const [k, v] of Object.entries(input)) if (k !== "audio") q.set(k, String(v));
      const body = await new Response(input.audio.body).arrayBuffer();
      res = await fetch(url + "?" + q, { method: "POST", headers: { ...auth, "Content-Type": input.audio.contentType || "application/octet-stream" }, body });
    } else {
      res = await fetch(url, { method: "POST", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify(input) });
    }
    const j = await res.json().catch(() => ({}));
    if (!res.ok || j.success === false) throw new Error("Workers AI " + model + " failed: " + res.status + " " + JSON.stringify(j.errors ?? j).slice(0, 300));
    return j.result;
  }
}
export default { fetch() { return new Response("not found", { status: 404 }); } };
`;

const mf = new Miniflare(
  convertV4MiniflareOptions({
    host: HOST,
    port: PORT,
    upstream: worker.origin, // request.url carries your public address, not the container's
    cf: false, // no lookup of Cloudflare's request metadata
    resourcePersistencePath: DATA_DIR,
    log: new Log(process.env.LOG_LEVEL === "debug" ? LogLevel.DEBUG : LogLevel.INFO),
    workers: [
      {
        name: "fewchat",
        modules: [{ type: "ESModule", path: at("dist", "index.js"), contents: readFileSync(at("dist", "index.js"), "utf8") }],
        compatibilityDate: worker.compatibilityDate,
        compatibilityFlags: worker.compatibilityFlags,
        bindings: { ...vars, ...secrets },
        d1Databases: { DB: "fewchat" },
        durableObjects: { LIVE: { className: "LiveHub", useSQLite: true } },
        queueProducers: { SEND_QUEUE: { queueName: worker.queue } },
        queueConsumers: {
          [worker.queue]: {
            maxBatchSize: worker.queueConsumer.max_batch_size ?? 10,
            maxBatchTimeout: worker.queueConsumer.max_batch_timeout ?? 1,
          },
        },
        serviceBindings: { AI: { name: "ai", entrypoint: "Ai" } },
      },
      {
        name: "ai",
        modules: [{ type: "ESModule", path: at("dist", "ai-shim.js"), contents: AI_SHIM }],
        compatibilityDate: worker.compatibilityDate,
        bindings: Object.fromEntries(["CF_ACCOUNT_ID", "CF_API_TOKEN"].filter((k) => process.env[k]).map((k) => [k, process.env[k]])),
      },
    ],
  }),
);

// ------------------------------------------------------------------ database: same logic as `npm run setup` (migrate)
const TRACK = "_fewchat_migrations";
async function migrate() {
  const db = await mf.getD1Database("DB", "fewchat");
  const files = readdirSync(at("migrations")).filter((f) => f.endsWith(".sql")).sort();
  const read = (...p) => readFileSync(at(...p), "utf8").trim();
  const record = (names) =>
    `CREATE TABLE IF NOT EXISTS ${TRACK} (name TEXT PRIMARY KEY, applied_at INTEGER NOT NULL);\n` +
    names.map((n) => `INSERT OR IGNORE INTO ${TRACK} (name, applied_at) VALUES ('${n}', ${Date.now()});`).join("\n");
  const run = (sql) => db.prepare(sql).run();

  const seen = new Set((await db.prepare(`SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('leads', '${TRACK}')`).all()).results.map((r) => r.name));
  if (!seen.has("leads")) {
    await run([read("schema.sql"), ...files.map((f) => read("migrations", f)), record(files)].join("\n\n"));
    return console.log(`[fewchat] Built the database tables (${files.length + 1} files)`);
  }
  const applied = new Set(seen.has(TRACK) ? (await db.prepare(`SELECT name FROM ${TRACK}`).all()).results.map((r) => r.name) : []);
  const fresh = files.filter((f) => !applied.has(f));
  for (const f of fresh) {
    try {
      await run(`${read("migrations", f)}\n\n${record([f])}`);
    } catch (e) {
      if (seen.has(TRACK) || !/duplicate column name|already exists/i.test(String(e?.message))) throw new Error(`Database change ${f} failed: ${e?.message}`);
      await run(record([f]));
    }
  }
  console.log(fresh.length ? `[fewchat] Applied ${fresh.length} database change(s)` : "[fewchat] Database is up to date");
}

// --------------------------------------------------------------------------------------------- the cron triggers
let entry;
async function fire(cron) {
  try {
    await entry.scheduled({ cron, scheduledTime: new Date() });
  } catch (e) {
    console.error(`[fewchat] cron ${cron} failed:`, e?.message ?? e);
  }
}
function everyMinute() {
  // Only "* * * * *" is used by FewChat; align to the top of each minute like Cloudflare does.
  const next = () => setTimeout(() => { for (const c of worker.crons) fire(c); next(); }, 60_000 - (Date.now() % 60_000) + 50);
  next();
}

await mf.ready;
await migrate();
entry = await mf.getWorker("fewchat");
if (worker.crons.some((c) => c !== "* * * * *")) console.warn("[fewchat] Only every-minute crons are supported here; others run every minute too.");
if (process.env.DISABLE_CRON !== "1") everyMinute();
console.log(`[fewchat] Running on http://${HOST}:${PORT} for ${worker.origin}  (data: ${DATA_DIR})`);

let stopping = false;
for (const sig of ["SIGTERM", "SIGINT"]) {
  process.on(sig, async () => {
    if (stopping) return;
    stopping = true;
    console.log(`[fewchat] ${sig}: shutting down`);
    await mf.dispose().catch(() => {});
    process.exit(0);
  });
}
