#!/bin/bash
# ============================================================
# Pixel Watch かんたん接続 v4
# Mac専用 / bash 3.2 互換 / 外部依存は adb と osascript のみ
#
# v4 厳格レビューでの主な対策:
# [安全] 接続先が「時計」であることを端末種別で確認してから使う
# （スマホへ誤ってAPKを入れる事故を防ぐ）
# [安全] APKは対象機種・ファイル名・サイズを確認してから入れる
# [安全] 入力値（IP:ポート／6桁コード）を検証してから adb に渡す
# [安定] 全adb呼び出しにタイムアウト。詰まったら自動で諦める
# [安定] 見つからない時は adb サーバ再起動を1回だけ挟む
# [高速] 端末情報は1回の通信でまとめて取得
# ============================================================

VERSION="4.0"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$PATH"

# ---------- タイムアウト付き実行 ----------
# run_timeout 秒数 コマンド...
run_timeout() {
  local secs="$1"
  shift
  # perl の alarm で実行する（macOS標準の perl を使用。sleep監視方式は
  # 終了待ちが残って遅くなるため不採用：レビューで発見し差し替え）
  perl -e 'my $s = shift; alarm $s; exec @ARGV or exit 127' "$secs" "$@"
}

# ---------- GUI部品 ----------

gui_info() {
WC_TITLE="$1" WC_MSG="$2" osascript - <<'EOF' 2>/dev/null
display dialog (system attribute "WC_MSG") with title (system attribute "WC_TITLE") buttons {"OK"} default button "OK" with icon note
EOF
}

gui_error() {
WC_TITLE="$1" WC_MSG="$2" osascript - <<'EOF' 2>/dev/null
display dialog (system attribute "WC_MSG") with title (system attribute "WC_TITLE") buttons {"OK"} default button "OK" with icon caution
EOF
}

gui_notify() {
WC_TITLE="$1" WC_MSG="$2" osascript - <<'EOF' 2>/dev/null
display notification (system attribute "WC_MSG") with title (system attribute "WC_TITLE")
EOF
}

gui_choose() {
WC_PROMPT="$1" WC_DEFAULT="$2" osascript - <<'EOF' 2>/dev/null
set thePrompt to (system attribute "WC_PROMPT")
set theDefault to (system attribute "WC_DEFAULT")
set theItems to {"つなぐ（自動で探す）", "APKを入れる", "切断する", "ペアリングし直す", "番号を手で入れてつなぐ", "終わる"}
set choice to choose from list theItems with prompt thePrompt with title "Pixel Watch かんたん接続" OK button name "決定" cancel button name "閉じる" default items {theDefault}
if choice is false then return ""
return item 1 of choice as text
EOF
}

gui_ask() {
WC_MSG="$1" osascript - <<'EOF' 2>/dev/null
set r to display dialog (system attribute "WC_MSG") with title "Pixel Watch かんたん接続" default answer "" buttons {"キャンセル", "OK"} default button "OK"
return text returned of r
EOF
}

gui_pick_apk() {
osascript - <<'EOF' 2>/dev/null
try
return POSIX path of (choose file with prompt "入れたいAPKファイルを選んでください")
on error
return ""
end try
EOF
}

gui_confirm() {
# $1=本文 $2=実行ボタンの文字。押されたボタンを返す
WC_MSG="$1" WC_OK="$2" osascript - <<'EOF' 2>/dev/null
set okLabel to (system attribute "WC_OK")
set r to display dialog (system attribute "WC_MSG") with title "Pixel Watch かんたん接続" buttons {"やめる", okLabel} default button "やめる" with icon caution
return button returned of r
EOF
}

# ---------- adb を探す ----------

find_adb() {
local cand
for cand in \
"$(command -v adb 2>/dev/null)" \
"$HOME/Library/Android/sdk/platform-tools/adb" \
"$HOME/Android/Sdk/platform-tools/adb" \
"$HOME/workspace/tools/android-sdk/platform-tools/adb" \
"/opt/homebrew/bin/adb" \
"/usr/local/bin/adb"; do
if [ -n "$cand" ]; then
if [ -x "$cand" ]; then
printf '%s' "$cand"
return 0
fi
fi
done
return 1
}

