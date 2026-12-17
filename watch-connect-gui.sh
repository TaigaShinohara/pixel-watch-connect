#!/bin/bash
# ============================================================
# Pixel Watch かんたん接続 v5.2 (GUI版)
# Mac専用 / bash 3.2 互換 / 外部依存は adb と osascript のみ
#
# v5.0 ゼロストレスUX:
# ・起動したら未接続なら即座に自動接続を試行（ワンクリック削減）
# ・接続成功や中間ステップで不要な OK ダイアログを出さず通知バナーで進行
# ・「APKを入れる」は未接続でも確認なしで自動接続→そのままファイル選択へ
# ・「自動接続の見守り（ON/OFF）」で、時計をONにするだけの完全ノー操作接続に対応
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CORE_LIB=""
if [ -f "$SCRIPT_DIR/watch-connect-core.sh" ]; then
  CORE_LIB="$SCRIPT_DIR/watch-connect-core.sh"
elif [ -f "$SCRIPT_DIR/../Resources/watch-connect-core.sh" ]; then
  CORE_LIB="$SCRIPT_DIR/../Resources/watch-connect-core.sh"
fi

if [ -n "$CORE_LIB" ]; then
  # shellcheck source=watch-connect-core.sh
  . "$CORE_LIB"
  trap 'wc_lock_release' EXIT INT TERM
else
  osascript -e 'display dialog "共通ライブラリ（watch-connect-core.sh）が見つかりません。" with title "Pixel Watch かんたん接続" buttons {"OK"} default button "OK" with icon caution' 2>/dev/null || true
  exit 1
fi

# ---------- GUI部品 ----------

gui_info() {
  WC_TITLE="$1" WC_MSG="$2" osascript - <<'EOF' 2>/dev/null || true
display dialog (system attribute "WC_MSG") with title (system attribute "WC_TITLE") buttons {"OK"} default button "OK" with icon note
EOF
}

gui_error() {
  WC_TITLE="$1" WC_MSG="$2" osascript - <<'EOF' 2>/dev/null || true
display dialog (system attribute "WC_MSG") with title (system attribute "WC_TITLE") buttons {"OK"} default button "OK" with icon caution
EOF
}

gui_notify() {
  wc_notify_mac "$1" "$2"
}

gui_choose() {
  local agent_label="自動接続の見守り：ONにする"
  if wc_agent_installed; then
    agent_label="自動接続の見守り：OFFにする"
  fi
  WC_PROMPT="$1" WC_DEFAULT="$2" WC_AGENT_ITEM="$agent_label" osascript - <<'EOF' 2>/dev/null || true
set thePrompt to (system attribute "WC_PROMPT")
set theDefault to (system attribute "WC_DEFAULT")
set agentItem to (system attribute "WC_AGENT_ITEM")
set theItems to {"つなぐ（自動で探す）", "APKを入れる", "切断する", "ペアリングし直す", agentItem, "番号を手で入れてつなぐ", "終わる"}
set choice to choose from list theItems with prompt thePrompt with title "Pixel Watch かんたん接続" OK button name "決定" cancel button name "閉じる" default items {theDefault}
if choice is false then return ""
return item 1 of choice as text
EOF
}

gui_ask() {
  WC_MSG="$1" osascript - <<'EOF' 2>/dev/null || true
set r to display dialog (system attribute "WC_MSG") with title "Pixel Watch かんたん接続" default answer "" buttons {"キャンセル", "OK"} default button "OK"
return text returned of r
EOF
}

gui_pick_apk() {
  osascript - <<'EOF' 2>/dev/null || true
try
  return POSIX path of (choose file with prompt "入れたいAPKファイルを選んでください")
on error
  return ""
end try
EOF
}

gui_confirm() {
  # $1=本文 $2=実行ボタンの文字。押されたボタンを返す
  WC_MSG="$1" WC_OK="$2" osascript - <<'EOF' 2>/dev/null || true
set okLabel to (system attribute "WC_OK")
set r to display dialog (system attribute "WC_MSG") with title "Pixel Watch かんたん接続" buttons {"やめる", okLabel} default button "やめる" with icon caution
return button returned of r
EOF
}

# コアライブラリの UI フックを GUI 用に上書き
ui_progress() { :; }
ui_hint() { gui_notify "Pixel Watch かんたん接続" "$1"; }
ui_on_watch_connected() {
  gui_notify "Pixel Watch に自動接続しました" "$2"
}

ui_on_watch_attention() {
  gui_notify "$2" "$3"
}

# ---------- ヘルプ・バージョン ----------

