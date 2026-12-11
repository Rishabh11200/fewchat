# FewChat on your own VPS (Docker)

FewChat is written as a Cloudflare Worker (D1, a Queue, a Durable Object, an every-minute cron). This setup runs that
same Worker code, unchanged, in **workerd** (Cloudflare's open-source runtime) through **Miniflare** inside one
container:

| On Cloudflare | Here |
| --- | --- |
| D1 database | SQLite in the `fewchat-data` volume |
| Queue `fewchat-send` | Miniflare's local queue (same volume) |
| Durable Object `LiveHub` (live Inbox) | Local SQLite-backed Durable Object |
| Cron `* * * * *` | Fired by `selfhost/server.mjs` at the top of every minute (no public endpoint) |
| Workers AI (voice-note transcription) | Optional: calls Cloudflare's REST API if `CF_ACCOUNT_ID` + `CF_API_TOKEN` are set |
| Secrets | `.env` (passed as Worker bindings) |
| 10 ms CPU limit / $5 plan | No limit, no Cloudflare plan needed |

Don't use `npm run setup` / `check` / `update` / `deploy`: those talk to Cloudflare.

## You need

- A VPS with Docker + Compose, and a (sub)domain pointing at it, e.g. `dm.example.com`.
- A reverse proxy with a real HTTPS certificate in front (Meta refuses plain http). Caddy or nginx examples below.
- The Meta side from SETUP.md: Instagram professional account, Facebook account, a Facebook Page linked to the Instagram account.

## Quick start

```bash
git clone https://github.com/Rishabh11200/fewchat.git && cd fewchat
bash selfhost/init.sh
```

That one command does the whole server side, and you can run it again any time (it never overwrites what's there):

1. Asks for your public address, Instagram username, business name, contact email and default link, and writes
   `fewchat.config.json`.
2. Creates `.env` (chmod 600) with a generated `ADMIN_PASSWORD`, `INBOUND_SECRET` and `META_VERIFY_TOKEN`. Your
   console password is the `ADMIN_PASSWORD=` line.
3. Asks for your Meta **App ID**, **App secret** and **Configuration ID**. Don't have them yet? Press Enter: run it
   again once you've made the Meta app (step 4 below).
4. Asks before building and starting the container, then waits until FewChat answers.
5. Tells you what's next: the reverse proxy if your address doesn't load yet, the Meta app if it's missing, and
   otherwise offers to register the Instagram webhook for you.

So the usual order is: `init.sh` → reverse proxy (step 2) → Meta app (step 4) → `init.sh` again → log in (step 5).
The steps below explain each part, if you'd rather do it by hand.

## 1. Get the code and answer the questions

```bash
git clone https://github.com/Rishabh11200/fewchat.git && cd fewchat
bash selfhost/init.sh   # answer "n" when it asks to start, if you want to do step 3 yourself
```

## 2. Reverse proxy

FewChat listens on `127.0.0.1:8787`. The live Inbox uses a WebSocket at `/admin/live/ws`, so the proxy must pass upgrades.

**Caddy** (WebSockets work by default):

```caddy
dm.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

**nginx:**

```nginx
server {
    server_name dm.example.com;
    listen 443 ssl http2;
    # ssl_certificate ... (certbot)
    client_max_body_size 25m;
    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_read_timeout 3600s;
    }
}
```

If your proxy runs in Docker on the same network, drop the `ports:` block in `docker-compose.yml`, join the proxy's
network and point it at `fewchat:8787` instead.

## 3. Start it

```bash
docker compose up -d --build
docker compose logs -f
```

You should see `Built the database tables` then `Running on http://0.0.0.0:8787 for https://dm.example.com`.
Open `https://dm.example.com/privacy`: it should load. The console login (`/login`) needs `META_APP_SECRET` to make
a session, so log in after step 4.

## 4. The Meta app

Follow **SETUP.md → "3. The Meta app"**, steps 1–9 (Unified login), with `<url>` = your address. In short:

1. developers.facebook.com/apps → Create app → use case *Manage messaging & content on Instagram*.
2. Instagram account in the business portfolio and linked to a Facebook Page.
3. *API setup with Unified login* → Create configuration from template → note the **Configuration ID**.
4. Redirect URL: `https://dm.example.com/auth/callback`.
5. Permissions: add `business_management`, `pages_show_list`; configuration: Pages on, `instagram_basic`,
   `instagram_manage_messages`, `instagram_manage_comments`, `business_management`, `pages_show_list`.
6. App settings → Basic: app domain `dm.example.com`, privacy `<url>/privacy`, terms `<url>/terms`, data deletion
   `<url>/data-deletion`, a category. Note **App ID** and **App secret**. Publish the app.
7. App roles → add your Instagram account as an **Instagram tester** and accept it in the Instagram app.

Then run `bash selfhost/init.sh` again: it asks for the App ID, App secret and Configuration ID, rebuilds (the app
id and config id are baked in at build time) and registers the webhook. By hand, that is:

```bash
nano .env                     # META_APP_SECRET=<App secret>
nano fewchat.config.json      # "instagram_app_id": "<App ID>", "login_config_id": "<Configuration ID>"
docker compose up -d --build  # app id / config id are baked in at build time
bash selfhost/webhook.sh      # points Meta's webhook at <url>/meta (what `npm run setup` does on Cloudflare)
```

`webhook.sh` first checks your address answers the verification, then registers the subscription and prints what
Meta has. If Meta refuses, set it by hand: Unified login → *Configure webhooks*, callback `<url>/meta`, verify token =
`META_VERIFY_TOKEN` from `.env`, fields `messages, messaging_postbacks, messaging_seen, messaging_referral,
message_reactions, message_edit, comments, live_comments, standby`.

## 5. Connect Instagram and test

On a computer, open `https://dm.example.com/login` → **Log in with Instagram** → share the business portfolio,
**the Facebook Page**, and the Instagram account. Then DM the account from a second Instagram account: it should
show up in the Inbox within seconds. Then try a *Comment keyword → DM link* automation (README, "Your first automation").

## Optional extras (in `.env`, then `docker compose up -d`)

- `ANTHROPIC_API_KEY` — AI replies (beta) and describing photos. Write `src/prompt.ts` / `src/knowledge.ts` first
  (docs/AI.md), then rebuild.
- `ALERT_TOPIC` — phone alerts through ntfy.
- `CF_ACCOUNT_ID` + `CF_API_TOKEN` (token with *Workers AI: Read*) — voice-note transcription via Workers AI's free tier.
  Without them, voice notes simply aren't transcribed.
- `AUTOPILOT=true` etc. — any plain var from `templates/wrangler.jsonc` can be overridden from `.env`.

## Everyday

```bash
git pull && docker compose up -d --build   # update; new database migrations apply on start
docker compose logs -f --tail=100          # logs
docker compose restart                     # restart
```

**Backups:** everything lives in the `fewchat-data` volume (`docker volume ls`; usually `fewchat_fewchat-data`):

```bash
docker compose stop
docker run --rm -v fewchat_fewchat-data:/data -v "$PWD":/backup alpine tar czf /backup/fewchat-$(date +%F).tgz -C /data .
docker compose start
```

The D1 database is the `.sqlite` file under `d1/miniflare-D1DatabaseObject/` in that volume, readable with any SQLite tool.

## Good to know

- One container, one process. Fine for one Instagram account (that's what FewChat is built for).
- Miniflare is Cloudflare's local simulator, not their production platform: it's the same runtime and code, but if
  something breaks after an upstream FewChat update, check here first.
- Keep `.env` private; `ADMIN_PASSWORD` also works as HTTP basic auth for the console.

## Credits

FewChat is by Jason Cooperson ([jasonc00person/fewchat](https://github.com/jasonc00person/fewchat), MIT). Docker
self-hosting by [@Rishabh11200](https://github.com/Rishabh11200).
