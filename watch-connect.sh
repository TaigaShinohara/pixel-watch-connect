#!/bin/bash
# ============================================================
# Pixel Watch かんたん接続 v5.2 (CLI版)
# Mac専用 / bash 3.2 互換 / 外部依存は adb のみ
#
# ・ダブルクリック（watch-connect.command）で起動すると、
#   未接続ならまず自動でつないでからメニューを表示します
# ・ターミナルからの引数実行:
#   ./watch-connect.sh --auto                     自動接続だけ（IP:ポート不要）
#   ./watch-connect.sh --watch                    時計ONを検知して即自動接続（見守り待機）
#   ./watch-connect.sh --install-agent            Mac常駐の自動接続見守りをON
#   ./watch-connect.sh --uninstall-agent          Mac常駐の自動接続見守りをOFF
#   ./watch-connect.sh --agent-status             自動接続見守りの状態確認
#   ./watch-connect.sh app.apk                    自動接続＋APKを入れる
#   ./watch-connect.sh 192.168.1.5:37123          手動指定で接続
#   ./watch-connect.sh 192.168.1.5:37123 app.apk  手動接続＋APKを入れる
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CORE_LIB="$SCRIPT_DIR/watch-connect-core.sh"
if [ ! -f "$CORE_LIB" ]; then
  echo "エラー: 共通ライブラリが見つかりません: $CORE_LIB" >&2
  exit 1
fi
# shellcheck source=watch-connect-core.sh
. "$CORE_LIB"
trap 'wc_lock_release' EXIT INT TERM

# ---------- CLI用 UI ----------

line() { echo "------------------------------------------------------------"; }

ui_progress() {
  if [ -t 1 ]; then
    printf '\r\033[K %s…' "$1"
  fi
}

ui_progress_clear() {
  if [ -t 1 ]; then
    printf '\r\033[K'
  fi
}

ui_hint() {
  ui_progress_clear
  echo ""
  echo " $1"
}

ui_on_watch_connected() {
  echo "$(date '+%H:%M:%S') ◎ 自動接続しました: $2 ($1)"
  wc_notify_mac "Pixel Watch に自動接続しました" "$2"
}

ui_on_watch_attention() {
  echo "$(date '+%H:%M:%S') ！ 要対応 ($1): $2 - $3"
  wc_notify_mac "$2" "$3"
}

# ---------- ヘルプ・バージョン・エージェント管理（adb 不要で即返す） ----------

case "${1:-}" in
  --help|-h)
    echo "Pixel Watch かんたん接続 v$VERSION"
    echo ""
    echo "使い方:"
    echo "  引数なしで実行 → 自動接続を試してから番号メニュー"
    echo "  ./watch-connect.sh --auto                   自動接続だけ（IP:ポート不要）"
    echo "  ./watch-connect.sh --watch                  時計ONをイベント検知して即自動接続"
    echo "  ./watch-connect.sh --install-agent          バックグラウンド自動接続をON（LaunchAgent）"
    echo "  ./watch-connect.sh --uninstall-agent        バックグラウンド自動接続をOFF"
    echo "  ./watch-connect.sh --agent-status           バックグラウンド自動接続の状態を表示"
    echo "  ./watch-connect.sh [IP:ポート] [アプリ.apk]"
    echo "  ./watch-connect.sh --version                バージョン表示"
    exit 0 ;;
  --version|-v)
    echo "Pixel Watch かんたん接続 v$VERSION"
    exit 0 ;;
  --agent-status)
    if wc_agent_installed; then
      echo "自動接続の見守り: ON ($WC_AGENT_PLIST)"
      exit 0
    else
      echo "自動接続の見守り: OFF"
      exit 1
    fi ;;
  --install-agent)
    if wc_agent_install "$SCRIPT_DIR/watch-connect.sh"; then
      echo "◎ 自動接続の見守りをONにしました（時計のワイヤレスデバッグをONにするだけで自動接続します）"
      exit 0
    else
      echo "× 自動接続の見守りの登録に失敗しました。" >&2
      exit 1
    fi ;;
  --uninstall-agent)
    wc_agent_uninstall
    echo "◎ 自動接続の見守りをOFFにしました。"
    exit 0 ;;
esac

# ---------- adb 検出 ----------

ADB="${WC_ADB:-$(find_adb "$SCRIPT_DIR" || true)}"

