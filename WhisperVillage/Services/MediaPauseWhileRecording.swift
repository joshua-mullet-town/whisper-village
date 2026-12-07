import AppKit
import Foundation
import MediaRemoteAdapter

/// Whatever is playing on the Mac pauses while Josh talks, and picks back up when he stops
/// (Josh 2026-12-07: "if I'm watching say YouTube and I start talking then I have to go pause
/// YouTube... It would be cool if I could mute everything while I'm recording").
///
/// PAUSE, not mute: a muted YouTube keeps playing and he loses his place. This uses the Mac's
/// "Now Playing" controls (the same thing the keyboard's play/pause key drives), so it covers
/// YouTube and other video in the browser, Spotify, Music and podcasts.
///
/// Rules, all deliberate:
///  - Only pauses if something is actually playing; only resumes what THIS paused. So a
///    recording never starts music that was already stopped.
///  - Resumes only if that same app is still running and still the one in Now Playing, so if
///    Josh moved on to something else, it leaves him alone.
///  - "Talking" = recordingState == .recording. Whisper Village's own Pause counts as not
///    talking, so YouTube comes back while a take is paused.
///
/// Lives outside WhisperState on purpose (see RecordingStateWatch): the didSet only hands the
/// state over; every command runs off the main actor.
final class MediaPauseWhileRecording: @unchecked Sendable {
    static let shared = MediaPauseWhileRecording()

    private let controller = MediaRemoteAdapter.MediaController()
    private let queue = DispatchQueue(label: "town.mullet.WhisperVillage.mediaPause")
    // Read/written on `queue` only.
    private var nowPlayingBundle: String?
    private var nowPlayingIsPlaying = false
    private var talking = false
    private var pausedBundle: String?

    private init() {
        controller.onTrackInfoReceived = { [weak self] info in
            self?.queue.async {
                self?.nowPlayingBundle = info.payload.bundleIdentifier
                self?.nowPlayingIsPlaying = info.payload.isPlaying ?? false
            }
        }
        controller.onListenerTerminated = { [weak self] in
            // The listener died (rare). Bring it back so the next take still knows what's playing.
            StreamingLogger.shared.log("🔇 media listener stopped; restarting")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.controller.startListening() }
        }
    }

    /// Start watching Now Playing at launch, so the state is already known when a take starts.
    func start() {
        DispatchQueue.main.async { self.controller.startListening() }
    }

    /// Called from recordingState's didSet. Cheap: just hands the state to our queue.
    func stateChanged(_ state: RecordingState) {
        let nowTalking = (state == .recording)
        queue.async { self.apply(talking: nowTalking) }
    }

    private func apply(talking nowTalking: Bool) {
        guard nowTalking != talking else { return }
        talking = nowTalking
        if nowTalking {
            guard nowPlayingIsPlaying, let bundle = nowPlayingBundle else {
                StreamingLogger.shared.log("🔇 take started, nothing playing — leaving media alone")
                return
            }
            pausedBundle = bundle
            controller.pause()
            StreamingLogger.shared.log("🔇 take started: paused \(bundle)")
        } else {
            guard let bundle = pausedBundle else { return }
            pausedBundle = nil
            // Let the Now Playing state settle (the pause itself may still be landing).
            queue.asyncAfter(deadline: .now() + 0.3) {
                guard !self.talking else { return }   // he started talking again already
                let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundle }
                // Not gated on "still paused": on a quick take that update may not have arrived yet,
                // and play() on something already playing does nothing.
                guard running, self.nowPlayingBundle == bundle else {
                    StreamingLogger.shared.log("🔇 take ended: NOT resuming \(bundle) (running=\(running), nowPlaying=\(self.nowPlayingBundle ?? "none"), playing=\(self.nowPlayingIsPlaying))")
                    return
                }
                self.controller.play()
                StreamingLogger.shared.log("🔇 take ended: resumed \(bundle)")
            }
        }
    }
}
