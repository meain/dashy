import AVFoundation
import Foundation

/// An installed voice the user can pick for reading aloud.
public struct SpeechVoiceInfo: Identifiable, Sendable, Hashable {
    public enum Quality: Int, Sendable { case standard = 1, enhanced = 2, premium = 3
        public var label: String { self == .premium ? "Premium" : self == .enhanced ? "Enhanced" : "Standard" }
    }
    public var id: String
    public var name: String
    public var language: String
    public var quality: Quality
}

public enum SpeechVoices {
    /// The voices worth offering: your system language, best quality first. The novelty voices (Bells, Zarvox,
    /// Whisper and friends) and the robotic Eloquence ones (Eddy, Flo, Grandma, Reed…) are left out.
    public static func available() -> [SpeechVoiceInfo] {
        let lang = (Locale.current.language.languageCode?.identifier ?? "en")
        return AVSpeechSynthesisVoice.speechVoices()
            .filter {
                $0.language.hasPrefix(lang) && !$0.identifier.hasPrefix("com.apple.speech.synthesis.voice.")
                    && !$0.identifier.hasPrefix("com.apple.eloquence.")
            }
            .map {
                SpeechVoiceInfo(id: $0.identifier, name: $0.name, language: $0.language,
                                quality: SpeechVoiceInfo.Quality(rawValue: $0.quality.rawValue) ?? .standard)
            }
            .sorted { ($1.quality.rawValue, $0.name) < ($0.quality.rawValue, $1.name) }
    }

    /// The sentence the voice preview speaks.
    public static let previewText = "The lock is released before the token is written. That is why the race only shows up under the race detector."
}
