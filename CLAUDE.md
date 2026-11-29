# cmd-eikana-lite

左⌘の単押しで英数、右⌘の単押しでかなに切り替える、macOS のメニューバー常駐アプリ。Karabiner-Elements をこの 1 機能のためだけに使うのをやめ、全部読める小さなアプリに置き換えるのが目的。

## 守ること
- **機能を足さない。** 外部依存・ネットワーク通信・ファイル書き込み・設定画面を持たないこと自体が目的。
- **操作感を変えない。** 左右⌘の単押しの判定条件（下記）は Karabiner の `to_if_alone` に合わせている。
- **元の⌘のイベントは変更もブロックもしない。** タップは `.listenOnly` で作り、切り替えは別のキーイベントを送って行う。
- 進め方は `docs/plan.md` の PR 計画に従い、PR ごとに人間のレビューとマージを待つ。作業の記録は、実際に起きたことだけを書き、PR6 のあとに `docs/devlog.md` としてまとめてコミットする（それまでは gitignore した `docs/devlog-draft.md` に書く）。

## 仕様
- 「単独」の条件: ⌘を押した時点で他の修飾キー（Shift / Control / Option / fn / 反対側の⌘）が押されていない。離すまでにキー入力・マウスクリック・スクロールがない。押していた時間が 1.0 秒以内。Caps Lock は判定から除外する。
- メニューは「状態表示」「権限設定を開く」「終了」のみ。対象は macOS 13 以降、手元のアーキテクチャのみ。

## 技術上の決定（理由は docs/plan.md と devlog）
- `CGEvent.tapCreate` は `.cghidEventTap` ＋ `.listenOnly`。状態は `refcon` 経由でクラスのインスタンスに持たせ、グローバルな可変変数は使わない。`.tapDisabledByTimeout` / `.tapDisabledByUserInput` を受けたら再有効化する。
- 左右の判定: keyCode 55（`kVK_Command`）/ 54（`kVK_RightCommand`）。押下と解放はデバイス依存フラグ 0x08 / 0x10 で判断し、どちらも立っていなければ `.maskCommand` にフォールバックする。経過時間は `systemUptime` で測る。
- 切り替えは `TISSelectInputSource` を使わず、keyCode 102（`kVK_JIS_Eisu`）/ 104（`kVK_JIS_Kana`）を合成して送る。`eventSourceUserData` で自分が送ったイベントを見分ける。post は `DispatchQueue.main.async` で行う。
- 権限の状態は、入力監視を `CGPreflightListenEventAccess`、アクセシビリティを `AXIsProcessTrusted()` で確かめる。`CGPreflightPostEventAccess` は、プロセスの起動後に付いた権限を反映しない。
- ログは判定結果だけを `.debug` で出す。⌘以外のキーコードはログに出さない。
- `swiftc` は `-swift-version 5` でビルドする。全処理をメインスレッドで行う。

## 落とし穴
- ad-hoc 署名は再ビルドで権限が外れる。自己署名証明書 `cmd-eikana-lite Dev` で署名する。`security find-identity` に `-v` を付けると自己署名証明書が見えない。
- 起動は `open` か launchd 経由で。バイナリを直接実行すると、権限がターミナルに付く。
- バイナリ名と最低 OS は `Info.plist` を正とし、`build.sh` はそこから読む。`CFBundleExecutable` とバイナリ名が食い違うと、起動しても何も動かない。
- LaunchAgent の `KeepAlive` は `{ SuccessfulExit = false }`。単純な `true` だと「終了」しても再起動される。
- セキュア入力が有効な間は、タップにキーが届かない可能性がある（仕様上の制限）。
- シェルスクリプトの文字列の中の変数は、常に `${VAR}` と書く。`/bin/bash`（3.2）は、`$VAR` の直後の全角文字を変数名の一部として読む。