case "${1:-}" in
  --help|-h)
    echo "Pixel Watch かんたん接続 GUI版 v$VERSION"
    echo "使い方: ./watch-connect-gui.sh [--quick|--auto|--watch|--version]"
    exit 0 ;;
  --version|-v)
    echo "Pixel Watch かんたん接続 GUI版 v$VERSION"
    exit 0 ;;
esac

# ---------- adb 検出 ----------

ADB="${WC_ADB:-$(find_adb "$SCRIPT_DIR" || true)}"
if [ -z "$ADB" ]; then
  gui_error "準備が必要です" "道具（adb）がこのパソコンにまだ入っていません。

Android Studio か Platform-Tools をインストールしてください。
（入っていれば自動で見つけます）"
  exit 1
fi

# ---------- 状態取得 ----------

SERIAL=""
MODEL=""
BATTERY=""
OSVER=""
WIP=""
NOTE_UNAUTHORIZED=0
NOTE_OTHER_DEVICE=0

# 接続中デバイスから時計を探し、情報をまとめて取る
refresh_status() {
  SERIAL=""
  MODEL=""
  BATTERY=""
  OSVER=""
  WIP=""
  NOTE_UNAUTHORIZED=0
  NOTE_OTHER_DEVICE=0

  local devs s state
  devs="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && NF>=2 {print $1, $2}')"
  wc_cleanup_offline "$devs"
  if printf '%s\n' "$devs" | grep -v '^emulator-' | grep -q "unauthorized"; then
    NOTE_UNAUTHORIZED=1
  fi
  while read -r s state; do
    if [ "$state" = "device" ]; then
      if is_watch_serial "$s"; then
        SERIAL="$s"
        break
      else
        NOTE_OTHER_DEVICE=1
      fi
    fi
  done <<EOF2
$devs
EOF2

  if [ -z "$SERIAL" ]; then
    return 1
  fi

  # 情報は1回の通信でまとめて取得（高速化）
  local info
  info="$(watch_info "$SERIAL")"
  MODEL="$(watch_info_model "$info")"
  OSVER="$(watch_info_os "$info")"
  BATTERY="$(watch_info_battery "$info")"
  WIP="$(printf '%s' "$SERIAL" | sed -n 's/^\([0-9.]*\):[0-9]*$/\1/p')"
  if [ -z "$WIP" ]; then
    WIP="$(run_timeout 8 "$ADB" -s "$SERIAL" shell ip -f inet addr show wlan0 2>/dev/null | awk '/inet / {print $2; exit}' | cut -d/ -f1)"
  fi
  return 0
}

status_text() {
  local agent_state="OFF"
  wc_agent_installed && agent_state="ON（時計をONにするだけで自動接続）"

  if [ -n "$SERIAL" ]; then
    local t="状態：つながっています"
    t="$t
時計：$MODEL"
    [ -n "$BATTERY" ] && t="$t
バッテリー：$BATTERY%"
    [ -n "$OSVER" ] && t="$t
Android：$OSVER"
    t="$t
接続先：$SERIAL"
    [ -n "$WIP" ] && t="$t
時計のWi-Fiアドレス：$WIP"
    t="$t
自動見守り：$agent_state

Pixel Watch かんたん接続 v$VERSION"
    printf '%s' "$t"
  else
    local t="状態：つながっていません"
    if [ "$NOTE_UNAUTHORIZED" = "1" ]; then
      t="$t

時計の画面に「デバッグを許可しますか？」が出ていたら
「許可」を押してから、もう一度「つなぐ」を選んでください。"
    fi
    if [ "$NOTE_OTHER_DEVICE" = "1" ]; then
      t="$t

（スマホなど別の機械はつながっていますが、時計はまだです）"
    fi
    t="$t
自動見守り：$agent_state

時計の「ワイヤレスデバッグ」をONにするだけで自動接続します。
（時計の設定 → システム → 開発者向けオプション）

Pixel Watch かんたん接続 v$VERSION"
    printf '%s' "$t"
  fi
}

# ---------- GUI アクション ----------

# 接続を試みる（成功時は通知バナーのみでOKダイアログを挟まずスムーズに次へ進む）
do_connect() {
  refresh_status
  if [ -n "$SERIAL" ]; then
    gui_notify "Pixel Watch かんたん接続" "接続済み：$(watch_summary_line "$SERIAL")"
    return 0
  fi
  gui_notify "Pixel Watch かんたん接続" "時計を探しています（最大${WC_WAIT}秒）…"
  if wc_connect_auto; then
    refresh_status
    gui_notify "つながりました" "$(watch_summary_line "$SERIAL")"
    return 0
  fi

  refresh_status
  local reason_msg
  reason_msg="$(wc_reason_text)"
  if [ "$WC_REASON" = "unpaired" ] && [ "${WC_NOPROMPT:-0}" != "1" ]; then
    local ans
    ans="$(gui_confirm "$reason_msg

今すぐペアリングし直しますか？" "ペアリングする")"
    if [ "$ans" = "ペアリングする" ]; then
      do_pair
      return $?
    fi
  else
    gui_error "時計につながりませんでした" "$reason_msg

（探索の記録: $WC_LOG）"
  fi
  return 1
}

