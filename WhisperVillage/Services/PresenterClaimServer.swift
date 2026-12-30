import Foundation
import AppKit
import Network
import SwiftData
import os

/// Tiny HTTP server on port 8179 for fire-and-forget presenter integration.
/// POST /claim { "cardId": "..." } — stops recording, transcribes in background,
/// POSTs result to http://localhost:3005/api/presenter/respond
class PresenterClaimServer {
    static let shared = PresenterClaimServer()

    private let port: UInt16 = 8179
    private var listener: NWListener?
    private let logger = Logger(subsystem: "town.mullet.WhisperVillage", category: "PresenterClaimServer")
    private weak var whisperState: WhisperState?
    private var modelContainer: ModelContainer?

    private init() {}

    func start(whisperState: WhisperState, modelContainer: ModelContainer? = nil) {
        self.whisperState = whisperState
        self.modelContainer = modelContainer
        // Start reading Settings → Sounds from Homestead now, so the very first sound after launch
        // already follows Josh's settings (the reader is otherwise created lazily on first play).
        _ = HomesteadSoundSettings.shared

        do {
            let params = NWParameters.tcp
            listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            listener?.newConnectionHandler = { [weak self] connection in
                // Only this Mac and Josh's own tailnet devices may connect.
                // Anyone else on the Wi-Fi could otherwise open the mic,
                // read the last dictation, or answer cards.
                PeerGate.shared.admit(connection, label: "http:8179") {
                    self?.handleConnection(connection)
                }
            }
            listener?.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.logger.notice("PresenterClaimServer listening on port \(self?.port ?? 0)")
                case .failed(let error):
                    self?.logger.error("PresenterClaimServer failed: \(error.localizedDescription)")
                default:
                    break
                }
            }
            listener?.start(queue: .global(qos: .userInitiated))
        } catch {
            logger.error("Failed to start PresenterClaimServer: \(error.localizedDescription)")
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))

        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self = self, let data = data else {
                connection.cancel()
                return
            }

            let request = String(data: data, encoding: .utf8) ?? ""

            // Websites open in a browser on this Mac arrive as loopback, which
            // PeerGate admits. Only the presenter's origin may drive us.
            let verdict = BrowserOriginGate.decide(request)
            if !verdict.ok {
                self.recordOriginBlock(request: request, reason: verdict.reason)
                self.sendResponse(connection: connection, status: 403, body: "{\"error\":\"cross-origin request refused\"}")
                return
            }
            self.setAllowedOrigin(verdict.allowOrigin, for: connection)

            // Handle CORS preflight for all endpoints (allowed origins only, above)
            if request.hasPrefix("OPTIONS ") {
                self.sendResponse(connection: connection, status: 200, body: "{\"ok\":true}")
                return
            }

            #if DEBUG
            // DEBUG builds only (the Dev app): set the "last transcription" a
            // /claim falls back to, so the send path can be tested with a fake
            // transcript instead of a live microphone. Never in Release.
            if request.hasPrefix("POST /debug-seed-last") {
                let bodyString = request.range(of: "\r\n\r\n").map { String(request[$0.upperBound...]) } ?? ""
                let json = (try? JSONSerialization.jsonObject(with: Data(bodyString.utf8))) as? [String: Any]
                let text = json?["text"] as? String ?? ""
                DispatchQueue.main.async { LastTranscriptionService.shared.store(text) }
                self.sendResponse(connection: connection, status: 200, body: "{\"seeded\":true}")
                return
            }
            #endif

            if request.hasPrefix("POST /claim") {
                // Extract JSON body from HTTP request
                if let bodyStart = request.range(of: "\r\n\r\n") {
                    let bodyString = String(request[bodyStart.upperBound...])
                    self.handleClaim(bodyString: bodyString, connection: connection)
                } else {
                    self.sendResponse(connection: connection, status: 400, body: "{\"error\":\"No body\"}")
                }
            } else if request.hasPrefix("POST /peek") || request.hasPrefix("GET /peek") {
                self.handlePeek(connection: connection)
            } else if request.hasPrefix("POST /cancel") || request.hasPrefix("GET /cancel") {
                self.handleCancel(connection: connection)
            } else if request.hasPrefix("GET /status") {
                self.handleStatus(connection: connection)
            } else if request.hasPrefix("POST /log-transcription") {
                if let bodyStart = request.range(of: "\r\n\r\n") {
                    let bodyString = String(request[bodyStart.upperBound...])
                    self.handleLogTranscription(bodyString: bodyString, connection: connection)
                } else {
                    self.sendResponse(connection: connection, status: 400, body: "{\"error\":\"No body\"}")
                }
            } else if request.hasPrefix("POST /start") || request.hasPrefix("GET /start") {
                let bodyString = request.range(of: "\r\n\r\n").map { String(request[$0.upperBound...]) } ?? ""
                self.handleStart(bodyString: bodyString, connection: connection)
            } else if request.hasPrefix("GET /health") {
                self.sendResponse(connection: connection, status: 200, body: "{\"ok\":true}")
            } else {
                self.sendResponse(connection: connection, status: 404, body: "{\"error\":\"Not found\"}")
            }
        }
    }

    // MARK: - Voice-triggered dictation ("Hey Alfred")
    //
    // POST /start { "deliverTo": "holler-alfred", "silenceMs": 1800, "maxMs": 30000 }
    //
    // Opens the normal mini recorder — the same one the hotkey opens, with the
    // same start sound — then stops on its own once you stop talking, and sends
    // the transcript to a steward instead of pasting it at the cursor.
    //
    // Stopping is hands-free by design: you can't press a key from across the
    // room. We watch the live audio meter and end the message after a pause,
    // which is why `silenceMs` is tunable rather than hard-coded.

    private func handleStart(bodyString: String, connection: NWConnection) {
        let json = (try? JSONSerialization.jsonObject(
            with: Data(bodyString.utf8))) as? [String: Any] ?? [:]

        let deliverTo = json["deliverTo"] as? String ?? "holler-alfred"
        let silenceMs = json["silenceMs"] as? Int ?? 1800
        let maxMs = json["maxMs"] as? Int ?? 30000
        // Optional. The wake listener knows how confident it was; this process
        // never hears the audio, so without these the envelope below would be
        // asserting provenance it cannot see. Absent = older listener, and the
        // envelope says so rather than implying certainty.
        let wakeScore = json["wakeScore"] as? Double
        let wakeThreshold = json["wakeThreshold"] as? Double

        Task { @MainActor in
            guard let whisperState = self.whisperState else {
                self.sendResponse(connection: connection, status: 503,
                                  body: "{\"error\":\"not ready\"}")
                return
            }
            guard whisperState.recordingState != .recording else {
                // Already recording (hotkey, or a second wake fired). Don't
                // hijack a dictation the user started themselves.
                self.sendResponse(connection: connection, status: 409,
                                  body: "{\"error\":\"already recording\"}")
                return
            }

            self.logger.notice("Voice-triggered dictation starting, will deliver to \(deliverTo)")
            self.sendResponse(connection: connection, status: 200,
                              body: "{\"started\":true,\"deliverTo\":\"\(deliverTo)\"}")

            // Paint the recorder gold — this one is going to a steward, not the cursor.
            whisperState.deliveringToSteward = deliverTo

            // Arm the watch BEFORE the recorder can start, so a fast transition
            // can't be missed. The watch is actor-free, so this is cheap here.
            RecordingStateWatch.shared.onNextRecordingStart { [weak self] in
                Task.detached {
                    await self?.stopOnSilenceThenDeliver(deliverTo: deliverTo,
                                                         silenceMs: silenceMs,
                                                         maxMs: maxMs,
                                                         wakeScore: wakeScore,
                                                         wakeThreshold: wakeThreshold)
                }
            }

            // Post the notification from OFF the main actor. This is the whole
            // bug, and it is subtle: NotificationCenter.post is SYNCHRONOUS, so
            // posting from inside this @MainActor task runs the observer inline,
            // inside our still-executing task. The observer's own
            // `Task { await toggleMiniRecorder() }` then inherits this actor and
            // queues BEHIND us — so the recorder can never start, and the main
            // actor is pinned forever.
            //
            // The hotkey works precisely because it posts from a Carbon handler
            // with no enclosing task, so the observer's inner Task is scheduled
            // independently. Detaching here reproduces that condition.
            Task.detached {
                NotificationCenter.default.post(name: .toggleMiniRecorder, object: nil)
            }
        }
    }

    /// Wait for the speaker to finish, then stop and hand the text off.
    ///
    /// Deliberately NOT @MainActor as a whole: this waits for up to `maxMs`, and
    /// holding the main actor that long would stall every other request (and the
    /// UI). It hops onto the main actor only for the instant it takes to read
    /// state, then gets off again.
    private func stopOnSilenceThenDeliver(deliverTo: String, silenceMs: Int, maxMs: Int,
                                          wakeScore: Double? = nil,
                                          wakeThreshold: Double? = nil) async {
        let tick = 100                     // how often we look at the meter
        let speechLevel = 0.14             // above this counts as "still talking"
        let graceMs = 3000                 // give them a moment to start talking

        // No wait-for-start loop here on purpose: this only runs once the
        // recorder has ALREADY reported it started, so there is nothing to
        // wait for and nothing to poll.
        var elapsed = 0
        var quietFor = 0
        var heardSpeech = false

        while elapsed < maxMs {
            try? await Task.sleep(nanoseconds: UInt64(tick) * 1_000_000)
            elapsed += tick

            // One quick hop onto the main actor to read state, then straight off.
            let snapshot: (stillRecording: Bool, level: Double)? = await MainActor.run {
                guard let ws = self.whisperState else { return nil }
                return (ws.recordingState == .recording,
                        ws.streamingRecorder.audioMeter.averagePower)
            }
            guard let snapshot else { return }

            // User stopped it themselves (hotkey / cancel) — leave it alone.
            if !snapshot.stillRecording {
                logger.notice("Recording ended by the user; not delivering")
                return
            }

            if snapshot.level > speechLevel {
                heardSpeech = true
                quietFor = 0
            } else {
                quietFor += tick
            }

            if heardSpeech && quietFor >= silenceMs { break }
            if !heardSpeech && elapsed > graceMs { break }
        }

        await finishAndDeliver(deliverTo: deliverTo, heardSpeech: heardSpeech,
                               wakeScore: wakeScore, wakeThreshold: wakeThreshold)
    }

    @MainActor
    private func finishAndDeliver(deliverTo: String, heardSpeech: Bool,
                                  wakeScore: Double? = nil,
                                  wakeThreshold: Double? = nil) async {
        guard let whisperState = whisperState else { return }

        guard heardSpeech else {
            // Nothing was said — discard rather than send an empty message.
            logger.notice("No speech heard; discarding")
            playRoomCue("didnt-catch")
            await whisperState.stopStreamingTranscription()
            _ = await whisperState.streamingRecorder.stopRecording()
            await whisperState.recorder.stopRecording()
            await whisperState.dismissMiniRecorder()
            return
        }

        let interim = whisperState.interimTranscription
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let audioFile = whisperState.claimTakeFileNames().last
        await whisperState.stopStreamingTranscription()
        let samples = await whisperState.streamingRecorder.getCurrentSamples()
        _ = await whisperState.streamingRecorder.stopRecording()
        await whisperState.recorder.stopRecording()

        var text = ""
        if samples.count > 16000, let transcribed =
            await whisperState.transcribeCapturedSamples(samples) {
            text = transcribed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty { text = interim }

        await whisperState.dismissMiniRecorder()

        guard !text.isEmpty else {
            logger.notice("Nothing transcribed; nothing sent")
            playRoomCue("didnt-catch")
            return
        }

        LastTranscriptionService.shared.store(text)
        if let container = self.modelContainer {
            let context = container.mainContext
            context.insert(Transcription(text: text, duration: 0,
                                         transcriptionModelName: "Voice → \(deliverTo)",
                                         audioFileName: audioFile))
            try? context.save()
        }

        await deliverToSteward(session: deliverTo, text: text,
                               wakeScore: wakeScore, wakeThreshold: wakeThreshold)
    }

    /// Hand the spoken message to a steward through the Homestead queue.
    private func deliverToSteward(session: String, text: String,
                                  wakeScore: Double? = nil,
                                  wakeThreshold: Double? = nil) async {
        guard let url = URL(string: "http://localhost:3005/api/queue") else { return }

        // The reply instructions ride along in the message itself, so any steward
        // reached this way knows to answer out loud rather than with a card --
        // Joshua is across the room, not looking at a screen.
        let speakTool = "\(Self.roomDeviceDir)/speak.mjs"

        // What the device actually knows, stated as what it is. The wake model's
        // confidence is the ONLY provenance signal in this pipeline, and it is a
        // signal about the PHRASE, not the SPEAKER -- a television can score 0.95.
        // Handing the reader a raw number plus the threshold in force lets them
        // weigh it; a pre-thresholded boolean would just relocate this judgement
        // into a field and hand back an assertion to trust. (2026-09-12: the
        // device delivered 40s of televised sports commentary wrapped in the old
        // unqualified "Joshua spoke this" line.)
        let provenance: String
        if let score = wakeScore {
            let bar = wakeThreshold.map { String(format: "%.2f", $0) } ?? "unknown"
            provenance = String(format: """
            HOW THIS REACHED YOU: the wake phrase scored %.3f (fires at %@). That is the \
            wake model's confidence that it heard the PHRASE -- it is NOT evidence about \
            WHO spoke, and a television or a passing conversation can score high. Weigh \
            it as one signal and judge the content on its own terms. If it does not read \
            like Joshua addressing you, it probably is not.
            """, score, bar)
        } else {
            provenance = """
            HOW THIS REACHED YOU: the listening device fired on its wake phrase. No \
            confidence score accompanied this capture, so there is NOTHING here telling \
            you whether Joshua spoke it -- judge that from the content alone.
            """
        }

        let instruction = """
        The listening device in the room captured this and routed it to you.

        \(provenance)

        It said: "\(text)"

        HOW TO REPLY — OUT LOUD, NOT WITH A CARD. He is across the room and is not \
        looking at a screen, so a card is invisible to him. Do NOT send him a card for \
        this. Reply by running:

            node "\(speakTool)" --text "your reply"

        Add --ask when your reply is a question:

            node "\(speakTool)" --text "Which Thursday?" --ask

        --ask reopens the microphone the moment you stop speaking, so he can answer \
        straight away without saying the wake phrase again. His answer comes back to \
        you as another message like this one. Keep asking until you know what he wants, \
        then do it and confirm out loud.

        KEEP IT VERY SHORT. This is spoken aloud, so every word costs him time. A \
        confirmation should be about three words ("Added to your calendar."). A question \
        should be the shortest one that resolves the ambiguity ("Which Thursday?"). Never \
        read back what he said, never explain what you are about to do, never list \
        options unless he must choose between them. Most requests should be one and done: \
        do the thing, say it is done, stop.
        """

        var envelope: [String: Any] = [
            "type": "action",
            "from": "hey-alfred-device",
            "instruction": instruction,
            "spoken_text": text,
            "source": "hey-alfred-room-device",
            "reply_with": "voice",
            "speak_tool": speakTool,
        ]
        // Raw, unthresholded, and named for what it measures. Deliberately NOT
        // a "wake_confident" boolean: that would bury the 0.5 call in a field
        // and give the reader an assertion instead of a number.
        if let score = wakeScore { envelope["wake_score"] = score }
        if let bar = wakeThreshold { envelope["wake_threshold"] = bar }
        // LOAD-BEARING COPY -- DO NOT REMOVE OR SOFTEN THIS STRING.
        // Field-confirmed 2026-09-19: a college-football broadcast tripped the
        // wake word three times in 90 minutes (0.640/0.672/0.694). Alfred read
        // this sentence and stayed silent every time. He reported that without
        // it he would have read 0.69 as "probably Josh, slightly garbled" and
        // answered the television. The number alone reads as provenance; the
        // sentence is what makes it a measurement. They must travel together.
        // Detail: ~/.homestead/stewards/mcgucket/research/hey-alfred-false-wake-tv.md
        envelope["wake_score_measures"] =
            "confidence the WAKE PHRASE was heard; NOT evidence of who spoke"
        guard let envelopeData = try? JSONSerialization.data(withJSONObject: envelope),
              let envelopeString = String(data: envelopeData, encoding: .utf8) else { return }

        let payload: [String: Any] = [
            "target_session": session,
            "message_override": envelopeString,
            "type": "action",
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(code) {
                logger.notice("Delivered to \(session): \(text.prefix(50))...")
                playRoomCue("got-it")
            } else {
                logger.error("Delivery to \(session) failed: HTTP \(code)")
                playRoomCue("didnt-catch")
            }
        } catch {
            logger.error("Delivery to \(session) failed: \(error.localizedDescription)")
            playRoomCue("didnt-catch")
        }
    }

    /// Where the room device lives. Permanent home -- NOT a worker directory,
    /// which gets deleted when the worker that built it is torn down.
    static let roomDeviceDir =
        "\(NSHomeDirectory())/.homestead/stewards/mcgucket/devices/hey-alfred"

    /// Tell the room what just happened, since nobody there is looking at a screen.
    ///
    ///   got-it       rising  -- heard you, it's on its way to Alfred
    ///   didnt-catch  falling -- heard nothing usable, nobody is going to answer
    ///
    /// Before these, a discarded capture was SILENT: the device looked fine and
    /// Alfred just never answered, so Joshua could not tell "dropped" from
    /// "Alfred is thinking". Every voice-triggered capture now ends in exactly
    /// one of the two. The files live with the device so they can be swapped
    /// without rebuilding this app; missing file = no sound, never an error.
    private func playRoomCue(_ name: String) {
        // Settings → Sounds in Homestead (2026-12-02): Josh can turn each cue off, swap it, or set
        // its volume. No answer from Homestead -> the device's own file, as before.
        let eventId = name == "got-it" ? "room.gotIt" : (name == "didnt-catch" ? "room.didntCatch" : "")
        let settings = HomesteadSoundSettings.shared
        defer { settings.refresh() }
        var volume: Float = 1.0
        var path = "\(Self.roomDeviceDir)/sounds/\(name).wav"
        if let e = settings.entry(eventId) {
            if !e.on { logger.notice("Room cue \(name): off in Settings → Sounds"); return }
            volume = e.volume
            if let f = e.file { path = f }
        }
        guard FileManager.default.fileExists(atPath: path) else {
            logger.error("Room cue missing: \(path)")
            return
        }
        logger.notice("Room cue: \(name)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = ["-v", String(volume), path]
        if (try? p.run()) != nil { HomesteadSoundSettings.reportPlayed(eventId) }
    }

    private func handlePeek(connection: NWConnection) {
        logger.notice("Peek requested")

        Task { @MainActor in
            guard let whisperState = self.whisperState else {
                self.sendResponse(connection: connection, status: 200, body: "{\"transcript\":\"Whisper Village not ready\"}")
                return
            }

            // Trigger the peek transcription (same as tapping Peek in the notch bar)
            await whisperState.peekTranscription()

            // Return the current transcription text (peek also stores, so it's cleaned)
            let rawText = whisperState.interimTranscription.trimmingCharacters(in: .whitespacesAndNewlines)
            let lastText = LastTranscriptionService.shared.lastText ?? ""
            // Store interim so it gets cleaned too
            if !rawText.isEmpty {
                LastTranscriptionService.shared.store(rawText)
            }
            let result = LastTranscriptionService.shared.lastText ?? lastText

            let escaped = result.replacingOccurrences(of: "\\", with: "\\\\")
                                .replacingOccurrences(of: "\"", with: "\\\"")
                                .replacingOccurrences(of: "\n", with: "\\n")
            self.sendResponse(connection: connection, status: 200, body: "{\"transcript\":\"\(escaped)\"}")
        }
    }

    private func handleStatus(connection: NWConnection) {
        Task { @MainActor in
            let isRecording = self.whisperState?.recordingState == .recording || self.whisperState?.recordingState == .paused
            let hasTranscript = !(LastTranscriptionService.shared.lastText ?? "").isEmpty
            self.sendResponse(connection: connection, status: 200, body: "{\"ok\":true,\"recording\":\(isRecording),\"hasTranscript\":\(hasTranscript)}")
        }
    }

    private func handleCancel(connection: NWConnection) {
        logger.notice("Cancel recording requested")
        sendResponse(connection: connection, status: 200, body: "{\"cancelled\":true}")

        Task { @MainActor in
            guard let whisperState = self.whisperState else { return }

            // Cancel used to throw the audio away with no transcription and no
            // message, so a mis-pressed Alt+C looked exactly like the app silently
            // failing — and a Send tap straight afterwards reported "nothing
            // transcribed" because there was nothing left to claim. Salvage the
            // words first: transcribe what was captured and keep it as the last
            // transcript (and on the clipboard) so the recording is recoverable.
            let wasRecording = whisperState.recordingState == .recording
                || whisperState.recordingState == .paused

            if wasRecording {
                let samples = await whisperState.streamingRecorder.getCurrentSamples()
                DictationAuditLog.shared.log("CANCEL_SALVAGE_START", [
                    "samples": samples.count,
                    "audioSeconds": Double(samples.count) / 16000.0,
                ])

                if samples.count > 16000,
                   let salvaged = await whisperState.transcribeCapturedSamples(samples) {
                    let text = salvaged.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        LastTranscriptionService.shared.store(text)
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(text, forType: .string)
                        DictationAuditLog.shared.log("CANCEL_SALVAGED", ["chars": text.count])
                        NotificationManager.shared.showNotification(
                            title: "Recording cancelled — your words are on the clipboard (Cmd+V) and ready to send.",
                            type: .warning,
                            duration: 6.0
                        )
                    }
                }
            }

            await whisperState.dismissMiniRecorder()
        }
    }

    private func handleLogTranscription(bodyString: String, connection: NWConnection) {
        guard let bodyData = bodyString.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
              let text = json["text"] as? String, !text.isEmpty else {
            sendResponse(connection: connection, status: 400, body: "{\"error\":\"text required\"}")
            return
        }

        guard let container = self.modelContainer else {
            logger.error("Log transcription failed: modelContainer is nil")
            sendResponse(connection: connection, status: 503, body: "{\"error\":\"not ready\"}")
            return
        }

        let duration = json["duration"] as? Double ?? 0
        let source = json["source"] as? String ?? "phone"

        // Support optional timestamp from caller (Unix epoch seconds).
        // Convert to Swift Date properly — callers send seconds-since-1970,
        // NOT seconds-since-reference-date (2001-01-01).
        let timestamp: Date
        if let epochSeconds = json["timestamp"] as? Double {
            timestamp = Date(timeIntervalSince1970: epochSeconds)
        } else {
            timestamp = Date()
        }

        logger.notice("Log transcription from \(source), timestamp: \(timestamp): \(text.prefix(50))...")

        Task.detached {
            let context = ModelContext(container)
            let newTranscription = Transcription(
                text: text,
                duration: duration,
                timestamp: timestamp,
                transcriptionModelName: source
            )
            context.insert(newTranscription)
            do {
                try context.save()
                self.logger.notice("Transcription saved via background context, timestamp=\(timestamp.timeIntervalSinceReferenceDate)")
            } catch {
                self.logger.error("Failed to save transcription: \(error.localizedDescription)")
            }
        }

        sendResponse(connection: connection, status: 200, body: "{\"logged\":true}")
    }

    private func handleClaim(bodyString: String, connection: NWConnection) {
        guard let bodyData = bodyString.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
              let cardId = json["cardId"] as? String else {
            sendResponse(connection: connection, status: 400, body: "{\"error\":\"cardId required\"}")
            return
        }

        logger.notice("Claim received for card: \(cardId)")

        // Return immediately — transcription happens async
        sendResponse(connection: connection, status: 200, body: "{\"claimed\":true,\"cardId\":\"\(cardId)\"}")

        // Fire-and-forget: stop recording, transcribe, send to presenter
        Task { @MainActor in
            await self.claimAndTranscribe(cardId: cardId)
        }
    }

    @MainActor
    private func claimAndTranscribe(cardId: String) async {
        guard let whisperState = whisperState else {
            logger.error("WhisperState not available")
            return
        }

        // Get current text or transcribe
        var text = ""
        var audioFile: String?

        if whisperState.recordingState == .recording || whisperState.recordingState == .paused {
            // A claim sends only the current segment, so only the newest file belongs to it.
            audioFile = whisperState.claimTakeFileNames().last
            // Claims are always a deliberate Send tap in the presenter, so this
            // legitimately takes over the recording. Record it, though: a claim
            // consumes a dictation that would otherwise have gone to the cursor,
            // and that is indistinguishable from a silent drop when reading logs
            // after the fact.
            DictationAuditLog.shared.log("CLAIM_TOOK_RECORDING", [
                "state": "\(whisperState.recordingState)",
                "userInitiated": whisperState.isUserInitiatedRecording,
            ])

            // Currently recording — stop, transcribe the audio
            logger.notice("Stopping recording for claim \(cardId)")
            text = await stopAndTranscribeLiveRecording(whisperState, includePausedSegments: false)

        } else {
            // Not recording — use last transcription if available
            text = LastTranscriptionService.shared.lastText ?? ""
        }

        guard !text.isEmpty else {
            // The presenter is left waiting with no reason given. Say so on screen:
            // the usual cause is that the recording was already cancelled or
            // consumed, which is invisible from the card's side.
            logger.notice("No text to send for claim \(cardId)")
            DictationAuditLog.shared.log("CLAIM_NOTHING_TO_SEND", ["cardId": cardId])
            NotificationManager.shared.showNotification(
                title: "Nothing to send — no recording was waiting. Record again, then tap Send.",
                type: .error,
                duration: 6.0
            )
            return
        }

        // Store as last transcription
        LastTranscriptionService.shared.store(text)

        // A claim consumes a recording that may well have been meant for the
        // cursor — the user dictates, then taps Send, and there is no way here to
        // tell which they intended. Put the words on the clipboard as well so a
        // mis-aimed send is a Cmd+V away from being recovered instead of gone.
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        DictationAuditLog.shared.log("CLAIM_TEXT_TO_CLIPBOARD", ["chars": text.count])

        // Save to SwiftData history
        if let container = self.modelContainer {
            let context = container.mainContext
            let newTranscription = Transcription(
                text: text,
                duration: 0,
                transcriptionModelName: "Presenter Claim",
                audioFileName: audioFile
            )
            context.insert(newTranscription)
            try? context.save()
        }

        // POST to presenter respond endpoint
        logger.notice("Sending response for card \(cardId): \(text.prefix(50))...")
        let (ok, detail) = await postToPresenter(cardId: cardId, text: text)
        DictationAuditLog.shared.log(ok ? "CLAIM_SEND_OK" : "CLAIM_SEND_FAILED",
                                     ["cardId": cardId, "detail": detail, "chars": text.count])
        if ok {
            // Josh 2026-11-30: the same "sent" sound as the notch house button, for
            // every send — cards, stewards, anything the presenter aims a claim at.
            // Played only once Homestead says the words landed, never on the tap.
            SoundManager.shared.playSendSound()
        } else {
            // .error plays the error sound and shows the toast.
            NotificationManager.shared.showNotification(
                title: "✗ Didn't send (\(detail)). Your words are on the clipboard — Cmd+V to resend.",
                type: .error, duration: 8.0)
        }
    }

    /// Stop the live recording, transcribe what was captured, and close the
    /// recorder. Returns "" when nothing usable was heard. Shared by /claim and
    /// the notch's Send to Homestead button so both stop the same way.
    ///
    /// `includePausedSegments`: segments already locked in by Pause live in
    /// `pausedSegments`, not in the audio buffer. The notch button keeps them;
    /// /claim keeps its long-standing behaviour (current segment only).
    @MainActor
    private func stopAndTranscribeLiveRecording(_ whisperState: WhisperState,
                                                includePausedSegments: Bool) async -> String {
        let earlier = includePausedSegments ? whisperState.pausedSegments : []

        // Get streaming interim if available
        let interim = whisperState.interimTranscription.trimmingCharacters(in: .whitespacesAndNewlines)

        // Stop recording
        await whisperState.stopStreamingTranscription()
        let samples = await whisperState.streamingRecorder.getCurrentSamples()
        _ = await whisperState.streamingRecorder.stopRecording()
        await whisperState.recorder.stopRecording()

        // Transcribe the captured audio
        var text = ""
        if samples.count > 16000 {
            if let transcribed = await whisperState.transcribeCapturedSamples(samples) {
                text = transcribed.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Fall back to streaming interim if transcription failed
        if text.isEmpty && !interim.isEmpty {
            text = interim
        }

        // Dismiss the recorder UI
        await whisperState.dismissMiniRecorder()

        let parts = (earlier + [text]).filter { !$0.isEmpty }
        return parts.joined(separator: "\n")
    }

    // MARK: - Send to Homestead (notch button)
    //
    // Josh 2026-11-26: the phone's floating "send to steward" circle, on the Mac.
    // While recording, one tap in the notch stops, transcribes and hands the
    // words to the Homestead steward, with no Homestead window open.
    //
    // Delivery reuses the desktop presenter's own steward-send route:
    // /api/presenter/respond with id `_walkie_<session>` puts the words on the
    // walkie queue for that session. With a sendId it waits for the real enqueue
    // and answers 200 {success:true, queue_id} or 500, so the result shown here
    // is Homestead's answer, not a guess.

    static let homesteadSteward = "holler-homestead"

    @MainActor
    func sendLiveRecording(toSession session: String, label: String) async {
        guard let whisperState = whisperState else { return }
        guard whisperState.recordingState == .recording || whisperState.recordingState == .paused else {
            NotificationManager.shared.showNotification(
                title: "Not recording — nothing to send to \(label).", type: .warning, duration: 3.0)
            return
        }
        DictationAuditLog.shared.log("NOTCH_SEND_START", ["target": session])

        let audioFiles = whisperState.claimTakeFileNames()
        let raw = await stopAndTranscribeLiveRecording(whisperState, includePausedSegments: true)
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            DictationAuditLog.shared.log("NOTCH_SEND_NOTHING", ["target": session])
            NotificationManager.shared.showNotification(
                title: "Didn't catch any words — nothing went to \(label).", type: .error, duration: 5.0)
            return
        }

        // Same safety net as /claim: if this never lands, the words are a Cmd+V away.
        LastTranscriptionService.shared.store(text)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let container = self.modelContainer {
            let context = container.mainContext
            context.insert(Transcription(text: text, duration: 0,
                                         transcriptionModelName: "Notch → \(session)",
                                         audioFileName: audioFiles.isEmpty ? nil : audioFiles.joined(separator: ",")))
            try? context.save()
        }

        NotificationManager.shared.showNotification(
            title: "Sending to \(label)…", type: .info, duration: 3.0)

        let sendId = "wv-" + UUID().uuidString.lowercased()
        let (ok, detail) = await postSteward(session: session, text: text, sendId: sendId)
        DictationAuditLog.shared.log(ok ? "NOTCH_SEND_OK" : "NOTCH_SEND_FAILED",
                                     ["target": session, "sendId": sendId, "detail": detail, "chars": text.count])
        let preview = text.count > 60 ? String(text.prefix(60)) + "…" : text
        if ok {
            // .success notifications are log-only in this app, so show the toast
            // and play the send sound directly — he has to SEE that it went.
            let title = "✓ Sent to \(label): \"\(preview)\""
            NotificationManager.shared.showNotification(title: title, type: .success, duration: 4.0)
            SoundManager.shared.playSendSound()
            NotificationManager.shared.showPeekToast(text: title, duration: 4.0)
        } else {
            NotificationManager.shared.showNotification(
                title: "✗ Didn't reach \(label) (\(detail)). Your words are on the clipboard — Cmd+V to resend.",
                type: .error, duration: 8.0)
        }
    }

    /// POST the words to a steward through Homestead. Returns (delivered, detail).
    private func postSteward(session: String, text: String, sendId: String) async -> (Bool, String) {
        guard let url = URL(string: "http://localhost:3005/api/presenter/respond") else { return (false, "bad url") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        let payload: [String: Any] = [
            "id": "_walkie_\(session)",
            "text": text,
            "button": "Reply",
            "sendId": sendId,
        ]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if (200..<300).contains(code), json?["success"] as? Bool == true {
                logger.notice("Notch send to \(session) delivered: \(String(describing: json?["queue_id"] ?? ""))")
                return (true, "queued")
            }
            logger.error("Notch send to \(session) refused: HTTP \(code)")
            return (false, "Homestead answered \(code)")
        } catch {
            logger.error("Notch send to \(session) failed: \(error.localizedDescription)")
            return (false, "Homestead not answering")
        }
    }

    /// POST a claim's words to /api/presenter/respond. Returns (delivered, detail).
    /// Homestead answers synchronously: 2xx with success:true only once the words
    /// reached the card or were enqueued for the steward; success:false, 4xx or
    /// 5xx when they did not (the presenter raises its own failure card then).
    private func postToPresenter(cardId: String, text: String) async -> (Bool, String) {
        guard let url = URL(string: "http://localhost:3005/api/presenter/respond") else { return (false, "bad url") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15

        let payload: [String: Any] = [
            "id": cardId,
            "text": text,
            "button": "Reply"
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            logger.notice("Presenter respond: HTTP \(code) success=\(String(describing: json?["success"] ?? "nil"))")
            if (200..<300).contains(code), json?["success"] as? Bool == true {
                return (true, String(describing: json?["routed"] ?? "card"))
            }
            if (200..<300).contains(code) { return (false, "Homestead couldn't deliver it") }
            return (false, "Homestead answered \(code)")
        } catch {
            logger.error("Failed to POST to presenter: \(error.localizedDescription)")
            return (false, "Homestead not answering")
        }
    }

    // MARK: - Browser origin bookkeeping
    //
    // The origin a connection's request was allowed under, echoed back in
    // Access-Control-Allow-Origin. Never "*": that let any website read /peek.
    private let originLock = NSLock()
    private var allowedOriginByConnection: [ObjectIdentifier: String] = [:]

    private func setAllowedOrigin(_ origin: String?, for connection: NWConnection) {
        guard let origin = origin else { return }
        originLock.lock(); allowedOriginByConnection[ObjectIdentifier(connection)] = origin; originLock.unlock()
    }

    private func takeAllowedOrigin(for connection: NWConnection) -> String? {
        originLock.lock(); defer { originLock.unlock() }
        return allowedOriginByConnection.removeValue(forKey: ObjectIdentifier(connection))
    }

    /// One line per refusal in ~/Library/Logs/WhisperVillage-origin-blocks.log.
    private func recordOriginBlock(request: String, reason: String) {
        let line = request.components(separatedBy: "\r\n").first ?? ""
        logger.warning("Refused browser request \(line, privacy: .public): \(reason, privacy: .public)")
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/WhisperVillage-origin-blocks.log")
        let entry = "\(ISO8601DateFormatter().string(from: Date())) \(line) \(reason)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(entry.data(using: .utf8)!); try? h.close()
        } else {
            try? entry.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func sendResponse(connection: NWConnection, status: Int, body: String) {
        let statusText: String
        switch status {
        case 200: statusText = "OK"
        case 400: statusText = "Bad Request"
        case 403: statusText = "Forbidden"
        case 404: statusText = "Not Found"
        default: statusText = "Error"
        }

        var cors = ""
        if let origin = takeAllowedOrigin(for: connection) {
            cors = "Access-Control-Allow-Origin: \(origin)\r\nVary: Origin\r\n"
                + "Access-Control-Allow-Methods: POST, GET, OPTIONS\r\n"
                + "Access-Control-Allow-Headers: Content-Type\r\n"
        }

        let response = "HTTP/1.1 \(status) \(statusText)\r\n"
            + "Content-Type: application/json\r\n"
            + cors
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n"
            + "\r\n"
            + body

        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
