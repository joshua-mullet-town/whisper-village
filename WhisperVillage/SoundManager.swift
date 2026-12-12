import Foundation
import AVFoundation
import AppKit
import SwiftUI
import os

private let soundLogger = Logger(subsystem: "town.mullet.WhisperVillage", category: "SoundManager")

/// Available sounds for recording feedback
enum SoundOption: String, CaseIterable, Identifiable {
    case pop = "pop"
    case tink = "tink"
    case bottle = "bottle"
    case glass = "glass"
    case ping = "ping"
    case purr = "purr"
    case morse = "morse"
    case hero = "hero"
    case funk = "funk"
    case submarine = "submarine"
    case originalStart = "originalStart"
    case originalStop = "originalStop"
    case originalEsc = "originalEsc"
    case none = "none"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pop: return "Pop"
        case .tink: return "Tink"
        case .bottle: return "Bottle"
        case .glass: return "Glass"
        case .ping: return "Ping"
        case .purr: return "Purr"
        case .morse: return "Morse"
        case .hero: return "Hero"
        case .funk: return "Funk"
        case .submarine: return "Submarine"
        case .originalStart: return "Original Start"
        case .originalStop: return "Original Stop"
        case .originalEsc: return "Original Esc"
        case .none: return "Silent"
        }
    }

    /// System sound name (nil for bundled sounds)
    var systemSoundName: String? {
        switch self {
        case .pop: return "Pop"
        case .tink: return "Tink"
        case .bottle: return "Bottle"
        case .glass: return "Glass"
        case .ping: return "Ping"
        case .purr: return "Purr"
        case .morse: return "Morse"
        case .hero: return "Hero"
        case .funk: return "Funk"
        case .submarine: return "Submarine"
        case .originalStart, .originalStop, .originalEsc, .none: return nil
        }
    }

    /// Which bundled sound to use (if applicable)
    var bundledSoundType: BundledSoundType? {
        switch self {
        case .originalStart: return .start
        case .originalStop: return .stop
        case .originalEsc: return .esc
        default: return nil
        }
    }

    enum BundledSoundType {
        case start, stop, esc
    }

    /// Sounds suitable for each event type (filtered list)
    static var forStart: [SoundOption] {
        [.pop, .tink, .bottle, .glass, .ping, .morse, .hero, .funk, .originalStart, .none]
    }

    static var forStop: [SoundOption] {
        [.pop, .tink, .bottle, .glass, .ping, .purr, .morse, .submarine, .originalStop, .none]
    }

    static var forCancel: [SoundOption] {
        [.pop, .tink, .bottle, .glass, .funk, .morse, .purr, .originalEsc, .none]
    }

    static var forSend: [SoundOption] {
        [.hero, .ping, .submarine, .pop, .tink, .bottle, .glass, .morse, .funk, .none]
    }
}


/// Settings → Sounds in Homestead's presenter (Josh 2026-12-02) is the ONE place every sound is
/// controlled. This reads it from Homestead over localhost and keeps a copy refreshed every 10s
/// (and after every play), so a change there reaches the next sound with no rebuild.
/// Homestead unreachable for 2+ minutes -> nil -> this app's own sounds, so it never goes silent
/// on its own; it is only silent when Josh turned that sound off.
final class HomesteadSoundSettings {
    static let shared = HomesteadSoundSettings()

    struct Entry {
        let on: Bool
        let custom: Bool      // true = play `file`; false = this app's own sound for the event
        let file: String?
        let volume: Float
    }

    private let url = URL(string: "http://127.0.0.1:3005/api/sound-settings")!
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var fetchedAt: Date = .distantPast
    private var timer: Timer?
    private var inFlight = false

    private init() {
        refresh()
        DispatchQueue.main.async {
            self.timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.refresh() }
        }
    }

    func entry(_ id: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(fetchedAt) < 120 else { return nil }
        return entries[id]
    }

    /// Tell Homestead this sound really played (Josh 2026-12-12: count every sound so the most-heard
    /// ones get worked on first; Homestead lib/sound-plays.js). Fire-and-forget.
    static func reportPlayed(_ id: String) {
        guard !id.isEmpty, let u = URL(string: "http://127.0.0.1:3005/api/sound-settings") else { return }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 3
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["action": "played", "event": id, "from": "whisper-village"])
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }

    func refresh() {
        lock.lock()
        if inFlight { lock.unlock(); return }
        inFlight = true
        lock.unlock()
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self else { return }
            defer { self.lock.lock(); self.inFlight = false; self.lock.unlock() }
            guard let data = data, (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let events = json["events"] as? [[String: Any]] else { return }
            var next: [String: Entry] = [:]
            for e in events {
                guard let id = e["id"] as? String, (e["locked"] as? Bool) != true else { continue }
                next[id] = Entry(
                    on: (e["on"] as? Bool) ?? true,
                    custom: (e["custom"] as? Bool) ?? false,
                    file: e["file"] as? String,
                    volume: Float((e["volume"] as? Double) ?? 0.5)
                )
            }
            self.lock.lock(); self.entries = next; self.fetchedAt = Date(); self.lock.unlock()
        }.resume()
    }
}

