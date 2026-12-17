#!/bin/bash
# ============================================================
# Pixel Watch かんたん接続 - 共通コアライブラリ (v5.2)
# Mac専用 / bash 3.2 互換 / 外部依存は adb のみ（CLI/GUI共通）
#
# v5.2 安定性・堅牢性強化:
# ・run_timeout を fork+setpgrp ウォッチドッグ化（SIGALRM無視コマンドも確実に終了・孤児防止）
# ・run_timeout_match に SIGINT/SIGTERM 伝播と SIGKILL フォールバックを追加
# ・PID生存確認付きロック＆アトミック書き込み（.tmp.$$）で二重起動の競合を防止
# ・watch_info をプレフィックス付き厳密パース化し、出力ズレを防止
# ・前回記憶(known-watch)の試行失敗を mDNS 広告の故障と誤認しないよう診断精度を改善
# ・clean_path のエスケープ解除強化・状態ディレクトリ権限保護(700)・ログ肥大化防止
# ============================================================

VERSION="5.2"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$PATH"

# ---------- タイムアウト付き実行（プロセスグループ回収・ハング完全防止） ----------

# run_timeout 秒数 コマンド...
run_timeout() {
  local secs="$1"
  shift
  case "$secs" in ''|*[!0-9]*) secs=10 ;; esac
  perl -e '
    use POSIX qw(setsid);
    my $s = shift @ARGV;
    my $pid = fork();
    exit 127 unless defined $pid;
    if ($pid == 0) {
      eval { setpgrp(0, 0); };
      exec @ARGV;
      exit 127;
    }
    my $kill_pg = sub {
      kill("TERM", -$pid);
      kill("TERM", $pid);
      select(undef, undef, undef, 0.15);
      kill("KILL", -$pid);
      kill("KILL", $pid);
      waitpid($pid, 0);
    };
    $SIG{ALRM} = sub { $kill_pg->(); exit 124; };
    $SIG{INT}  = sub { $kill_pg->(); exit 130; };
    $SIG{TERM} = sub { $kill_pg->(); exit 143; };
    alarm $s;
    waitpid($pid, 0);
    my $st = $?;
    alarm 0;
    exit(($st >> 8) & 0xff) if ($st & 127) == 0;
    exit(128 + ($st & 127));
  ' "$secs" "$@"
}

# run_timeout_match 秒数 Perl正規表現 コマンド...
# 出力から最初に一致した1行を返した瞬間に子プロセスグループを確実に終了する（dns-sd高速化用）
run_timeout_match() {
  local secs="$1" pat="$2"
  shift 2
  case "$secs" in ''|*[!0-9]*) secs=5 ;; esac
  perl -e '
    my $s = shift @ARGV;
    my $pat = shift @ARGV;
    pipe(my $r, my $w) or exit 127;
    my $pid = fork();
    exit 127 unless defined $pid;
    if ($pid == 0) {
      close($r);
      eval { setpgrp(0, 0); };
      open(STDOUT, ">&", $w) or exit 127;
      close($w);
      exec @ARGV;
      exit 127;
    }
    close($w);
    my $kill_pg = sub {
      kill("TERM", -$pid);
      kill("TERM", $pid);
      select(undef, undef, undef, 0.05);
      kill("KILL", -$pid);
      kill("KILL", $pid);
      waitpid($pid, 0);
    };
    $SIG{ALRM} = sub { $kill_pg->(); exit 124; };
    $SIG{INT}  = sub { $kill_pg->(); exit 130; };
    $SIG{TERM} = sub { $kill_pg->(); exit 143; };
    alarm $s;
    while (my $line = <$r>) {
      if ($line =~ /$pat/) {
        print $line;
        alarm 0;
        close($r);
        $kill_pg->();
        exit 0;
      }
    }
    alarm 0;
    close($r);
    waitpid($pid, 0);
    exit 1;
  ' "$secs" "$pat" "$@"
}

# ---------- 入力整形・検証（Pure Bash / 外部プロセス不要） ----------

# 前後の空白・引用符・ドラッグ時のバックスラッシュエスケープを取り除く
clean_path() {
  local p="$1"
  p="$(printf '%s' "$p" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  case "$p" in
    \"*\") p="${p:1:${#p}-2}" ;;
    \'*\') p="${p:1:${#p}-2}" ;;
  esac
  # ドラッグ時に付く "\ " "\(" "\)" "\'" などのシェルエスケープを解除
  p="$(printf '%s' "$p" | sed 's/\\\([^\\]\)/\1/g')"
  printf '%s' "$p"
}

# 形だけでなく、各数値の範囲まで見る（999.999.1.1:99999 等をはじく）
valid_endpoint() {
  local ep="$1" host port port_num o o_num old_ifs
  case "$ep" in
    *:*) ;;
    *) return 1 ;;
  esac
  host="${ep%:*}"
  port="${ep##*:}"
  case "$host" in
    ''|*[!0-9.]*|.*|*.|*..*) return 1 ;;
  esac
  case "$port" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "${#port}" -le 5 ] || return 1
  port_num="${port#"${port%%[!0]*}"}"
  [ -n "$port_num" ] || return 1
  [ "$port_num" -ge 1 ] && [ "$port_num" -le 65535 ] || return 1

  old_ifs="$IFS"
  IFS='.'
  set -- $host
  IFS="$old_ifs"
  [ "$#" -eq 4 ] || return 1
  for o in "$1" "$2" "$3" "$4"; do
    [ "${#o}" -ge 1 ] && [ "${#o}" -le 3 ] || return 1
    o_num="${o#"${o%%[!0]*}"}"
    [ -z "$o_num" ] && o_num=0
    [ "$o_num" -le 255 ] || return 1
  done
  return 0
}

