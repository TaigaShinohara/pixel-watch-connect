#!/bin/bash
# ============================================================
# Pixel Watch かんたん接続 自動テストスイート (v5.2 / bash 3.2 互換)
# 実機・ネットワークに依存せずモック adb で主要ロジック・堅牢性を検証します
# ============================================================

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PASS=0
FAIL=0

ok() {
  PASS=$((PASS + 1))
  printf '  [PASS] %s\n' "$1"
}

ng() {
  FAIL=$((FAIL + 1))
  printf '  [FAIL] %s\n' "$1" >&2
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    ok "$name"
  else
    ng "$name (expected='$expected', actual='$actual')"
  fi
}

echo "=== 1. 構文チェック (bash -n) & bash 3.2 互換チェック ==="
SCRIPTS="watch-connect-core.sh watch-connect.sh watch-connect-gui.sh watch-connect.command watch-connect-gui.command watch-connect-quick.command build-app.sh"
for f in $SCRIPTS; do
  if bash -n "$SCRIPT_DIR/$f"; then
    ok "syntax: $f"
  else
    ng "syntax: $f"
  fi
  if grep -Eq 'declare[[:space:]]+-A|mapfile|readarray|\|\&' "$SCRIPT_DIR/$f"; then
    ng "bash3.2-compat: $f contains bash4+ syntax"
  else
    ok "bash3.2-compat: $f"
  fi
done

echo "=== 2. 共通コア単体テスト ==="
# shellcheck source=watch-connect-core.sh
. "$SCRIPT_DIR/watch-connect-core.sh"

# valid_endpoint
for ep in "192.168.1.5:37123" "0.0.0.0:1" "255.255.255.255:65535" "10.0.0.8:5555"; do
  valid_endpoint "$ep" && ok "valid_endpoint accept: $ep" || ng "valid_endpoint should accept: $ep"
done
for ep in "" "192.168.1.5" "192.168.1.5:0" "192.168.1.5:65536" "256.1.1.1:5555" "192.168.1:5555" "192.168.1.5.:5555" "192.168..5:5555" "192.168.1.5:12:34" "abc.def.ghi.jkl:5555" "*.*.*.*:5555"; do
  valid_endpoint "$ep" && ng "valid_endpoint should reject: $ep" || ok "valid_endpoint reject: ${ep:-<empty>}"
done

# valid_code
for c in "000000" "123456" "999999"; do
  valid_code "$c" && ok "valid_code accept: $c" || ng "valid_code should accept: $c"
done
for c in "" "12345" "1234567" "12345a" " 12345"; do
  valid_code "$c" && ng "valid_code should reject: $c" || ok "valid_code reject: ${c:-<empty>}"
done

# clean_path（引用符・空白・括弧エスケープ）
assert_eq "clean_path quotes" "/tmp/my app.apk" "$(clean_path '  "/tmp/my app.apk"  ')"
assert_eq "clean_path escaped space" "/tmp/my app.apk" "$(clean_path '/tmp/my\ app.apk')"
assert_eq "clean_path escaped parens" "/tmp/app (1).apk" "$(clean_path '/tmp/app\ \(1\).apk')"

# run_timeout: SIGALRMを無視するプロセスでも確実に終了(124)させること
run_timeout 1 perl -e '$SIG{ALRM}="IGNORE"; sleep 10;'
assert_eq "run_timeout kills SIGALRM-ignoring process" "124" "$?"

# run_timeout_match: 即座にマッチ行を返して終了すること
match_out="$(run_timeout_match 3 'target_line' perl -e '$|=1; print "noise\n"; print "target_line_123\n"; sleep 10;')"
assert_eq "run_timeout_match early exit" "target_line_123" "$match_out"

echo "=== 3. ファイル検証・排他ロック・同フォルダ adb 検出テスト ==="
TMP_TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST_DIR"' EXIT

# 0バイトAPK拒否 & 非空APK許可
: > "$TMP_TEST_DIR/empty.apk"
printf 'PK\003\004dummy' > "$TMP_TEST_DIR/valid.apk"
validate_apk_file "$TMP_TEST_DIR/empty.apk" >/dev/null 2>&1 && ng "validate_apk_file should reject 0-byte apk" || ok "validate_apk_file rejects 0-byte apk"
validate_apk_file "$TMP_TEST_DIR/valid.apk" >/dev/null 2>&1 && ok "validate_apk_file accepts non-empty apk" || ng "validate_apk_file should accept valid apk"

# 死んだPIDの古いロックを自動回収してロック取得できること
WC_STATE_DIR="$TMP_TEST_DIR/lockstate"
WC_LOCK_DIR="$WC_STATE_DIR/connect.lock"
mkdir -p "$WC_LOCK_DIR"
printf '999999\n' > "$WC_LOCK_DIR/pid"
if wc_lock_acquire; then
  ok "wc_lock_acquire recovers stale lock"
  wc_lock_release
  [ ! -d "$WC_LOCK_DIR" ] && ok "wc_lock_release cleans lock dir" || ng "wc_lock_release failed"
