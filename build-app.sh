#!/bin/bash
# ============================================================
# PixelWatchConnect.app ビルドスクリプト (v5.2)
# 既存の署名済み PixelWatchConnect.app を上書きせず、
# /tmp 上でクリーンに組み立て・署名してから dist/PixelWatchConnect.app へ配置します。
# （iCloud Drive 配下の Desktop でも codesign の detritus エラーを回避）
#
# 使い方:
#   ./build-app.sh                        # 未署名で dist/ に生成
#   SIGN_IDENTITY="-" ./build-app.sh      # アドホック署名つきで生成
#   SIGN_IDENTITY="Developer ID Application: ..." ./build-app.sh
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(sed -n 's/^VERSION="\([^"]*\)"/\1/p' "$SCRIPT_DIR/watch-connect-core.sh" | head -1)"
if [ -z "$VERSION" ]; then
  echo "エラー: watch-connect-core.sh から VERSION を取得できませんでした。" >&2
  exit 1
fi

bash -n "$SCRIPT_DIR/watch-connect-core.sh"
bash -n "$SCRIPT_DIR/watch-connect-gui.sh"

STAGE_DIR="$(mktemp -d /tmp/pwc-build.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT
STAGE_APP="$STAGE_DIR/PixelWatchConnect.app"

mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"

cat "$SCRIPT_DIR/watch-connect-gui.sh" > "$STAGE_APP/Contents/MacOS/watch-connect-gui"
cat "$SCRIPT_DIR/watch-connect-core.sh" > "$STAGE_APP/Contents/Resources/watch-connect-core.sh"
chmod +x "$STAGE_APP/Contents/MacOS/watch-connect-gui" "$STAGE_APP/Contents/Resources/watch-connect-core.sh"

printf 'APPL????' > "$STAGE_APP/Contents/PkgInfo"

cat > "$STAGE_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>PixelWatchConnect</string>
  <key>CFBundleDisplayName</key>
  <string>Pixel Watch かんたん接続</string>
  <key>CFBundleIdentifier</key>
  <string>com.pasopaso.watchconnect</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleExecutable</key>
  <string>watch-connect-gui</string>
  <key>LSMinimumSystemVersion</key>
  <string>11.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

xattr -cr "$STAGE_APP" 2>/dev/null || true

if [ -n "${SIGN_IDENTITY:-}" ]; then
  if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --deep --sign - "$STAGE_APP"
  else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$STAGE_APP"
  fi
fi

# ビルド結果の自己検証（バンドル単体で共通コアを読み込んで起動できること）
ver_check="$("$STAGE_APP/Contents/MacOS/watch-connect-gui" --version)"
if [ "$ver_check" != "Pixel Watch かんたん接続 GUI版 v${VERSION}" ]; then
  echo "エラー: ビルド後の起動検証に失敗しました: $ver_check" >&2
  exit 1
fi

OUT_DIR="$SCRIPT_DIR/dist"
APP_DIR="$OUT_DIR/PixelWatchConnect.app"
mkdir -p "$OUT_DIR"
rm -rf "$APP_DIR"
ditto --norsrc "$STAGE_APP" "$APP_DIR"

echo "ビルド完了: $APP_DIR (v${VERSION})"
