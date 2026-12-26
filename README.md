# Rich Menu Bar Items

macOS のメニューバーに時計、バッテリー、音量、CPU、GPU、メモリ、ディスク、ネットワークの情報を表示します。内蔵画面と外部ディスプレイで表示形式を変えられます。

![メニューバーの表示例](widget-preview.png)

## ビルドと起動

ソースから手元の Mac 用にビルドします。ビルド済みアプリの配布はありません。

- macOS 15 以降をターゲットにしています。動作確認環境は Apple Silicon、macOS 27.3、Swift 6.4.4 です。
- macOS 15 以降の SDK と Swift 6 系のコンパイラを含む Xcode または Command Line Tools が必要です。未導入ならターミナルで `xcode-select --install` を実行してください。

このリポジトリを clone するか、GitHub の **Code → Download ZIP** から取得して展開します。ターミナルで Makefile のあるディレクトリに移動し、次を実行します。

```sh
make
open "Rich Menu Bar Items.app"
```

`make run` でもビルドと起動ができます。ビルド時にローカル用のアドホック署名を付けます。外部パッケージや Apple Developer アカウントは不要です。

## 設定と更新

- メニューバーの項目を右クリックすると設定が開きます。左側のスイッチで表示項目を選び、ドラッグで並べ替えます。
- ログイン時に起動する場合は、先にアプリを終了し、使い続ける場所（例として「アプリケーション」）へ移動してから開きます。**共通設定 → ログイン時に起動** をオンにし、承認が必要な場合は画面の案内に従ってください。
- 更新時は起動中のアプリを終了し、最新のソースで `make -B` を実行します。移動した場合は同じ場所のアプリを置き換え、再起動してください。再ビルド後は権限とログイン項目の状態を確認してください。

## 権限とデータ

- 周辺の Wi-Fi 名の表示には位置情報、ペアリング済み機器の接続操作には Bluetooth の許可を使います。Bluetooth の電源操作や SMC センサー値の取得には非公開のインターフェースを使うため、機種や OS によって利用できない場合があります。
- バッテリー履歴は `pmset` のログを取り込み、`~/Library/Application Support/Rich Menu Bar Items/BatteryHistory.json` に保存します。
- Codex は初期状態でオフです。有効にすると ChatGPT.app、Codex.app、/opt/homebrew/bin、/usr/local/bin の順に Codex CLI を探し、サインイン済みの CLI 経由で利用枠を取得します。通常は約5分ごとに通信します。

## 開発

`Sources/` に Swift コード、`Resources/` に日本語と英語のリソースがあります。`make test` は `Tests/main.swift` をアプリのエントリーポイントと差し替えてコンパイルし、チェックを実行します。テスト実行ファイルとモジュールキャッシュは `.build/` に生成されます。

## ライセンス

[MIT License](LICENSE)
