#!/bin/zsh
# сборка Tonica.app и dmg в dist/
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
APP_NAME=Tonica
VERSION=2.0
ARCH=$(uname -m)
FFMPEG_ROOT="$ROOT/.build/ffmpeg-$ARCH"
FF_BIN_DIR=${TONICA_FFMPEG_BIN_DIR:-"$FFMPEG_ROOT/bin"}
DIST=$ROOT/dist
BUILD=$ROOT/.build/package-$ARCH
APP=$BUILD/$APP_NAME.app

echo "==> Компиляция"
swift build -c release --arch "$ARCH" "$@"
BIN=$(swift build -c release --show-bin-path "$@")/$APP_NAME

if [[ -z "${TONICA_FFMPEG_BIN_DIR:-}" || ! -x "$FFMPEG_ROOT/bin/pkgconf" ]]; then
  "$ROOT/scripts/build_ffmpeg.sh"
fi
"$ROOT/scripts/build_ipod.sh"

rm -rf "$BUILD"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$DIST"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

echo "==> Иконка"
ICONSET=$BUILD/AppIcon.iconset; mkdir -p "$ICONSET"
swift scripts/make_icon.swift "$BUILD/icon.png"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$BUILD/icon.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sips -z $((sz*2)) $((sz*2)) "$BUILD/icon.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>local.tonica.app</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSAppleEventsUsageDescription</key><string>Tonica imports converted files and adds them to Music playlists when requested.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Audio</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array><string>public.audio</string><string>public.folder</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/ru.lproj"
cat > "$APP/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSAppleEventsUsageDescription" = "Tonica imports converted files and adds them to Music playlists when requested.";
STRINGS
cat > "$APP/Contents/Resources/ru.lproj/InfoPlist.strings" <<'STRINGS'
"NSAppleEventsUsageDescription" = "Tonica импортирует сконвертированные треки и добавляет их в плейлисты приложения «Музыка» по вашему запросу.";
STRINGS

echo "==> Встраиваю FFmpeg и FFprobe"
FF_DIR=$APP/Contents/Resources/ffmpeg
mkdir -p "$FF_DIR/bin" "$FF_DIR/lib"
if [[ ! -x "$FF_BIN_DIR/ffmpeg" || ! -x "$FF_BIN_DIR/ffprobe" ]]; then
  echo "FFmpeg и FFprobe не найдены в $FF_BIN_DIR" >&2
  exit 1
fi

python3 scripts/bundle_native_tools.py "$FF_DIR" "$ARCH" "$FF_BIN_DIR" ffmpeg ffprobe

echo "==> Встраиваю libgpod"
IPOD_DIR=$APP/Contents/Resources/ipod
IPOD_WORK=$ROOT/.build/ipod-work-$ARCH
mkdir -p "$IPOD_DIR/"{bin,lib,licenses}
python3 scripts/bundle_native_tools.py "$IPOD_DIR" "$ARCH" "$ROOT/.build/ipod-$ARCH/bin" tonica-ipoddb
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
for license in \
  libgpod-0.8.3/COPYING glib-2.84.4/COPYING gdk-pixbuf-2.42.12/COPYING \
  libffi-3.4.8/LICENSE pcre2-10.45/LICENCE.md libplist-2.7.0/COPYING.LESSER
do
  cp "$IPOD_WORK/$license" "$IPOD_DIR/licenses/${license//\//-}"
done
PROXY_LICENSE=$(find "$IPOD_WORK/glib-2.84.4/subprojects/proxy-libintl" -maxdepth 1 -iname 'copying*' -print -quit)
if [[ -n "$PROXY_LICENSE" ]]; then cp "$PROXY_LICENSE" "$IPOD_DIR/licenses/proxy-libintl-COPYING"; fi

mkdir -p "$BUILD/ipod-source/"{.build/ipod-sources,scripts,Native}
while read -r hash file url; do
  cp "$ROOT/.build/ipod-sources/$file" "$BUILD/ipod-source/.build/ipod-sources/"