do_disconnect() {
  refresh_status
  if [ -z "$SERIAL" ]; then
    gui_notify "Pixel Watch かんたん接続" "今は時計とつながっていません。"
    return 0
  fi
  local ans
  ans="$(gui_confirm "時計との接続を切りますか？
接続先：$SERIAL" "切断する")"
  if [ "$ans" = "切断する" ]; then
    wc_disconnect_clean "$SERIAL"
    refresh_status
    if [ -z "$SERIAL" ]; then
      gui_notify "切断しました" "時計との接続を切り、不要な待機を停止しました。"
    else
      gui_error "切断を確認できませんでした" "もう一度「切断する」を試してください。"
      return 1
    fi
  fi
  return 0
}

do_install() {
  refresh_status
  if [ -z "$SERIAL" ]; then
    # 余計な「先につなぎます」ダイアログを挟まず、そのまま自動接続へ
    do_connect || return 1
    refresh_status
    [ -n "$SERIAL" ] || return 1
  fi
  local apk
  apk="$(gui_pick_apk)"
  if [ -z "$apk" ]; then
    return 0
  fi
  local err_msg
  if ! err_msg="$(validate_apk_file "$apk")"; then
    gui_error "ファイルを確認してください" "$err_msg"
    return 1
  fi
  case "$apk" in -*) apk="./$apk" ;; esac

  # 入れる前の最終確認（対象機種・名前・サイズ）
  local base bytes size_mb ans
  base="$(basename "$apk")"
  bytes="$(stat -f %z "$apk" 2>/dev/null || stat -c %s "$apk" 2>/dev/null || echo 0)"
  size_mb="$(awk -v b="${bytes:-0}" 'BEGIN {printf "%.1f", b/1048576}')"
  ans="$(gui_confirm "このアプリを入れますか？

入れる時計：${MODEL:-$SERIAL}
ファイル：$base
大きさ：${size_mb} MB" "入れる")"
  if [ "$ans" != "入れる" ]; then
    return 0
  fi

  gui_notify "Pixel Watch かんたん接続" "アプリを入れています…"
  local out
  out="$(run_timeout 600 "$ADB" -s "$SERIAL" install -r "$apk" 2>&1)"
  if printf '%s' "$out" | grep -q "Success"; then
    gui_notify "アプリを入れました" "${MODEL:-$SERIAL} ← $base"
    return 0
  else
    local advice short
    advice="$(install_error_advice_text "$out")"
    short="$(printf '%s' "$out" | head -c 300)"
    gui_error "入れられませんでした" "$advice

詳細：
$short"
    return 1
  fi
}

do_pair() {
  gui_info "ペアリングの手順" "時計で操作してください：
1. 設定 → システム → 開発者向けオプション
2. ワイヤレスデバッグ をON
3.「ペアリングコードでデバイスをペアリング」をタップ
　（6桁のコードが出ます。開いたままにしてください）

OKを押すと、Macが時計のペアリング画面を自動で探します。
入力するのは6桁のコードだけです。"
  local endpoint code
  gui_notify "Pixel Watch かんたん接続" "ペアリング画面を探しています…"
  if wc_find_pairing 90; then
    endpoint="$WC_PAIR_EP"
  else
    endpoint="$(gui_ask "ペアリング画面が自動では見つかりませんでした。
時計に出ている「IPアドレスとポート」を入力してください
例：192.168.1.5:41234")"
    if [ -z "$endpoint" ]; then
      return 0
    fi
    endpoint="$(printf '%s' "$endpoint" | tr -d '[:space:]')"
    if ! valid_endpoint "$endpoint"; then
      gui_error "入力の形が違います" "「IPアドレス:ポート」の形で入力してください。
例：192.168.1.5:41234

入力されたもの：$endpoint"
      return 1
    fi
  fi
  code="$(gui_ask "時計に表示された「6桁のペアリングコード」を入力してください")"
  if [ -z "$code" ]; then
    return 0
  fi
  code="$(printf '%s' "$code" | tr -d '[:space:]')"
  if ! valid_code "$code"; then
    gui_error "コードの形が違います" "6桁の数字で入力してください。"
    return 1
  fi
  if wc_do_pair "$endpoint" "$code"; then
    gui_notify "ペアリング完了" "続けて時計へ自動接続します…"
    WC_NOPROMPT=1 do_connect
  else
    gui_error "ペアリングできませんでした" "コードは1回限りで、時間が経つと使えなくなります。
時計のペアリング画面を開き直して、新しいコードでやり直してください。"
    return 1
  fi
}

