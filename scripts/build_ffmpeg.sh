#!/bin/bash
# Build the bundled tools for the native architecture and macOS 14.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
CACHE=$ROOT/.build/ffmpeg-sources
ARCH=$(uname -m)
PREFIX=$ROOT/.build/ffmpeg-$ARCH
WORK=$ROOT/.build/ffmpeg-build-$ARCH
JOBS=${TONICA_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}
STAMP=$(shasum -a 256 "$ROOT/scripts/build_ffmpeg.sh" | cut -d ' ' -f 1)
if [[ -x "$PREFIX/bin/ffmpeg" && -x "$PREFIX/bin/ffprobe" && -f "$PREFIX/stamp" ]] &&
   [[ $(cat "$PREFIX/stamp") == "$STAMP" ]]; then
    exit 0
fi
mkdir -p "$CACHE" "$WORK" "$PREFIX"

download() {
    local file=$1 url=$2 hash=$3
    if ! (cd "$CACHE" && printf '%s  %s\n' "$hash" "$file" | shasum -a 256 -c --status); then
        local temp
        temp=$(mktemp "$CACHE/download.XXXXXX")
        if ! curl --fail --location --retry 2 --connect-timeout 15 --max-time 240 --silent --show-error \
            -o "$temp" "$url" ||
            ! printf '%s  %s\n' "$hash" "$temp" | shasum -a 256 -c --status; then
            rm -f "$temp"
            printf 'Checksum or download failed for %s\n' "$file" >&2
            exit 1
        fi
        mv -f "$temp" "$CACHE/$file"
    fi
}

download ffmpeg-9.0.2.tar.xz https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz \
    8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
download lame-4.0.tar.gz https://downloads.sourceforge.net/project/lame/lame/4.0/lame-4.0.tar.gz \
    3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb
download opus-1.6.1.tar.gz https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz \
    6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
download pkgconf-2.5.1.tar.xz https://distfiles.ariadne.space/pkgconf/pkgconf-2.5.1.tar.xz \
    cd05c9589b9f86ecf044c10a2269822bc9eb001eced2582cfffd658b0a50c243

export MACOSX_DEPLOYMENT_TARGET=14.0
export CC=/usr/bin/clang
export CFLAGS='-O2 -mmacosx-version-min=14.0'
export LDFLAGS='-mmacosx-version-min=14.0 -Wl,-headerpad_max_install_names'
export PKG_CONFIG_LIBDIR=$PREFIX/lib/pkgconfig
unset PKG_CONFIG_PATH

configure_and_build() {
    local name=$1 archive=$2 target=$3
    shift 3
    local log=$WORK/$name.log
    printf '==> Building %s (%s)\n' "$name" "$log"
    rm -rf "$WORK/$name"
    tar -xf "$CACHE/$archive" -C "$WORK"
    if ! (cd "$WORK/$name" &&
        ./configure --prefix="$PREFIX" "$@" &&
        make -j "$JOBS" &&
        make "$target") >"$log" 2>&1; then
        tail -n 40 "$log" >&2
        exit 1
    fi
}

configure_and_build pkgconf-2.5.1 pkgconf-2.5.1.tar.xz install --disable-shared --enable-static
export PKG_CONFIG=$PREFIX/bin/pkgconf
export ac_cv_prog_cc_c23=no
configure_and_build lame-4.0 lame-4.0.tar.gz install --disable-decoder --disable-frontend --disable-debug \
    --disable-dependency-tracking --enable-shared --disable-static
configure_and_build opus-1.6.1 opus-1.6.1.tar.gz install --disable-doc --disable-shared --enable-static

configure_and_build ffmpeg-9.0.2 ffmpeg-9.0.2.tar.xz install-progs \
    --disable-autodetect --disable-network --disable-doc --disable-debug --disable-ffplay --disable-x86asm \
    --disable-shared --enable-static --enable-libopus --enable-libmp3lame --enable-audiotoolbox --enable-zlib --enable-videotoolbox \
    --pkg-config="$PKG_CONFIG" --pkg-config-flags=--static --extra-cflags="-I$PREFIX/include -mmacosx-version-min=14.0" \
    --extra-ldflags="-L$PREFIX/lib -mmacosx-version-min=14.0 -Wl,-headerpad_max_install_names" \
    --disable-encoders \
    --enable-encoder=aac,aac_at,alac,flac,libmp3lame,libopus,vorbis,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,mjpeg,png,mpeg4,srt

"$PREFIX/bin/ffmpeg" -hide_banner -version >"$WORK/version.txt"
"$PREFIX/bin/ffprobe" -hide_banner -version >/dev/null
printf '%s\n' "$STAMP" > "$PREFIX/stamp"