else
  ng "wc_lock_acquire failed to recover stale lock"
fi

# 同フォルダ adb 優先検出
cat > "$TMP_TEST_DIR/adb" <<'MOCK'
#!/bin/bash
exit 0
MOCK
chmod +x "$TMP_TEST_DIR/adb"
found="$(find_adb "$TMP_TEST_DIR")"
assert_eq "find_adb prefers local script dir" "$TMP_TEST_DIR/adb" "$found"

echo "=== 4. モック adb を使った統合テスト ==="
MOCK_ADB="$TMP_TEST_DIR/mock-adb"
DISCONNECT_LOG="$TMP_TEST_DIR/disconnect.log"
KILL_LOG="$TMP_TEST_DIR/kill.log"
cat > "$MOCK_ADB" <<'MOCK'
#!/bin/bash
mode="${MOCK_ADB_MODE:-connected_watch}"
if [ "${1:-}" = "-s" ]; then
  serial="$2"
  shift 2
fi
cmd="${1:-}"
case "$cmd" in
  start-server)
    exit 0 ;;
  kill-server)
    [ -n "${MOCK_KILL_LOG:-}" ] && printf 'killed\n' >> "$MOCK_KILL_LOG"
    exit 0 ;;
  devices)
    echo "List of devices attached"
    case "$mode" in
      connected_watch)
        echo "192.168.1.50:37123	device" ;;
      offline_ghost)
        echo "192.168.1.50:37123	offline" ;;
      phone_only)
        echo "192.168.1.60:37123	device" ;;
      unauthorized)
        echo "192.168.1.50:37123	unauthorized" ;;
      noads)
        ;;
    esac ;;
  mdns)
    echo "List of discovered mdns services" ;;
  shell)
    shift
    case "$*" in
      *ro.build.characteristics*)
        if [ "$mode" = "phone_only" ]; then
          echo "default"
          echo "Pixel 9"
        else
          echo "nosdcard,watch"
          echo "Pixel Watch 3"
        fi ;;
      *WC_MODEL=*)
        echo "WC_MODEL=Pixel Watch 3"
        echo "WC_OS=14"
        echo "  level: 85" ;;
      *ro.serialno*)
        echo "WATCH123456" ;;
    esac ;;
  disconnect)
    [ -n "${MOCK_DISCONNECT_LOG:-}" ] && printf '%s\n' "${2:-}" >> "$MOCK_DISCONNECT_LOG"
    exit 0 ;;
esac
MOCK
chmod +x "$MOCK_ADB"

STATE_DIR="$TMP_TEST_DIR/state"

# offline 自動掃除テスト
ADB="$MOCK_ADB" MOCK_ADB_MODE=offline_ghost MOCK_DISCONNECT_LOG="$DISCONNECT_LOG" WC_STATE_DIR="$STATE_DIR" WC_LOG="$STATE_DIR/last-run.log" wc_cleanup_offline ""
assert_eq "wc_cleanup_offline disconnects stale wifi device" "192.168.1.50:37123" "$(cat "$DISCONNECT_LOG" 2>/dev/null || true)"

# watch_summary_line（プレフィックス付き厳密パース）
summary="$(ADB="$MOCK_ADB" MOCK_ADB_MODE=connected_watch watch_summary_line "192.168.1.50:37123")"
assert_eq "watch_summary_line" "Pixel Watch 3（バッテリー 85%）" "$summary"

# CLI --version & 未知オプション即拒否
ver_out="$("$SCRIPT_DIR/watch-connect.sh" --version)"
assert_eq "CLI --version" "Pixel Watch かんたん接続 v$VERSION" "$ver_out"
WC_ADB="$MOCK_ADB" "$SCRIPT_DIR/watch-connect.sh" --unknown-flag >/dev/null 2>&1
assert_eq "CLI rejects unknown option immediately (exit 2)" "2" "$?"

# CLI --auto (時計接続済み)
cli_ok="$(MOCK_ADB_MODE=connected_watch WC_ADB="$MOCK_ADB" WC_STATE_DIR="$STATE_DIR" WC_NO_DNSSD=1 WC_WAIT=1 "$SCRIPT_DIR/watch-connect.sh" --auto)"
case "$cli_ok" in
  *"Pixel Watch 3"*85%*) ok "CLI --auto connected watch info" ;;
  *) ng "CLI --auto connected watch info: $cli_ok" ;;
esac

