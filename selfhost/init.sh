#!/usr/bin/env bash
# FewChat on your own server, in one command: bash selfhost/init.sh
#   1. asks a few questions and writes fewchat.config.json (first run only)
#   2. creates .env with generated passwords
#   3. takes your Meta App ID, App secret and Configuration ID (Enter skips: run this again once you have them)
#   4. builds and starts the container, and waits until FewChat answers
#   5. once the Meta values are in, registers the Instagram webhook (selfhost/webhook.sh)
# Safe to run again any time: it never overwrites a value that's already there.
set -euo pipefail
cd "$(dirname "$0")/.."

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
ask() { local v; read -r -p "$1: " v; printf '%s' "$v"; }
yes_no() { local v; read -r -p "$1 [Y/n] " v; case "$v" in [nN]*) return 1 ;; *) return 0 ;; esac; }
cfg() { grep -o "\"$1\": *\"[^\"]*\"" fewchat.config.json | head -1 | sed 's/.*: *"\(.*\)"/\1/'; }
set_cfg() { sed -i.bak "s|\"$1\": *\"[^\"]*\"|\"$1\": \"$(json_escape "$2" | sed 's/[|&]/\\&/g')\"|" fewchat.config.json && rm -f fewchat.config.json.bak; }
envv() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | sed 's/^["'\'']//; s/["'\'']$//'; }
set_env() {
  local key="$1" value="$2"
  if grep -qE "^${key}=" .env; then sed -i.bak "s|^${key}=.*|${key}=$(printf '%s' "$value" | sed 's/[|&]/\\&/g')|" .env && rm -f .env.bak
  else printf '%s=%s\n' "$key" "$value" >> .env; fi
}

# ------------------------------------------------------------------------------------------------ what's needed
command -v docker >/dev/null || { echo "Docker isn't installed. Install it first: https://docs.docker.com/engine/install/"; exit 1; }
if docker compose version >/dev/null 2>&1; then COMPOSE=(docker compose)
elif command -v docker-compose >/dev/null; then COMPOSE=(docker-compose)
else echo "Docker Compose isn't installed (docker compose version failed)."; exit 1; fi
command -v openssl >/dev/null || { echo "openssl is needed to generate passwords (apt install openssl)."; exit 1; }

# ------------------------------------------------------------------------------------------------ 1. your answers
if [ ! -f fewchat.config.json ]; then
  say "1. A few questions (saved in fewchat.config.json, edit it any time)"
  url=$(ask "Public HTTPS address FewChat will live at (e.g. https://dm.example.com)")
  url="${url%/}"
  case "$url" in https://*) ;; *) echo "It must start with https:// (Meta refuses plain http)."; exit 1 ;; esac
  handle=$(ask "Instagram username (no @)"); handle="${handle#@}"
  business=$(ask "Your name or business name (shown on the privacy page)")
  email=$(ask "Contact email (public, on the privacy page)")
  link=$(ask "Link your DMs send by default (optional, Enter = your Instagram profile)")
  [ -n "$link" ] || link="https://www.instagram.com/${handle}"
  cat > fewchat.config.json <<EOF
{
  "instagram_handle": "$(json_escape "$handle")",
  "business_name": "$(json_escape "$business")",
  "contact_email": "$(json_escape "$email")",
  "website": "",
  "link": "$(json_escape "$link")",
  "community_name": "",
  "skool_slugs": [],
  "worker_name": "fewchat",
  "login": "unified",
  "instagram_app_id": "",
  "login_config_id": "",
  "url": "$(json_escape "$url")"
}
EOF
  echo "Wrote fewchat.config.json"
else
  echo "fewchat.config.json is already there, keeping it."
fi
URL=$(cfg url || true)

# ------------------------------------------------------------------------------------------------ 2. passwords
[ -f .env ] || cp .env.example .env
chmod 600 .env
fill() { if [ -z "$(envv "$1")" ]; then set_env "$1" "$2"; echo "Generated $1"; fi; }
readable() { LC_ALL=C tr -dc 'abcdefghjkmnpqrstuvwxyz23456789' < /dev/urandom | head -c 16 | sed 's/.\{4\}/&-/g; s/-$//'; }
fill INBOUND_SECRET "$(openssl rand -hex 32)"
fill ADMIN_PASSWORD "$(readable)"
fill META_VERIFY_TOKEN "$(openssl rand -hex 16)"

# ------------------------------------------------------------------------------------------------ 3. the Meta app
if [ -z "$(cfg instagram_app_id)" ] || [ -z "$(envv META_APP_SECRET)" ] || [ -z "$(cfg login_config_id)" ]; then
  say "2. Your Meta app (selfhost/README.md, step 4). Don't have it yet? Press Enter to skip and run this again later."
  [ -n "$(cfg instagram_app_id)" ] || { v=$(ask "App ID"); [ -z "$v" ] || set_cfg instagram_app_id "$v"; }
  [ -n "$(envv META_APP_SECRET)" ] || { v=$(ask "App secret"); [ -z "$v" ] || set_env META_APP_SECRET "$v"; }
  [ -n "$(cfg login_config_id)" ] || { v=$(ask "Configuration ID (Unified login)"); [ -z "$v" ] || set_cfg login_config_id "$v"; }
fi
META_READY=0
[ -n "$(cfg instagram_app_id)" ] && [ -n "$(envv META_APP_SECRET)" ] && [ -n "$(cfg login_config_id)" ] && META_READY=1

# ------------------------------------------------------------------------------------------------ 4. start it
say "3. Start FewChat"
echo "This builds the image and starts it on 127.0.0.1:8787 (a few minutes the first time; a rebuild picks up"
echo "changes to fewchat.config.json)."
if ! yes_no "Build and start it now?"; then
  echo "Skipped. Start it yourself with: ${COMPOSE[*]} up -d --build"
  exit 0
fi
"${COMPOSE[@]}" up -d --build

printf 'Waiting for FewChat to answer'
ok=0
for _ in $(seq 1 60); do
  state=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' fewchat 2>/dev/null || echo missing)
  case "$state" in
    healthy) ok=1; break ;;
    exited|dead|missing) break ;;
  esac
  printf '.'; sleep 3
done
echo
if [ "$ok" != 1 ]; then
  echo "FewChat didn't come up (state: ${state}). The last lines of its log:"
  "${COMPOSE[@]}" logs --tail=40 fewchat || true
  exit 1
fi
echo "FewChat is running."

# ------------------------------------------------------------------------------------------------ 5. what's next
public=$(curl -fsS -o /dev/null -w '%{http_code}' "${URL}/privacy" 2>/dev/null || true)
if [ "$public" != 200 ]; then
  say "Next: your reverse proxy"
  echo "${URL}/privacy doesn't load from here yet. Point your proxy (Caddy or nginx, selfhost/README.md step 2) at"
  echo "127.0.0.1:8787 with an HTTPS certificate, then run this again."
  exit 0
fi

if [ "$META_READY" != 1 ]; then
  say "Next: the Meta app"
  echo "${URL} is up. Create the Meta app (selfhost/README.md step 4), then run: bash selfhost/init.sh"
  exit 0
fi

if yes_no "Register the Instagram webhook on your Meta app now?"; then bash selfhost/webhook.sh; fi

say "Done"
echo "Open ${URL}/login on a computer → Log in with Instagram, and share the business portfolio, the Facebook Page"
echo "and the Instagram account. Your console password is the ADMIN_PASSWORD= line in .env."
echo "Then DM your account from a second Instagram account: it shows up in the Inbox within seconds."
