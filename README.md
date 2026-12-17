# Pixel Watch かんたん接続

Google Pixel Watch と Mac を、ポート番号を調べず、**不要な時は一切動かさず（常駐ゼロ）**、必要な時だけワンクリックでつなぐためのツールです。

Pixel Watch の充電器は充電専用で、USBケーブルではパソコンとつながりません。
データ接続は Wi-Fi デバッグ（adb）を使うしかありませんが、接続ポートが毎回変わるのが面倒でした。
このツールは、今のポートを自動で探して（mDNS / Bonjour）接続します。

## v5.2 の最適化（常駐ゼロ・堅牢性強化）

- **ワンクリック即接続（`watch-connect-quick.command`）**: ダブルクリックするとメニューや OK ダイアログを出さずに自動接続し、通知バナーを出して**即プロセス終了**します（普段は裏で何も動きません）
- **切断時に不要な `adb` サーバも自動停止**: 時計を切断した時、他に USB スマホ等が接続されていなければ `adb` サーバ自体も停止し、アイドル時の負荷を完全にゼロにします
- **プロセス管理と排他制御の強化**: `fork` + `setpgrp` ウォッチドッグによる確実なタイムアウト回収、二重起動防止ロック（古い PID 自動回収つき）、アトミック保存、状態フォルダ権限保護（`700`）、ログ肥大化防止を実装
- **診断・検証の精度向上**: `watch_info` のプレフィックス付き厳密パース、0 バイト APK 拒否、括弧エスケープ解除、`offline` ゴースト接続の自動掃除に対応
- **iCloud Desktop 対応ビルド＆69 件の自動テスト**: `build-app.sh` は `/tmp` ステージング上で署名・起動自己検証してから `dist/` へ配置します
- **オプションの自動見守り（必要な人だけ ON）**: 常駐させたい場合のみ `--install-agent` または GUI メニューから ON/OFF できます（未ペアリング・許可待ち通知つき）

## ファイル構成

- `watch-connect-quick.command` — **ワンクリック即接続ランチャー（おすすめ・常駐ゼロ）**
- `watch-connect-gui.command` / `watch-connect-gui.sh` — GUIメニュー版（APK インストール・切断・ペアリング用）
- `watch-connect.command` / `watch-connect.sh` — ターミナル（文字画面）版
- `watch-connect-core.sh` — CLI / GUI 共通エンジン
- `build-app.sh` — `dist/PixelWatchConnect.app` を生成するビルドスクリプト
- `test-watch-connect.sh` — モック `adb` による自動テスト

## 使い方（おすすめ：常駐ゼロのワンクリック即接続）

1. 時計の「ワイヤレスデバッグ」を ON にする
   （時計の設定 → システム → 開発者向けオプション → ワイヤレスデバッグ）
2. `watch-connect-quick.command` をダブルクリック
   → メニューなしで自動接続し、通知を出してすぐ終了します（ペアリング切れの時だけ 6 桁コード入力へ進みます）

APK のインストールや切断を行いたい時は `watch-connect-gui.command`（または `dist/PixelWatchConnect.app`）を開いてください。

## 使い方（ターミナル版）

```sh
./watch-connect.sh --auto                     # 自動接続だけ（IP:ポート不要）
./watch-connect.sh app.apk                    # 自動接続 + APKを入れる
./watch-connect.sh 192.168.1.5:37123          # 手動指定で接続
./watch-connect.sh 192.168.1.5:37123 app.apk  # 手動接続 + APKを入れる
./watch-connect.sh --uninstall-agent          # 常駐見守りをOFF（常駐ゼロにする）
```

探索ログは `~/Library/Application Support/PixelWatchConnect/last-run.log` に保存されます。

## 必要なもの

- Mac（macOS 11以降）
- adb（Android Studio か [SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) に含まれます。スクリプトと同じフォルダに `adb` を置いても使えます）
- Pixel Watch（Wear OS）と、時計とMacがつながる同じWi-Fi

## 屋外で使う時

- フリーWi-Fiでは基本つながりません（端末同士の通信が遮断されていることが多いため）
- スマホのテザリングに、Macと時計の両方をつなげば使えます

## 安全のための設計

- 接続先が「時計」であることを端末種別で確認してから使います（スマホに誤って接続・インストールしない）
- APKを入れる前に、対象の時計・ファイル名・大きさの確認画面を出します
- 入力値（IPアドレスとポート、6桁のペアリングコード）は範囲まで検証してから使います
- すべての通信にタイムアウトがあります（固まりません）
- 切断は時計だけを対象にし、他の機器がつながっている時は `adb` サーバを止めません

## ライセンス

MIT License
