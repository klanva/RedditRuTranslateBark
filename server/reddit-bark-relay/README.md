# Reddit -> Bark 24/7 Relay

Лёгкий серверный релей (0 сторонних Python-пакетов), который раз в 60 секунд проверяет приватную JSON-ленту непрочитанных уведомлений Reddit и мгновенно шлёт iOS-пуши через **Bark** (`APNs`), даже когда приложение Reddit полностью выгружено на iPhone.

## Быстрая установка на Linux VPS

```bash
git clone --depth 1 https://github.com/klanva/RedditRuTranslateBark.git ~/reddit-bark-relay \
  && cd ~/reddit-bark-relay/server/reddit-bark-relay \
  && bash install.sh
```

Скрипт сам:
1. Спросит ключ/ссылку из приложения **Bark** (`https://api.day.app/YOUR_KEY`).
2. Попросит приватную ссылку JSON на непрочитанные сообщения с `https://old.reddit.com/prefs/feeds/` («your unread messages» → JSON).
3. Сразу отправит тестовый пуш на iPhone для проверки.
4. Запустит контейнер через `docker compose` (или `systemd`, если Docker не установлен).

## Self-hosted Bark (по желанию)

```bash
docker compose --profile selfhost-bark up -d --build
```