valid_code() {
  case "$1" in
    [0-9][0-9][0-9][0-9][0-9][0-9]) return 0 ;;
    *) return 1 ;;
  esac
}

# APKファイルの事前検証（存在・拡張子・サイズ>0）。問題なければ0、エラーなら1（stderrに理由）
validate_apk_file() {
  local apk="$1" bytes
  if [ ! -f "$apk" ]; then
    printf '%s' "そのファイルが見つかりません: $apk"
    return 1
  fi
  case "$(printf '%s' "$apk" | tr '[:upper:]' '[:lower:]')" in
    *.apk) ;;
    *)
      printf '%s' "これは .apk ファイルではないようです: $apk"
      return 1 ;;
  esac
  bytes="$(stat -f %z "$apk" 2>/dev/null || stat -c %s "$apk" 2>/dev/null || echo 0)"
  case "$bytes" in ''|*[!0-9]*) bytes=0 ;; esac
  if [ "$bytes" -le 0 ]; then
    printf '%s' "ファイルが空（0バイト）のためインストールできません: $apk"
    return 1
  fi
  return 0
}

# ---------- adb を探す ----------

# $1: スクリプト設置ディレクトリ（省略可。同フォルダの adb を最優先で拾う）
find_adb() {
  local script_dir="${1:-}" cand
  if [ -n "$script_dir" ] && [ -x "$script_dir/adb" ]; then
    printf '%s' "$script_dir/adb"
    return 0
  fi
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

# ---------- 端末判定・情報取得 ----------

# そのシリアルが「時計」なら0（スマホへの誤投入防止。1回のadb通信で両方取得）
is_watch_serial() {
  local s="$1" props
  props="$(run_timeout 8 "$ADB" -s "$s" shell 'getprop ro.build.characteristics; getprop ro.product.model' 2>/dev/null | tr -d '\r')"
  case "$props" in
    *watch*|*Watch*) return 0 ;;
  esac
  return 1
}

# 接続中デバイスの中から時計のシリアルを返す（なければ空）
watch_serial() {
  local s devs
  devs="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}')"
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    if is_watch_serial "$s"; then
      printf '%s' "$s"
      return 0
    fi
  done <<EOF_WS
$devs
EOF_WS
  return 1
}

# 時計以外の機械（スマホ等）がつながっているか
other_device_connected() {
  local s devs
  devs="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}')"
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    if ! is_watch_serial "$s"; then
      return 0
    fi
  done <<EOF_OD
$devs
EOF_OD
  return 1
}

# 時計の情報を1回の通信でプレフィックス付きでまとめて取る（行ズレ防止）
watch_info() {
  local serial="$1"
  run_timeout 12 "$ADB" -s "$serial" shell 'printf "WC_MODEL=%s\nWC_OS=%s\n" "$(getprop ro.product.model)" "$(getprop ro.build.version.release)"; dumpsys battery' 2>/dev/null | tr -d '\r'
}

watch_info_model() {
  printf '%s\n' "$1" | sed -n 's/^WC_MODEL=//p' | head -1
}

watch_info_os() {
  printf '%s\n' "$1" | sed -n 's/^WC_OS=//p' | head -1
}

watch_info_battery() {
  printf '%s\n' "$1" | awk -F': ' '/level:/ {print $2; exit}' | tr -d ' '
}

# 時計の要約1行（通知バナー用。例: "Pixel Watch 3（バッテリー 85%）"）
watch_summary_line() {
  local serial="$1" info model battery
  info="$(watch_info "$serial")"
  model="$(watch_info_model "$info")"
  battery="$(watch_info_battery "$info")"
  if [ -n "$model" ] && [ -n "$battery" ]; then
    printf '%s（バッテリー %s%%）' "$model" "$battery"
  elif [ -n "$model" ]; then
    printf '%s' "$model"
  else
    printf '%s' "$serial"
  fi
}

# offline 状態のまま残っている古い Wi-Fi 接続を掃除する（スリープ復帰後の詰まり解消）
wc_cleanup_offline() {
  local devs="$1" s list
  if [ -z "$devs" ]; then
    devs="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && NF>=2 {print $1, $2}')"
  fi
  list="$(printf '%s\n' "$devs" | awk '$2=="offline" && ($1 ~ /:/ || $1 ~ /_adb/) {print $1}')"
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    wc_log "cleanup offline endpoint $s"
    run_timeout 6 "$ADB" disconnect "$s" >/dev/null 2>&1 || true
  done <<EOF_OFF
$list
EOF_OFF
}