ADB="$(find_adb)"
if [ -z "$ADB" ]; then
gui_error "準備が必要です" "道具（adb）がこのパソコンにまだ入っていません。

Android Studio か Platform-Tools をインストールしてください。
（入っていれば自動で見つけます）"
exit 1
fi
if [ -x "$(dirname "$0")/adb" ]; then
ADB="$(dirname "$0")/adb"
fi

# ---------- 入力検証 ----------

valid_endpoint() {
  # 形だけでなく、各数値の範囲まで見る（999.999.1.1:99999 等をはじく）
  local ep="$1"
  printf '%s' "$ep" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}:[0-9]{1,5}$' || return 1
  local host port o1 o2 o3 o4
  host="${ep%:*}"
  port="${ep##*:}"
  o1="${host%%.*}"
  local rest="${host#*.}"
  o2="${rest%%.*}"
  rest="${rest#*.}"
  o3="${rest%%.*}"
  o4="${rest##*.}"
  local o
  for o in "$o1" "$o2" "$o3" "$o4"; do
    if [ "$o" -gt 255 ]; then
      return 1
    fi
  done
  if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
    return 1
  fi
  return 0
}

valid_code() {
printf '%s' "$1" | grep -Eq '^[0-9]{6}$'
}

# ---------- 端末の判定 ----------

# そのシリアルが「時計」なら0
is_watch_serial() {
local s="$1" char model
char="$(run_timeout 8 "$ADB" -s "$s" shell getprop ro.build.characteristics 2>/dev/null | tr -d '\r ')"
case "$char" in
*watch*) return 0;;
esac
model="$(run_timeout 8 "$ADB" -s "$s" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
case "$model" in
*Watch*) return 0;;
*watch*) return 0;;
esac
return 1
}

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
if printf '%s' "$devs" | grep -q "unauthorized"; then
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
info="$(run_timeout 12 "$ADB" -s "$SERIAL" shell "getprop ro.product.model; getprop ro.build.version.release; dumpsys battery" 2>/dev/null | tr -d '\r')"
MODEL="$(printf '%s\n' "$info" | sed -n '1p')"
OSVER="$(printf '%s\n' "$info" | sed -n '2p')"
BATTERY="$(printf '%s\n' "$info" | awk -F': ' '/level/ {print $2; exit}' | tr -d ' ')"
WIP="$(printf '%s' "$SERIAL" | sed -n 's/^\([0-9.]*\):[0-9]*$/\1/p')"
if [ -z "$WIP" ]; then
WIP="$(run_timeout 8 "$ADB" -s "$SERIAL" shell ip -f inet addr show wlan0 2>/dev/null | awk '/inet / {print $2; exit}' | cut -d/ -f1)"
fi
return 0
}

status_text() {
if [ -n "$SERIAL" ]; then
local t="状態：つながっています"
t="$t
時計：$MODEL"
if [ -n "$BATTERY" ]; then
t="$t
バッテリー：$BATTERY%"
fi
if [ -n "$OSVER" ]; then
t="$t
Android：$OSVER"
fi
t="$t
接続先：$SERIAL"
if [ -n "$WIP" ]; then
t="$t
時計のWi-Fiアドレス：$WIP"
fi
t="$t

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

つなぐ時は、時計の「ワイヤレスデバッグ」をONにしてから
「つなぐ」を選んでください。
（時計の設定 → システム → 開発者向けオプション）

Pixel Watch かんたん接続 v$VERSION"
printf '%s' "$t"
fi
}

# ---------- アクション ----------

# 1つの接続候補を試す。時計だったら0、違ったら切って1
try_endpoint() {
local ep="$1"
run_timeout 15 "$ADB" connect "$ep" >/dev/null 2>&1
# 接続直後はデバイス一覧への反映が少し遅れることがある
local k s
for k in 1 2 3; do
s="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk -v ep="$ep" '$1==ep && $2=="device" {print $1; exit}')"
if [ -n "$s" ]; then
if is_watch_serial "$s"; then
return 0
fi
# 時計ではない機械（スマホ等）だったら、間違って使わないよう切る
run_timeout 8 "$ADB" disconnect "$ep" >/dev/null 2>&1
return 1
fi
sleep 1
done
return 1
}

