import AppKit
import CoreAudio
import Foundation
import MediaRemoteAdapter

/// The Mac goes quiet while Josh talks, and comes back when he stops.
///
/// Josh 2026-12-07: "if I'm watching say YouTube and I start talking then I have to go pause
/// YouTube" — then, after v1.9.47 paused everything: "sometimes I'm streaming something like a
/// game and that one I might want to just be muted... pause for like YouTube if it comes back
/// on is actually nice... how do you know when to pause versus just mute?"
///
/// THE RULE (two layers, every take):
///  1. PAUSE recorded media: if the Mac's Now Playing says something is playing AND it has a
///     length (a YouTube video, a song, a podcast), pause it, so he keeps his place, and resume
///     it after. Something with no length is live (a stream): pausing live makes no sense, so
///     it is NOT paused — layer 2 covers it.
///  2. MUTE the Mac's sound for the take: catches live streams, games, and anything that never
///     shows up in Now Playing. Only unmuted if WE muted it (already-muted stays muted).
///
/// Whisper Village's own chimes must still be heard: the start chime gets a head start before
/// the mute lands, and SoundManager lifts the mute (liftMuteNow) before the stop / cancel /
/// send / error chimes. A crash mid-take can't leave the Mac muted: the fact is saved before
/// muting, and the next launch undoes it.
///
/// "Talking" = recordingState == .recording; WV's own Pause counts as not talking.
final class MediaPauseWhileRecording: @unchecked Sendable {
    static let shared = MediaPauseWhileRecording()

    private static let mutedKey = "wvMutedOutputForTake"
    /// Lets the start chime play out before the mute lands.
    private static let muteDelay: TimeInterval = 0.6

    private let controller = MediaRemoteAdapter.MediaController()
    private let queue = DispatchQueue(label: "town.mullet.WhisperVillage.mediaPause")
    // Read/written on `queue` only.
    private var nowPlayingBundle: String?
    private var nowPlayingIsPlaying = false
    private var nowPlayingDurationMicros: Double = 0
    private var talking = false
    private var pausedBundle: String?
    // Guarded by muteLock (touched from SoundManager's thread too).
    private let muteLock = NSLock()
    private var mutedByUs = false

    private init() {
        controller.onTrackInfoReceived = { [weak self] info in
            self?.queue.async {
                self?.nowPlayingBundle = info.payload.bundleIdentifier
                self?.nowPlayingIsPlaying = info.payload.isPlaying ?? false
                self?.nowPlayingDurationMicros = info.payload.durationMicros ?? 0
            }
        }
        controller.onListenerTerminated = { [weak self] in
            StreamingLogger.shared.log("🔇 media listener stopped; restarting")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.controller.startListening() }
        }
    }

    /// At launch: undo a mute a crashed take left behind, and start watching Now Playing.
    func start() {
        if UserDefaults.standard.bool(forKey: Self.mutedKey) {
            muteLock.lock(); mutedByUs = true; muteLock.unlock()
            liftMuteNow(why: "launch: a take ended without unmuting")
        }
        DispatchQueue.main.async { self.controller.startListening() }
    }

    /// Called from recordingState's didSet. Cheap: just hands the state to our queue.
    func stateChanged(_ state: RecordingState) {
        let nowTalking = (state == .recording)
        if !nowTalking { liftMuteNow(why: "take ended") }   // sync, so any chime after this is heard
        queue.async { self.apply(talking: nowTalking) }
    }

    private func apply(talking nowTalking: Bool) {
        guard nowTalking != talking else { return }
        talking = nowTalking
        if nowTalking {
            if nowPlayingIsPlaying, let bundle = nowPlayingBundle, nowPlayingDurationMicros > 0 {
                pausedBundle = bundle
                controller.pause()
                StreamingLogger.shared.log("🔇 take started: paused \(bundle) (recorded, \(Int(nowPlayingDurationMicros / 1_000_000))s long)")
            } else if nowPlayingIsPlaying {
                StreamingLogger.shared.log("🔇 take started: \(nowPlayingBundle ?? "?") is live (no length), muting instead of pausing")
            }
            queue.asyncAfter(deadline: .now() + Self.muteDelay) {
                guard self.talking else { return }
                self.muteNow()
            }
        } else {
            guard let bundle = pausedBundle else { return }
            pausedBundle = nil
            queue.asyncAfter(deadline: .now() + 0.3) {
                guard !self.talking else { return }   // he started talking again already
                let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundle }
                // Not gated on "still paused": on a quick take that update may not have arrived
                // yet, and play() on something already playing does nothing.
                guard running, self.nowPlayingBundle == bundle else {
                    StreamingLogger.shared.log("🔇 take ended: NOT resuming \(bundle) (running=\(running), nowPlaying=\(self.nowPlayingBundle ?? "none"))")
                    return
                }
                self.controller.play()
                StreamingLogger.shared.log("🔇 take ended: resumed \(bundle)")
            }
        }
    }

    // MARK: - Mute

    private func muteNow() {
        muteLock.lock(); defer { muteLock.unlock() }
        guard !mutedByUs else { return }
        if Self.outputMuted() == true {
            StreamingLogger.shared.log("🔇 Mac was already muted; leaving it to him")
            return
        }
        // Saved BEFORE muting: a crash between the two must still find it at next launch.
        UserDefaults.standard.set(true, forKey: Self.mutedKey)
        UserDefaults.standard.synchronize()
        if Self.setOutputMuted(true) {
            mutedByUs = true
            StreamingLogger.shared.log("🔇 Mac muted for the take")
        } else {
            UserDefaults.standard.set(false, forKey: Self.mutedKey)
            StreamingLogger.shared.log("🔇 could not mute the Mac")
        }
    }

    /// Unmute now, if we muted. Synchronous and safe from any thread; SoundManager calls it
    /// before every end-of-take chime so the chime is heard.
    func liftMuteNow(why: String = "chime") {
        muteLock.lock(); defer { muteLock.unlock() }
        guard mutedByUs else { return }
        _ = Self.setOutputMuted(false)
        mutedByUs = false
        UserDefaults.standard.set(false, forKey: Self.mutedKey)
        StreamingLogger.shared.log("🔇 Mac unmuted (\(why))")
        // A chime in the MIDDLE of a take (an error toast, a send) must not leave the rest of the
        // take unmuted: once it has played, mute again if he is still talking.
        queue.asyncAfter(deadline: .now() + 1.2) {
            guard self.talking else { return }
            self.muteNow()
        }
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return st == noErr && id != 0 ? id : nil
    }

    private static var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                             mScope: kAudioDevicePropertyScopeOutput,
                                                             mElement: kAudioObjectPropertyElementMain)

    private static func outputMuted() -> Bool? {
        if let dev = defaultOutputDevice(), AudioObjectHasProperty(dev, &muteAddr) {
            var v = UInt32(0); var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &muteAddr, 0, nil, &size, &v) == noErr { return v != 0 }
        }
        return osascript("output muted of (get volume settings)").map { $0 == "true" }
    }

    /// CoreAudio first (instant); AppleScript for devices without a mute control.
    private static func setOutputMuted(_ on: Bool) -> Bool {
        if let dev = defaultOutputDevice(), AudioObjectHasProperty(dev, &muteAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(dev, &muteAddr, &settable) == noErr, settable.boolValue {
                var v = UInt32(on ? 1 : 0)
                if AudioObjectSetPropertyData(dev, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr { return true }
            }
        }
        return osascript(on ? "set volume with output muted" : "set volume without output muted") != nil
    }

    private static func osascript(_ script: String) -> String? {
        let p = Process(); let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]; p.standardOutput = pipe; p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
