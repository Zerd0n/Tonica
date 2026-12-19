<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
  <img alt="Tonica" src="docs/brand/logo-primary.svg" width="320">
</picture>

# Tonica 2.0

[Монохромный логотип для печати](docs/brand/logo-mono-black.svg)

Нативный менеджер iPod и аудиоконвертер для macOS 14+. Основная цель — iPod Video 5G и 5.5G с оригинальной прошивкой Apple. Tonica обновляет iTunesDB, ArtworkDB и Photo Database напрямую. Старый конвертер, пресеты и поиск обложек доступны в прежнем рабочем процессе.

[Скачать Tonica 2.0 для Apple Silicon](https://github.com/Zerd0n/Tonica/releases/download/v2.0/Tonica-2.0-arm64.dmg) · [Для Intel](https://github.com/Zerd0n/Tonica/releases/download/v2.0/Tonica-2.0-x86_64.dmg)

На iPod Video 5G с iTunesDB `0x75` проверили перенос 27 треков AAC/M4A без перекодирования. Все 55 старых треков остались на месте. На плеере проверили воспроизведение и обложки всех 27 новых песен. [Подробности проверки](DEVICE_COMPATIBILITY.md#physical-verification)

## Быстрый старт

1. Установите приложение из DMG для своего Mac. В сборку включены FFmpeg, FFprobe, libgpod. Сборки из репозитория подписываются локальной подписью.
2. Подключите iPod. Выберите его в боковой панели. Если том уже смонтирован и устройство не появилось, нажмите **Открыть том…**.
3. Перед первой записью сохраните полную копию. Перетащите папку с FLAC на **Обзор** или **Музыка**. Предпросмотр покажет, где Tonica скопирует файлы, сменит контейнер или преобразует FLAC в ALAC.
4. Нажмите **Перенести**. Дождитесь окончания операции, извлеките iPod и проверьте треки на устройстве. Статус **Supported** основан на тестах с синтетическими библиотеками.

В двухрежимном iPod переключатель **Настройки → Целевая прошивка** выбирает Apple или Rockbox.

## Build and test

Install Xcode or macOS Command Line Tools with Swift 5.10 or later and Python 3. The build downloads checksum-pinned dependency archives on its first run.

```bash
./scripts/build.sh
TONICA_IPOD_BIN_DIR="$PWD/.build/ipod-$(uname -m)/bin" \
  TONICA_FFMPEG_BIN_DIR="$PWD/.build/ffmpeg-$(uname -m)/bin" swift test
```

The DMG and corresponding-source archives are written to `dist/`. On an Apple Silicon Mac with Rosetta, `arch -x86_64 /bin/zsh scripts/build.sh` selects the Intel build. Tests use synthetic USB/disk paths under macOS temporary storage. The native integration tests require the built helper specified above. To also run the end-to-end transfer on a disposable FAT32 filesystem, run `./scripts/test_disk_image.sh`. The script attaches its own temporary disk image and detaches it at the end.

- [Device status and physical verification](DEVICE_COMPATIBILITY.md)
- [Architecture and transaction model](ARCHITECTURE.md)
- [Backup and recovery](docs/recovery.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)
- [Changelog](CHANGELOG.md)

## Audio converter / Аудиоконвертер


[English](#english) · [Русский](#русский) · [Device compatibility / Совместимость](docs/device-compatibility.md) · [Changelog](CHANGELOG.md)

## English

Tonica is a macOS music converter for batches of local files. It supports FLAC, ALAC, WAV, AIFF, MP3, AAC in M4A, Opus, and Ogg Vorbis in Standard Mode. You can edit tags, replace and save artwork, and find covers via Apple Music and Deezer. Switch the interface language in the Language menu.

### Convert for an iPod

1. Open Tonica and drop in tracks or a folder. Let Tonica finish reading the files.
2. Open **Devices**, select **Apple firmware** or **Rockbox**, and find your model. If the preset offers a firmware switch, enable it only for the indicated version. The star saves a favorite.
3. Choose a quality mode. Expand **Storage Calculator** to estimate space for the full list and choose a factory or custom capacity. Keep **Smart Conversion** enabled to copy compatible tracks or rewrite their container without re-encoding audio where possible. Review the warnings before converting.
4. Click **Use Preset**, choose an output folder, and convert all tracks or the selection. **Standard Mode** restores the ordinary format controls. Conversion keeps the originals. The separate **Write Cover and Tags to File** command edits the source when you explicitly choose it.

**Maximum Quality** prefers a lossless profile. **Lossless** recommends a 16-bit CD-rate recipe, such as ALAC/M4A at 44.1 kHz for iPod Video 5G. **Balanced** and **Storage Saver** prefer smaller AAC or MP3 files. **Custom** exposes only the preset's encoding options. Tonica may preserve a lower source rate, depth, or channel count. Smart also preserves lossy audio when a lossless mode is selected. With Smart off, Tonica honors the requested codec when possible and warns before re-encoding a lossy source.

Artwork can be kept, replaced, omitted, or resized to baseline JPEG with proportions preserved. The limits in the interface are suggested dimensions. ALAC and FLAC storage estimates use a compression heuristic. The calculator uses decimal GB, and the available capacity on a formatted device may be lower.

### Music and Rockbox

- Open **Import into Music** to import selected conversion results. Turn on automatic import to do this after future Standard or Apple preset conversions. Choose a playlist name to create or reuse an ordinary user playlist. Approve access in **System Settings → Privacy & Security → Automation** if macOS asks. Tonica checks the Music file location and remembers the file fingerprint and Music persistent ID for prior Tonica imports. A file imported by another app and copied into the Music library may be a separate entry. Music may copy files into its media folder depending on its settings.
- Sync Apple firmware via Finder if macOS recognizes the connected iPod. Early FireWire models require compatible hardware and OS support. Tonica does not edit the Music or iPod database directly. [Apple sync instructions](https://support.apple.com/en-ie/108311)
- Choose a regular music directory for Rockbox. Tonica writes `Artist/Album/Track` there and can save an optional `cover.jpg` per album. Existing album art files are kept. Rockbox must already be installed on the device. [Rockbox ports](https://github.com/Rockbox/www/blob/master/index.t)

### Install, build, and test

Download the DMG for your Mac from [Tonica 2.0 on GitHub](https://github.com/Zerd0n/Tonica/releases/tag/v2.0), open it, and drag Tonica into Applications. The build has an ad-hoc signature. For a build from a trusted source that Gatekeeper blocks, use **System Settings → Privacy & Security → Open Anyway**.

Building requires macOS 14+, the Xcode command-line tools, Python 3, and internet access on the first build. Build on the Mac architecture you intend to distribute. The default script downloads pinned FFmpeg dependencies, checks their SHA-256 digests, builds for macOS 14.0, and embeds FFmpeg, FFprobe, and their linked libraries.

```bash
xcode-select --install
./scripts/build.sh
TONICA_FFMPEG_BIN_DIR="$PWD/dist/Tonica.app/Contents/Resources/ffmpeg/bin" swift test
hdiutil verify dist/Tonica-2.0-$(uname -m).dmg
```

The app, disk image, and corresponding FFmpeg source archive appear under `dist/`. Keep the source archive available alongside the DMG when redistributing the default build. Codec builds are cached under `.build/`, and build logs are in `.build/ffmpeg-build-<architecture>/`. An explicit `TONICA_FFMPEG_BIN_DIR` can select other FFmpeg and FFprobe builds with a macOS 14.0 deployment target and matching architecture. The distributor is responsible for those binaries' license notices and source availability. For development, `swift test` also works with a compatible local FFmpeg providing `libmp3lame` and `libopus`.

If Automation was declined, re-enable access in System Settings. If Music cannot import a track, try MP3, AAC or ALAC in M4A, WAV, or AIFF. If the output folder is unwritable, choose another location and retry. Tonica publishes completed outputs from temporary files and numbers collisions by default. You can delete generated outputs independently of the originals. To undo an import, remove the imported entries or playlist using Music.

## Русский

Tonica — пакетный конвертер локальной музыки для macOS. Обычный режим поддерживает FLAC, ALAC, WAV, AIFF, MP3, AAC в M4A, Opus и Ogg Vorbis. Можно править теги, заменять и сохранять обложки, а также искать их через Apple Music и Deezer. Язык интерфейса меняется в меню «Язык».

### Конвертация для iPod

1. Откройте Tonica, добавьте треки или папку и дождитесь завершения анализа.
2. Откройте **Устройства**, выберите **Прошивка Apple** или **Rockbox** и найдите модель. Включайте переключатель версии прошивки, только если она установлена на устройстве. Звезда сохраняет пресет в избранное.
3. Выберите режим качества. В **Калькуляторе памяти** укажите заводской или свой объём, чтобы оценить размер всего списка треков. Оставьте **Умную конвертацию** включённой, чтобы по возможности копировать совместимые треки или переносить звук в другой контейнер. Перед запуском ознакомьтесь с предупреждениями.
4. Нажмите **Использовать пресет**, выберите папку и конвертируйте выделенные треки или весь список. Кнопка **Обычный режим** возвращает прежние настройки. Конвертация сохраняет исходники. Отдельная команда **Записать обложку и теги в файл** меняет исходник по вашему запросу.

**Максимальное качество** предпочитает формат без потерь. Режим **Без потерь** рекомендует параметры CD, например ALAC/M4A 16 бит, 44,1 кГц для iPod Video 5G. **Баланс** и **Экономия памяти** предпочитают AAC или MP3. В режиме **Вручную** доступны параметры выбранного профиля. Tonica сохраняет меньшую частоту, разрядность или число каналов исходника, если это возможно. При включённой умной конвертации lossy-трек остаётся lossy даже в режиме «Без потерь». При отключении умного режима Tonica использует заданный кодек, когда это возможно, и предупреждает перед перекодированием исходника с потерями.

Обложку можно сохранить, заменить, пропустить или уменьшить с преобразованием в JPEG и сохранением пропорций. Размеры в интерфейсе рекомендательные. Калькулятор приблизительно оценивает сжатие ALAC и FLAC. Объём считается в десятичных ГБ, а после форматирования доступное место может быть меньше.

### «Музыка» и Rockbox

- В меню **Импорт в «Музыку»** можно импортировать выбранные результаты и включить автоматический импорт после конвертации в обычном режиме или с пресетом Apple. Укажите название, чтобы создать или повторно использовать обычный плейлист. При запросе macOS разрешите доступ в разделе **Системные настройки → Конфиденциальность и безопасность → Автоматизация**. Tonica сверяет путь файла в «Музыке» и запоминает отпечаток файла и постоянный ID предыдущих импортов. Если другой импорт уже скопировал тот же файл в медиатеку, может появиться отдельная запись. Приложение «Музыка» может копировать файлы в папку медиатеки в зависимости от настроек.
- Оригинальную прошивку синхронизируйте через Finder, если macOS распознаёт подключённый iPod. Для ранних моделей с FireWire нужны подходящие оборудование и ОС. Tonica не редактирует базы «Музыки» и iPod напрямую. [Инструкция Apple по синхронизации](https://support.apple.com/en-ie/108311)
- Для Rockbox выберите обычную папку с музыкой. Tonica создаёт структуру `Исполнитель/Альбом/Трек` и по запросу сохраняет `cover.jpg` рядом с треками. Существующий файл обложки сохраняется. На плеере уже должна быть установлена прошивка Rockbox. [Список портов Rockbox](https://github.com/Rockbox/www/blob/master/index.t)

### Установка, сборка и тестирование

Скачайте DMG для своего Mac со [страницы Tonica 2.0 на GitHub](https://github.com/Zerd0n/Tonica/releases/tag/v2.0), откройте образ и перетащите Tonica в «Программы». Сборка подписана ad hoc. Если Gatekeeper блокирует сборку из доверенного источника, выберите **Системные настройки → Конфиденциальность и безопасность → Всё равно открыть**.

Для сборки нужны macOS 14+, инструменты командной строки Xcode, Python 3 и доступ к сети при первом запуске. Собирайте на Mac с нужной архитектурой. Скрипт загружает зафиксированные версии исходников FFmpeg и зависимостей, проверяет SHA-256, собирает для macOS 14.0 и встраивает FFmpeg, FFprobe и связанные библиотеки.

```bash
xcode-select --install
./scripts/build.sh
TONICA_FFMPEG_BIN_DIR="$PWD/dist/Tonica.app/Contents/Resources/ffmpeg/bin" swift test
hdiutil verify dist/Tonica-2.0-$(uname -m).dmg
```

Приложение, образ и архив исходников FFmpeg появятся в `dist/`. При распространении сборки оставляйте архив исходников доступным рядом с DMG. Кэш сборки находится в `.build/`, журналы — в `.build/ffmpeg-build-<архитектура>/`. Переменная `TONICA_FFMPEG_BIN_DIR` позволяет указать другую сборку FFmpeg и FFprobe для macOS 14.0 с нужной архитектурой. Условия распространения и исходники этой сборки нужно предоставить самостоятельно. Для разработки `swift test` также работает с установленным совместимым FFmpeg с кодеками `libmp3lame` и `libopus`.

Если доступ к автоматизации отклонён, включите его в настройках macOS. Для импорта в «Музыку» используйте MP3, AAC или ALAC в M4A, WAV или AIFF. При ошибке доступа на запись выберите другую папку. Tonica переносит на место только завершённый файл и по умолчанию нумерует совпадающие имена. Чтобы отменить конвертацию после завершения, удалите выходные файлы. Импортированные записи и плейлист можно удалить средствами «Музыки».
