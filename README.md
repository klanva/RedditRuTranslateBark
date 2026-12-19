# RedditRuTranslateBark

Нативный iOS `.dylib`-твик для `Reddit 2026.50.0` (совместим с `MoesReddit 4.9.5`) с двумя функциями:

1. **Автоматический локальный перевод постов и комментариев (`EN → RU`)** через встроенный в iOS системный фреймворк **Apple `Translation`** (`TranslationSession`, iOS 18–26+):
   - 0 МБ встроенных ML-моделей в `.ipa`;
   - умный фильтр UI-хрома (не переводит вкладки, кнопки, `r/`, `u/`, счётчики и уже русский текст);
   - сохраняет шрифт и оформление `NSAttributedString`, безопасно переиспользует ячейки, кэширует переводы в памяти и на диске;
   - режимы «Только перевод» и «Перевод + оригинал».
2. **Мгновенные push-уведомления через Bark** (`Finb/Bark`, App Store `id1403753865`):
   - встроенный перехват входящих уведомлений Reddit (`NSURLSession` / `RedditServiceSessionDelegate`) с опциональным переводом текста пуша;
   - 24/7 Linux-релей (`server/reddit-bark-relay/`) для доставки пушей при полностью закрытом Reddit.

## Как открыть настройки внутри Reddit

**Удержание 3 пальцами (0.55 сек)** в любом месте экрана Reddit откроет панель **«Reddit RU + Bark»**.

При первом запуске нажмите **«Скачать офлайн-модель EN → RU»**, чтобы iOS загрузила системный пакет перевода Apple.

## Сборка `.dylib` и патч `.ipa`

- CI (`.github/workflows/build-dylib.yml`) на `macos-26` автоматически прогоняет `swift test` и собирает `build/RedditRuTranslateBark.dylib`.
- Внедрение в `.ipa` на Windows / macOS / Linux (без Python):

```bash
node scripts/patch_ipa.mjs Reddit2026.50.0Moe-MoesReddit4.9.5Patched.ipa build/RedditRuTranslateBark.dylib Reddit2026.50.0-RuTranslate-Bark.ipa
```
