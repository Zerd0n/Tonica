# Third-party notices

Tonica ships native media and device helpers as separate executables. The iPod database helper links to libgpod and GdkPixbuf at runtime. Tonica's Swift executable communicates with these tools through subprocess arguments, JSON and local files.

| Component | Release | License and scope |
|---|---|---|
| FFmpeg | 9.0.2 | LGPL-2.1-or-later with the selected build flags. GPL and nonfree components are disabled. |
| LAME | 4.0 | LGPL, shared library used by FFmpeg. |
| Opus | 1.6.1 | BSD-3-Clause, included in the FFmpeg tools. |
| libgpod | 0.8.3 | LGPL-2.1-or-later in the core source headers. The archive also contains GPL-2.0-or-later tools and bindings outside this build. |
| GLib and GdkPixbuf | 2.84.4 and 2.42.12 | LGPL-2.1-or-later. |
| proxy-libintl | commit `33934de` | LGPL-2.0-or-later. |
| libffi and PCRE2 | 3.4.8 and 10.45 | MIT and BSD-style licenses, respectively. See upstream texts for copyright and exceptions. |
| libplist | 2.7.0 | LGPL-2.1-or-later library used by libgpod. |
| pkgconf, Meson, Ninja | pinned by the build scripts | Build-time tools. Their executables are excluded from the app. |

License texts ship in `Contents/Resources/ffmpeg/licenses` and `Contents/Resources/ipod/licenses`. Distribute the matching `Tonica-2.0-ffmpeg-source.tar` and `Tonica-2.0-ipod-source.tar` with the DMGs. They include the pinned upstream archives, build configuration, libgpod patch and native adapters. Extract both archives to the same directory and run `scripts/build_ffmpeg.sh` followed by `scripts/build_ipod.sh` to rebuild the bundled helpers.

The dynamic libraries remain replaceable. A modified app bundle needs a new local signature after replacing a dylib. Preserve the license texts, provide matching corresponding source and enable users to rebuild and debug modified libraries when distributing. This document does not change Tonica's license.