# 時計を切断し、他に有効な接続デバイス（スマホ等）が無ければ不要な adb サーバも停止する
wc_disconnect_clean() {
  local serial="$1" rem
  run_timeout 10 "$ADB" disconnect "$serial" >/dev/null 2>&1 || true
  rem="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && NF>=2 && $2!="offline" {print $1}')"
  if [ -z "$rem" ]; then
    wc_log "no other devices; stopping idle adb server"
    run_timeout 8 "$ADB" kill-server >/dev/null 2>&1 || true
  fi
}

# APKインストール失敗時の原因別アドバイス（1行テキストを返す）
install_error_advice_text() {
  case "$1" in
    *INSTALL_FAILED_UPDATE_INCOMPATIBLE*)
      printf '%s' "署名が違うため上書きできません。時計側で今のアプリを一度消してから、もう一度入れてください。" ;;
    *INSTALL_FAILED_VERSION_DOWNGRADE*)
      printf '%s' "今入っている方が新しいバージョンです。古いものは上書きできません。" ;;
    *INSTALL_FAILED_OLDER_SDK*)
      printf '%s' "そのアプリは、時計のAndroidより新しい仕組みを必要としています。" ;;
    *INSTALL_FAILED_INSUFFICIENT_STORAGE*)
      printf '%s' "時計の空き容量が足りません。使っていないアプリを消してから試してください。" ;;
    *INSTALL_FAILED_INVALID_APK*)
      printf '%s' "ファイルが壊れているか、時計用ではない可能性があります。" ;;
    *)
      printf '%s' "理由の詳細は下に出ています。" ;;
  esac
}

# 1つの接続候補を試す。0=時計につながった / 1=つながらない / 2=時計ではない機器（切断済み）
try_endpoint() {
  local ep="$1" out k s state devs
  out="$(run_timeout 12 "$ADB" connect "$ep" 2>&1)"
  wc_log "adb connect $ep: $(printf '%s' "$out" | head -1)"
  # 明らかな接続失敗なら無駄なリトライ待機をせず即終了
  case "$out" in
    *"connected to"*|*"already connected"*) ;;
    *"failed"*|*"cannot"*|*"refused"*|*"unable"*|*"No route"*|*"timed out"*)
      return 1 ;;
  esac
  # 接続直後はデバイス一覧への反映が少し遅れることがある
  for k in 1 2 3; do
    devs="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && NF>=2 {print $1, $2}')"
    state="$(printf '%s\n' "$devs" | awk -v ep="$ep" '$1==ep {print $2; exit}')"
    if [ "$state" = "device" ]; then
      if is_watch_serial "$ep"; then
        return 0
      fi
      # 時計ではない機械（スマホ等）だったら、間違って使わないよう切る
      run_timeout 8 "$ADB" disconnect "$ep" >/dev/null 2>&1 || true
      return 2
    elif [ "$state" = "offline" ] && [ "$k" = "1" ]; then
      # already connected だが offline だった場合、1回だけ切断して繋ぎ直す
      wc_log "endpoint $ep is offline; reconnecting once"
      run_timeout 6 "$ADB" disconnect "$ep" >/dev/null 2>&1 || true
      out="$(run_timeout 10 "$ADB" connect "$ep" 2>&1)"
    fi
    # adb が mDNS の名前で自動接続していて、IP:ポートの名前では載らない場合
    case "$out" in
      *"connected to"*|*"already connected"*)
        s="$(watch_serial)"
        if [ -n "$s" ]; then return 0; fi ;;
    esac
    sleep 1
  done
  return 1
}

# ================= 自動接続エンジン（CLI版・GUI版で共通） =================
# 記録するもの: 時計のシリアル/IP/ポートと探索ログのみ（ペアリングコードは残さない）

WC_STATE_DIR="${WC_STATE_DIR:-$HOME/Library/Application Support/PixelWatchConnect}"
WC_KNOWN="$WC_STATE_DIR/known-watch"
WC_OTHER="$WC_STATE_DIR/known-other"
WC_LOG="$WC_STATE_DIR/last-run.log"
WC_LOCK_DIR="$WC_STATE_DIR/connect.lock"
WC_WAIT="${WC_WAIT:-60}"
case "$WC_WAIT" in ''|*[!0-9]*) WC_WAIT=60 ;; esac

WC_REASON=""        # ok / unpaired / stale / unreach / noroute / notwatch / unauth / noads
WC_PAIR_EP=""       # 時計がペアリング待ち受け中なら IP:ポート
WC_STALE_IP=""      # 広告はあるのに応答しなかった時計らしきIP
WC_NONWATCH=" "     # 今回「時計ではない」と分かったIP
WC_KNOWN_SERIAL=""
WC_KNOWN_IP=""
WC_KNOWN_PORT=""
WC_USB=""

# UIフックのデフォルト（呼び出し側で上書き可能）
ui_progress() { :; }
ui_hint() { :; }
ui_on_watch_connected() { :; }
ui_on_watch_attention() { :; }

wc_ensure_state_dir() {
  if [ ! -d "$WC_STATE_DIR" ]; then
    mkdir -p "$WC_STATE_DIR" 2>/dev/null || return 1
    chmod 700 "$WC_STATE_DIR" 2>/dev/null || true
  fi
  return 0
}

