# 実装計画（PR 計画）

2026-11-28 に承認。計画を変えるときは、理由を添えて相談し、このファイルも更新する。

## 前提
- `main` には初期コミット（`.gitignore` と短い README）だけを入れ、以降の変更はすべて PR で行う。
- PR はそれぞれ `main` から切り、前の PR がマージされてから次に着手する。ブランチ名は `pr<番号>-<内容>`。
- PR は Draft で作る。ready for review にするのもマージするのも人間。
- 各 PR は、コミット前にセルフレビューを行う。
- 作業の記録（`docs/devlog.md`）は各 PR に含めず、PR6 のあとにまとめて 1 つの PR で入れる。
- `swiftc` は `-swift-version 5` でビルドする。Swift 6 モードにすると、C コールバックと `refcon` の受け渡しに並行性のチェックがかかり、本筋と関係のないアノテーションが増えるため。代わりに、タップのコールバックもタイマーも、すべてメインの run loop で動かす。
- ログは判定結果だけを `.debug` レベルで出す（`log stream --level debug` のときだけ見える）。⌘以外のキーコードはログに出さない。
- LICENSE は MIT（PR6）。

## PR1: 雛形、ビルドと署名のスクリプト、メニューバーの「終了」
- 目的: `.app` を組み立てて署名し、`open` で起動するとメニューバーにだけ出る状態にする。
- ファイル: `Sources/main.swift`、`Resources/Info.plist`、`scripts/build.sh`、`CLAUDE.md`、`docs/plan.md`
- 完了条件: `scripts/build.sh` が通り、`codesign --verify --strict` が成功する。証明書がなければ ad-hoc 署名にフォールバックし、警告を出す。
- 人間の確認: 自己署名証明書 `cmd-eikana-lite Dev` を作る。`open build/cmd-eikana-lite.app` で起動し、Dock に出ないこと、メニューの「終了」で終わることを確かめる。`codesign -dvv` で署名者を見る（`Authority=` の行は `-dvv` 以上でないと出ない）。
- 新しい概念:
  - `.app` バンドル: `Contents/MacOS/<実行ファイル>` と `Contents/Info.plist` を決まった配置で持つディレクトリ。Finder や `open` はこれを 1 つのアプリとして扱う。
  - Info.plist: アプリのメタデータ。`CFBundleExecutable` が実際のバイナリ名と食い違うと、起動しても何も動かない。
  - `LSUIElement`: true にすると、Dock とアプリ切替に出ず、メニューバーにだけ常駐する。
  - コード署名: TCC は権限を署名の designated requirement に紐づける。ad-hoc 署名だとビルドのたびにこれが変わり、権限が外れる。
  - `security find-identity -p codesigning`: 自己署名証明書は「信頼されていない」ので、`-v` を付けると表示されない。
  - `open` での起動: バイナリを直接実行すると、権限の付与先がターミナルになる。
- 依存: なし

## PR2: 権限の確認と要求、状態の表示
- 目的: 入力監視とアクセシビリティの権限を確認・要求し、メニューに状態を出す。数秒おきのタイマーで確認し直す。
- ファイル: `Sources/main.swift`
- 完了条件: ビルドが通る。権限がなければメニューに「未許可」と出て、「権限設定を開く」でシステム設定の該当ページが開く。
- 人間の確認: 初回のダイアログ、権限を付けたあとの表示の更新、再ビルド後も権限が残ること（「手動テスト項目」の 9 番目の前半）。
- 新しい概念:
  - TCC: プライバシー権限を管理する仕組み。権限はアプリの署名と結びつけて記録される。
  - 入力監視（ListenEvent）とアクセシビリティ（PostEvent）: 前者はキー入力を読むのに、後者は合成したイベントを送るのに必要。
  - `CGPreflight…Access` / `CGRequest…Access`: 前者は状態を返すだけ、後者は初回だけダイアログを出す。
    - 実装で分かったこと: `CGPreflightPostEventAccess` は、プロセスの起動後に付いた権限を反映しない。アクセシビリティの状態は `AXIsProcessTrusted()` で確かめる（devlog）。
  - `x-apple.systempreferences:` の URL: システム設定の特定のページを開く。
- 依存: PR1

## PR3: イベントタップと単押しの判定（ログ出力のみ）
- 目的: 判定ロジックを実装し、結果をログに出す。キーはまだ送らない。
- ファイル: `Sources/main.swift`
- 完了条件: ビルドが通る。入力監視が許可されるとタップが作られ、単押しのたびにログに出る（`.listenOnly` のタップに要るのは入力監視だけ）。
- 人間の確認: Karabiner-Elements を止めてから、`/usr/bin/log stream --level debug --predicate 'subsystem == "io.github.m-shimao.cmd-eikana-lite"'` を見ながら、「手動テスト項目」の 2〜8 項目目（⌘+C/V/Tab/Space、⌘+クリック/スクロール、同時押し、1 秒超、Caps Lock、内蔵・外付け、スリープ復帰）を試す。
  - Karabiner はキーボードを占有して作り直したイベントを流すので、動いたままだと Karabiner の出力を判定することになる（devlog）。zsh では `log` が組み込みコマンドなので、`/usr/bin/log` と書く。