if [ -z "$ADB" ]; then
  line
  echo " Pixel Watch かんたん接続 v$VERSION"
  line
  echo ""
  echo " 準備に必要な道具（adb）が、このパソコンにまだ入っていません。"
  echo ""
  echo " 入れ方（1回だけ）:"
  echo " 1. 下のページから「SDK Platform-Tools」をダウンロード"
  echo "    https://developer.android.com/tools/releases/platform-tools"
  echo " 2. 解凍して出てきたフォルダを、書類フォルダなどに置く"
  echo " 3. そのフォルダの中の adb を、このスクリプトと同じ場所に置く"
  echo " …分からなければ、Android Studio を入れてください（adbが含まれます）"
  echo ""
  if [ "$(uname)" = "Darwin" ] && [ -t 0 ]; then
    printf " ダウンロードページを開きますか？ [y/N] "
    read -r ans
    case "$ans" in
      y|Y) open "https://developer.android.com/tools/releases/platform-tools" ;;
    esac
  fi
  if [ -t 0 ]; then
    echo ""
    printf " Enterキーを押すと閉じます…"
    read -r _
  fi
  exit 1
fi

# ---------- 表示・案内 ----------

show_connected() {
  local serial info model osver battery
  serial="$(watch_serial)"
  if [ -z "$serial" ]; then
    echo ""
    echo " × 時計とはつながっていません。"
    if other_device_connected; then
      echo " （スマホなど別の機械はつながっていますが、時計はまだです）"
    fi
    return 1
  fi
  info="$(watch_info "$serial")"
  model="$(watch_info_model "$info")"
  osver="$(watch_info_os "$info")"
  battery="$(watch_info_battery "$info")"
  echo ""
  echo " ◎ つながりました！"
  [ -n "$model" ] && echo " 時計: $model"
  [ -n "$battery" ] && echo " バッテリー: ${battery}%"
  [ -n "$osver" ] && echo " Android: $osver"
  echo " 接続先: $serial"
  return 0
}

checklist() {
  echo ""
  echo " うまくいかない時の確認（上から順に）:"
  echo " 1. 時計とパソコンが、同じWi-Fiにつながっている"
  echo "    （屋外では、スマホのテザリングに両方つなぐ）"
  echo " 2. 時計の「ワイヤレスデバッグ」がONになっている"
  echo "    （Wi-Fiをつなぎ直すと、自動でOFFになります）"
  echo "    時計の設定 → システム → 開発者向けオプション"
  echo "    → ワイヤレスデバッグ"
  echo " 3. 時計の画面をつけておく（画面OFFでWi-Fiが切れます）"
  echo " 4. それでもダメなら、ペアリングが切れているかも。"
  echo "    メニューの「3. ペアリングし直す」を試してください"
}

# ---------- アクション ----------

# 自動で探してつなぐ。成功で0、失敗で1
auto_connect() {
  if [ -n "$(watch_serial)" ]; then
    show_connected
    return 0
  fi
  echo ""
  echo " 時計を探しています（最大${WC_WAIT}秒）。そのまま待ってください…"
  if wc_connect_auto; then
    ui_progress_clear
    show_connected
    return 0
  fi
  ui_progress_clear
  echo ""
  echo " × 時計につながりませんでした。"
  echo ""
  wc_reason_text | sed 's/^/ /'
  echo ""
  echo " （探索の記録: $WC_LOG ）"
  if [ "$WC_REASON" = "unpaired" ] && [ -t 0 ] && [ "${WC_NOPROMPT:-0}" != "1" ]; then
    echo ""
    printf " 今ペアリングしますか？ [y/N] "
    read -r ans
    case "$ans" in
      y|Y) pair_wizard; return $? ;;
    esac
  fi
  return 1
}

manual_connect() {
  echo ""
  echo " 時計の画面に表示されている「IPアドレスとポート」を"
  echo " そのまま入力してください。"
  echo " 例: 192.168.1.5:37123"
  echo " （時計の設定 → 開発者向けオプション → ワイヤレスデバッグ の画面に出ます）"
  echo ""
  printf " IPアドレスとポート: "
  read -r endpoint
  endpoint="$(clean_path "$endpoint")"
  if ! valid_endpoint "$endpoint"; then
    echo " × 入力の形が違うようです（例: 192.168.1.5:37123）"
    return 1
  fi
  run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
  if try_endpoint "$endpoint"; then
    wc_on_connected
    show_connected
    return 0
  fi
  echo " × つながりませんでした。"
  checklist
  return 1
}