wc_log() {
  local dir size
  dir="$(dirname "$WC_LOG")"
  [ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || return 0
  # ログ肥大化防止（200KBを超えたら直近100行を残して切り詰め）
  if [ -f "$WC_LOG" ]; then
    size="$(stat -f %z "$WC_LOG" 2>/dev/null || stat -c %s "$WC_LOG" 2>/dev/null || echo 0)"
    case "$size" in ''|*[!0-9]*) size=0 ;; esac
    if [ "$size" -gt 204800 ]; then
      tail -n 100 "$WC_LOG" > "$WC_LOG.tmp.$$" 2>/dev/null && mv "$WC_LOG.tmp.$$" "$WC_LOG" 2>/dev/null || true
    fi
  fi
  printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$WC_LOG" 2>/dev/null || true
}

# 簡易排他ロック（二重起動の競合防止。死んだPIDの古いロックは自動回収）
wc_lock_acquire() {
  wc_ensure_state_dir || return 0
  local i pid
  for i in 1 2 3 4 5; do
    if mkdir "$WC_LOCK_DIR" 2>/dev/null; then
      printf '%s\n' "$$" > "$WC_LOCK_DIR/pid" 2>/dev/null || true
      return 0
    fi
    pid="$(cat "$WC_LOCK_DIR/pid" 2>/dev/null || true)"
    case "$pid" in ''|*[!0-9]*) pid="" ;; esac
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      rm -rf "$WC_LOCK_DIR" 2>/dev/null || true
      continue
    fi
    sleep 1
  done
  return 1
}

wc_lock_release() {
  local pid
  pid="$(cat "$WC_LOCK_DIR/pid" 2>/dev/null || true)"
  if [ "$pid" = "$$" ]; then
    rm -rf "$WC_LOCK_DIR" 2>/dev/null || true
  fi
}

wc_known_load() {
  WC_KNOWN_SERIAL=""; WC_KNOWN_IP=""; WC_KNOWN_PORT=""
  [ -f "$WC_KNOWN" ] || return 0
  local s i p
  s="$(sed -n 's/^serial=//p' "$WC_KNOWN" | head -1)"
  i="$(sed -n 's/^ip=//p' "$WC_KNOWN" | head -1)"
  p="$(sed -n 's/^port=//p' "$WC_KNOWN" | head -1)"
  if printf '%s' "$s" | grep -Eq '^[A-Za-z0-9]{6,40}$'; then
    WC_KNOWN_SERIAL="$s"
  fi
  if valid_endpoint "$i:${p:-0}" 2>/dev/null; then
    WC_KNOWN_IP="$i"
    WC_KNOWN_PORT="$p"
  fi
  return 0
}

# 「時計ではない」と分かった機器（スマホ等）のシリアルを覚える。次回から接続自体を試さない
wc_other_known() {
  local sn
  [ -f "$WC_OTHER" ] || return 1
  while IFS= read -r sn; do
    [ -z "$sn" ] && continue
    case "$1" in *"-$sn-"*|*"-$sn") return 0 ;; esac
  done < "$WC_OTHER"
  return 1
}

wc_other_remember() {
  local sn
  sn="$(printf '%s' "$1" | sed -n 's/^adb-\([A-Za-z0-9]*\)-.*/\1/p')"
  printf '%s' "$sn" | grep -Eq '^[A-Za-z0-9]{6,40}$' || return 0
  wc_other_known "adb-$sn-x" && return 0
  wc_ensure_state_dir || return 0
  printf '%s\n' "$sn" >> "$WC_OTHER" 2>/dev/null || true
  return 0
}

# 成功した時計を覚える（秘密情報は含まない・PID付き一時ファイルでアトミック保存）
wc_known_save() {
  local serial="$1" ip="$2" port="$3" tmp
  printf '%s' "$serial" | grep -Eq '^[A-Za-z0-9]{6,40}$' || return 0
  wc_ensure_state_dir || return 0
  tmp="$WC_KNOWN.tmp.$$"
  {
    printf 'serial=%s\n' "$serial"
    if valid_endpoint "$ip:$port" 2>/dev/null; then
      printf 'ip=%s\nport=%s\n' "$ip" "$port"
    fi
    printf 'saved=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
  } > "$tmp" 2>/dev/null && mv "$tmp" "$WC_KNOWN" 2>/dev/null || rm -f "$tmp" 2>/dev/null
  return 0
}

# TCPで生死確認: open / refused / down / noroute / timeout
wc_tcp_probe() {
  local out
  out="$(run_timeout 4 nc -zv -G 1 "$1" "$2" 2>&1)"
  case "$out" in
    *succeeded*) echo open ;;
    *refused*) echo refused ;;
    *"Host is down"*) echo down ;;
    *"No route"*) echo noroute ;;
    *) echo timeout ;;
  esac
}

# adb が見ている mDNS の広告: 「名前 種類 IP:ポート」
wc_adb_records() {
  run_timeout 8 "$ADB" mdns services 2>/dev/null | awk '$2 ~ /^_adb/ {print $1 " " $2 " " $NF}'
}

