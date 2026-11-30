#!/bin/bash
# install.sh で入れたものを取り除く。LaunchAgent を外し、アプリと plist を消し、権限の記録も消す。
# 何度実行しても同じ状態になる（入っていなければ何もしない）。自己署名証明書は消さない。
# 文字列の中の変数は常に ${VAR} と書く。/bin/bash（3.2）は、$VAR の直後の全角文字を変数名の一部として読むため。
set -euo pipefail
cd "$(dirname "$0")/.."

PLIST=Resources/Info.plist
APP_NAME=$(plutil -extract CFBundleExecutable raw -o - "${PLIST}")
LABEL=$(plutil -extract CFBundleIdentifier raw -o - "${PLIST}")
APP="${HOME}/Applications/${APP_NAME}.app"
AGENT="${HOME}/Library/LaunchAgents/${LABEL}.plist"
DOMAIN="gui/$(id -u)"

if launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
  launchctl bootout "${DOMAIN}/${LABEL}"
  for _ in $(seq 1 50); do
    launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || break
    sleep 0.1
  done
fi
pkill -x "${APP_NAME}" || true

# 入力監視とアクセシビリティの記録を消す。アプリを消すと Bundle ID が引けなくなり tccutil が失敗するので、先に行う。
# 記録がない、またはアプリが見つからないときは失敗するが、取り除く目的には影響しないので続ける。
if [[ -d "${APP}" ]]; then
  for service in ListenEvent PostEvent Accessibility; do
    tccutil reset "${service}" "${LABEL}" >/dev/null 2>&1 || true
  done
fi

rm -f "${AGENT}"
rm -rf "${APP}"
echo "アンインストール完了"
