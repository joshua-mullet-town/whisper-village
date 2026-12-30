import Foundation
import SwiftData

@Model
final class Transcription {
    var id: UUID
    var text: String
    var timestamp: Date
    var duration: TimeInterval
    var transcriptionModelName: String?
    /// File name(s) in the Recordings folder this text came from, comma-separated when the take was
    /// paused and resumed. nil for older texts and for texts that didn't come from this Mac's mic.
    var audioFileName: String?

    init(text: String, duration: TimeInterval, timestamp: Date = Date(), transcriptionModelName: String? = nil, audioFileName: String? = nil) {
        self.id = UUID()
        self.text = text
        self.timestamp = timestamp
        self.duration = duration
        self.transcriptionModelName = transcriptionModelName
        self.audioFileName = audioFileName
    }
}