# macOS 標準 Bonjour（dns-sd）で見える広告。adb の mDNS に出ないものだけ補う
# $1=adbの広告（重複除外用） $2=調べる種類（空白区切り）
wc_dnssd_records() {
  command -v dns-sd >/dev/null 2>&1 || return 0
  [ "${WC_NO_DNSSD:-0}" = "1" ] && return 0
  local have="$1" types="$2" type names name hp host port ip
  for type in $types; do
    names="$(run_timeout 2 dns-sd -B "$type" local. 2>/dev/null | awk '$2=="Add" {print $NF}' | sort -u)"
    while IFS= read -r name; do
      [ -z "$name" ] && continue
      if printf '%s\n' "$have" | grep -Fq "$name $type "; then continue; fi
      hp="$(run_timeout_match 2 'can be reached at ' dns-sd -L "$name" "$type" local. 2>/dev/null | sed -n 's/.*can be reached at \(.*\):\([0-9][0-9]*\) (interface.*/\1 \2/p' | head -1)"
      [ -z "$hp" ] && continue
      host="${hp% *}"; port="${hp##* }"
      ip="$(run_timeout_match 2 'Add\s+.*[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' dns-sd -G v4 "$host" 2>/dev/null | awk '$2=="Add" {for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {print $i; exit}}' | head -1)"
      [ -z "$ip" ] && continue
      printf '%s %s %s:%s\n' "$name" "$type" "$ip" "$port"
    done <<EOF_DNSSD
$names
EOF_DNSSD
  done
}

# 接続成功後の後始末（覚える）
wc_on_connected() {
  local s ser ip port
  s="$(watch_serial)"
  [ -z "$s" ] && return 0
  ser="$(run_timeout 8 "$ADB" -s "$s" shell getprop ro.serialno 2>/dev/null | tr -d '\r ')"
  ip=""; port=""
  case "$s" in *:*) ip="${s%:*}"; port="${s##*:}" ;; esac
  wc_known_save "$ser" "$ip" "$port"
  wc_log "connected ip=${ip:-?} port=${port:-?}"
}

# 候補の一覧（「名前 種類 IP:ポート」の行）を順に試す。つながったら0
wc_try_records() {
  local recs="$1" sorted name type ep ip port st rc s skip is_known_guess
  [ -z "$recs" ] && return 1
  # 既知の時計を先頭へ
  sorted="$(printf '%s\n' "$recs" | awk -v ks="$WC_KNOWN_SERIAL" -v kip="$WC_KNOWN_IP" '{ p=1; if (ks!="" && index($1, ks)>0) p=0; split($3,a,":"); if (kip!="" && a[1]==kip) p=0; print p, $0 }' | sort -s -k1,1n | cut -d' ' -f2-)"
  while read -r name type ep; do
    [ -z "$ep" ] && continue
    ip="${ep%:*}"; port="${ep##*:}"
    valid_endpoint "$ep" || continue
    if [ "${type#_adb-tls-pairing}" != "$type" ]; then
      wc_log "ad pairing $name $ep"
      st="$(wc_tcp_probe "$ip" "$port")"
      if [ "$st" = "open" ]; then WC_PAIR_EP="$ep"; F_PAIR=1; fi
      continue
    fi
    skip=0
    for s in $WC_USB; do
      case "$name" in *"-$s-"*|*"-$s") skip=1 ;; esac
    done
    if [ "$skip" = "1" ]; then wc_log "skip usb-device ad $name"; continue; fi
    case "$WC_NONWATCH" in *" $ip "*) continue ;; esac
    if wc_other_known "$name"; then wc_log "skip known non-watch $name"; continue; fi

    is_known_guess=0
    [ "$name" = "known-watch" ] && is_known_guess=1
    [ "$is_known_guess" = "0" ] && F_ADS=1

    st="$(wc_tcp_probe "$ip" "$port")"
    wc_log "probe $name $type $ep -> $st"
    case "$st" in open|refused) F_LAN_OK=1 ;; esac
    case "$st" in
      open)
        try_endpoint "$ep"; rc=$?
        if [ "$rc" = "0" ]; then wc_on_connected; return 0; fi
        if [ "$rc" = "2" ]; then
          WC_NONWATCH="$WC_NONWATCH$ip "; F_NOTWATCH=1
          wc_other_remember "$name"
          wc_log "not a watch: $name (disconnected)"
        else
          F_OPENFAIL=1
        fi
        ;;
      refused)
        if [ "$is_known_guess" = "0" ]; then F_REFUSED=1; WC_STALE_IP="$ip"; fi ;;
      down|timeout)
        if [ "$is_known_guess" = "0" ]; then F_DOWN=1; WC_STALE_IP="$ip"; fi ;;
      noroute)
        F_NOROUTE=1 ;;
    esac
  done <<EOF_RECS
$sorted
EOF_RECS
  return 1
}

