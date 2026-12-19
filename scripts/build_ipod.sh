#!/bin/bash
# Build the isolated iPod tools and their shared libraries for macOS 14.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
ARCH=$(uname -m)
CACHE=$ROOT/.build/ipod-sources
WORK=$ROOT/.build/ipod-work-$ARCH
PREFIX=$ROOT/.build/ipod-$ARCH
JOBS=${TONICA_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}
mkdir -p "$CACHE" "$WORK" "$PREFIX"/{bin,lib/pkgconfig,licenses}
export MACOSX_DEPLOYMENT_TARGET=14.0
export CC=/usr/bin/clang CXX=/usr/bin/clang++
export CFLAGS='-O2 -mmacosx-version-min=14.0' CXXFLAGS='-O2 -mmacosx-version-min=14.0'
export LDFLAGS='-mmacosx-version-min=14.0 -Wl,-headerpad_max_install_names'
export PKG_CONFIG=$ROOT/.build/ffmpeg-$ARCH/bin/pkgconf PKG_CONFIG_LIBDIR=$PREFIX/lib/pkgconfig
export PATH="$PREFIX/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset PKG_CONFIG_PATH
export ac_cv_prog_cc_c23=no lt_cv_sys_max_cmd_len=131072

while read -r hash file url; do
    if ! (cd "$CACHE" && printf '%s  %s\n' "$hash" "$file" | shasum -a 256 -c --status); then
        temp=$(mktemp "$CACHE/download.XXXXXX")
        trap 'rm -f "$temp"' EXIT
        curl -fsSL --retry 2 --connect-timeout 15 --max-time 240 -o "$temp" "$url"
        printf '%s  %s\n' "$hash" "$temp" | shasum -a 256 -c --status
        mv -f "$temp" "$CACHE/$file"
        trap - EXIT
    fi
done < scripts/ipod-sources.lock

stamp=$(shasum -a 256 scripts/build_ipod.sh scripts/ipod-sources.lock | shasum -a 256 | cut -d ' ' -f1)

build() {
    local name=$1 archive=$2 method=$3
    local stamp=$stamp
    shift 3
    if [[ -f "$PREFIX/.$name" && $(cat "$PREFIX/.$name") == "$stamp" ]]; then return; fi
    echo "==> $name"
    rm -rf "$WORK/$name" "$WORK/$name-build"
    tar -xf "$CACHE/$archive" -C "$WORK"
    if ! (cd "$WORK/$name" && "$method" "$@") >"$WORK/$name.log" 2>&1; then
        tail -n 50 "$WORK/$name.log" >&2
        return 1
    fi
    printf '%s\n' "$stamp" > "$PREFIX/.$name"
}

autotools() {
    ./configure --prefix="$PREFIX" --enable-shared --disable-static --disable-dependency-tracking "$@"
    make -j "$JOBS"
    make install
}

ninja_build() {
    /usr/bin/python3 configure.py --bootstrap
    install -m 755 ninja "$PREFIX/bin/ninja"
}

meson_build() {
    local builddir=$PWD/build
    /usr/bin/python3 "$WORK/meson-1.7.2/meson.py" setup "$builddir" --prefix "$PREFIX" \
        --buildtype release --wrap-mode nodownload -Dpkg_config_path="$PKG_CONFIG_LIBDIR" "$@"
    ninja -C "$builddir" -j "$JOBS"
    ninja -C "$builddir" install
}

glib_build() {
    tar -xf "$CACHE/proxy-libintl-33934de.tar.gz" -C subprojects
    mv subprojects/proxy-libintl-33934de09af6a6627eb44e310a8079df009abdbb subprojects/proxy-libintl
    meson_build -Dnls=disabled -Dtests=false -Dintrospection=disabled -Dsysprof=disabled -Dlibmount=disabled -Dxattr=false
}

pixbuf_build() {
    sed -i '' "/^[[:space:]]*subdir('thumbnailer')/d" meson.build
    sed -i '' '1i\
# Modified by Tonica on 2026-12-08 to omit the thumbnailer.
' meson.build
    meson_build "$@"
}