do_manual() {
  local endpoint
  endpoint="$(gui_ask "時計の画面に表示されている「IPアドレスとポート」を入力してください
例：192.168.1.5:37123
（ワイヤレスデバッグの画面に出ます）")"
  if [ -z "$endpoint" ]; then
    return 0
  fi
  endpoint="$(printf '%s' "$endpoint" | tr -d '[:space:]')"
  if ! valid_endpoint "$endpoint"; then
    gui_error "入力の形が違います" "「IPアドレス:ポート」の形で入力してください。
例：192.168.1.5:37123

入力されたもの：$endpoint"
    return 1
  fi
  run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
  if try_endpoint "$endpoint"; then
    wc_on_connected
    refresh_status
    gui_notify "つながりました" "$(watch_summary_line "$SERIAL")"
  else
    gui_error "つながりませんでした" "入力した番号：$endpoint

・数字が合っているか
・同じWi-Fi（テザリング）に両方いるか
・相手が時計かどうか
を確認してください。"
  fi
}

do_toggle_agent() {
  local self_path
  self_path="$SCRIPT_DIR/$(basename "$0")"
  if wc_agent_installed; then
    wc_agent_uninstall
    gui_notify "自動接続の見守りをOFFにしました" "バックグラウンド待機を停止しました。"
  else
    if wc_agent_install "$self_path"; then
      gui_notify "自動接続の見守りをONにしました" "時計のワイヤレスデバッグをONにするだけで自動接続します。"
    else
      gui_error "設定できませんでした" "バックグラウンド自動接続の登録に失敗しました。"
      return 1
    fi
  fi
  return 0
}

# ---------- 引数モード ----------

# ワンクリック即接続モード（メニューを出さず接続・通知して即終了＝常駐ゼロ）
if [ "${1:-}" = "--quick" ]; then
  if refresh_status; then
    gui_notify "接続済みです" "$(watch_summary_line "$SERIAL")"
    exit 0
  fi
  gui_notify "Pixel Watch かんたん接続" "時計を探しています（最大${WC_WAIT}秒）…"
  if wc_connect_auto; then
    refresh_status
    [ -n "$SERIAL" ] && gui_notify "つながりました" "$(watch_summary_line "$SERIAL")"
    exit 0
  fi
  case "$WC_REASON" in
    unpaired)
      ans="$(gui_confirm "$(wc_reason_text)

今すぐペアリングし直しますか？" "ペアリングする")"
      if [ "$ans" = "ペアリングする" ]; then
        do_pair
        exit $?
      fi ;;
    unauth)
      gui_notify "Pixel Watch で許可が必要です" "時計の画面に出ている「デバッグを許可」をタップしてから、もう一度実行してください。" ;;
    *)
      gui_error "時計につながりませんでした" "$(wc_reason_text)

（探索の記録: $WC_LOG）" ;;
  esac
  exit 1
fi

if [ "${1:-}" = "--watch" ]; then
  wc_watch_loop
  exit 0
fi

if [ "${1:-}" = "--auto" ]; then
  WC_NOPROMPT=1
  gui_notify() { :; }
  gui_info() { :; }
  ui_hint() { echo "$1" >&2; }
  if [ -n "$(watch_serial)" ] || wc_connect_auto; then
    refresh_status
    status_text
    echo ""
    exit 0
  fi
  wc_reason_text
  exit 1
fi

# ---------- 起動時ゼロクリック自動接続 ----------
# 起動直後に未接続なら、まず数秒だけ静かに自動接続を試みる
# （時計がすでにONなら操作ゼロでつながった状態のメニューが開く）
if ! refresh_status; then
  gui_notify "Pixel Watch かんたん接続" "時計を探しています…"
  if WC_WAIT=6 WC_SILENT_HINT=1 wc_connect_auto; then
    refresh_status
    [ -n "$SERIAL" ] && gui_notify "つながりました" "$(watch_summary_line "$SERIAL")"
  fi
fi

# ---------- メインループ ----------

while true; do
  refresh_status
  if [ -n "$SERIAL" ]; then
    def="APKを入れる"
  else
    def="つなぐ（自動で探す）"
  fi
  choice="$(gui_choose "$(status_text)

やりたいことを選んでください" "$def")"
  case "$choice" in
    "つなぐ（自動で探す）") do_connect ;;
    "APKを入れる") do_install ;;
    "切断する") do_disconnect ;;
    "ペアリングし直す") do_pair ;;
    "自動接続の見守り："*) do_toggle_agent ;;
    "番号を手で入れてつなぐ") do_manual ;;
    *) break ;;
  esac
done
