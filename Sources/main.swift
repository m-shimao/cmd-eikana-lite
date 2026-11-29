// cmd-eikana-lite
// 左⌘の単押しで英数、右⌘の単押しでかなに切り替える、メニューバー常駐アプリ。
// 外部依存・ネットワーク通信・ファイル書き込み・設定画面を持たない。

import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    // NSStatusItem はメニューバー右側のアイコンと、そのメニュー。
    // 参照を持ち続けないと解放され、アイコンが消える。
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SF Symbols の "command"（⌘の形）。template にすると、メニューバーの明暗に合わせて色が変わる。
        if let icon = NSImage(systemSymbolName: "command", accessibilityDescription: "cmd-eikana-lite") {
            icon.isTemplate = true
            statusItem.button?.image = icon
        } else {
            // シンボルを読めないとメニューバーに何も出ず、Dock もないので「終了」に届かなくなる。文字で代わりを出す。
            statusItem.button?.title = "⌘"
        }

        let menu = NSMenu()
        // terminate は終了コード 0 で終わる。LaunchAgent の KeepAlive = { SuccessfulExit = false } は、
        // 0 以外の終了コードかシグナル（クラッシュや kill）で終わったときだけ再起動するので、
        // 「終了」を選べば launchd に起こし直されない。
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }
}

// main.swift では、トップレベルのコードがそのままエントリポイントになる（@main は不要）。
let app = NSApplication.shared
// NSApplication.delegate は weak 参照なので、ここで強参照を持っておく。持たないと即座に解放され、何も起きない。
let delegate = AppDelegate()
app.delegate = delegate
// メインの run loop を回す。イベントの受け取りもタイマーも、すべてこのループの上で動く。戻ってこない。
app.run()
