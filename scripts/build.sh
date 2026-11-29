#!/bin/bash
# build/<アプリ名>.app を組み立て、署名して検証する。
# 文字列の中の変数は常に ${VAR} と書く。/bin/bash（3.2）は、$VAR の直後の全角文字を変数名の一部として読むため。
set -euo pipefail
cd "$(dirname "$0")/.."

# バイナリ名と最低 OS は Info.plist を正とし、ここで読み出す。
# CFBundleExecutable と実際のバイナリ名が食い違うと、起動しても何も動かないため、二重に書かない。
PLIST=Resources/Info.plist
APP_NAME=$(plutil -extract CFBundleExecutable raw -o - "${PLIST}")
MIN_OS=$(plutil -extract LSMinimumSystemVersion raw -o - "${PLIST}")
APP="build/${APP_NAME}.app"
IDENTITY="cmd-eikana-lite Dev"

# .app バンドルの最小構成:
#   Contents/Info.plist          アプリのメタデータ
#   Contents/MacOS/<実行ファイル> CFBundleExecutable の名前で置く
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS"
cp "${PLIST}" "${APP}/Contents/Info.plist"

# -swift-version 5: Swift 6 モードの厳格な並行性チェックを避ける。このアプリは全処理をメインスレッドで行う。
# -target: 手元のアーキテクチャのみ。
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos${MIN_OS}" \
  -o "${APP}/Contents/MacOS/${APP_NAME}" Sources/main.swift \
  -framework Cocoa

# 署名 ID を選ぶ。TCC（プライバシー権限）は権限を署名に紐づけて記録する。
# ad-hoc 署名はビルドのたびに署名が変わるため、再ビルドすると入力監視・アクセシビリティの権限が外れる。
# -p codesigning: コード署名に使える ID だけを表示する。
# -v（有効なものだけ）は付けない。自己署名証明書は「信頼されていない」扱いなので、-v を付けると表示されない。
# 一覧の各行は `  1) <SHA-1> "<名前>"` の形。名前で指定すると、同じ名前の証明書が複数あるときに
# codesign が ambiguous で失敗するので、最初に見つかった行の SHA-1 で指定する。
identities=$(security find-identity -p codesigning)
sign_id=$(awk -v name="\"${IDENTITY}\"" 'index($0, name) { print $2; exit }' <<<"${identities}")
if [[ -z "${sign_id}" ]]; then
  echo "警告: 証明書「${IDENTITY}」が見つからないため、ad-hoc 署名にする。" >&2
  echo "      再ビルドのたびに、入力監視とアクセシビリティの権限を付け直す必要がある。" >&2
  sign_id=-
fi

# .app を指定すると、バンドル全体（実行ファイルと Info.plist）がまとめて署名される。
codesign --force --sign "${sign_id}" "${APP}"
codesign --verify --strict --verbose=2 "${APP}"

if [[ "${sign_id}" == "-" ]]; then
  echo "ビルド完了: ${APP}（ad-hoc 署名）"
else
  echo "ビルド完了: ${APP}（署名: ${IDENTITY}、${sign_id}）"
fi
echo "起動は open \"${APP}\" で行う。バイナリを直接実行すると、権限がターミナルに付いてしまう。"
