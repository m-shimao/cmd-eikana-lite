// cmd-eikana-lite
// 左⌘の単押しで英数、右⌘の単押しでかなに切り替える、メニューバー常駐アプリ。
// 外部依存・ネットワーク通信・ファイル書き込み・設定画面を持たない。

import Cocoa

/// 動作に要る 2 つのプライバシー権限（TCC）の状態。
private struct Permissions {
    /// 入力監視（ListenEvent）。イベントタップでキー入力を読むのに要る。
    let listen: Bool
    /// アクセシビリティ（PostEvent）。合成したキーイベントを送るのに要る。
    let post: Bool

    /// どちらも状態を返すだけで、ダイアログは出さない。
    /// アクセシビリティは CGPreflightPostEventAccess ではなく AXIsProcessTrusted で確かめる。
    /// CGPreflightPostEventAccess は、プロセスの起動後に付いた権限を反映せず、再起動するまで false を返し続けるため。
    /// 入力監視は、許可するとシステムがアプリの再起動を促すので、CGPreflightListenEventAccess のままでよい。
    static func current() -> Permissions {
        Permissions(listen: CGPreflightListenEventAccess(), post: AXIsProcessTrusted())
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // NSStatusItem はメニューバー右側のアイコンと、そのメニュー。
    // 参照を持ち続けないと解放され、アイコンが消える。
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    // 状態表示の行。action を持たないので、メニューの自動有効化で押せない（灰色の）項目になる。
    private let listenItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let postItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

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
        menu.addItem(listenItem)
        menu.addItem(postItem)
        menu.addItem(.separator())
        let openSettings = NSMenuItem(title: "権限設定を開く", action: #selector(openPrivacySettings), keyEquivalent: "")
        openSettings.target = self
        menu.addItem(openSettings)
        menu.addItem(.separator())
        // terminate は終了コード 0 で終わる。LaunchAgent の KeepAlive = { SuccessfulExit = false } は、
        // 0 以外の終了コードかシグナル（クラッシュや kill）で終わったときだけ再起動するので、
        // 「終了」を選べば launchd に起こし直されない。
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // 未許可なら要求する（許可済みなら何もしない）。TCC は要求の記録を署名（designated requirement）ごとに持ち、
        // システムのダイアログが出るのは、同じ署名・同じ権限で初回だけ。2 回目以降は何も出ないので、
        // 利用者は「権限設定を開く」から自分で許可する。ad-hoc 署名で再ビルドすると署名が変わり、また出る。
        CGRequestListenEventAccess()
        CGRequestPostEventAccess()
        refreshPermissions()

        // 権限はシステム設定で付け外しされ、アプリには通知が来ないので、数秒おきに確認し直す。
        // .common モードに登録するのは、メニューを開いている間（イベント追跡モード）も表示を更新するため。
        // 繰り返しのタイマーは run loop が保持するので、参照を持たなくてよい。
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
        // 多少ずれてよいので、OS がほかのタイマーとまとめて起こせるよう許容幅を付ける（省電力のため）。
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshPermissions() {
        let current = Permissions.current()
        listenItem.title = "入力監視: " + (current.listen ? "許可済み" : "未許可")
        postItem.title = "アクセシビリティ: " + (current.post ? "許可済み" : "未許可")
    }

    /// システム設定の「プライバシーとセキュリティ」の該当ページを開く。
    /// 入力監視、アクセシビリティの順に見て、最初に未許可のもののページを開く。両方許可済みなら入力監視を開く。
    @objc private func openPrivacySettings() {
        let current = Permissions.current()
        let anchor = current.listen && !current.post ? "Privacy_Accessibility" : "Privacy_ListenEvent"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

// main.swift では、トップレベルのコードがそのままエントリポイントになる（@main は不要）。
let app = NSApplication.shared
// NSApplication.delegate は weak 参照なので、ここで強参照を持っておく。持たないと即座に解放され、何も起きない。
let delegate = AppDelegate()
app.delegate = delegate
// メインの run loop を回す。イベントの受け取りもタイマーも、すべてこのループの上で動く。戻ってこない。
app.run()