# 1回分の探索。つながったら0
wc_round() {
  local round="$1" devs recs d s wifi_devs
  # 1回の adb devices で USB除外・offline掃除・unauthorized判定・既存接続確認をまとめて処理
  devs="$(run_timeout 8 "$ADB" devices 2>/dev/null | awk 'NR>1 && NF>=2 {print $1, $2}')"
  wc_cleanup_offline "$devs"
  WC_USB="$(printf '%s\n' "$devs" | awk '$2=="device" && $1 !~ /:/ && $1 !~ /^emulator-/ && $1 !~ /_adb/ {print $1}')"
  if printf '%s\n' "$devs" | awk '$2=="unauthorized" && $1 !~ /^emulator-/ {f=1} END{exit !f}'; then
    F_UNAUTH=1
  fi
  # 探索中に adb 自身が自動で時計に再接続していた場合は即成功
  wifi_devs="$(printf '%s\n' "$devs" | awk '$2=="device" && ($1 ~ /:/ || $1 ~ /_adb/) {print $1}')"
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    if is_watch_serial "$s"; then
      wc_on_connected
      return 0
    fi
  done <<EOF_WD
$wifi_devs
EOF_WD

  recs="$(wc_adb_records)"
  # 前回成功した時計の場所は、広告が無くても試す（ただし広告故障の誤診断はしない）
  if [ -n "$WC_KNOWN_IP" ] && ! printf '%s\n' "$recs" | grep -Fq " $WC_KNOWN_IP:"; then
    recs="$recs
known-watch _adb-tls-connect._tcp $WC_KNOWN_IP:$WC_KNOWN_PORT"
  fi
  recs="$(printf '%s\n' "$recs" | sed '/^$/d')"
  wc_try_records "$recs" && return 0
  # adb の mDNS に出ていないものを macOS 標準の Bonjour で補う（奇数回だけ）
  if [ $((round % 2)) = 1 ]; then
    d="$(wc_dnssd_records "$recs" "_adb-tls-connect._tcp _adb-tls-pairing._tcp")"
    if [ -n "$d" ]; then
      wc_log "dns-sd extra: $(printf '%s' "$d" | tr '\n' ';')"
      wc_try_records "$d" && return 0
    fi
  fi
  return 1
}

wc_decide_reason() {
  if [ "$F_UNAUTH" = "1" ]; then WC_REASON="unauth"
  elif [ "$F_OPENFAIL" = "1" ] || [ "$F_PAIR" = "1" ]; then WC_REASON="unpaired"
  elif [ "$F_NOROUTE" = "1" ] && [ "$F_LAN_OK" != "1" ] && [ "$F_DOWN" != "1" ]; then WC_REASON="noroute"
  elif [ "$F_REFUSED" = "1" ]; then WC_REASON="stale"
  elif [ "$F_DOWN" = "1" ] || [ "$F_NOROUTE" = "1" ]; then WC_REASON="unreach"
  elif [ "$F_NOTWATCH" = "1" ]; then WC_REASON="notwatch"
  else WC_REASON="noads"
  fi
}

# 待っている間に出す一言（原因が分かる範囲で具体的に）
wc_wait_hint() {
  if [ "$F_OPENFAIL" = "1" ] || [ "$F_PAIR" = "1" ]; then
    echo "時計はつながる状態ですが、まだ信頼されていないようです。もう少し探します…"
  elif [ "$F_REFUSED" = "1" ]; then
    echo "時計の広告は古く、接続口が閉じています。時計で「ワイヤレスデバッグ」をONにしてください。ONにすると自動でつながります（最大${WC_WAIT}秒待ちます）"
  elif [ "$F_DOWN" = "1" ]; then
    echo "時計が応答しません。時計の画面をつけて、同じWi-Fiにつながっているか確かめてください。つながり次第、自動で続けます（最大${WC_WAIT}秒待ちます）"
  else
    echo "時計がまだ見つかりません。時計の「ワイヤレスデバッグ」がONか確かめてください（最大${WC_WAIT}秒待ちます）"
  fi
}

# 失敗の原因別の案内（複数行の平文）
wc_reason_text() {
  local ip="$WC_STALE_IP" at=""
  if [ -n "$ip" ]; then at="（${ip}）"; fi
  case "$WC_REASON" in
    unauth)
      echo "【原因】時計が、このMacからのデバッグ許可を待っています。"
      echo "→ 時計の画面に「デバッグを許可しますか？」が出ていたら「許可」を押して、もう一度つないでください。" ;;
    unpaired)
      echo "【原因】時計は見えていますが、このMacをまだ信頼していません（ペアリングが無い、または切れています）。"
      echo "→ 「ペアリングし直す」を選んでください。時計の画面でペアリング画面を開くと、"
      echo "  IPアドレスやポートは自動で見つけます。入力するのは時計に出る6桁のコードだけです。" ;;
    stale)
      echo "【原因】時計の広告（mDNS）だけが古く残っています${at}。この住所は生きていますが、接続を受け付けていません。"
      echo "  時計側の「ワイヤレスデバッグ」がOFFになっています。Wi-Fiをつなぎ直すと、Androidは自動でOFFにします。"
      echo "→ 時計の 設定 → システム → 開発者向けオプション → ワイヤレスデバッグ をONにして、もう一度つないでください。" ;;
    unreach)
      echo "【原因】時計の広告は残っていますが、時計${at}が応答しません。"
      echo "  時計が画面OFFでWi-Fiを切っている（スリープ）か、別のWi-Fiにいる可能性が高いです。"
      echo "→ 時計の画面をつけ、ワイヤレスデバッグの画面を開いたまま、もう一度つないでください。"
      echo "  Macと同じWi-Fi（屋外ならテザリング）につながっているかも確認してください。" ;;
    noroute)
      echo "【原因】Macから時計への通信が、macOSに止められています。"
      echo "→ システム設定 → プライバシーとセキュリティ → ローカルネットワーク で、"
      echo "  使っているターミナル（またはこのアプリ）をONにしてください。" ;;
    notwatch)
      echo "【原因】見つかったのはスマホなど時計ではない機器だけでした（安全のため接続していません）。"
      echo "→ 時計のワイヤレスデバッグがONか、時計が同じWi-Fiにいるか確かめてください。" ;;
    *)
      echo "【原因】時計の広告がまったく見えません。"
      echo "→ 時計の「ワイヤレスデバッグ」がON、Macと同じWi-Fi（屋外ならテザリング）、の2点を確かめてください。"
      echo "  それでも出ない時は、システム設定 → ローカルネットワーク で、使っているターミナル（またはこのアプリ）がONか確認してください。" ;;
  esac
}

