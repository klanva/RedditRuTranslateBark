#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${DIR}"

echo "=== Reddit -> Bark 24/7 Relay Installer ==="

if [[ ! -f .env ]]; then
  echo ""
  read -r -p "Bark Server URL [https://api.day.app]: " BARK_SERVER_URL
  BARK_SERVER_URL="${BARK_SERVER_URL:-https://api.day.app}"

  read -r -p "Bark Device Key (or full https://api.day.app/KEY URL): " RAW_BARK
  if [[ "${RAW_BARK}" == http*://*/* ]]; then
    BARK_SERVER_URL="$(echo "${RAW_BARK}" | sed -E 's|(https?://[^/]+).*|\1|')"
    BARK_DEVICE_KEY="$(echo "${RAW_BARK}" | sed -E 's|https?://[^/]+/([^/]+).*|\1|')"
  else
    BARK_DEVICE_KEY="${RAW_BARK}"
  fi

  echo ""
  echo "Open https://old.reddit.com/prefs/feeds/ -> copy JSON link of 'your unread messages'"
  read -r -p "Paste full JSON URL (or press Enter to enter username + feed token separately): " REDDIT_FEED_URL

  REDDIT_USERNAME=""
  REDDIT_FEED_TOKEN=""
  if [[ -z "${REDDIT_FEED_URL}" ]]; then
    read -r -p "Reddit username (without u/): " REDDIT_USERNAME
    read -r -p "Reddit feed token: " REDDIT_FEED_TOKEN
  fi

  read -r -p "Poll interval in seconds [60]: " POLL_SECONDS
  POLL_SECONDS="${POLL_SECONDS:-60}"

  cat > .env <<EOF
BARK_SERVER_URL=${BARK_SERVER_URL}
BARK_DEVICE_KEY=${BARK_DEVICE_KEY}
BARK_LEVEL=timeSensitive
BARK_GROUP=Reddit
BARK_ICON_URL=https://www.redditstatic.com/desktop2x/img/favicon/android-icon-192x192.png
REDDIT_USERNAME=${REDDIT_USERNAME}
REDDIT_FEED_TOKEN=${REDDIT_FEED_TOKEN}
REDDIT_FEED_URL=${REDDIT_FEED_URL}
POLL_SECONDS=${POLL_SECONDS}
SEED_EXISTING_ON_FIRST_RUN=1
OPEN_IN_APP_SCHEME=reddit://
STATE_FILE=/data/state.json
EOF
  chmod 600 .env
  echo "[+] Wrote ${DIR}/.env"
fi

echo "[*] Sending test push to Bark..."
python3 "${DIR}/relay.py" --env "${DIR}/.env" --test

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  mkdir -p "${DIR}/data"
  echo "[*] Starting Docker Compose service..."
  docker compose up -d --build
  echo "[+] Running in Docker! Logs: docker compose logs -f"
else
  echo "[*] Docker Compose not found -> installing systemd service..."
  SERVICE_PATH="/etc/systemd/system/reddit-bark-relay.service"
  STATE_PATH="${DIR}/data/state.json"
  mkdir -p "${DIR}/data"
  sudo tee "${SERVICE_PATH}" >/dev/null <<EOF
[Unit]
Description=Reddit -> Bark 24/7 Push Relay
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${DIR}
Environment=STATE_FILE=${STATE_PATH}
ExecStart=/usr/bin/python3 ${DIR}/relay.py --env ${DIR}/.env
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable --now reddit-bark-relay
  echo "[+] Running via systemd! Logs: journalctl -u reddit-bark-relay -f"
fi
