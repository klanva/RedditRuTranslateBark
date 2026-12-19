#!/usr/bin/env python3
"""
Reddit -> Bark 24/7 Relay (stdlib-only, zero pip dependencies).

Polls Reddit's private unread inbox JSON feed (no OAuth app required):
  https://www.reddit.com/message/unread/.json?feed=<REDDIT_FEED_TOKEN>&user=<REDDIT_USERNAME>
and forwards every new reply/message directly to Bark (POST <BARK_SERVER_URL>/push)
with instant iOS APNs delivery and deep links back into Reddit.

Modeled directly after PaperlessDiary-iOS-bark's relay architecture.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any


DEFAULT_BARK_SERVER = "https://api.day.app"
DEFAULT_ICON_URL = "https://www.redditstatic.com/desktop2x/img/favicon/android-icon-192x192.png"


def load_env_file(path: Path) -> None:
    if not path.is_file():
        return
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip().strip('"').strip("'")
        if key and key not in os.environ:
            os.environ[key] = val


def env_str(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def env_int(name: str, default: int) -> int:
    try:
        return int(env_str(name, str(default)))
    except ValueError:
        return default


def normalize_bark_push_url(server_url: str) -> str:
    base = (server_url or DEFAULT_BARK_SERVER).strip().rstrip("/")
    if not base.startswith(("http://", "https://")):
        base = "https://" + base
    if base.lower().endswith("/push"):
        return base
    return base + "/push"


def build_reddit_feed_url() -> tuple[str, str]:
    direct = env_str("REDDIT_FEED_URL")
    user = env_str("REDDIT_USERNAME")
    token = env_str("REDDIT_FEED_TOKEN")
    if direct:
        # Ensure .json endpoint even if user pasted .rss
        parsed = urllib.parse.urlsplit(direct)
        path = parsed.path.replace(".rss", ".json")
        if not path.endswith(".json"):
            path = path.rstrip("/") + "/.json"
        url = urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, path, parsed.query, ""))
        qs = urllib.parse.parse_qs(parsed.query)
        resolved_user = user or (qs.get("user", ["reddit"])[0])
        return url, resolved_user

    if not user or not token:
        raise ValueError(
            "Set REDDIT_USERNAME and REDDIT_FEED_TOKEN (or REDDIT_FEED_URL) in .env. "
            "Get token at https://old.reddit.com/prefs/feeds/ -> 'your unread messages' -> JSON."
        )
    query = urllib.parse.urlencode({"feed": token, "user": user})
    return f"https://www.reddit.com/message/unread/.json?{query}", user


def send_bark_push(
    *,
    title: str,
    body: str,
    subtitle: str | None = None,
    url: str | None = None,
) -> None:
    device_key = env_str("BARK_DEVICE_KEY").strip("/")
    if not device_key:
        raise ValueError("BARK_DEVICE_KEY is missing in environment/.env")

    endpoint = normalize_bark_push_url(env_str("BARK_SERVER_URL", DEFAULT_BARK_SERVER))
    payload: dict[str, Any] = {
        "device_key": device_key,
        "title": title,
        "body": body,
        "level": env_str("BARK_LEVEL", "timeSensitive"),
        "group": env_str("BARK_GROUP", "Reddit"),
        "icon": env_str("BARK_ICON_URL", DEFAULT_ICON_URL),
        "isArchive": 1,
    }
    if subtitle:
        payload["subtitle"] = subtitle
    if url:
        payload["url"] = url
    sound = env_str("BARK_SOUND")
    if sound:
        payload["sound"] = sound

    req = urllib.request.Request(
        endpoint,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={
            "Content-Type": "application/json; charset=utf-8",
            "Accept": "application/json",
            "User-Agent": "RedditRuTranslateBark-Relay/1.0",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        raw = resp.read().decode("utf-8", errors="replace")
        if resp.status < 200 or resp.status >= 300:
            raise RuntimeError(f"Bark HTTP {resp.status}: {raw}")
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict) and parsed.get("code") not in (None, 200):
                raise RuntimeError(f"Bark rejected ({parsed.get('code')}): {parsed.get('message')}")
        except json.JSONDecodeError:
            pass


def fetch_unread_items(feed_url: str, username: str) -> list[dict[str, Any]]:
    req = urllib.request.Request(
        feed_url,
        headers={
            "User-Agent": f"ios:RedditRuTranslateBark:v1.0 (by /u/{username})",
            "Accept": "application/json",
        },
        method="GET",
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode("utf-8"))

    children = data.get("data", {}).get("children", [])
    items: list[dict[str, Any]] = []
    for child in children:
        kind = child.get("kind", "")
        inner = child.get("data", {})
        if not isinstance(inner, dict):
            continue
        item_id = inner.get("name") or inner.get("id")
        body = (inner.get("body") or "").strip()
        if not item_id or not body:
            continue

        author = (inner.get("author") or "").strip()
        subreddit = inner.get("subreddit_name_prefixed") or (
            f"r/{inner['subreddit']}" if inner.get("subreddit") else ""
        )
        subject = (inner.get("subject") or "").strip()
        context = (inner.get("context") or inner.get("permalink") or "").strip()

        if author:
            title = f"Сообщение от u/{author}" if kind == "t4" else f"Ответ от u/{author}"
        elif subject:
            title = subject
        else:
            title = "Reddit · Новое уведомление"

        subtitle_parts = [p for p in (subreddit, subject) if p]
        subtitle = " · ".join(subtitle_parts) if subtitle_parts else None

        scheme = env_str("OPEN_IN_APP_SCHEME", "reddit://")
        if context.startswith("/"):
            if scheme == "reddit://":
                deep_link = f"https://www.reddit.com{context}"
            else:
                deep_link = f"https://www.reddit.com{context}"
        elif context.startswith(("http://", "https://", "reddit://")):
            deep_link = context
        else:
            deep_link = "reddit://inbox"

        items.append(
            {
                "id": str(item_id),
                "title": title,
                "subtitle": subtitle,
                "body": body[:450],
                "url": deep_link,
            }
        )
    return items


def load_seen(state_path: Path) -> tuple[bool, list[str]]:
    if not state_path.is_file():
        return False, []
    try:
        data = json.loads(state_path.read_text(encoding="utf-8"))
        seen = data.get("seen_ids", [])
        if isinstance(seen, list):
            return True, [str(x) for x in seen]
    except Exception:
        pass
    return False, []


def save_seen(state_path: Path, seen_ids: list[str]) -> None:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    trimmed = seen_ids[-500:]
    tmp = state_path.with_suffix(".tmp")
    tmp.write_text(json.dumps({"seen_ids": trimmed}, indent=2), encoding="utf-8")
    tmp.replace(state_path)


def poll_once(feed_url: str, username: str, state_path: Path) -> int:
    had_state, seen_ids = load_seen(state_path)
    seen_set = set(seen_ids)
    items = fetch_unread_items(feed_url, username)

    # First boot: seed existing unread items without spamming old replies
    seed_first = env_str("SEED_EXISTING_ON_FIRST_RUN", "1") != "0"
    if not had_state and seed_first:
        seeded = [item["id"] for item in items]
        save_seen(state_path, seeded)
        print(f"[relay] First run: seeded {len(seeded)} existing unread item(s).", flush=True)
        return 0

    sent = 0
    # Oldest first so notifications arrive in chronological order
    for item in reversed(items):
        if item["id"] in seen_set:
            continue
        send_bark_push(
            title=item["title"],
            subtitle=item["subtitle"],
            body=item["body"],
            url=item["url"],
        )
        seen_set.add(item["id"])
        seen_ids.append(item["id"])
        sent += 1
        print(f"[relay] Pushed {item['id']}: {item['title']}", flush=True)

    if sent > 0 or not had_state:
        save_seen(state_path, seen_ids)
    return sent


def main() -> int:
    parser = argparse.ArgumentParser(description="Reddit -> Bark 24/7 Push Relay")
    parser.add_argument("--env", default=".env", help="Path to .env file")
    parser.add_argument("--test", action="store_true", help="Send a test Bark push and exit")
    parser.add_argument("--once", action="store_true", help="Poll Reddit once and exit")
    args = parser.parse_args()

    load_env_file(Path(args.env))

    if args.test:
        send_bark_push(
            title="Reddit Relay · Проверка",
            subtitle="24/7 Linux Relay -> Bark",
            body="Релей Reddit работает. Новые ответы и сообщения придут сюда мгновенно.",
            url="reddit://inbox",
        )
        print("[relay] Test push sent successfully.", flush=True)
        return 0

    feed_url, username = build_reddit_feed_url()
    state_path = Path(env_str("STATE_FILE", "/data/state.json" if Path("/data").is_dir() else "state.json"))
    poll_seconds = max(20, env_int("POLL_SECONDS", 60))

    if args.once:
        poll_once(feed_url, username, state_path)
        return 0

    print(f"[relay] Started Reddit -> Bark relay for u/{username} (poll={poll_seconds}s)", flush=True)
    while True:
        try:
            poll_once(feed_url, username, state_path)
        except urllib.error.HTTPError as e:
            print(f"[relay] HTTP error {e.code}: {e.reason}", file=sys.stderr, flush=True)
        except Exception as e:
            print(f"[relay] Error: {e}", file=sys.stderr, flush=True)
        time.sleep(poll_seconds)


if __name__ == "__main__":
    raise SystemExit(main())
