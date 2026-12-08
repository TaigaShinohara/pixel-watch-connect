#!/bin/bash
# ============================================================
# Pixel Watch かんたん接続 v4
# Mac専用 / bash 3.2 互換 / 外部依存は adb のみ
#
# v4 厳格レビューでの主な対策（GUI版と共通）:
# [安全] 接続先が「時計」であることを端末種別で確認してから使う
# （スマホへ誤ってAPKを入れる事故を防ぐ）
# [安全] APKは対象機種・ファイル名・サイズを確認してから入れる
# [安全] 入力値（IP:ポート／6桁コード）を検証してから adb に渡す
# [安定] 全adb呼び出しにタイムアウト。詰まったら自動で諦める
# [安定] 見つからない時は adb サーバ再起動を1回だけ挟む
# [高速] 端末情報は1回の通信でまとめて取得
#
# ・ダブルクリック（.command）で開くと、番号を選ぶだけの
# メニュー式になります。コマンドを覚える必要はありません。
# ・上級者向けに、引数での実行もできます:
#./watch-connect.sh 自動接続だけ
#./watch-connect.sh app.apk 自動接続＋APKを入れる
#./watch-connect.sh 192.168.1.5:37123 手動指定で接続
#./watch-connect.sh 192.168.1.5:37123 app.apk
# ============================================================

VERSION="4.0"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$PATH"

# ---------- タイムアウト付き実行 ----------
# run_timeout 秒数 コマンド...
run_timeout() {
  local secs="$1"
  shift
  # perl の alarm で実行する（macOS標準の perl を使用）
  perl -e 'my $s = shift; alarm $s; exec @ARGV or exit 127' "$secs" "$@"
}

# ---------- 小物 ----------

line() { echo "------------------------------------------------------------";}

# 前後の空白と引用符を取り除く（ドラッグ＆ドロップしたパス用）
clean_path() {
local p="$1"
# 末尾・先頭の空白
p="$(printf '%s' "$p" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
# 囲まれた引用符
case "$p" in
\"*\") p="${p:1:${#p}-2}";;
\'*\') p="${p:1:${#p}-2}";;
esac
# ドラッグ時に付く "\ " （バックスラッシュ＋空白）を普通の空白へ
p="$(printf '%s' "$p" | sed 's/\\ / /g')"
printf '%s' "$p"
}

# 形だけでなく、各数値の範囲まで見る（999.999.1.1:99999 等をはじく）
valid_endpoint() {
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

# ---------- adb を探す ----------

find_adb() {
local cand
for cand in \
"$(command -v adb 2>/dev/null || true)" \
"$HOME/Library/Android/sdk/platform-tools/adb" \
"$HOME/Android/Sdk/platform-tools/adb" \
"$HOME/workspace/tools/android-sdk/platform-tools/adb" \
"$HOME/workspace/tools/platform-tools/adb" \
"/opt/homebrew/bin/adb" \
"/usr/local/bin/adb"; do
if [ -n "$cand" ] && [ -x "$cand" ]; then
printf '%s' "$cand"
return 0
fi
done
return 1
}

ADB="$(find_adb || true)"

if [ -z "$ADB" ]; then
line
echo " Pixel Watch かんたん接続"
line
echo ""
echo " 準備に必要な道具（adb）が、このパソコンにまだ入っていません。"
echo ""
echo " 入れ方（1回だけ）:"
echo " 1. 下のページから「SDK Platform-Tools」をダウンロード"
echo " https://developer.android.com/tools/releases/platform-tools"
echo " 2. 解凍して出てきたフォルダを、書類フォルダなどに置く"
echo " 3. そのフォルダの中の adb を、このスクリプトと同じ場所に置く"
echo " …分からなければ、Android Studio を入れてください（adbが含まれます）"
echo ""
if [ "$(uname)" = "Darwin" ]; then
printf " ダウンロードページを開きますか？ [y/N] "
read -r ans
case "$ans" in
y|Y) open "https://developer.android.com/tools/releases/platform-tools";;
esac
fi
echo ""
printf " Enterキーを押すと閉じます…"
read -r _
exit 1
fi

# スクリプトと同じフォルダに adb が置かれた場合も拾う
if [ -x "$(dirname "$0")/adb" ]; then
ADB="$(dirname "$0")/adb"
fi

# ---------- 接続まわり ----------

# そのシリアルが「時計」なら0（スマホへの誤投入防止）
is_watch_serial() {
local s="$1" char model
char="$(run_timeout 8 "$ADB" -s "$s" shell getprop ro.build.characteristics 2>/dev/null | tr -d '\r ')"
case "$char" in
*watch*) return 0 ;;
esac
model="$(run_timeout 8 "$ADB" -s "$s" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
case "$model" in
*Watch*) return 0 ;;
*watch*) return 0 ;;
esac
return 1
}