done < scripts/ipod-sources.lock
cp scripts/{ipod-sources.lock,build_ipod.sh,build_ffmpeg.sh,bundle_native_tools.py} "$BUILD/ipod-source/scripts/"
cp Native/*.m "$BUILD/ipod-source/Native/"
cp THIRD_PARTY_NOTICES.md "$BUILD/ipod-source/"
tar -cf "$BUILD/$APP_NAME-$VERSION-ipod-source.tar" -C "$BUILD/ipod-source" .
find "$IPOD_DIR/lib" -type f -name "*.dylib" -exec codesign --force --sign - {} +
for helper in "$IPOD_DIR"/bin/*; do codesign --force --sign - "$helper"; done
fixture="$BUILD/tonica-stage-$(uuidgen)"
mkdir "$fixture"
"$IPOD_DIR/bin/tonica-ipoddb" fixture "$fixture" MA002
"$IPOD_DIR/bin/tonica-ipoddb" read "$fixture" > "$BUILD/ipod-smoke.json"


if [[ -z "${TONICA_FFMPEG_BIN_DIR:-}" ]]; then
  NOTICE_DIR=$FF_DIR/licenses
  FF_WORK=$ROOT/.build/ffmpeg-build-$ARCH
  mkdir -p "$NOTICE_DIR"
  cp "$FF_WORK/ffmpeg-9.0.2/COPYING.LGPLv2.1" "$NOTICE_DIR/FFmpeg-LGPL-2.1.txt"
  cp "$FF_WORK/lame-4.0/COPYING" "$NOTICE_DIR/LAME-LGPL.txt"
  cp "$FF_WORK/opus-1.6.1/COPYING" "$NOTICE_DIR/Opus-BSD.txt"
  cat > "$NOTICE_DIR/README.txt" <<'NOTICE'
FFmpeg 9.0.2 (LGPL 2.1 or later), LAME 4.0 (LGPL) and Opus 1.6.1 (BSD).
Corresponding source archives and the build script are in
Tonica-2.0-ffmpeg-source.tar alongside the Tonica 2.0 distribution.
NOTICE
  mkdir -p "$BUILD/ffmpeg-source/"{.build/ffmpeg-sources,scripts}
  cp "$ROOT"/.build/ffmpeg-sources/{ffmpeg-9.0.2.tar.xz,lame-4.0.tar.gz,opus-1.6.1.tar.gz,pkgconf-2.5.1.tar.xz} \
    "$BUILD/ffmpeg-source/.build/ffmpeg-sources/"
  cp "$ROOT/scripts/build_ffmpeg.sh" "$BUILD/ffmpeg-source/scripts/"
  tar -cf "$BUILD/$APP_NAME-$VERSION-ffmpeg-source.tar" -C "$BUILD/ffmpeg-source" .
fi

find "$FF_DIR/lib" -type f -name "*.dylib" -exec codesign --force --sign - {} +
codesign --force --sign - "$FF_DIR/bin/ffmpeg"
codesign --force --sign - "$FF_DIR/bin/ffprobe"
"$FF_DIR/bin/ffmpeg" -hide_banner -version > "$BUILD/ffmpeg-version.txt"
"$FF_DIR/bin/ffprobe" -hide_banner -version > "$BUILD/ffprobe-version.txt"
head -1 "$BUILD/ffmpeg-version.txt"

echo "==> Подпись приложения"
codesign --force --sign - "$APP/Contents/MacOS/$APP_NAME"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Создание DMG"
STAGE=$BUILD/dmg; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG=$DIST/$APP_NAME-$VERSION-$ARCH.dmg
STAGED_DMG=$BUILD/$APP_NAME-$VERSION.dmg
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$STAGED_DMG" >/dev/null
hdiutil verify "$STAGED_DMG" >/dev/null
mv -f "$STAGED_DMG" "$DMG"
osascript -l JavaScript -e 'function run(args) {
  ObjC.import("AppKit")
  $.NSWorkspace.sharedWorkspace.setIconForFileOptions($.NSImage.alloc.initWithContentsOfFile(args[0]), args[1], 0)
}' "$BUILD/icon.png" "$DMG" >/dev/null 2>&1 || true
if [[ -f "$BUILD/$APP_NAME-$VERSION-ffmpeg-source.tar" ]]; then
  mv -f "$BUILD/$APP_NAME-$VERSION-ffmpeg-source.tar" "$DIST/"
fi

mv -f "$BUILD/$APP_NAME-$VERSION-ipod-source.tar" "$DIST/"

rm -rf "$DIST/$APP_NAME-$ARCH.app"; cp -R "$APP" "$DIST/$APP_NAME-$ARCH.app"
echo "==> Готово"
ls -lh "$DMG"