do_connect() {
refresh_status
if [ -n "$SERIAL" ]; then
gui_info "もうつながっています" "$(status_text)"
return 0
fi
gui_notify "Pixel Watch かんたん接続" "時計を探しています…"
run_timeout 8 "$ADB" start-server >/dev/null 2>&1

local round ep restarted=0
for round in 1 2 3 4 5 6; do
# 発見した候補を全部試す（スマホが先に見つかってもやり過ごす）
local eps
eps="$(run_timeout 10 "$ADB" mdns services 2>/dev/null | awk '/_adb-tls-connect\._tcp/ {print $NF}' | sort -u)"
if [ -n "$eps" ]; then
local one
for one in $eps; do
if try_endpoint "$one"; then
refresh_status
gui_info "つながりました" "$(status_text)"
return 0
fi
done
fi
# 途中で1回だけ adb サーバを再起動して立て直す（安定化）
if [ "$round" = "3" ]; then
if [ "$restarted" = "0" ]; then
restarted=1
run_timeout 8 "$ADB" kill-server >/dev/null 2>&1
run_timeout 8 "$ADB" start-server >/dev/null 2>&1
fi
fi
sleep 2
done

refresh_status
gui_error "見つかりませんでした" "確認してください：
1. 時計とパソコンが同じWi-Fiにいる
　（屋外ではスマホのテザリングに両方つなぐ）
2. 時計の「ワイヤレスデバッグ」がON
3. 時計の画面に許可を求める表示が出たら「許可」
4. それでもダメなら「ペアリングし直す」"
return 1
}

do_disconnect() {
refresh_status
if [ -z "$SERIAL" ]; then
gui_info "つながっていません" "今は時計とつながっていないので、切るものがありません。"
return 0
fi
local ans
ans="$(gui_confirm "時計との接続を切りますか？
接続先：$SERIAL" "切断する")"
if [ "$ans" = "切断する" ]; then
case "$SERIAL" in
*:*)
run_timeout 10 "$ADB" disconnect "$SERIAL" >/dev/null 2>&1
;;
*)
run_timeout 10 "$ADB" -s "$SERIAL" disconnect >/dev/null 2>&1
run_timeout 10 "$ADB" disconnect "$SERIAL" >/dev/null 2>&1
;;
esac
refresh_status
if [ -z "$SERIAL" ]; then
gui_info "切断しました" "時計との接続を切りました。
またつなぐ時は「つなぐ」を選んでください。"
else
gui_error "切断を確認できませんでした" "もう一度「切断する」を試してください。"
fi
fi
}

install_error_advice() {
case "$1" in
*INSTALL_FAILED_UPDATE_INCOMPATIBLE*)
printf '%s' "署名が違うため上書きできません。時計側で今のアプリを一度消してから、もう一度入れてください。";;
*INSTALL_FAILED_VERSION_DOWNGRADE*)
printf '%s' "今入っている方が新しいバージョンです。古いものは上書きできません。";;
*INSTALL_FAILED_OLDER_SDK*)
printf '%s' "そのアプリは、時計のAndroidより新しい仕組みを必要としています。";;
*INSTALL_FAILED_INSUFFICIENT_STORAGE*)
printf '%s' "時計の空き容量が足りません。使っていないアプリを消してから試してください。";;
*INSTALL_FAILED_INVALID_APK*)
printf '%s' "ファイルが壊れているか、時計用ではない可能性があります。";;
*)
printf '%s' "理由の詳細は下に出ています。";;
esac
}