pair_wizard() {
  line
  echo " ペアリングし直す（時計を見ながら進めてください）"
  line
  echo ""
  echo " 1. 時計で 設定 → システム → 開発者向けオプション → ワイヤレスデバッグ をON"
  echo " 2. 「ペアリングコードでデバイスをペアリング」をタップ"
  echo "    （6桁のコードが出ます。時計の画面は開いたままにしてください）"
  echo ""
  echo " このMacが、時計のペアリング画面を自動で探します（最大90秒）…"
  local endpoint code
  if wc_find_pairing 90; then
    ui_progress_clear
    endpoint="$WC_PAIR_EP"
    echo ""
    echo " ◎ 時計のペアリング画面を見つけました。IPアドレスの入力は要りません。"
  else
    ui_progress_clear
    echo ""
    echo " × 時計のペアリング画面が自動では見つかりませんでした。"
    echo "   （ペアリング画面を開いているか、同じWi-Fiかを確かめてください）"
    echo "   どうしても見つからない時だけ、時計に出ている IPアドレスとポート を入力してください。"
    printf " IPアドレスとポート（やめる時は何も入れずにEnter）: "
    read -r endpoint
    endpoint="$(clean_path "$endpoint")"
    if [ -z "$endpoint" ]; then
      echo " 中止しました。"
      return 1
    fi
    if ! valid_endpoint "$endpoint"; then
      echo " × 入力の形が違うようです。もう一度お試しください。"
      return 1
    fi
  fi
  printf " 時計に表示された 6桁のペアリングコード: "
  read -r code
  code="$(printf '%s' "$code" | tr -d '[:space:]')"
  if ! valid_code "$code"; then
    echo " × コードは6桁の数字で入力してください。"
    return 1
  fi
  echo ""
  echo " ペアリング中…"
  if wc_do_pair "$endpoint" "$code"; then
    echo " ◎ ペアリングできました。続けて接続します。"
    WC_NOPROMPT=1 auto_connect
  else
    echo ""
    echo " × ペアリングできませんでした。"
    echo "   コードは1回限りで、時間が経つと使えなくなります。"
    echo "   時計のペアリング画面を開き直して、新しいコードでやり直してください。"
    return 1
  fi
}

install_apk() {
  local apk="$1"

  # まず時計につなぐ（つながらないのにファイル選びをさせない）
  if [ -z "$(watch_serial)" ]; then
    echo ""
    echo " まず時計へつなぎます。"
    auto_connect || return 1
  fi

  if [ -z "$apk" ]; then
    echo ""
    echo " 入れたいアプリ（.apkファイル）を、この画面に"
    echo " ドラッグ＆ドロップして、Enterキーを押してください。"
    echo " （やめる時は、何も入れずにEnter）"
    echo ""
    printf " ファイル: "
    read -r apk
    apk="$(clean_path "$apk")"
    if [ -z "$apk" ]; then
      echo " 中止しました。"
      return 0
    fi
  fi

  local err_msg
  if ! err_msg="$(validate_apk_file "$apk")"; then
    echo " × $err_msg"
    return 1
  fi
  case "$apk" in -*) apk="./$apk" ;; esac

  # 入れる前の最終確認（対象機種・名前・サイズ）
  local target model base bytes size_mb ans
  target="$(watch_serial)"
  if [ -z "$target" ]; then
    echo " × 時計が見つかりません。インストールを中止します。"
    return 1
  fi
  model="$(run_timeout 8 "$ADB" -s "$target" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
  base="$(basename "$apk")"
  bytes="$(stat -f %z "$apk" 2>/dev/null || stat -c %s "$apk" 2>/dev/null || echo 0)"
  size_mb="$(awk -v b="${bytes:-0}" 'BEGIN {printf "%.1f", b/1048576}')"
  echo ""
  echo " このアプリを入れますか？"
  echo " 入れる時計: ${model:-$target}"
  echo " ファイル: $base"
  echo " 大きさ: ${size_mb} MB"
  printf " 入れるなら y、やめるなら Enter: "
  read -r ans
  case "$ans" in
    y|Y) ;;
    *) echo " 中止しました。"; return 0 ;;
  esac

  echo ""
  echo " アプリを入れています。少し待ってください…"
  echo " ファイル: $apk"
  local out
  out="$(run_timeout 600 "$ADB" -s "$target" install -r "$apk" 2>&1)"
  echo "$out" | sed 's/^/ /'
  if printf '%s' "$out" | grep -q "Success"; then
    echo ""
    echo " ◎ 入りました！ 時計のアプリ一覧に出ているはずです。"
    return 0
  fi
  echo ""
  echo " × 入れられませんでした。よくある理由:"
  echo " $(install_error_advice_text "$out")"
  return 1
}

