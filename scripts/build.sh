#!/bin/zsh
# сборка Tonica.app и dmg в dist/
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
APP_NAME=Tonica
VERSION=1.2
ARCH=$(uname -m)
FFMPEG_ROOT="$ROOT/.build/ffmpeg-$ARCH"
FF_BIN_DIR=${TONICA_FFMPEG_BIN_DIR:-"$FFMPEG_ROOT/bin"}
DIST=$ROOT/dist
BUILD=$ROOT/.build/package
APP=$BUILD/$APP_NAME.app

echo "==> Компиляция"
swift build -c release "$@"
BIN=$(swift build -c release --show-bin-path "$@")/$APP_NAME

if [[ -z "${TONICA_FFMPEG_BIN_DIR:-}" ]]; then
  "$ROOT/scripts/build_ffmpeg.sh"
fi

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
  <key>CFBundleVersion</key><string>2</string>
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

python3 - "$FF_DIR" "$ARCH" "$FF_BIN_DIR" <<'PYTHON'
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

dest, architecture, bin_dir = sys.argv[1:]
dest, bin_dir = Path(dest), Path(bin_dir).resolve()
lib_dir = dest / "lib"
binaries = {name: (bin_dir / name).resolve() for name in ("ffmpeg", "ffprobe")}

def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)

def dependencies(path):
    return [line.strip().split(" (", 1)[0] for line in run("otool", "-L", str(path)).splitlines()
            if " (compatibility version" in line]

def external(path):
    return path.startswith("/") and not path.startswith(("/usr/lib/", "/System/Library/"))

def validate(path):
    run("lipo", str(path), "-verify_arch", architecture)
    commands = run("otool", "-arch", architecture, "-l", str(path))
    minimum = re.search(r"^\s*minos (\d+)\.(\d+)", commands, re.M)
    if not minimum:
        minimum = re.search(r"LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\d+)\.(\d+)", commands)
    if not minimum or tuple(map(int, minimum.groups())) > (14, 0):
        raise SystemExit(f"{path} does not target macOS 14.0. Use scripts/build_ffmpeg.sh.")

libs = {}
todo = list(binaries.values())
while todo:
    path = todo.pop()
    validate(path)
    for dependency in dependencies(path):
        if not external(dependency):
            continue
        name = os.path.basename(dependency)
        original = Path(dependency).resolve(strict=True)
        if name in libs and libs[name] != original:
            raise SystemExit(f"Conflicting libraries named {name}")
        if name not in libs:
            libs[name] = original
            todo.append(original)

def relocate(source, target, is_binary):
    shutil.copy2(source, target)
    os.chmod(target, 0o755)
    prefix = "@executable_path/../lib/" if is_binary else "@loader_path/"
    command = ["install_name_tool"]
    if not is_binary:
        command += ["-id", prefix + target.name]
    for dependency in dependencies(target):
        if external(dependency):
            command += ["-change", dependency, prefix + os.path.basename(dependency)]
    if len(command) > 1:
        subprocess.run([*command, str(target)], check=True)

for name, original in libs.items():
    relocate(original, lib_dir / name, False)
for name, original in binaries.items():
    relocate(original, dest / "bin" / name, True)
print(f"   {len(libs)} linked libraries bundled")
PYTHON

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
Tonica-1.2-ffmpeg-source.tar alongside the Tonica 1.2 distribution.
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
DMG=$DIST/$APP_NAME-$VERSION.dmg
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

rm -rf "$DIST/$APP_NAME.app"; cp -R "$APP" "$DIST/"
echo "==> Готово"
ls -lh "$DMG"
