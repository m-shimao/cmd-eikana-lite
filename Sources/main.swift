// cmd-eikana-lite
// 左⌘の単押しで英数、右⌘の単押しでかなに切り替える、メニューバー常駐アプリ。
// 外部依存・ネットワーク通信・ファイル書き込み・設定画面を持たない。

import Carbon.HIToolbox
import Cocoa
import IOKit.hidsystem
import os

// 判定結果だけを .debug で出す（`log stream --level debug` のときだけ見える）。⌘以外のキーコードは出さない。
// 文字列の補間は既定で <private> に伏せられるので、判定結果には privacy: .public を付ける。
private let logger = Logger(subsystem: "io.github.m-shimao.cmd-eikana-lite", category: "judge")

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

/// 左右どちらの⌘か。
private enum Side {
    case left, right

    /// flagsChanged のキーコードから決める。⌘以外なら nil。
    init?(keyCode: Int64) {
        switch keyCode {
        case Int64(kVK_Command): self = .left
        case Int64(kVK_RightCommand): self = .right
        default: return nil
        }
    }

    var name: String { self == .left ? "左⌘" : "右⌘" }
    /// 単押しで送るキー。左は英数（102）、右はかな（104）。JIS キーボードのキーで、Carbon の Events.h の定数。
    var inputSourceKey: CGKeyCode { CGKeyCode(self == .left ? kVK_JIS_Eisu : kVK_JIS_Kana) }
    var opposite: Side { self == .left ? .right : .left }

    /// デバイス依存フラグ（IOKit の IOLLEvent.h）。CGEventFlags の下位ビットに、左右の⌘のどちらが押されているかが入る。
    var deviceFlag: UInt64 {
        UInt64(self == .left ? NX_DEVICELCMDKEYMASK : NX_DEVICERCMDKEYMASK)
    }

    /// この⌘が押されている状態か。
    /// 左右どちらかのデバイス依存フラグが立っていればそれで判断し、どちらも立っていなければ .maskCommand で判断する。
    /// デバイス依存フラグを付けないキーボードやソフトウェアがありうるので、その場合は左右の区別をあきらめる。
    func isPressed(in flags: CGEventFlags) -> Bool {
        let device = flags.rawValue & (Side.left.deviceFlag | Side.right.deviceFlag)
        return device != 0 ? flags.rawValue & deviceFlag != 0 : flags.contains(.maskCommand)
    }
}

/// 英数・かなのキーイベントを合成して送る。
/// TISSelectInputSource で入力ソースを直接切り替えないのは、バックグラウンドのアプリから切り替えると、
/// メニューバーの表示だけが変わって実際の入力が変わらない不具合があるため。キーを送れば、実際のキーボードと同じ経路で切り替わる。
private enum InputSourceKey {
    /// 自分が送ったイベントの目印。eventSourceUserData（任意の 64bit 値）に入れ、タップで見分ける。値に意味はない。
    static let marker: Int64 = 0x636D_6465_6B6E

    /// .hidSystemState: 実際のキーボードと同じ段から来たイベントとして扱わせる。
    /// このソースから作ったイベントには、userData が eventSourceUserData として付く。
    private static let source: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = marker
        return source
    }()

    /// keyDown と keyUp を HID の段（.cghidEventTap）に流し込む。アクセシビリティの権限がないと、何も起きない。
    static func post(for side: Side) {
        for keyDown in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: side.inputSourceKey, keyDown: keyDown)?.post(tap: .cghidEventTap)
        }
    }
}

