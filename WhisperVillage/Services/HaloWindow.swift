import AppKit
import SwiftUI
import WebKit

/// Halo, the voice Josh talks back and forth with (2026-12-28: "get the talk mechanism out of homestead and into Whisper
/// Village", and never reinstall for a change to it).
///
/// KEEP THIS SMALL AND DUMB. It is a clear window, the microphone and "his Halo key was tapped". The page it loads
/// (homestead repo: electron-presenter/renderer/halo.js, served by lib/voice-service.js on 127.0.0.1:3053) decides what a tap
/// means, what it looks like and everything about the talk, and it reloads itself when it changes. New ideas go THERE.
@MainActor
final class HaloWindow: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let shared = HaloWindow()
    static let page = URL(string: ProcessInfo.processInfo.environment["HALO_URL"] ?? "http://127.0.0.1:3053/halo")!

    /// Off until he picks a key in Settings.
    @Published var hotkey: HotkeyManager.HotkeyOption {
        didSet { UserDefaults.standard.set(hotkey.rawValue, forKey: "haloHotkey"); listenForKey() }
    }

    private var panel: HaloPanel?
    private var web: WKWebView?
    private var ready = false
    private var size = "off"
    private var pending: [String] = []
    private var monitors: [Any] = []
    private var downAt: TimeInterval?
    private var lastEvent: TimeInterval = 0

    private override init() {
        hotkey = HotkeyManager.HotkeyOption(rawValue: UserDefaults.standard.string(forKey: "haloHotkey") ?? "") ?? .none
        super.init()
    }

    func start() { listenForKey() }

    // MARK: - What the rest of the app can ask

    func tap() { run("haloKey()") }
    /// "on" or "off", from Homestead or a menu.
    func turn(_ what: String) { run("haloDo('\(what == "on" ? "on" : "off")')") }
    /// While he dictates, Halo must not hear it.
    func dictating(_ on: Bool) { if ready { web?.evaluateJavaScript("haloDictating(\(on))") } }

    private func run(_ js: String) {
        make()
        if ready { web?.evaluateJavaScript(js) } else { pending = [js] }
    }

    // MARK: - The key: a clean tap, so Command-C with that same key isn't one

    private func listenForKey() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []; downAt = nil
        guard hotkey.isModifierKey, hotkey != .none else { return }
        make() // loaded and waiting, so the first tap is quick
        let kinds: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] e in MainActor.assumeIsolated { self?.saw(e) } }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] e in MainActor.assumeIsolated { self?.saw(e) }; return e }) { monitors.append(m) }
    }

    private func saw(_ e: NSEvent) {
        guard e.type == .flagsChanged else { downAt = nil; return } // something else was pressed with it
        guard e.timestamp != lastEvent else { return }
        lastEvent = e.timestamp
        guard e.keyCode == hotkey.keyCode else { downAt = nil; return }
        let held = e.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        if !held.isEmpty { downAt = held.rawValue.nonzeroBitCount == 1 ? e.timestamp : nil; return }
        if let d = downAt, e.timestamp - d < 0.5 { tap() }
        downAt = nil
    }

    // MARK: - The window

    private func make() {
        guard web == nil else { return }
        let conf = WKWebViewConfiguration()
        conf.userContentController.add(self, name: "halo")
        conf.mediaTypesRequiringUserActionForPlayback = []
        conf.preferences.inactiveSchedulingPolicy = .none // it waits out of sight, and must be awake when he taps
        let w = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 64), configuration: conf)
        w.navigationDelegate = self; w.uiDelegate = self
        w.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        w.isInspectable = true
        #endif
        let p = HaloPanel(contentRect: w.frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar; p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = w; web = w; panel = p
        place(); load()
    }

    private func load() { ready = false; web?.load(URLRequest(url: Self.page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)) }

    private func place() {
        guard let p = panel else { return }
        // Out of sight it stays on screen, clear and untouchable: a page in a closed window is put to sleep.
        p.alphaValue = size == "off" ? 0 : 1
        p.ignoresMouseEvents = size == "off"
        let s = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let a = s?.visibleFrame else { return }
        let big = size == "big", w = big ? min(1100, a.width - 40) : 520, h = big ? min(780, a.height - 40) : 64
        p.setFrame(NSRect(x: a.midX - w / 2, y: big ? a.midY - h / 2 : a.maxY - h - 4, width: w, height: h), display: true)
        if big { p.makeKeyAndOrderFront(nil) } else { p.orderFrontRegardless() }
    }

    // MARK: - What the page asks for

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, Self.isOurs(m.frameInfo.securityOrigin), let b = m.body as? [String: Any], let what = b["do"] as? String else { return }
        switch what {
        case "ready":
            ready = true
            pending.forEach { web?.evaluateJavaScript($0) }; pending = []
        case "size":
            size = b["to"] as? String ?? "off"; place()
        case "open":
            if let s = b["url"] as? String, let u = URL(string: s), ["https", "http"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
        default: break
        }
    }

    private static func isOurs(_ o: WKSecurityOrigin) -> Bool { o.host == page.host && o.port == (page.port ?? 0) }

    /// Only our own page gets the microphone, never one it shows inside it. macOS still asks once for the app itself.
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(type == .microphone && f.isMainFrame && Self.isOurs(origin) ? .grant : .deny)
    }

    /// The window itself never leaves our page; a link opens in his browser.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = a.request.url, a.targetFrame?.isMainFrame ?? true else { return decisionHandler(.allow) }
        if u.host == Self.page.host, u.port == Self.page.port { return decisionHandler(.allow) }
        if a.navigationType == .linkActivated, ["https", "http"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
        decisionHandler(.cancel)
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { again(e.localizedDescription) }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { again(e.localizedDescription) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { again("the page stopped") }

    /// The voice service may be starting again. Keep trying; a tap he already made still counts for a few seconds.
    private func again(_ why: String) {
        StreamingLogger.shared.log("Halo page: \(why)")
        ready = false; size = "off"; place()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in guard let self, !self.ready else { return }; self.load() }
        if !pending.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in guard let self, !self.ready else { return }; self.pending = []; NSSound.beep() } }
    }
}

/// Borderless windows refuse the keyboard unless told otherwise; the big view has buttons and settings.
final class HaloPanel: NSPanel { override var canBecomeKey: Bool { true } }

struct HaloKeySection: View {
    @ObservedObject private var halo = HaloWindow.shared
    @EnvironmentObject private var hotkeyManager: HotkeyManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Halo key").font(.system(size: 13, weight: .semibold))
            Picker("", selection: $halo.hotkey) {
                ForEach(HotkeyManager.HotkeyOption.allCases.filter { $0 != .custom && ($0 == .none || $0 != hotkeyManager.selectedHotkey1) }, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.menu).frame(width: 200)
            Text("Tap: talk with Halo, tap again to stop. Tap twice: cheap or smart.").font(.system(size: 11)).foregroundColor(.secondary)
        }
    }
}