# 接続中デバイスの中から時計のシリアルを返す（なければ空）
watch_serial() {
local s
for s in $(run_timeout 8 "$ADB" devices 2>/dev/null | awk '$2=="device"{print $1}'); do
if is_watch_serial "$s"; then
printf '%s' "$s"
return 0
fi
done
return 1
}

# 時計以外の機械（スマホ等）がつながっているか
other_device_connected() {
local s
for s in $(run_timeout 8 "$ADB" devices 2>/dev/null | awk '$2=="device"{print $1}'); do
if ! is_watch_serial "$s"; then
return 0
fi
done
return 1
}

# 時計の情報を1回の通信でまとめて取る
watch_info() {
local serial="$1"
run_timeout 12 "$ADB" -s "$serial" shell "getprop ro.product.model; getprop ro.build.version.release; dumpsys battery" 2>/dev/null | tr -d '\r'
}

show_connected() {
local serial model osver battery
serial="$(watch_serial)"
if [ -z "$serial" ]; then
echo ""
echo " × 時計とはつながっていません。"
if other_device_connected; then
echo " （スマホなど別の機械はつながっていますが、時計はまだです）"
fi
return 1
fi
local info
info="$(watch_info "$serial")"
model="$(printf '%s\n' "$info" | sed -n '1p')"
osver="$(printf '%s\n' "$info" | sed -n '2p')"
battery="$(printf '%s\n' "$info" | awk -F': ' '/level/ {print $2; exit}' | tr -d ' ')"
echo ""
echo " ◎ つながりました！"
if [ -n "$model" ]; then
echo " 時計: $model"
fi
if [ -n "$battery" ]; then
echo " バッテリー: ${battery}%"
fi
if [ -n "$osver" ]; then
echo " Android: $osver"
fi
echo " 接続先: $serial"
return 0
}

checklist() {
echo ""
echo " うまくいかない時の確認（上から順に）:"
echo " 1. 時計とパソコンが、同じWi-Fiにつながっている"
echo " （屋外では、スマホのテザリングに両方つなぐ）"
echo " 2. 時計の「ワイヤレスデバッグ」がONになっている"
echo " 時計の設定 → システム → 開発者向けオプション"
echo " → ワイヤレスデバッグ"
echo " 3. それでもダメなら、ペアリングが切れているかも。"
echo " メニューの「3. ペアリングし直す」を試してください"
}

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

# 自動で探してつなぐ。成功で0、失敗で1
auto_connect() {
if [ -n "$(watch_serial)" ]; then
show_connected
return 0
fi

echo ""
echo " 時計を探しています。そのまま待ってください…"
run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true

local i endpoint restarted=0
for i in 1 2 3 4 5 6; do
local eps one
eps="$(run_timeout 10 "$ADB" mdns services 2>/dev/null | awk '/_adb-tls-connect\._tcp/ {print $NF}' | sort -u)"
for one in $eps; do
if try_endpoint "$one"; then
show_connected
return 0
fi
done
# 途中で1回だけ adb サーバを再起動して立て直す（安定化）
if [ "$i" = "3" ] && [ "$restarted" = "0" ]; then
restarted=1
run_timeout 8 "$ADB" kill-server >/dev/null 2>&1 || true
run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
fi
printf " …探しています (%s/6)\r" "$i"
sleep 2
done
echo ""
echo " × 時計が見つかりませんでした。"
checklist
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
if try_endpoint "$endpoint"; then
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
echo " "
echo " 1. 設定アプリを開く"
echo " 2. システム → 開発者向けオプション"
echo " 3. ワイヤレスデバッグ をタップ（ONにする）"
echo " 4. 「ペアリングコードでデバイスをペアリング」をタップ"
echo " → 6桁の数字と、IPアドレスとポートが表示されます"
echo ""
printf " 時計に表示された IPアドレスとポート（例 192.168.1.5:41234）: "
read -r endpoint
endpoint="$(clean_path "$endpoint")"
if ! valid_endpoint "$endpoint"; then
echo " × 入力の形が違うようです。もう一度お試しください。"
return 1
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
local out
out="$(run_timeout 30 "$ADB" pair "$endpoint" "$code" 2>&1)"
if printf '%s' "$out" | grep -qi "Successfully paired"; then
echo " ◎ ペアリングできました。続けて接続します。"
auto_connect
else
echo ""
echo " × ペアリングできませんでした。"
echo " コードは1回限りで、時間が経つと使えなくなります。"
echo " 時計の画面を開き直して、新しいコードでやり直してください。"
return 1
fi
}