/// CGEventTap で入力を見て、左右の⌘の単押しを判定する。
/// 「単独」の条件: 押した時点で他の修飾キー（Shift / Control / Option / fn / 反対側の⌘）が押されていない。
/// 離すまでにキー入力・マウスクリック・スクロールがない。押していた時間が 1.0 秒以内。Caps Lock は判定から除外する。
/// Karabiner-Elements の to_if_alone に合わせている。
private final class CommandTap {
    /// 単押しとみなす、押していた時間の上限（秒）。
    private static let maxHoldDuration: TimeInterval = 1.0
    /// 押した時点で押されていてはいけない修飾キー。Caps Lock（.maskAlphaShift）は含めない。
    private static let otherModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]

    private var tap: CFMachPort?
    /// 単押しの候補として押されている⌘と、押した時刻（systemUptime）。
    private var pending: (side: Side, downAt: TimeInterval)?

    /// タップを作り、メインの run loop に登録する。すでに作っていれば何もしない。
    /// 入力監視の権限がないと失敗し、false を返す。
    func start() -> Bool {
        guard tap == nil else { return true }
        // flagsChanged: 修飾キーには keyDown / keyUp がなく、このイベントだけが来る。
        // keyDown・マウスのボタンを押したとき・スクロール: 押している間に来たら、単押しではなくなる。
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        // .cghidEventTap: ウィンドウサーバに渡る前の HID の段で見る。⌘+Tab の Tab のように、システムが先に消費するキーも見える。
        // .listenOnly: 見るだけで、イベントを変更もブロックもしない。コールバックが詰まっても入力は止まらない。
        // C のコールバックは何も捕まえられないので、self のポインタを refcon（userInfo）で渡す。
        // passUnretained は参照カウントを増やさない。インスタンスはアプリが終わるまで生きているので問題ない。
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                if let refcon {
                    Unmanaged<CommandTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        // タップは run loop のソースとして登録しないと、コールバックが呼ばれない。
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        // 自分が送った英数・かなのキーは、利用者の入力ではないので数えない。
        // 数えると、送ったあとすぐに反対側の⌘を押したとき、そのキーで候補が取り消される。
        if event.getIntegerValueField(.eventSourceUserData) == InputSourceKey.marker { return }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // OS がタップを止めると、そのことがイベントとして届く。止まっている間のイベントは見えていないので、候補も捨てる。
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            pending = nil
        case .flagsChanged:
            handleFlagsChanged(event)
        case .keyDown:
            cancel(because: "キー入力")
        case .scrollWheel:
            // 指を離したあとの慣性スクロールは 1 秒ほど続く。利用者の操作ではないので数えない。
            // 数えると、スクロールしてすぐの単押しが効かなくなる。
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) == Int64(CGMomentumScrollPhase.none.rawValue) {
                cancel(because: "スクロール")
            }
        default:
            cancel(because: "クリック")
        }
    }

    private func handleFlagsChanged(_ event: CGEvent) {
        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let side = Side(keyCode: keyCode) else {
            // ⌘以外の修飾キー。Caps Lock は判定から除外し、それ以外は押している間の⌘を単押しでなくする。
            if keyCode != Int64(kVK_CapsLock) {
                cancel(because: "他の修飾キー")
            }
            return
        }

        if side.isPressed(in: flags) {
            // 反対側の⌘が候補として押されていれば、同時押しなのでそちらは単押しではない。
            cancel(because: "反対側の⌘")
            if flags.isDisjoint(with: Self.otherModifiers) && flags.rawValue & side.opposite.deviceFlag == 0 {
                pending = (side, ProcessInfo.processInfo.systemUptime)
            } else {
                logRejected(side, "押した時点で他の修飾キー")
            }
            return
        }

        // 離した。候補でなければ（押した時点で他の修飾キーがあった、または途中で取り消した）何もしない。
        guard let candidate = pending, candidate.side == side else { return }
        pending = nil
        // systemUptime はスリープ中に止まり、時計の変更で戻らない単調な時刻。
        let held = ProcessInfo.processInfo.systemUptime - candidate.downAt
        if held <= Self.maxHoldDuration {
            logger.debug("\(side.name, privacy: .public): 単押し")
            // コールバックの中では送らず、すぐに返す。送るのは、メインの run loop がこのコールバックを終えたあと。
            DispatchQueue.main.async { InputSourceKey.post(for: side) }
        } else {
            logRejected(side, "1 秒を超えて押していた")
        }
    }

    /// 候補として押している⌘があれば、単押しではなくする。
    private func cancel(because reason: String) {
        guard let candidate = pending else { return }
        pending = nil
        logRejected(candidate.side, reason)
    }

    private func logRejected(_ side: Side, _ reason: String) {
        logger.debug("\(side.name, privacy: .public): 単押しではない（\(reason, privacy: .public)）")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // NSStatusItem はメニューバー右側のアイコンと、そのメニュー。
    // 参照を持ち続けないと解放され、アイコンが消える。
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    // 状態表示の行。action を持たないので、メニューの自動有効化で押せない（灰色の）項目になる。
    private let listenItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let postItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let commandTap = CommandTap()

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
        refresh()

        // 権限はシステム設定で付け外しされ、アプリには通知が来ないので、数秒おきに確認し直す。
        // .common モードに登録するのは、メニューを開いている間（イベント追跡モード）も表示を更新するため。
        // 繰り返しのタイマーは run loop が保持するので、参照を持たなくてよい。
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        // 多少ずれてよいので、OS がほかのタイマーとまとめて起こせるよう許容幅を付ける（省電力のため）。
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    /// 権限の表示を更新し、入力監視が許可されていればタップを作る（作ってあれば何もしない）。
    /// タップは入力を見るだけ（.listenOnly）なので、入力監視の権限だけで作れる。
    private func refresh() {
        let current = Permissions.current()
        listenItem.title = "入力監視: " + (current.listen ? "許可済み" : "未許可")
        postItem.title = "アクセシビリティ: " + (current.post ? "許可済み" : "未許可")
        if current.listen && !commandTap.start() {
            // 3 秒おきに試し直すので、永続化される .error ではなく .debug で出す。
            logger.debug("イベントタップを作れなかった")
        }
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
