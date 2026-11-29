#!/bin/bash
# ビルドしたアプリを ~/Applications に置き、ログイン時に起動する LaunchAgent として登録する。
# 何度実行しても同じ状態になる（入れ直しになる）。
# 文字列の中の変数は常に ${VAR} と書く。/bin/bash（3.2）は、$VAR の直後の全角文字を変数名の一部として読むため。
set -euo pipefail
cd "$(dirname "$0")/.."

# 名前と Bundle ID は Info.plist を正とする。LaunchAgent のラベルには Bundle ID を使う。
PLIST=Resources/Info.plist
APP_NAME=$(plutil -extract CFBundleExecutable raw -o - "${PLIST}")
LABEL=$(plutil -extract CFBundleIdentifier raw -o - "${PLIST}")
APP_DIR="${HOME}/Applications"
APP="${APP_DIR}/${APP_NAME}.app"
AGENT="${HOME}/Library/LaunchAgents/${LABEL}.plist"
# gui/<uid>: ログイン中の GUI セッションのドメイン。LaunchAgent はここに読み込む。
DOMAIN="gui/$(id -u)"

scripts/build.sh

# 読み込み済みなら外す（実行中なら止まる）。bootout は止め終わる前に戻ることがあるので、消えるまで待つ。
if launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
  launchctl bootout "${DOMAIN}/${LABEL}"
  for _ in $(seq 1 50); do
    launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || break
    sleep 0.1
  done
fi
# open で起動したものが残っていると、タップが 2 つになり、単押しのたびにキーが 2 回送られる。
pkill -x "${APP_NAME}" || true

# ditto は、署名を含むバンドルの中身と属性をそのまま写す。
mkdir -p "${APP_DIR}" "$(dirname "${AGENT}")"
rm -rf "${APP}"
ditto "build/${APP_NAME}.app" "${APP}"

# ProgramArguments は .app の中のバイナリを直接指定する。launchd から起動したプロセスは責任元がアプリ自身になるので、
# open で起動したときと同じく、権限はアプリに付く。
# RunAtLoad: 読み込んだとき（ログイン時と bootstrap のとき）に起動する。
# KeepAlive = { SuccessfulExit = false }: 0 以外の終了コードかシグナルで終わったときだけ起こし直す。
# メニューの「終了」は終了コード 0 なので、起こし直されない。単純な true だと「終了」しても再起動される。
cat >"${AGENT}" <<PLIST_END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>${LABEL}</string>
	<key>ProgramArguments</key>
	<array>
		<string>${APP}/Contents/MacOS/${APP_NAME}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
</dict>
</plist>
PLIST_END
plutil -lint "${AGENT}" >/dev/null

launchctl bootstrap "${DOMAIN}" "${AGENT}"
echo "インストール完了: ${APP}"
echo "LaunchAgent: ${AGENT}"
