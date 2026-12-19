# Tonica 2.0 device compatibility

**Verified** requires a physical test of the listed functionality. **Supported** indicates implemented behavior exercised on automated fixtures. **Experimental** indicates a working implementation awaiting relevant validation. **Read Only** allows direct inspection when a readable volume/database is present. **Unsupported** means a direct backend for the requested function is unavailable.

| Family and generation | Storage and Apple database | Artwork, video, photos | Tonica 2.0 |
|---|---|---|---|
| iPod 1G, 2G | FireWire disk. Early binary iTunesDB without later hashes. | Monochrome. | Read Only when macOS mounts it and libgpod can read the supplied library. |
| iPod 3G, 4G | Disk mode, early binary iTunesDB. 3G may require FireWire for power. | Monochrome. | Read Only. |
| iPod photo / Color Display | Disk mode, binary iTunesDB and model-specific image databases. | ArtworkDB and Photo Database. | Read Only for music. |
| iPod mini 1G, 2G | Disk mode, binary iTunesDB. | Monochrome. | Read Only. |
| iPod Video 5G (2005) | Disk mode, little-endian binary iTunesDB. FAT32 or HFS+. | ArtworkDB, Photo Database, MPEG-4 Simple 320×240 preset. | **Verified** on one device for `0x75` AAC/M4A transfer, playback, and artwork. See [physical verification](#physical-verification). |
| iPod Video 5.5G (Late 2006) | Disk mode, same database family as 5G. Model identified separately. | ArtworkDB, Photo Database, MPEG-4 Simple 640×480 preset. | Supported on synthetic libraries. Physical checklist pending. |
| iPod classic 2007, 2008, 2009 | Disk mode, Hash58 verification. | ArtworkDB, Photo Database and video. | Read Only. |
| iPod nano 1G, 2G | Disk mode, binary iTunesDB. | Color artwork and photos. | Read Only. |
| iPod nano 3G, 4G | Disk mode, Hash58. | ArtworkDB, Photo Database and video. | Read Only. |
| iPod nano 5G | Disk mode, compressed DB plus SQLite variants and Hash72. | Color artwork, photos and video. | Read Only where libgpod parses the available database. |
| iPod nano 6G | Disk mode, HashAB in libgpod's model table. | Color artwork and photos. | Read Only where a parseable database is present. |
| iPod nano 7G | Disk mode. Format and checksum compatibility open for this backend. | Color artwork, photos and video. | Unsupported for write. A readable library may open when the database is parseable. |
| iPod shuffle 1G, 2G | Disk mode. iTunesSD and iTunesDB. | No display. | Read Only for available iTunesDB. |
| iPod shuffle 3G, 4G | Disk mode. Model-specific iTunesSD entries and supplemental data. | No display. | Read Only for available iTunesDB. |
| iPod touch 1G–7G | USB Lockdown and AFC instead of a normal mounted filesystem. iOS format and sync protocol vary. | iOS-managed libraries. | Unsupported for direct library management. Converter presets remain available. |
| Rockbox on a mounted iPod | Filesystem folders, optional Rockbox tag cache. | Album sidecar covers, theme-dependent. | Supported for directory-based reads, direct FLAC/audio copy and M3U8. |

## Evidence and bounds

- The Apple model list distinguishes the 2005 and 2006 Video revisions. Tonica uses libgpod's model and serial mapping instead of guessing from capacity. [Apple identification](https://support.apple.com/en-us/103823)
- The library's source contains separate artwork/photo profiles and model-dependent Hash58, Hash72 and HashAB logic. Tonica enables writing only for the two uncompressed Video generations with known header versions, no alternate DB and no unsupported checksum metadata. Recent libraries and nonstandard layouts can be read-only even on a known model. [libgpod source](https://github.com/gtkpod/libgpod) · [MacPorts assessment](https://ports.macports.org/port/libgpod/details/)
- The unsigned Apple `0x75` layout on iPod Video has an import path for ready-to-copy AAC in M4A. Tonica keeps existing track records and playlists, adds device thumbnails from embedded covers, and leaves any recognized legacy Shuffle `iTunesSD` intact. Use **Music → Add** or **Music → From Converter** to preview and transfer the files. **Add Artwork from Files** adds embedded covers to music entries that have no thumbnail, without copying the audio again.

To test `0x75` import and restore locally, point `TONICA_APPLE75_SNAPSHOT` at a backup containing `iPod_Control` and its media, and `TONICA_APPLE75_AUDIO` at a folder of compatible files that are absent from that library. The test makes its own temporary copy.

```bash
TONICA_APPLE75_SNAPSHOT=/path/to/ipod-backup \
TONICA_APPLE75_AUDIO=/path/to/aac-files \
TONICA_IPOD_BIN_DIR="$PWD/.build/ipod-$(uname -m)/bin" \
TONICA_FFMPEG_BIN_DIR="$PWD/.build/ffmpeg-$(uname -m)/bin" \
swift test --filter testApple75ImportOnLibraryCopy
```
- Tonica uses conservative MPEG-4 Simple/AAC-LC video profiles with square pixels and a padded frame. Resolution, frame rate, profile, software conversion and subtitle burn-in are tested. Video playback on the original firmware still needs testing. [2005 technical specifications archive](https://everymac.com/systems/apple/ipod/specs/ipod_5thgen.html) · [Late 2006 manuals](https://support.apple.com/en-us/docs/ipod/131146)
- Audio decoder limits for the converter are tracked separately in [Tonica 1.2 audio presets](docs/device-compatibility.md).

## Physical verification

**2026-12-11 — iPod Video 5G, Apple firmware 1.3, iTunesDB `0x75`.** Tonica copied 27 AAC/M4A tracks without re-encoding. The library grew from 55 to 82 tracks and kept its `0x75` format. A comparison with the backup confirmed that the 55 existing track records, their media files, and the playlist data were preserved.

Tonica added device thumbnails for the 27 new tracks from their embedded covers. After safely ejecting the iPod, the owner confirmed that all 27 new tracks played and displayed their covers on the device.

## Physical checklist

### iPod Video 5G first, then repeat on 5.5G

1. Use a device with a small, replaceable test library and an existing working iTunesDB. Record firmware version and FAT32/HFS+, then make a full backup to the Mac.
2. Open Tonica, confirm the expected model, correct free space and available firmware mode. Drag a folder of FLAC files containing Unicode tags and embedded JPEG/PNG artwork. Include a compatible AAC/MP3 track.
3. Preview. Confirm FLAC → ALAC, compatible copy/remux, correct duplicate behavior and no change to iTunesDB or media files at this stage.
4. Transfer, eject, disconnect and open Music on the iPod. Verify playback, navigation by album and artist, track order and visible artwork. Reconnect and verify existing statistics and dates.
5. Import an M3U8, edit a tag and cover, make and edit a playlist, and export it. Compare exported bytes and relative paths. Import one short video with an SRT and one JPEG/PNG/HEIC album. Verify on-device category, playback and thumbnails.
6. On the disposable library, cancel a large transfer. Then simulate a disconnect during a separate test write. Reconnect the same iPod and run **Backups → Recover Operation**. Verify the previous library still plays. Restore the initial backup and confirm both data and media.
7. For dual boot, explicitly switch to Rockbox in Settings. Copy a FLAC and verify it plays in Rockbox. Compare Apple database hashes before and after.