do_install() {
refresh_status
if [ -z "$SERIAL" ]; then
gui_info "先につなぎます" "まだつながっていないので、先に接続を試します。"
do_connect
refresh_status
if [ -z "$SERIAL" ]; then
return 1
fi
fi
local apk
apk="$(gui_pick_apk)"
if [ -z "$apk" ]; then
return 0
fi
case "$(printf '%s' "$apk" | tr '[:upper:]' '[:lower:]')" in
*.apk);;
*)
gui_error "ファイルが違います" "選ばれたものは.apk ファイルではないようです：
$apk"
return 1
;;
esac
if [ ! -f "$apk" ]; then
gui_error "ファイルが見つかりません" "$apk"
return 1
fi

# 入れる前の最終確認（対象機種・名前・サイズ）
local base size_mb
base="$(basename "$apk")"
local bytes
bytes="$(stat -f %z "$apk" 2>/dev/null)"
if [ -z "$bytes" ]; then
bytes="$(stat -c %s "$apk" 2>/dev/null)"
fi
size_mb="$(awk -v b="${bytes:-0}" 'BEGIN {printf "%.1f", b/1048576}')"
local ans
ans="$(gui_confirm "このアプリを入れますか？

入れる時計：$MODEL
ファイル：$base
大きさ：${size_mb} MB" "入れる")"
if [ "$ans" != "入れる" ]; then
return 0
fi

gui_notify "Pixel Watch かんたん接続" "アプリを入れています…"
local out
out="$(run_timeout 600 "$ADB" -s "$SERIAL" install -r "$apk" 2>&1)"
if printf '%s' "$out" | grep -q "Success"; then
gui_info "入りました" "アプリを入れました。
時計のアプリ一覧に出ているはずです。

時計：$MODEL
ファイル：$base"
else
local advice short
advice="$(install_error_advice "$out")"
short="$(printf '%s' "$out" | head -c 300)"
gui_error "入れられませんでした" "$advice

詳細：
$short"
fi
}

do_pair() {
gui_info "ペアリングの手順" "時計で操作してください：
1. 設定アプリを開く
2. システム → 開発者向けオプション
3. ワイヤレスデバッグ をタップ（ON）
4.「ペアリングコードでデバイスをペアリング」をタップ

次の画面で、表示された数字を入力します。"
local endpoint code
endpoint="$(gui_ask "時計に表示された「IPアドレスとポート」を入力してください
例：192.168.1.5:41234")"
if [ -z "$endpoint" ]; then
return 0
fi
endpoint="$(printf '%s' "$endpoint" | tr -d ' ')"
if ! valid_endpoint "$endpoint"; then
gui_error "入力の形が違います" "「IPアドレス:ポート」の形で入力してください。
例：192.168.1.5:41234

入力されたもの：$endpoint"
return 1
fi
code="$(gui_ask "時計に表示された「6桁のペアリングコード」を入力してください")"
if [ -z "$code" ]; then
return 0
fi
code="$(printf '%s' "$code" | tr -d ' ')"
if ! valid_code "$code"; then
gui_error "コードの形が違います" "6桁の数字で入力してください。"
return 1
fi
local out
out="$(run_timeout 30 "$ADB" pair "$endpoint" "$code" 2>&1)"
if printf '%s' "$out" | grep -qi "Successfully paired"; then
gui_info "ペアリングできました" "続けて接続を試します。"
do_connect
else
gui_error "ペアリングできませんでした" "コードは1回限りで、時間が経つと使えなくなります。
時計の画面を開き直して、新しいコードでやり直してください。"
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
endpoint="$(printf '%s' "$endpoint" | tr -d ' ')"
if ! valid_endpoint "$endpoint"; then
gui_error "入力の形が違います" "「IPアドレス:ポート」の形で入力してください。
例：192.168.1.5:37123

入力されたもの：$endpoint"
return 1
fi
if try_endpoint "$endpoint"; then
refresh_status
gui_info "つながりました" "$(status_text)"
else
gui_error "つながりませんでした" "入力した番号：$endpoint

・数字が合っているか
・同じWi-Fi（テザリング）に両方いるか
・相手が時計かどうか
を確認してください。"
fi
}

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
"つなぐ（自動で探す）") do_connect;;
"APKを入れる") do_install;;
"切断する") do_disconnect;;
"ペアリングし直す") do_pair;;
"番号を手で入れてつなぐ") do_manual;;
*) break;;
esac
done
