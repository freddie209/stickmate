import Foundation

/// Where a file came from and how good it really is. Always describes the *source*,
/// so a 128 kbps stream is never shown as anything better.
public struct AudioQuality: Codable, Hashable, Sendable {
    /// original = uploader's own file; stream = SoundCloud stream; attached = a file you added;
    /// youtube/bandcamp = a copy you approved for a locked track ("find elsewhere").
    public enum Origin: String, Codable, Sendable { case original, stream, attached, youtube, bandcamp }
    public enum Codec: String, Codable, Sendable { case wav, aiff, flac, alac, mp3, aac, opus, vorbis, other }

    public var origin: Origin
    public var codec: Codec
    /// Kilobits per second for lossy sources; nil for lossless.
    public var kbps: Int?

    public init(origin: Origin, codec: Codec, kbps: Int? = nil) {
        self.origin = origin
        self.codec = codec
        self.kbps = kbps
    }

    public var isLossless: Bool { [.wav, .aiff, .flac, .alac].contains(codec) }

    /// "Original WAV", "Original MP3 320", "AAC 256", "MP3 128".
    public var badge: String {
        let name: String = switch codec {
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .flac: "FLAC"
        case .alac: "ALAC"
        case .mp3: "MP3"
        case .aac: "AAC"
        case .opus: "Opus"
        case .vorbis: "Ogg"
        case .other: "Audio"
        }
        let rate = (isLossless || kbps == nil) ? "" : " \(Self.nominal(kbps!))"
        switch origin {
        case .original: return "Original \(name)\(rate)"
        case .attached: return "Own \(name)\(rate)"
        case .stream: return "\(name)\(rate)"
        case .youtube: return "YouTube \(name)\(rate)"
        case .bandcamp: return "Bandcamp \(name)\(rate)"
        }
    }

    /// Worth buying a better copy? Lossless is fine; MP3 ≥ 256 and AAC ≥ 256 are fine.
    public var isLowQuality: Bool {
        if isLossless { return false }
        guard let kbps else { return true }
        switch codec {
        case .mp3: return kbps < 250
        case .aac: return kbps < 250
        default: return true
        }
    }

    /// Snap a measured bitrate (e.g. 317) to the label people expect (320). Never rounds up a tier
    /// by more than a few percent, so 128 stays 128.
    static func nominal(_ kbps: Int) -> Int {
        let tiers = [64, 96, 128, 160, 192, 224, 256, 320]
        if let t = tiers.first(where: { abs($0 - kbps) <= max(4, $0 / 25) }) { return t }
        return kbps
    }
}

/// Which file format we write, given the source. Lossy sources are never re-encoded
/// unless the deck can't play them (Opus/Ogg).
public enum OutputPlan: Equatable, Sendable {
    case keep(ext: String)                  // copy/remux, no quality change
    case mp3(kbps: Int)                     // encode to MP3
    case aiff                               // lossless → AIFF

    public static func decide(source: AudioQuality, keepLosslessAsAIFF: Bool) -> OutputPlan {
        switch source.codec {
        case .wav, .aiff, .flac, .alac:
            return keepLosslessAsAIFF ? .aiff : .mp3(kbps: 320)
        case .mp3: return .keep(ext: "mp3")
        case .aac: return .keep(ext: "m4a")
        case .opus, .vorbis, .other:
            // CDJs can't play Opus/Ogg. Encode at the nearest MP3 tier at or above the source,
            // never higher than needed (Opus 64 → MP3 128 is the floor for decent MP3).
            let k = source.kbps ?? 128
            let tier = [128, 160, 192, 256, 320].first { $0 >= k } ?? 320
            return .mp3(kbps: tier)
        }
    }
}
