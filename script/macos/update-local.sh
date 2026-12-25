#!/bin/bash
set -euo pipefail

# One-command local build, sign, install, and relaunch for macOS (osx-arm64).
# Reuses ffmpeg/ffprobe from the currently installed app so no binary assets
# need to live in the repository.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
APP_DEST="/Applications/哔哩下载姬.app"
VERSION="${DOWNKYI_VERSION:-$(tr -d '[:space:]' < "$REPO_ROOT/version.txt")}"
ARCH="${DOWNKYI_ARCH:-$(uname -m)}"
case "$ARCH" in
  arm64|aarch64) ARCH="arm64" ;;
  x86_64|x64) ARCH="x64" ;;
  *)
    echo "Unsupported architecture: $ARCH" >&2
    exit 1
    ;;
esac

# Prefer a stable local signing identity so macOS Keychain recognizes rebuilt
# apps and honors "Always Allow" across updates instead of re-prompting.
if [ -z "${DOWNKYI_LOCAL_SIGNING_IDENTITY:-}" ]; then
  DOWNKYI_LOCAL_SIGNING_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F '"' '/Apple Development:/ { print $2; exit }')"
fi
SIGNING_IDENTITY="${DOWNKYI_LOCAL_SIGNING_IDENTITY:--}"

STAGE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/downkyi-update.XXXXXX")"
PUBLISH_DIR="$STAGE_ROOT/publish"
trap 'rm -rf "$STAGE_ROOT" "$SCRIPT_DIR/哔哩下载姬.app"' EXIT

mkdir -p "$PUBLISH_DIR"

echo "[1/4] Publishing osx-$ARCH Release ($VERSION)..."
dotnet publish "$REPO_ROOT/src/DownKyi/DownKyi.csproj" \
  --self-contained \
  -r "osx-$ARCH" \
  -c Release \
  -p:DebugType=None \
  -p:DebugSymbols=false \
  -o "$PUBLISH_DIR"

FFMPEG_SRC="$APP_DEST/Contents/MacOS/ffmpeg"
if [ -d "$REPO_ROOT/src/DownKyi.Core/Binary/osx-$ARCH/ffmpeg" ]; then
  mkdir -p "$PUBLISH_DIR/ffmpeg"
  cp -RL "$REPO_ROOT/src/DownKyi.Core/Binary/osx-$ARCH/ffmpeg/." "$PUBLISH_DIR/ffmpeg/"
elif [ -d "$FFMPEG_SRC" ]; then
  mkdir -p "$PUBLISH_DIR/ffmpeg"
  cp -RL "$FFMPEG_SRC/." "$PUBLISH_DIR/ffmpeg/"
else
  echo "Warning: no ffmpeg directory found; continuing without bundled ffmpeg." >&2
fi
if [ -f "$PUBLISH_DIR/ffmpeg/ffmpeg" ]; then
  chmod +x "$PUBLISH_DIR/ffmpeg/ffmpeg"
fi
if [ -f "$PUBLISH_DIR/ffmpeg/ffprobe" ]; then
  chmod +x "$PUBLISH_DIR/ffmpeg/ffprobe"
fi

echo "[2/4] Packaging 哔哩下载姬.app..."
(
  cd "$SCRIPT_DIR"
  PUBLISH_OUTPUT_DIRECTORY="$PUBLISH_DIR/." /bin/bash ./package.sh "$ARCH" "$VERSION" >/dev/null
)

APP_BUILT="$SCRIPT_DIR/哔哩下载姬.app"
MAIN_EXECUTABLE="$APP_BUILT/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_BUILT/Contents/Info.plist")"

echo "[3/4] Signing with identity: $SIGNING_IDENTITY"
. "$SCRIPT_DIR/codesign-common.sh"
find "$APP_BUILT/Contents" -type f -print0 | while IFS= read -r -d '' file; do
  if [ "$file" = "$MAIN_EXECUTABLE" ]; then
    continue
  fi
  if is_signable_app_file "$file"; then
    codesign --force --sign "$SIGNING_IDENTITY" "$file" >/dev/null 2>&1
  fi
done
codesign --force --sign "$SIGNING_IDENTITY" "$MAIN_EXECUTABLE" >/dev/null 2>&1
codesign --force --sign "$SIGNING_IDENTITY" "$APP_BUILT" >/dev/null 2>&1
codesign --verify --strict "$APP_BUILT"

echo "[4/4] Installing to $APP_DEST..."
if pgrep -fx "$APP_DEST/Contents/MacOS/DownKyi" >/dev/null 2>&1; then
  pkill -fx "$APP_DEST/Contents/MacOS/DownKyi" || true
  sleep 1
fi
rm -rf "$APP_DEST"
mv "$APP_BUILT" "$APP_DEST"
xattr -cr "$APP_DEST"

echo "Done! Installed $APP_DEST (signed with: $SIGNING_IDENTITY)"
if [ "${DOWNKYI_NO_OPEN:-0}" != "1" ]; then
  open "$APP_DEST"
fi