gpod_build() {
    # The translation tools and GUI utilities are outside the library target.
    # Bypass only their configure checks. Use current autotools host detection.
    cp "$WORK/libplist-2.7.0/config.guess" "$WORK/libplist-2.7.0/config.sub" .
    /usr/bin/python3 - <<'PY'
from pathlib import Path
p = Path("configure")
s = p.read_text()
a = s.index('INTLTOOL_REQUIRED_VERSION_AS_INT=')
b = s.index('# Substitute ALL_LINGUAS', a)
s = s[:a] + s[b:]
p.write_text(s.replace("\n", "\n# Modified by Tonica on 2026-12-08 to skip unused tool checks.\n", 1))
p = Path("src/itdb_itunesdb.c")
s = p.read_text()
old = "        ipod_write_artwork_db (itdb);"
assert s.count(old) == 1
s = s.replace(old, """        if (ipod_write_artwork_db (itdb) != 0) {
            g_set_error_literal (&fexp->error, G_FILE_ERROR, G_FILE_ERROR_FAILED, "ArtworkDB write failed");
            goto err;
        }""")
a = s.index("\titdb_hash72_extract_hash_info (fimp->itdb->device,")
b = s.index(";", a) + 1
s = s[:a] + "\t/* Tonica keeps parsing read-only, including on Hash72 devices. */" + s[b:]
p.write_text("/* Modified by Tonica on 2026-12-08 for artwork errors and read-only parsing. */\n" + s)
p = Path("src/itdb_photoalbum.c")
s = p.read_text()
old = "g_return_val_if_fail (filename || image_data, NULL);"
assert s.count(old) == 1
p.write_text("/* Modified by Tonica on 2026-12-08 to accept a pixbuf. */\n" +
             s.replace(old, "g_return_val_if_fail (filename || image_data || pixbuf, NULL);"))
PY
    LIBPLIST_CFLAGS="$("$PKG_CONFIG" --cflags libplist-2.0)" \
        LIBGPOD_CFLAGS="$("$PKG_CONFIG" --cflags glib-2.0 gobject-2.0 gmodule-2.0 libplist-2.0)" \
        LIBGPOD_LIBS="$("$PKG_CONFIG" --libs glib-2.0 gobject-2.0 gmodule-2.0 libplist-2.0) -lsqlite3" \
        LIBXML_CFLAGS="-I$(xcrun --show-sdk-path)/usr/include/libxml2" LIBXML_LIBS="-lxml2" \
        ./configure --prefix="$PREFIX" --enable-shared --disable-static --without-libimobiledevice \
            --without-hal --disable-udev --without-python --enable-gdk-pixbuf
    make -C src -j "$JOBS"
    make -C src install
}
if [[ ! -x "$PKG_CONFIG" ]]; then
    echo "Run scripts/build_ffmpeg.sh first to install the pinned pkgconf." >&2
    exit 1
fi
classic() {
    build ninja-1.12.1 ninja-1.12.1.tar.gz ninja_build
    if [[ ! -f "$WORK/meson-1.7.2/meson.py" ]]; then tar -xf "$CACHE/meson-1.7.2.tar.gz" -C "$WORK"; fi
    build pcre2-10.45 pcre2-10.45.tar.bz2 autotools
    build libffi-3.4.8 libffi-3.4.8.tar.gz autotools --disable-docs
    build glib-2.84.4 glib-2.84.4.tar.xz glib_build
    build gdk-pixbuf-2.42.12 gdk-pixbuf-2.42.12.tar.xz pixbuf_build -Dpng=disabled -Djpeg=disabled -Dgif=disabled \
        -Dtiff=disabled -Dbuiltin_loaders=none -Dintrospection=disabled -Dman=false -Dtests=false -Dinstalled_tests=false
    build libgpod-0.8.3 libgpod-0.8.3.tar.bz2 gpod_build
    /usr/bin/clang -fobjc-arc -framework AppKit -framework ImageIO -framework Foundation $CFLAGS $LDFLAGS \
        -I"$PREFIX/include/gpod-1.0" -L"$PREFIX/lib" -lgpod \
        $("$PKG_CONFIG" --cflags --libs gdk-pixbuf-2.0) Native/iPodDatabase.m -o "$PREFIX/bin/tonica-ipoddb"
}
build libplist-2.7.0 libplist-2.7.0.tar.bz2 autotools --without-cython
classic
