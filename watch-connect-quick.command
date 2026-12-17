#!/bin/bash
# Pixel Watch かんたん接続 - ワンクリック即接続ランチャー（常駐ゼロ）
# ダブルクリックするとメニューを出さずに自動接続し、通知を出してすぐ終了します。
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$SCRIPT_DIR/watch-connect-gui.sh" --quick "$@"
