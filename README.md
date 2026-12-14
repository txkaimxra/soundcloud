# SCMusic — Нативный клиент SoundCloud для iOS (Apple Music iOS 26 Liquid Glass)

Нативное iOS-приложение (`iOS 17.0+`, Swift 5.9, SwiftUI) полностью на русском языке с дизайном в стиле **Apple Music (iOS 26 Liquid Glass)**, встроенным SOCKS5/HTTP-проксированием API и аудиопотоков, поддержкой **SoundCloud Go+ (AAC 256 кбит/с)** и офлайн-кэшем.

---

## Возможности

- **Дизайн Apple Music iOS 26 (Liquid Glass)**:
  - Разделённый парящий стеклянный таб-бар (`Главная`, `Поток`, `Медиатека` + отдельная круглая стеклянная капсула `Поиск`).
  - Плавающий стеклянный мини-плеер с плавным раскрытием через `matchedGeometryEffect`.
  - Полноэкранный плеер `Now Playing`: динамический размытый градиент из цветов обложки (`ColorExtractor`), пружинная физика обложки (`0.82` на паузе / `1.0` при воспроизведении), утолщающийся при касании слайдер прогресса, `MPVolumeView`, `AVRoutePickerView` (AirPlay), очередь «Далее», описание трека, таймер сна и режимы скорости/тона (`Slowed 0.8x` / `1.0x` / `Nightcore 1.25x`).
  - Темы: **Светлая** (`#FFFFFF` / `#F2F2F7`), **AMOLED Чёрная** (`#000000` / `#121212`) и **Как в системе**; акценты: Синий iOS (`#007AFF`), Красный (`#FA243C`), Оранжевый (`#FF5500`).
- **Встроенный обход блокировок без системного VPN**:
  - Поддержка **SOCKS5** и **HTTP/HTTPS** прокси с авторизацией (`connectionProxyDictionary` + нативный `Network.ProxyConfiguration` iOS 17+).
  - Проксирование самих медиапотоков `AVPlayer` (как HLS `.m3u8` + fMP4 сегментов, так и progressive `.mp3`) через `AVAssetResourceLoaderDelegate`.
- **Офлайн-режим (`Documents/OfflineCache`)**:
  - Скачивание отдельных треков и целых плейлистов (вместе с обложками `500×500`) для прослушивания без интернета и без прокси.

---

## Структура репозитория

- `DESIGN_SPEC.md` — полная визуальная и геометрическая спецификация интерфейса.
- `project.yml` — конфигурация генерации проекта XcodeGen.
- `.github/workflows/build-ipa.yml` — GitHub Actions CI для автоматической сборки неподписанного `SCMusic.ipa` на macOS.
- `scripts/test_sc_api.py` — диагностический скрипт проверки `client_id`, профиля `/me`, лайков, плейлистов и резолва потоков SoundCloud API v2 (стандартная библиотека Python).
- `Sources/` — исходный код Swift/SwiftUI приложения.
- `Resources/` — `Info.plist` (`UIBackgroundModes: audio`, русская локаль) и `Assets.xcassets`.

---

## Проверка SoundCloud API (Windows / macOS / Linux)

```bash
# Базовая проверка автопарсинга client_id, поиска и резолва HLS/MP3 потоков:
python scripts/test_sc_api.py

# Полная проверка с вашим oauth_token и опциональным прокси:
python scripts/test_sc_api.py --token "2-XXXXXX-..." --proxy "http://127.0.0.1:1080"
```

---

## Сборка `.ipa` через GitHub Actions

1. Отправьте репозиторий в GitHub (ветка `main` или `master`) либо запустите workflow вручную во вкладке **Actions → Build Unsigned IPA → Run workflow**.
2. Скачайте готовый артефакт **`SCMusic.ipa`**.
3. Установите `.ipa` на iPhone с помощью **SideStore**, **AltStore**, **Sideloadly** или **TrollStore**.