disconnect_watch() {
  local serial ans
  serial="$(watch_serial)"
  if [ -z "$serial" ]; then
    echo ""
    echo " 今は時計とつながっていないので、切るものがありません。"
    return 0
  fi
  echo ""
  echo " 時計との接続を切りますか？（接続先: $serial）"
  printf " 切るなら y、やめるなら Enter: "
  read -r ans
  case "$ans" in
    y|Y) ;;
    *) echo " 中止しました。"; return 0 ;;
  esac
  wc_disconnect_clean "$serial"
  if [ -z "$(watch_serial)" ]; then
    echo " ◎ 切断しました（他に接続機器が無ければ adb サーバも停止しました）。"
  else
    echo " × 切断を確認できませんでした。もう一度試してください。"
    return 1
  fi
}

toggle_agent_cli() {
  if wc_agent_installed; then
    wc_agent_uninstall
    echo ""
    echo " ◎ 自動接続の見守りをOFFにしました。"
  else
    if wc_agent_install "$SCRIPT_DIR/watch-connect.sh"; then
      echo ""
      echo " ◎ 自動接続の見守りをONにしました。"
      echo "    今後はアプリを開かなくても、時計のワイヤレスデバッグをONにするだけで自動接続します。"
    else
      echo ""
      echo " × 自動接続の見守りの登録に失敗しました。"
      return 1
    fi
  fi
}

# ---------- 引数モード ----------

if [ "${1:-}" = "--watch" ]; then
  echo "Pixel Watch 自動見守りモード開始（時計のワイヤレスデバッグONで即接続します / Ctrl+Cで終了）"
  wc_watch_loop
  exit 0
fi

if [ "${1:-}" = "--auto" ]; then
  auto_connect
  exit $?
fi

if [ "$#" -gt 0 ]; then
  MANUAL=""
  APK=""
  for arg in "$@"; do
    case "$arg" in
      -*)
        if [ ! -f "$arg" ]; then
          echo "不明なオプションです: $arg（--help で使い方を確認できます）" >&2
          exit 2
        fi ;;
    esac
    if valid_endpoint "$arg"; then
      MANUAL="$arg"
    else
      APK="$arg"
    fi
  done
  if [ -n "$MANUAL" ]; then
    run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
    if try_endpoint "$MANUAL"; then
      wc_on_connected
      show_connected || exit 1
    else
      echo "接続できませんでした。"
      checklist
      exit 1
    fi
  else
    auto_connect || exit 1
  fi
  if [ -n "$APK" ]; then
    install_apk "$APK"
  fi
  exit $?
fi

# ---------- メニュー（対話モード） ----------

line
echo " Pixel Watch かんたん接続 v$VERSION"
echo " 時計の「ワイヤレスデバッグ」をONにするだけで自動接続します"
line

# 起動時にまず短時間だけ自動接続を試みる（操作ゼロでつながる体験）
if [ -n "$(watch_serial)" ]; then
  show_connected
else
  echo ""
  echo " 時計を確認しています…"
  if WC_WAIT=4 WC_SILENT_HINT=1 wc_connect_auto; then
    ui_progress_clear
    show_connected
  else
    ui_progress_clear
    echo " （まだつながっていません。時計のワイヤレスデバッグをONにして「1」を選んでください）"
  fi
fi

while true; do
  agent_status="OFF"
  wc_agent_installed && agent_status="ON"
  echo ""
  echo " やりたいことを、番号で選んでEnterキーを押してください"
  echo ""
  echo " 1. 時計につなぐ"
  echo " 2. つないで、アプリ（APK）を入れる"
  echo " 3. ペアリングし直す（初めて／つながらなくなった時）"
  echo " 4. 番号（IP:ポート）を手で入れてつなぐ（上級者向け・通常は不要）"
  echo " 5. 切断する"
  echo " 6. 自動接続の見守りを切り替える（現在: $agent_status）"
  echo " 0. おわる"
  echo ""
  printf " 番号: "
  read -r choice
  case "$choice" in
    1) auto_connect ;;
    2) install_apk "" ;;
    3) pair_wizard ;;
    4) manual_connect ;;
    5) disconnect_watch ;;
    6) toggle_agent_cli ;;
    0) echo ""; echo " おつかれさまでした。"; break ;;
    *) echo " その番号はありません。0〜6で選んでください。" ;;
  esac
done