install_error_advice() {
case "$1" in
*INSTALL_FAILED_UPDATE_INCOMPATIBLE*)
echo " 署名が違うため上書きできません。時計側で今のアプリを一度消してから、もう一度入れてください。";;
*INSTALL_FAILED_VERSION_DOWNGRADE*)
echo " 今入っている方が新しいバージョンです。古いものは上書きできません。";;
*INSTALL_FAILED_OLDER_SDK*)
echo " そのアプリは、時計のAndroidより新しい仕組みを必要としています。";;
*INSTALL_FAILED_INSUFFICIENT_STORAGE*)
echo " 時計の空き容量が足りません。使っていないアプリを消してから試してください。";;
*INSTALL_FAILED_INVALID_APK*)
echo " ファイルが壊れているか、時計用ではない可能性があります。";;
*)
echo " 理由の詳細は下に出ています。";;
esac
}

install_apk() {
local apk="$1"

# まず時計につなぐ（つながらないのにファイル選びをさせない）
if [ -z "$(watch_serial)" ]; then
echo ""
echo "まず時計へつなぎます。"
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

if [ ! -f "$apk" ]; then
echo " × そのファイルが見つかりません: $apk"
return 1
fi
case "$(printf '%s' "$apk" | tr '[:upper:]' '[:lower:]')" in
*.apk);;
*) echo " × これは.apk ファイルではないようです: $apk"; return 1;;
esac

# 入れる前の最終確認（対象機種・名前・サイズ）
local target model base bytes size_mb ans
target="$(watch_serial)"
if [ -z "$target" ]; then
echo " × 時計が見つかりません。インストールを中止します。"
return 1
fi
model="$(run_timeout 8 "$ADB" -s "$target" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
base="$(basename "$apk")"
bytes="$(stat -f %z "$apk" 2>/dev/null)"
if [ -z "$bytes" ]; then
bytes="$(stat -c %s "$apk" 2>/dev/null)"
fi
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
*) echo " 中止しました。"; return 0;;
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
install_error_advice "$out"
return 1
}

disconnect_watch() {
local serial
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
*) echo " 中止しました。"; return 0;;
esac
case "$serial" in
*:*)
run_timeout 10 "$ADB" disconnect "$serial" >/dev/null 2>&1 || true
;;
*)
run_timeout 10 "$ADB" disconnect "$serial" >/dev/null 2>&1 || true
;;
esac
if [ -z "$(watch_serial)" ]; then
echo " ◎ 切断しました。"
else
echo " × 切断を確認できませんでした。もう一度試してください。"
return 1
fi
}

# ---------- 引数モード（従来どおり） ----------

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
echo "使い方:"
echo " 引数なしで実行 → 番号を選ぶメニュー（おすすめ）"
echo "./watch-connect.sh [IP:ポート] [アプリ.apk]"
exit 0
fi

if [ "$#" -gt 0 ]; then
MANUAL=""
APK=""
for arg in "$@"; do
if valid_endpoint "$arg"; then MANUAL="$arg"; else APK="$arg"; fi
done
if [ -n "$MANUAL" ]; then
run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
if try_endpoint "$MANUAL"; then
show_connected || exit 1
else
echo "接続できませんでした。"; checklist; exit 1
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
echo " 時計の「ワイヤレスデバッグ」をONにしてから始めてください"
line

while true; do
echo ""
echo " やりたいことを、番号で選んでEnterキーを押してください"
echo ""
echo " 1. 時計につなぐ"
echo " 2. つないで、アプリ（APK）を入れる"
echo " 3. ペアリングし直す（初めて／つながらなくなった時）"
echo " 4. 番号（IP:ポート）を手で入れてつなぐ（テザリング用）"
echo " 5. 切断する"
echo " 0. おわる"
echo ""
printf " 番号: "
read -r choice
case "$choice" in
1) auto_connect;;
2) install_apk "";;
3) pair_wizard;;
4) manual_connect;;
5) disconnect_watch;;
0) echo ""; echo " おつかれさまでした。"; break;;
*) echo " その番号はありません。0〜5で選んでください。";;
esac
done
