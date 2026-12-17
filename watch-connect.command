#!/bin/bash
# Pixel Watch かんたん接続 (CLI版ダブルクリック用ランチャー)
# 本体は同フォルダの watch-connect.sh です。
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$SCRIPT_DIR/watch-connect.sh" "$@"
