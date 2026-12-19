# Changelog / История изменений

## 2.0

- Verified AAC/M4A transfer from the converter on an iPod Video 5G with Apple iTunesDB `0x75`. All 27 new tracks played with artwork, and all 55 existing tracks were preserved.
- Added light, dark and system appearance options.
- Added the native iPod workspace with multi-device discovery, manual mount selection and an explicit Apple/Rockbox target.
- Added staged iPod Video 5G/5.5G transfer and FLAC-to-ALAC conversion, library edits, playlist management, artwork, photo albums, video conversion, and original-format export.
- Added per-device backups, a disk write journal, interruption recovery, cancellation and import previews.
- Added pinned native dependency builds, integration fixtures, and Russian and English device controls. Physical device verification is tracked in DEVICE_COMPATIBILITY.md.

## 1.2

### English

- Added 30 Apple firmware presets, 14 separate Rockbox presets, firmware variants, favorites, and device search.
- Added FFprobe analysis and Smart Conversion. Compatible audio can be copied or remuxed. Device encoding can use stereo downmix and dither when reducing PCM precision.
- Added device-sized JPEG artwork, optional Rockbox album artwork, and storage estimates for factory and custom capacities.
- Added opt-in Apple Music import, duplicate handling, and playlist support.
- Added automated conversion, artwork, metadata, safety, and catalog tests. The default bundle builds FFmpeg and FFprobe for macOS 14.0.

### Русский

- Добавлены 30 пресетов оригинальной прошивки Apple и 14 отдельных пресетов Rockbox, варианты прошивок, избранное и поиск.
- Добавлены анализ FFprobe и умная конвертация. Совместимое аудио можно копировать или переносить в другой контейнер. Для пресетов доступны сведение в стерео и дизеринг при снижении разрядности PCM.
- Добавлены оптимизация JPEG для устройства, файл обложки альбома Rockbox и расчёт памяти для заводского или своего накопителя.
- Добавлены опциональный импорт в «Музыку», обработка дубликатов и плейлисты.
- Добавлены тесты каталога, конвертации, метаданных, обложек и защиты файлов. По умолчанию FFmpeg и FFprobe собираются для macOS 14.0.

## 1.1

Existing batch audio conversion, cover search, tag editing, and Russian/English interface.