# 自動接続の本体。つながれば0、だめなら1（原因は WC_REASON）
wc_connect_auto() {
  WC_REASON=""; WC_PAIR_EP=""; WC_STALE_IP=""; WC_NONWATCH=" "
  F_ADS=0; F_REFUSED=0; F_DOWN=0; F_NOROUTE=0; F_LAN_OK=0; F_OPENFAIL=0; F_PAIR=0; F_NOTWATCH=0; F_UNAUTH=0
  wc_ensure_state_dir || true

  local locked=0
  if wc_lock_acquire; then
    locked=1
  else
    wc_log "another connect process is running; proceeding carefully"
  fi

  : > "$WC_LOG" 2>/dev/null || true
  wc_known_load
  run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
  local deadline round=0 hinted=0 restarted=0 wait_sec
  deadline=$(( $(date +%s) + WC_WAIT ))
  while :; do
    round=$((round + 1))
    if wc_round "$round"; then
      WC_REASON="ok"
      [ "$locked" = "1" ] && wc_lock_release
      return 0
    fi
    [ "$(date +%s)" -ge "$deadline" ] && break
    # 接続口が開いているのに2回続けて拒まれた／ペアリング画面が出ている時は、待たずに案内へ
    if [ "$round" -ge 2 ] && { [ "$F_OPENFAIL" = "1" ] || [ "$F_PAIR" = "1" ]; }; then break; fi
    if [ "$hinted" = "0" ] && [ "${WC_SILENT_HINT:-0}" != "1" ]; then
      hinted=1
      ui_hint "$(wc_wait_hint)"
    fi
    # 何も見えない状態が続く時だけ、adb サーバを1回立て直す（USB機器を使っていない時に限る）
    if [ "$round" = "6" ] && [ "$restarted" = "0" ] && [ "$F_ADS" = "0" ] && [ -z "$WC_USB" ]; then
      restarted=1
      wc_log "restart adb server"
      run_timeout 8 "$ADB" kill-server >/dev/null 2>&1 || true
      run_timeout 8 "$ADB" start-server >/dev/null 2>&1 || true
    fi
    ui_progress "探しています (${round}回目)"
    # 適応型ポーリング: 最初の5回は1秒間隔で即応、その後は2秒間隔
    if [ "$round" -le 5 ]; then wait_sec=1; else wait_sec=2; fi
    sleep "$wait_sec"
  done
  wc_decide_reason
  wc_log "result reason=$WC_REASON ads=$F_ADS refused=$F_REFUSED down=$F_DOWN openfail=$F_OPENFAIL pair=$F_PAIR"
  [ "$locked" = "1" ] && wc_lock_release
  return 1
}

