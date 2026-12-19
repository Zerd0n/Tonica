# Third-party notices

Tonica's MIT license applies to original project code, including its Swift app, Objective-C adapter and build scripts. Embedded patches to upstream code retain the upstream terms. These notices also accompany the original Tonica 2.0 release.

The app starts FFmpeg, FFprobe and tonica-ipoddb as separate processes. The iPod helper dynamically links to libgpod and GdkPixbuf. The default macOS builds include the following components.

| Component | Version | License and scope |
|---|---|---|
| FFmpeg and FFprobe | 9.0.2 | LGPL-2.1-or-later. The tools include static FFmpeg libraries. GPL and nonfree components are disabled. |
| LAME | 4.0 | LGPL-2.0-or-later. Shared MP3 encoder library. |
| Opus | 1.6.1 | BSD-3-Clause. Linked into the FFmpeg tools. |
| libgpod | 0.8.3 | Core library files use LGPL-2.1-or-later. Additional notices appear below. The GPL tools and bindings in the source archive are excluded from the app. |
| GLib and GdkPixbuf | 2.84.4 and 2.42.12 | LGPL-2.1-or-later. |
| proxy-libintl | commit `33934de` | LGPL-2.0-or-later. |
| libplist | 2.7.0 | LGPL-2.1-or-later. |
| libffi | 3.4.8 | MIT. |
| PCRE2 | 10.45 | BSD-3-Clause WITH PCRE2-exception. |
| pkgconf, Meson, Ninja | 2.5.1, 1.7.2, 1.12.1 | Build tools only. The source archives include their own terms. |

## License texts and corresponding source

In Tonica.app, open `Contents/Resources/ffmpeg/licenses` and `Contents/Resources/ipod/licenses`. The libgpod upstream COPYING file contains the GNU Library GPL v2. For the core files that specify LGPL 2.1 or later, see the LGPL 2.1 text included with GLib and FFmpeg.

The [Tonica 2.0 release](https://github.com/Zerd0n/Tonica/releases/tag/v2.0) provides the matching [FFmpeg source](https://github.com/Zerd0n/Tonica/releases/download/v2.0/Tonica-2.0-ffmpeg-source.tar) and [iPod source](https://github.com/Zerd0n/Tonica/releases/download/v2.0/Tonica-2.0-ipod-source.tar). Keep both archives, the notices and the license texts available alongside the DMGs when redistributing them.

Extract both archives into one empty directory. From that directory, run `./scripts/build_ffmpeg.sh` and then `./scripts/build_ipod.sh` with the macOS command line tools and Python 3 installed. The archives include upstream sources, build settings, patches and the iPod adapter. The scripts verify the archives before building.

You may modify the linked libraries, replace them with compatible builds, and reverse engineer the combined work to debug those changes. After replacing a library in a local copy, re-sign the modified binaries and app bundle locally. Keep those permissions intact when redistributing the app.

## Changes to upstream files

On 2026-12-08, Tonica changed the following files during the build. The source archives retain the original upstream files. The changes are applied by `scripts/build_ipod.sh`.

- libgpod 0.8.3, `configure` — skip checks for tools unused by the library build. The build also copies unmodified `config.guess` and `config.sub` from libplist 2.7.0.
- libgpod 0.8.3, `src/itdb_itunesdb.c` — report artwork database write failures and keep parsing read-only.
- libgpod 0.8.3, `src/itdb_photoalbum.c` — allow a pixbuf as the image input.
- GdkPixbuf 2.42.12, `meson.build` — omit the thumbnailer.

These changes are distributed under the applicable upstream licenses. The 2.0 license supplement includes a build script that adds dated comments to the modified files.

## Additional libgpod notices

### src/itdb_hash58.c

```text
/*
|  Copyright (C) 2007 Christophe Fergeau <teuf@gnome.org>
|
|  The code in this file is heavily based on the proof-of-concept code
|  written by wtbw
|
| Redistribution and use in source and binary forms, with or without
| modification, are permitted provided that the following conditions are met:
|
|   1. Redistributions of source code must retain the above copyright
| notice, this list of conditions and the following disclaimer.
|   2. Redistributions in binary form must reproduce the above copyright
| notice, this list of conditions and the following disclaimer in the
| documentation and/or other materials provided with the distribution.
|   3. The name of the author may not be used to endorse or promote
| products derived from this software without specific prior written
| permission.
|
| THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
| IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
| OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
| IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT, INDIRECT,
| INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING,
| BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS
| OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
| ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
| OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT
| OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY
| OF SUCH DAMAGE.
|
|
|  iTunes and iPod are trademarks of Apple
|
|  This product is not supported/written/published by Apple!
*/
```

### src/rijndael.c

```text
/* Rijndael Block Cipher - rijndael.c

   Written by Mike Scott 21st April 1999
   mike@compapp.dcu.ie

   Permission for free direct or derivative use is granted subject
   to compliance with any conditions that the originators of the
   algorithm place on its exploitation.

*/
```

### src/rijndael.h

```text
/* Rijndael Block Cipher - rijndael.h

   Written by Mike Scott 21st April 1999
   mike@compapp.dcu.ie

   Permission for free direct or derivative use is granted subject
   to compliance with any conditions that the originators of the
   algorithm place on its exploitation.

*/
```
