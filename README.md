<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
  <img alt="Tonica" src="docs/brand/logo-primary.svg" width="320">
</picture>

# Tonica 2.0

Tonica is a native macOS app for transferring music to an iPod, managing playlists, and converting audio files. It focuses on the iPod Video 5G and 5.5G running Apple's original firmware.

**Download for macOS 14 or later** · [Apple silicon](https://github.com/Zerd0n/Tonica/releases/download/v2.0/Tonica-2.0-arm64.dmg) · [Intel](https://github.com/Zerd0n/Tonica/releases/download/v2.0/Tonica-2.0-x86_64.dmg) · [Release notes and checksums](https://github.com/Zerd0n/Tonica/releases/tag/v2.0)

Tonica includes [FFmpeg](https://ffmpeg.org/) under LGPL 2.1 or later. The [2.0 release](https://github.com/Zerd0n/Tonica/releases/tag/v2.0) includes the matching FFmpeg and iPod source archives and license notices.

## Check your iPod

See the [device compatibility table](DEVICE_COMPATIBILITY.md) before transferring music. **Verified** means someone tested the listed features on a physical device. **Supported** means they passed automated tests with synthetic libraries.

On an iPod Video 5G with iTunesDB `0x75`, Tonica copied 27 AAC/M4A tracks without re-encoding them. All 27 played with cover art, and the original 55 tracks and playlists stayed intact. [Read the test results](DEVICE_COMPATIBILITY.md#physical-verification).

## Transfer music from your Mac

1. Open the DMG for your Mac and drag Tonica into **Applications**. The app includes FFmpeg, FFprobe, and libgpod. Release builds use an ad hoc signature and are not notarized by Apple.
2. Connect your iPod and select it in the sidebar. If macOS has mounted the device but Tonica doesn't list it, choose **Open Volume…**. On a dual-boot iPod, select Apple or Rockbox under **Settings → Target Firmware**.
3. [Make a full backup](docs/recovery.md) before your first transfer. On compatible Apple devices, Tonica writes directly to iTunesDB, ArtworkDB, and the Photo Database.
4. Drag files or a folder onto **Overview** or **Music**. To use files you've already converted, choose **Music → From Converter**.
5. Review the preview to see which tracks Tonica will copy, remux, or convert. For example, Tonica can convert FLAC to ALAC on supported models.
6. Click **Transfer**. When the transfer finishes, eject the iPod and check the tracks on the player.

## Audio converter

Drop files or a folder into the converter to process a batch. **Standard Mode** supports FLAC, ALAC, WAV, AIFF, MP3, AAC in M4A, Opus, and Ogg Vorbis. You can edit tags, search Apple Music and Deezer for covers, and change the interface language in the **Language** menu.

### Convert for an iPod

1. Open Tonica and drop in tracks or a folder. Let Tonica finish reading the files.
2. Open **Devices**, select **Apple firmware** or **Rockbox**, and find your model. If the preset offers a firmware switch, enable it only for the indicated version. The star saves a favorite.
3. Choose a quality mode. Expand **Storage Calculator** to estimate space for the full list and choose a factory or custom capacity. Keep **Smart Conversion** enabled to copy compatible tracks or rewrite their container without re-encoding audio where possible. Review the warnings before converting.
4. Click **Use Preset**, choose an output folder, and convert all tracks or the selection. **Standard Mode** restores the ordinary format controls. Conversion keeps the originals. The separate **Write Cover and Tags to File** command edits the source when you explicitly choose it.

**Maximum Quality** prefers a lossless profile. **Lossless** recommends a 16-bit CD-rate recipe, such as ALAC/M4A at 44.1 kHz for iPod Video 5G. **Balanced** and **Storage Saver** prefer smaller AAC or MP3 files. **Custom** exposes only the preset's encoding options. Tonica may preserve a lower source rate, depth, or channel count. Smart also preserves lossy audio when a lossless mode is selected. With Smart off, Tonica honors the requested codec when possible and warns before re-encoding a lossy source.

Artwork can be kept, replaced, omitted, or resized to baseline JPEG with proportions preserved. The limits in the interface are suggested dimensions. ALAC and FLAC storage estimates use a compression heuristic. The calculator uses decimal GB, and the available capacity on a formatted device may be lower.

### Import into Music

Choose **Import into Music** to add selected results to the Music app. You can create or reuse a playlist and enable automatic imports after future Standard or Apple preset conversions. If macOS asks for permission, grant access under **System Settings → Privacy & Security → Automation**.

Tonica checks file locations and remembers file fingerprints and Music IDs from earlier imports. Music may copy files into its own folder, so tracks imported through other apps can still appear twice. To undo an import, remove the entries or playlist in Music.

If Music rejects a file, try MP3, AAC or ALAC in M4A, WAV, or AIFF. If Tonica can't write to the output folder, choose another location. Tonica numbers files with conflicting names by default. You can delete converted files without affecting the originals.

### Rockbox

Install [Rockbox](https://github.com/Rockbox/www/blob/master/index.t) on the player first. Choose a music folder and Tonica will organize tracks under `Artist/Album/Track`. It can also save a `cover.jpg` for each album and will keep any existing cover file.

## Build and test

Install Xcode or macOS Command Line Tools with Swift 5.10 or later and Python 3. The build downloads checksum-pinned dependency archives on its first run.

```bash
./scripts/build.sh
TONICA_IPOD_BIN_DIR="$PWD/.build/ipod-$(uname -m)/bin" \
  TONICA_FFMPEG_BIN_DIR="$PWD/.build/ffmpeg-$(uname -m)/bin" swift test
hdiutil verify "dist/Tonica-2.0-$(uname -m).dmg"
```

The build writes the app, DMG, and dependency source archives to `dist/`. Keep the source archives available alongside the DMG when redistributing it. On an Apple silicon Mac with Rosetta, run `arch -x86_64 /bin/zsh scripts/build.sh` to build for Intel.

The build caches dependencies under `.build/` and stores FFmpeg logs in `.build/ffmpeg-build-<architecture>/`. To supply your own FFmpeg and FFprobe, set `TONICA_FFMPEG_BIN_DIR` to the directory containing binaries for the target architecture and macOS 14.0. Include the required license notices and source code when distributing custom builds.

The native integration tests use the helper built above and temporary device paths. For an end-to-end transfer test on FAT32, run `./scripts/test_disk_image.sh`. The script mounts a temporary disk image and detaches it when the test finishes.

## Documentation

- [Device status and physical verification](DEVICE_COMPATIBILITY.md)
- [Architecture and transaction model](ARCHITECTURE.md)
- [Backup and recovery](docs/recovery.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)
- [Changelog](CHANGELOG.md)
- [Converter presets and device compatibility](docs/device-compatibility.md)
- [Monochrome logo for print](docs/brand/logo-mono-black.svg)

## License

Tonica's original code and documentation are available under the [MIT License](LICENSE). See [Brand guidelines](BRAND.md) for the name, logo, and app icon.

Bundled tools, libraries, and changes to upstream code retain their own licenses. The [third-party notices](THIRD_PARTY_NOTICES.md) list the components and explain how to rebuild them.