# GUI --auto (時計接続済み)
gui_ok="$(MOCK_ADB_MODE=connected_watch WC_ADB="$MOCK_ADB" WC_STATE_DIR="$STATE_DIR" WC_NO_DNSSD=1 WC_WAIT=1 "$SCRIPT_DIR/watch-connect-gui.sh" --auto)"
case "$gui_ok" in
  *"Pixel Watch 3"*85%*) ok "GUI --auto connected watch info" ;;
  *) ng "GUI --auto connected watch info: $gui_ok" ;;
esac

# CLI --auto (スマホのみ接続: 時計として誤認しないこと)
cli_phone="$(MOCK_ADB_MODE=phone_only WC_ADB="$MOCK_ADB" WC_STATE_DIR="$STATE_DIR" WC_NO_DNSSD=1 WC_WAIT=1 "$SCRIPT_DIR/watch-connect.sh" --auto 2>&1 || true)"
case "$cli_phone" in
  *"時計につながりませんでした"*) ok "CLI --auto rejects non-watch device" ;;
  *) ng "CLI --auto should reject non-watch device: $cli_phone" ;;
esac

# GUI --auto (unauthorized 判定)
gui_unauth="$(MOCK_ADB_MODE=unauthorized WC_ADB="$MOCK_ADB" WC_STATE_DIR="$STATE_DIR" WC_NO_DNSSD=1 WC_WAIT=1 "$SCRIPT_DIR/watch-connect-gui.sh" --auto 2>&1 || true)"
case "$gui_unauth" in
  *"デバッグ許可を待っています"*) ok "GUI --auto detects unauthorized state" ;;
  *) ng "GUI --auto should detect unauthorized: $gui_unauth" ;;
esac

# --agent-status (未インストール状態のテスト用パスで確認)
agent_out="$(WC_AGENT_PLIST="$TMP_TEST_DIR/nonexistent.plist" "$SCRIPT_DIR/watch-connect.sh" --agent-status || true)"
assert_eq "CLI --agent-status OFF" "自動接続の見守り: OFF" "$agent_out"

# 見守りモードの要対応通知 & クールダウン連打防止テスト
ATTN_COUNT=0
ATTN_LAST=""
ui_on_watch_attention() {
  ATTN_COUNT=$((ATTN_COUNT + 1))
  ATTN_LAST="$1"
}
ADB="$MOCK_ADB" MOCK_ADB_MODE=unauthorized WC_STATE_DIR="$STATE_DIR" WC_LOG="$STATE_DIR/last-run.log" WC_NO_DNSSD=1 WC_WATCH_WAIT=1 WC_ATTENTION_COOLDOWN=300 wc_watch_try_once || true
ADB="$MOCK_ADB" MOCK_ADB_MODE=unauthorized WC_STATE_DIR="$STATE_DIR" WC_LOG="$STATE_DIR/last-run.log" WC_NO_DNSSD=1 WC_WATCH_WAIT=1 WC_ATTENTION_COOLDOWN=300 wc_watch_try_once || true
assert_eq "watch attention detects unauth" "unauth" "$ATTN_LAST"
assert_eq "watch attention cooldown prevents spam" "1" "$ATTN_COUNT"

# クリーン切断テスト（他デバイスなし→adb kill-server 実行 / スマホ接続中→実行しない）
: > "$KILL_LOG"
ADB="$MOCK_ADB" MOCK_ADB_MODE=noads MOCK_KILL_LOG="$KILL_LOG" WC_STATE_DIR="$STATE_DIR" WC_LOG="$STATE_DIR/last-run.log" wc_disconnect_clean "192.168.1.50:37123"
assert_eq "wc_disconnect_clean stops idle adb server" "killed" "$(cat "$KILL_LOG" 2>/dev/null || true)"
: > "$KILL_LOG"
ADB="$MOCK_ADB" MOCK_ADB_MODE=phone_only MOCK_KILL_LOG="$KILL_LOG" WC_STATE_DIR="$STATE_DIR" WC_LOG="$STATE_DIR/last-run.log" wc_disconnect_clean "192.168.1.50:37123"
assert_eq "wc_disconnect_clean keeps adb server when phone connected" "" "$(cat "$KILL_LOG" 2>/dev/null || true)"

echo "=== 5. GUI版 関数定義チェック（欠損・再帰防止） ==="
for fn in do_connect do_disconnect do_install do_pair do_manual do_toggle_agent refresh_status status_text; do
  if grep -Eq "^${fn}\(\)" "$SCRIPT_DIR/watch-connect-gui.sh"; then
    ok "GUI function defined: $fn"
  else
    ng "GUI function missing: $fn"
  fi
done
if grep -Eq "^wc_do_pair\(\)" "$SCRIPT_DIR/watch-connect-gui.sh"; then
  ng "GUI should not redefine wc_do_pair (must use core)"
else
  ok "GUI delegates wc_do_pair to core (no recursion bug)"
fi

echo ""
echo "テスト結果: PASS=$PASS / FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