# 時計がペアリング待ち受け中なら、そのIP:ポートを見つける（最大$1秒待つ）
wc_find_pairing() {
  local end rec d ep
  end=$(( $(date +%s) + $1 ))
  WC_PAIR_EP=""
  while :; do
    rec="$(wc_adb_records | awk '$2 ~ /^_adb-tls-pairing/ {print $1 " " $2 " " $NF}')"
    d="$(wc_dnssd_records "$rec" "_adb-tls-pairing._tcp")"
    if [ -n "$d" ]; then
      rec="$(printf '%s\n%s\n' "$rec" "$d" | sed '/^$/d')"
    fi
    while read -r _n _t ep; do
      [ -z "$ep" ] && continue
      valid_endpoint "$ep" || continue
      if [ "$(wc_tcp_probe "${ep%:*}" "${ep##*:}")" = "open" ]; then
        WC_PAIR_EP="$ep"
        wc_log "pairing endpoint found $ep"
        return 0
      fi
    done <<EOF_PAIR
$rec
EOF_PAIR
    [ "$(date +%s)" -ge "$end" ] && return 1
    ui_progress "ペアリング画面を探しています"
    sleep 1
  done
}

# ペアリング実行（コードはログに残さない）。成功で0
wc_do_pair() {
  local ep="$1" code="$2" out
  valid_endpoint "$ep" || return 1
  valid_code "$code" || return 1
  out="$(run_timeout 30 "$ADB" pair "$ep" "$code" 2>&1)"
  if printf '%s' "$out" | grep -qi "Successfully paired"; then
    wc_log "pair ok $ep"
    return 0
  fi
  wc_log "pair failed $ep"
  return 1
}

# ================= イベント駆動 自動見守りエンジン（オプション） =================

WC_AGENT_LABEL="com.pasopaso.watchconnect.agent"
WC_AGENT_PLIST="${WC_AGENT_PLIST:-$HOME/Library/LaunchAgents/${WC_AGENT_LABEL}.plist}"
WC_ATTENTION_COOLDOWN="${WC_ATTENTION_COOLDOWN:-300}"
WC_LAST_ATTN_REASON=""
WC_LAST_ATTN_AT=0

wc_notify_mac() {
  local title="$1" msg="$2"
  command -v osascript >/dev/null 2>&1 || return 0
  WC_TITLE="$title" WC_MSG="$msg" osascript - <<'EOF' 2>/dev/null || true
display notification (system attribute "WC_MSG") with title (system attribute "WC_TITLE")
EOF
}

wc_watch_notify_attention() {
  local reason="$1" title="$2" msg="$3" now
  now="$(date +%s)"
  if [ "$WC_LAST_ATTN_REASON" = "$reason" ] && [ $((now - WC_LAST_ATTN_AT)) -lt "$WC_ATTENTION_COOLDOWN" ]; then
    return 0
  fi
  WC_LAST_ATTN_REASON="$reason"
  WC_LAST_ATTN_AT="$now"
  wc_log "watch-daemon attention: $reason"
  ui_on_watch_attention "$reason" "$title" "$msg"
}

wc_watch_try_once() {
  local s summary
  s="$(watch_serial)"
  if [ -n "$s" ]; then
    WC_LAST_ATTN_REASON=""
    return 0
  fi
  if ! WC_WAIT="${WC_WATCH_WAIT:-10}" WC_SILENT_HINT=1 wc_connect_auto; then
    case "$WC_REASON" in
      unpaired)
        wc_watch_notify_attention "unpaired" "Pixel Watch のペアリングが必要です" "watch-connect-gui.command を開いて「ペアリングし直す」を実行してください（6桁コードのみ）" ;;
      unauth)
        wc_watch_notify_attention "unauth" "Pixel Watch で許可が必要です" "時計の画面に出ている「デバッグを許可」をタップしてください" ;;
    esac
    return 1
  fi
  s="$(watch_serial)"
  if [ -n "$s" ]; then
    WC_LAST_ATTN_REASON=""
    summary="$(watch_summary_line "$s")"
    wc_log "watch-daemon connected: $summary ($s)"
    ui_on_watch_connected "$s" "$summary"
    return 0
  fi
  return 1
}

wc_watch_loop() {
  local last_try=0 now line name
  wc_ensure_state_dir || true
  wc_log "watch-daemon started (pid=$$)"
  trap 'wc_lock_release; exit 0' INT TERM

  # 起動直後にすでに見えていれば即つなぐ
  wc_watch_try_once || true

  if ! command -v dns-sd >/dev/null 2>&1; then
    while true; do
      sleep 5
      wc_watch_try_once || true
    done
    return 0
  fi

  while true; do
    while IFS= read -r line; do
      name="$(printf '%s' "$line" | awk '{print $NF}')"
      if [ -n "$name" ] && wc_other_known "$name"; then
        continue
      fi
      now="$(date +%s)"
      if [ $((now - last_try)) -lt 4 ]; then
        continue
      fi
      last_try="$now"
      wc_log "watch-daemon mdns Add: $name"
      wc_watch_try_once || true
    done < <(perl -e '$|=1; $SIG{INT}=$SIG{TERM}=sub{exit 0}; open(my $fh, "-|", "dns-sd", "-B", "_adb-tls-connect._tcp", "local.") or exit 1; while (<$fh>) { print if /\sAdd\s/; }' 2>/dev/null)
    sleep 3
  done
}

wc_agent_installed() {
  [ -f "$WC_AGENT_PLIST" ]
}

wc_agent_install() {
  local runner="$1" uid tmp
  if [ -z "$runner" ] || [ ! -x "$runner" ]; then
    return 1
  fi
  mkdir -p "$(dirname "$WC_AGENT_PLIST")" 2>/dev/null || return 1
  wc_ensure_state_dir || return 1
  tmp="${WC_AGENT_PLIST}.tmp.$$"
  cat > "$tmp" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${WC_AGENT_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${runner}</string>
    <string>--watch</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>${WC_STATE_DIR}/watch-agent.log</string>
  <key>StandardErrorPath</key>
  <string>${WC_STATE_DIR}/watch-agent.log</string>
</dict>
</plist>
EOF
  mv "$tmp" "$WC_AGENT_PLIST" || { rm -f "$tmp"; return 1; }
  uid="$(id -u)"
  launchctl bootout "gui/${uid}/${WC_AGENT_LABEL}" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/${uid}" "$WC_AGENT_PLIST" >/dev/null 2>&1 || launchctl load -w "$WC_AGENT_PLIST" >/dev/null 2>&1 || return 1
  return 0
}

wc_agent_uninstall() {
  local uid
  uid="$(id -u)"
  launchctl bootout "gui/${uid}/${WC_AGENT_LABEL}" >/dev/null 2>&1 || launchctl unload -w "$WC_AGENT_PLIST" >/dev/null 2>&1 || true
  rm -f "$WC_AGENT_PLIST"
  return 0
}
