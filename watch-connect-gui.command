#!/bin/bash
# Pixel Watch かんたん接続 (GUI版ダブルクリック用ランチャー)
# 本体は同フォルダの watch-connect-gui.sh です。
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$SCRIPT_DIR/watch-connect-gui.sh" "$@"