class SoundManager: ObservableObject {
    static let shared = SoundManager()

    private var bundledStartSound: AVAudioPlayer?
    private var bundledStopSound: AVAudioPlayer?
    private var bundledEscSound: AVAudioPlayer?

    @AppStorage("isSoundFeedbackEnabled") private var isSoundFeedbackEnabled = true

    // Separate settings for each event
    @AppStorage("startSoundOption") private var startSoundRaw = SoundOption.pop.rawValue
    @AppStorage("stopSoundOption") private var stopSoundRaw = SoundOption.tink.rawValue
    @AppStorage("cancelSoundOption") private var cancelSoundRaw = SoundOption.glass.rawValue
    @AppStorage("sendSoundOption") private var sendSoundRaw = SoundOption.hero.rawValue

    var startSoundOption: SoundOption {
        get { SoundOption(rawValue: startSoundRaw) ?? .pop }
        set {
            startSoundRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var stopSoundOption: SoundOption {
        get { SoundOption(rawValue: stopSoundRaw) ?? .tink }
        set {
            stopSoundRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var cancelSoundOption: SoundOption {
        get { SoundOption(rawValue: cancelSoundRaw) ?? .glass }
        set {
            cancelSoundRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    var sendSoundOption: SoundOption {
        get { SoundOption(rawValue: sendSoundRaw) ?? .hero }
        set {
            sendSoundRaw = newValue.rawValue
            objectWillChange.send()
        }
    }

    private init() {
        setupBundledSounds()
    }

    private func setupBundledSounds() {
        if let startURL = Bundle.main.url(forResource: "recstart", withExtension: "mp3") {
            bundledStartSound = try? AVAudioPlayer(contentsOf: startURL)
            bundledStartSound?.prepareToPlay()
            bundledStartSound?.volume = 0.4
        }
        if let stopURL = Bundle.main.url(forResource: "recstop", withExtension: "mp3") {
            bundledStopSound = try? AVAudioPlayer(contentsOf: stopURL)
            bundledStopSound?.prepareToPlay()
            bundledStopSound?.volume = 0.4
        }
        if let escURL = Bundle.main.url(forResource: "esc", withExtension: "wav") {
            bundledEscSound = try? AVAudioPlayer(contentsOf: escURL)
            bundledEscSound?.prepareToPlay()
            bundledEscSound?.volume = 0.3
        }
    }

    private func playSystemSound(_ name: String, volume: Float = 0.5) {
        // Play on background thread to avoid conflicts with AVAudioEngine on main thread
        DispatchQueue.global(qos: .userInteractive).async {
            if let sound = NSSound(named: NSSound.Name(name)) {
                sound.volume = volume
                let didPlay = sound.play()
                soundLogger.info("🔊 System sound '\(name)' play() returned: \(didPlay)")
            } else {
                soundLogger.error("❌ System sound '\(name)' not found!")
            }
        }
    }

    private func playBundledSound(_ player: AVAudioPlayer?, volume: Float, name: String) {
        guard let player = player else {
            soundLogger.error("❌ Bundled sound player is nil for '\(name)'")
            return
        }
        // Play on background thread to avoid conflicts with AVAudioEngine on main thread
        DispatchQueue.global(qos: .userInteractive).async {
            player.currentTime = 0
            player.volume = volume
            let didPlay = player.play()
            soundLogger.info("🔊 Bundled sound '\(name)' play() returned: \(didPlay)")
            player.prepareToPlay()
        }
    }

    private func playOption(_ option: SoundOption, volume: Float = 0.5, eventType: String) {
        guard option != .none else {
            soundLogger.info("🔇 Sound disabled for \(eventType) (option=none)")
            return
        }

        soundLogger.info("🎵 Playing \(eventType) sound: \(option.displayName)")

        if let systemName = option.systemSoundName {
            playSystemSound(systemName, volume: volume)
        } else if let bundledType = option.bundledSoundType {
            switch bundledType {
            case .start: playBundledSound(bundledStartSound, volume: 0.4, name: "bundledStart")
            case .stop: playBundledSound(bundledStopSound, volume: 0.4, name: "bundledStop")
            case .esc: playBundledSound(bundledEscSound, volume: 0.3, name: "bundledEsc")
            }
        }
    }

    // MARK: Homestead-controlled playback

    private var filePlayers: [AVAudioPlayer] = []

    private func playFile(_ path: String, volume: Float, eventType: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path),
              let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else {
            soundLogger.error("❌ \(eventType): Homestead sound file missing \(path)")
            return false
        }
        soundLogger.info("🎵 \(eventType): Homestead pick \(path) vol \(volume)")
        DispatchQueue.main.async {
            self.filePlayers.removeAll { !$0.isPlaying }
            self.filePlayers.append(player)
            DispatchQueue.global(qos: .userInteractive).async { player.volume = volume; player.play() }
        }
        return true
    }

    /// Play one event the way Settings → Sounds says. Returns false when Homestead has no
    /// answer, so the caller falls back to this app's own behaviour.
    private func playViaHomestead(_ id: String, own: SoundOption, eventType: String) -> Bool {
        let settings = HomesteadSoundSettings.shared
        defer { settings.refresh() }
        guard let e = settings.entry(id) else { return false }
        if !e.on { soundLogger.info("🔇 \(eventType): off in Homestead Settings → Sounds"); return true }
        if e.custom, let file = e.file, playFile(file, volume: e.volume, eventType: eventType) {
            HomesteadSoundSettings.reportPlayed(id); return true
        }
        playOption(own, volume: e.volume, eventType: eventType)
        if own != .none { HomesteadSoundSettings.reportPlayed(id) }
        return true
    }

    func playStartSound() {
        soundLogger.info("▶️ playStartSound() called, enabled=\(self.isSoundFeedbackEnabled)")
        guard isSoundFeedbackEnabled else { return }
        if playViaHomestead("wv.start", own: startSoundOption, eventType: "START") { return }
        playOption(startSoundOption, eventType: "START")
    }

    func playStopSound() {
        // The Mac may be muted for the take; unmute first so this chime is heard.
        MediaPauseWhileRecording.shared.liftMuteNow()
        soundLogger.info("⏹️ playStopSound() called, enabled=\(self.isSoundFeedbackEnabled)")
        guard isSoundFeedbackEnabled else { return }
        if playViaHomestead("wv.stop", own: stopSoundOption, eventType: "STOP") { return }
        playOption(stopSoundOption, eventType: "STOP")
    }

    /// Something went wrong (error/warning notifications). Josh can change or turn this off in
    /// Settings → Sounds; if Homestead can't be reached it ALWAYS plays.
    func playEscSound() {
        // The Mac may be muted for the take; unmute first so this chime is heard.
        MediaPauseWhileRecording.shared.liftMuteNow()
        soundLogger.info("⏏️ playEscSound() called, enabled=\(self.isSoundFeedbackEnabled)")
        guard isSoundFeedbackEnabled else { return }
        if playViaHomestead("wv.error", own: cancelSoundOption, eventType: "ERROR") { return }
        playOption(cancelSoundOption, eventType: "CANCEL")
    }

    // The user's own cancel. Settings → Sounds first; then the 2026-12-01 picker's file
    // (~/.homestead/sounds/cancel.wav, still kept in step by Homestead); then the old setting.
    func playCancelSound() {
        // The Mac may be muted for the take; unmute first so this chime is heard.
        MediaPauseWhileRecording.shared.liftMuteNow()
        guard isSoundFeedbackEnabled else { return }
        if playViaHomestead("wv.cancel", own: cancelSoundOption, eventType: "CANCEL") { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".homestead/sounds")
        let file = dir.appendingPathComponent("cancel.wav")
        if playFile(file.path, volume: 1.0, eventType: "CANCEL") { return }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("choice.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["cancel"] as? String == "none" {
            soundLogger.info("🔇 CANCEL: Homestead pick is none")
            return
        }
        playOption(cancelSoundOption, eventType: "CANCEL")
    }

    func playSendSound() {
        // The Mac may be muted for the take; unmute first so this chime is heard.
        MediaPauseWhileRecording.shared.liftMuteNow()
        soundLogger.info("📤 playSendSound() called, enabled=\(self.isSoundFeedbackEnabled)")
        guard isSoundFeedbackEnabled else { return }
        if playViaHomestead("wv.send", own: sendSoundOption, eventType: "SEND") { return }
        playOption(sendSoundOption, eventType: "SEND")
    }

    /// Preview any sound option
    func preview(_ option: SoundOption) {
        playOption(option, eventType: "PREVIEW")
    }

    var isEnabled: Bool {
        get { isSoundFeedbackEnabled }
        set { isSoundFeedbackEnabled = newValue }
    }
} 
