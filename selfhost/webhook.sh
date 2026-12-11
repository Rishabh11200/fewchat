#!/usr/bin/env bash
# Points your Meta app's Instagram webhook at this server (what `npm run setup` does on Cloudflare).
# Needs "instagram_app_id" and "url" in fewchat.config.json, META_APP_SECRET and META_VERIFY_TOKEN in .env,
# and FewChat already running and reachable at that url (Meta calls it to verify).
set -euo pipefail
cd "$(dirname "$0")/.."

cfg() { grep -o "\"$1\": *\"[^\"]*\"" fewchat.config.json | sed 's/.*: *"\(.*\)"/\1/'; }
envv() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | sed 's/^["'\'']//; s/["'\'']$//'; }

APP_ID=$(cfg instagram_app_id); URL=$(cfg url)
SECRET=$(envv META_APP_SECRET); VERIFY=$(envv META_VERIFY_TOKEN)
[ -n "$APP_ID" ] || { echo 'Set "instagram_app_id" (your Meta App ID) in fewchat.config.json first.'; exit 1; }
[ -n "$SECRET" ] || { echo "Put your Meta App secret in .env (META_APP_SECRET=) first."; exit 1; }
FIELDS="messages,messaging_postbacks,messaging_seen,messaging_referral,message_reactions,message_edit,comments,live_comments,standby"

echo "Checking ${URL}/meta answers…"
got=$(curl -fsS "${URL}/meta?hub.mode=subscribe&hub.verify_token=${VERIFY}&hub.challenge=fewchat-ok" || true)
[ "$got" = "fewchat-ok" ] || { echo "Your address didn't answer the webhook check (got: ${got:-nothing}). Is the container up and the proxy pointing at it?"; exit 1; }

echo "Setting the webhook on Meta app ${APP_ID}…"
curl -sS -X POST "https://graph.facebook.com/v26.0/${APP_ID}/subscriptions" \
  --data-urlencode "object=instagram" \
  --data-urlencode "callback_url=${URL}/meta" \
  --data-urlencode "verify_token=${VERIFY}" \
  --data-urlencode "fields=${FIELDS}" \
  --data-urlencode "access_token=${APP_ID}|${SECRET}"
echo
echo "Now on Meta:"
curl -sS "https://graph.facebook.com/v26.0/${APP_ID}/subscriptions?access_token=${APP_ID}%7C${SECRET}"
echo
