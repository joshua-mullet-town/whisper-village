import AppKit
import Foundation

/// Send to phone (Josh 2026-12-03): copy anything in any app, press ⌃⌥P (or the menu item),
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

    func sendClipboard() {
        guard !sending else { return }
        let pb = NSPasteboard.general
        // A copied file in Finder: send its path for now (pictures and files come later).
        var text = pb.string(forType: .string)
        if text == nil, let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], let u = urls.first {
            text = u.isFileURL ? u.path : u.absoluteString
        }
        guard let payload = text?.trimmingCharacters(in: .whitespacesAndNewlines), !payload.isEmpty else {
            NotificationManager.shared.showNotification(title: "Nothing to send — copy some text or a link first", type: .warning)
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
