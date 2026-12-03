import AppKit
import Foundation

/// Send to phone (Josh 2026-12-03): select anything in any app, press ⌃⌥P (the menu item sends the clipboard),
/// and it lands on Josh's phone as a "From your Mac" notification with Open / Copy / Text it.
///
/// Whisper Village only hands the clipboard text to Homestead (POST /api/send-to-phone on this Mac).
/// Homestead stores it and pings the phone; the phone fetches the words back over the tailnet,
/// so the content never travels through an outside service.
@MainActor
final class SendToPhone {
    static let shared = SendToPhone()
    private init() {}

    private let endpoint = URL(string: "http://127.0.0.1:3005/api/send-to-phone")!
    private var sending = false

    /// The hotkey: send what's SELECTED right now (Josh 2026-12-03: "It's not what I'm actively
    /// selecting" — the clipboard still held his last dictation). We press ⌘C for him, take what
    /// it copied, then put his clipboard back exactly as it was. Nothing selected → nothing sent.
    func sendSelection() {
        guard !sending else { return }
        let pb = NSPasteboard.general
        let saved = snapshot(pb)
        let before = pb.changeCount
        pressCommandC()
        Task { @MainActor in
            // Give the front app up to ~0.5s to answer the copy.
            for _ in 0..<25 where pb.changeCount == before {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            // Nothing selected → send NOTHING. Falling back to the clipboard is what sent Josh an old
            // dictation instead of the link he was looking at; a surprise send is worse than none.
            guard pb.changeCount != before else {
                DictationAuditLog.shared.log("SEND_TO_PHONE", ["source": "nothing selected"])
                NotificationManager.shared.showNotification(title: "Nothing selected — highlight it, then press the key", type: .warning)
                return
            }
            let picked = self.readText(pb)
            self.restore(pb, saved)
            DictationAuditLog.shared.log("SEND_TO_PHONE", ["source": "selection"])
            self.send(picked)
        }
    }

    /// The menu item: send whatever is on the clipboard.
    func sendClipboard() {
        guard !sending else { return }
        send(readText(NSPasteboard.general))
    }

    private func readText(_ pb: NSPasteboard) -> String? {
        if let s = pb.string(forType: .string) { return s }
        // A copied file in Finder: send its path for now (pictures and files come later).
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], let u = urls.first {
            return u.isFileURL ? u.path : u.absoluteString
        }
        return nil
    }

    private func snapshot(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    private func restore(_ pb: NSPasteboard, _ items: [[NSPasteboard.PasteboardType: Data]]) {
        pb.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { d in
            let item = NSPasteboardItem()
            for (t, data) in d { item.setData(data, forType: t) }
            return item
        }
        pb.writeObjects(restored)
    }

    /// ⌘C with ONLY Command set, so the still-held Control/Option of the hotkey don't leak in.
    private func pressCommandC() {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0x08, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: 0x08, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func send(_ text: String?) {
        guard let payload = text?.trimmingCharacters(in: .whitespacesAndNewlines), !payload.isEmpty else {
            NotificationManager.shared.showNotification(title: "Nothing to send — select some text or a link first", type: .warning)
            return
        }

        sending = true
        var req = URLRequest(url: endpoint, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": payload, "from": Host.current().localizedName ?? "Mac"])
        DictationAuditLog.shared.log("SEND_TO_PHONE", ["len": "\(payload.count)"])

        Task { @MainActor in
            defer { self.sending = false }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let ok = (resp as? HTTPURLResponse)?.statusCode == 200 && (json?["ok"] as? Bool) == true
                if ok {
                    SoundManager.shared.playSendSound()
                    let preview = payload.count > 60 ? String(payload.prefix(60)) + "…" : payload
                    NotificationManager.shared.showPeekToast(text: "📲 Sent to phone: \(preview)", duration: 2.5)
                } else {
                    let why = (json?["error"] as? String) ?? ((json?["push"] as? [String: Any])?["error"] as? String) ?? "the phone didn't get it"
                    NotificationManager.shared.showNotification(title: "Send to phone failed: \(why)", type: .error)
                }
            } catch {
                NotificationManager.shared.showNotification(title: "Send to phone failed: Homestead isn't answering", type: .error)
            }
        }
    }
}
