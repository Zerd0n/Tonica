# Tonica 2.0 architecture

Tonica remains a SwiftPM SwiftUI application for macOS 14 and later. The 1.2 converter still uses `DeviceCatalog`, `DeviceSession`, `DevicePlanner`, `FFmpeg`, the tag editor and `CoverSearch`. The workspace embeds those views alongside the attached-device manager.

| Boundary | Implementation |
|---|---|
| Discovery and identity | Disk Arbitration watches appearance, removal and volume-path changes. IOKit walks USB parents for Apple iPod serial data. Foundation and `statfs` report volume attributes. Manual selection works for mounted volumes and read-only fixture directories. |
| Device backend | `DeviceBackend` separates mounted Apple and Rockbox targets. `DeviceCapabilities` gates actions using model, format, filesystem, mount and permissions. |
| Classic iPod database | `Native/iPodDatabase.m` uses libgpod for iTunesDB, ArtworkDB and Photo Database. Swift validates the write envelope, compares the staged output and controls device I/O. ImageIO decodes and scales JPEG, PNG and HEIC before libgpod builds model-specific thumbnails. |
| Media preparation | `DevicePlanner` and FFprobe plan audio copy, remux and conversion. The 5G and 5.5G MPEG‑4 video presets use different dimensions and rates. FFmpeg burns UTF-8 SRT text using transparent frames rendered locally and can extract a cover frame. |
| Transfer and export | `AppleIPodBackend` makes Click Wheel paths and builds a typed manifest. `MediaTransferService` exports original streams and M3U8 with relative paths. `RockboxBackend` works with ordinary media folders and safe relative paths. |
| Backup and recovery | `BackupService`, `DeviceTransaction` and `RecoveryService` own hashes, the mutation journal, backups and reverse-order recovery. |
| UI and jobs | `TonicaWorkspace` provides split navigation and the shared queue and session history. `IPodManager` runs transfers and filesystem work off the main actor and publishes progress to SwiftUI. Playback uses AVPlayer. |

## Classic write sequence

1. Confirm a known 5G/5.5G identity, supported uncompressed database envelope and writable external FAT32 or HFS+ mount. Record filesystem device and root inode.
2. Copy service data to a private Mac directory and record SHA-256 hashes. Convert or copy media locally. Run libgpod against this staging directory, then reopen the generated database and compare tracks, playlists, artwork flags and existing playback statistics.
3. Compare original hashes, check free space, and save a complete manifest and backup of the service files and any media to be deleted. Persist the transaction journal on the Mac.
4. Copy each changed file to an exclusive sibling temporary file and verify its SHA-256. On FAT volumes without no-replace rename support, Tonica claims new names with an exclusive journal-tagged reservation before renaming. Apply new media first, then thumbnails and databases. Delete explicitly selected media after the library update.
5. Check on-disk hashes, mark the journal committed, then clear it. A failure before commit restores recorded files in reverse order. A disconnect leaves a journal for explicit recovery upon reattachment.

Tonica uses an advisory lock between its own operations. It cannot coordinate with a separate application that changes the same volume. The mount fingerprint and file hashes detect many such races. FAT is not a transactional filesystem. For a crash or unplug during a series of renames, the durable Mac journal and backup are the recovery mechanism. Directory synchronization depends on filesystem support.

## Native build

`scripts/ipod-sources.lock` pins dependency versions and SHA-256. The libgpod build uses SDK SQLite and libxml2, GLib, libplist and GdkPixbuf with ImageIO instead of external image loaders. The patch excludes translation-tool checks for the library-only target, removes HashInfo creation on parse, propagates artwork write errors, and corrects libgpod’s validation of in-memory photo input. It keeps libgpod’s existing serialization and checksum code. `scripts/build.sh` relocates the dylibs, validates architecture and macOS deployment versions, signs executables locally and creates a DMG.

Using SwiftPM's C interoperability directly would load the aging parsers into the UI process and tie basic converter builds to installed native headers. The subprocess boundary provides timeouts and contains parser crashes, while keeping `swift build` available for the converter and Swift tests without provisioning the native libraries first.