- 新しい概念:
  - CGEventTap: OS の入力イベントの流れに差し込むフック。
  - `.cghidEventTap`: ウィンドウサーバに渡る前の HID の段で見る位置。⌘+Tab の Tab のように、システムが先に消費するキーも見えるようにするため。
  - `.listenOnly`: 見るだけで書き換えない。コールバックが詰まっても入力は止まらない。
  - run loop / `CFRunLoopSource`: タップはソースとしてメインの run loop に登録しないと、コールバックが呼ばれない。
  - `refcon` / `Unmanaged`: C のコールバックに `self` のポインタを渡す。`passUnretained` は参照カウントを増やさない。インスタンスはアプリが終わるまで生きているので問題ない。
  - `tapDisabledByTimeout`: コールバックが遅いと OS がタップを止め、そのことがイベントとして届く。受けたら有効にし直す。
  - `flagsChanged`: 修飾キーには keyDown / keyUp がなく、このイベントだけが来る。
  - キーコード 55 / 54（Carbon の `Events.h`）、デバイス依存フラグ 0x08 / 0x10（IOKit の `IOLLEvent.h`）。
  - `systemUptime`: スリープ中は止まり、時計の変更で戻らない単調な時刻。
  - Unified Logging（`Logger`）: OS のログに出す。アプリ自身はファイルを書かない。
- 依存: PR2

## PR4: 英数とかなの送信
- 目的: 単押しと判定したら、keyCode 102 / 104 の keyDown と keyUp を合成して送る。
- ファイル: `Sources/main.swift`
- 完了条件: ビルドが通り、単押しで入力ソースが切り替わる。
- 人間の確認: Karabiner の該当ルールを無効にして、「手動テスト項目」の 1〜7 項目目を実際の切り替えで確かめる。連打しても状態がずれないこと。
- 新しい概念:
  - `CGEventSource(stateID: .hidSystemState)`: 実際のキーボードと同じ段から来たイベントとして扱わせる。
  - `CGEvent.post(tap: .cghidEventTap)`: HID の段に流し込む。
  - `eventSourceUserData`: イベントに付けられる任意の 64bit 値。自分が送ったイベントを見分けるのに使う。
  - `kVK_JIS_Eisu` = 102、`kVK_JIS_Kana` = 104（Carbon の `Events.h`）。
  - `TISSelectInputSource` を使わない理由: キーを送れば、実際のキーボードで「英数」「かな」を押したときと同じ経路で切り替わるため。
  - `DispatchQueue.main.async` で送る理由: コールバックの中で送らず、すぐに返すため。
- 依存: PR3

## PR5: LaunchAgent とインストール・アンインストール
- ファイル: `scripts/install.sh`、`scripts/uninstall.sh`
- 完了条件: shellcheck が通る。install と uninstall を 2 回ずつ続けて実行しても壊れない（冪等）。
- 人間の確認: 「終了」で終わり、再起動されないこと。ログアウト・ログインで自動起動すること。再インストール後も権限が残ること。uninstall できれいに消えること。
- 新しい概念:
  - launchd: プロセスの起動と管理を担う。
  - LaunchAgent と LaunchDaemon: 前者はログイン中のユーザー権限で動き、`~/Library/LaunchAgents` に置く。後者は root。今回は前者。
  - `gui/<uid>` ドメイン: ログイン中の GUI セッション。`bootstrap` で読み込み、`bootout` で外す。
  - `RunAtLoad`: 読み込み時に起動する。
  - `KeepAlive = { SuccessfulExit = false }`: 異常終了したときだけ再起動する。
  - `ProgramArguments` は `.app` の中のバイナリを直接指定する。launchd から起動したプロセスは責任元がアプリ自身になるので、ターミナルに権限が付く問題は起きない（実機で確認: launchd から起動したアプリが要求すると、TCC の記録はアプリの Bundle ID で作られた）。
  - `tccutil reset <サービス> <Bundle ID>`: アンインストール後に残る権限の記録を消す。
- 依存: PR4

## PR6: README の仕上げ、LICENSE、テスト結果の記録
- ファイル: `README.md`、`LICENSE`
- 内容: README（何をするか、なぜ作ったか、導入手順と証明書の作り方、制限事項、アンインストール）。MIT の LICENSE。「手動テスト項目」の結果（パスワード入力欄での挙動を含む）。
- 依存: PR5

## その後
- Zenn の記事（`zenn-content`）の計画は、PR6 のあとに別に提示する。

## 手動テスト項目
1. 左⌘単押し → 英数、右⌘単押し → かな（連打しても状態がずれない）
2. ⌘+C / ⌘+V / ⌘+Tab / ⌘+Space で切り替わらない
3. ⌘+クリック、⌘+スクロールで切り替わらない
4. Shift+⌘ などの同時押しで切り替わらない
5. ⌘を 1 秒以上押し続けて離したときは切り替わらない
6. Caps Lock がオンでも正常に動く
7. 内蔵キーボードと外付けキーボードの両方で動く
8. スリープからの復帰後も動く
9. 再ビルド・再インストール後も、権限が維持される（自己署名証明書の効果）
10. メニューの「終了」で終了し、再起動されない。ログアウト→ログインで自動起動する
11. パスワード入力欄での挙動を確認し、記録する
