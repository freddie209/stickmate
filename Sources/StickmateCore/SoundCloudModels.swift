import Foundation

/// A playlist as Stickmate sees it: an ordered list of SoundCloud track IDs.
public struct SoundCloudPlaylist: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var uploader: String?
    public var url: String
    public var trackIDs: [String]
    public var trackURLs: [String: String]   // id → URL to fetch that exact track
    public var artworkURL: String?
}

/// One downloadable format offered for a track.
public struct SoundCloudFormat: Codable, Hashable, Sendable {
    public var formatID: String
    public var ext: String?
    public var acodec: String?
    public var abr: Double?
    public var proto: String?
    /// yt-dlp's preference; SoundCloud previews get -10.
    public var preference: Int? = nil

    /// Sent in pieces (HLS), so a half-finished download can't be resumed.
    public var isStreamedInPieces: Bool {
        (proto ?? "").lowercased().contains("m3u8") || formatID.lowercased().hasPrefix("hls")
    }

    /// A 30-second Go+ preview clip. Never saved.
    public var isPreview: Bool { formatID.lowercased().contains("preview") || (preference ?? 0) <= -10 }

    /// The uploader's own file ("download" format in yt-dlp).
    public var isOriginal: Bool { formatID == "download" }

    /// Our best guess at the source quality, before we probe the actual file.
    public var estimatedQuality: AudioQuality {
        if isOriginal {
            return AudioQuality(origin: .original, codec: Self.codec(acodec: acodec, ext: ext), kbps: abr.map { Int($0) })
        }
        return AudioQuality(origin: .stream, codec: Self.codec(acodec: acodec, ext: ext, id: formatID),
                            kbps: abr.map { Int($0.rounded()) } ?? Self.kbpsFromID(formatID))
    }

    static func codec(acodec: String?, ext: String?, id: String = "") -> AudioQuality.Codec {
        let s = [acodec, ext, id].compactMap { $0?.lowercased() }.joined(separator: " ")
        if s.contains("opus") { return .opus }
        if s.contains("aac") || s.contains("mp4a") || s.contains("m4a") { return .aac }
        if s.contains("mp3") { return .mp3 }
        if s.contains("flac") { return .flac }
        if s.contains("wav") { return .wav }
        if s.contains("aif") { return .aiff }
        if s.contains("alac") { return .alac }
        if s.contains("vorbis") || s.contains("ogg") { return .vorbis }
        return .other
    }

    /// "hls_aac_160k" → 160, "http_mp3_128" → 128 (also "hls_aac_256k").
    static func kbpsFromID(_ id: String) -> Int? {
        guard let m = id.range(of: #"(\d{2,3})k?$"#, options: .regularExpression) else { return nil }
        return Int(id[m].filter(\.isNumber))
    }
}

/// Everything we know about one SoundCloud track, from yt-dlp's JSON.
public struct SoundCloudTrack: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var uploader: String
    public var uploaderURL: String?
    public var durationSeconds: Double
    public var genre: String?
    public var year: Int?
    public var url: String
    public var artworkURL: String?
    public var description: String?
    public var formats: [SoundCloudFormat]
    /// SoundCloud encrypts this track for in-app playback only. Stickmate never tries to get round that.
    public var drmProtected: Bool = false

    /// SoundCloud only offers this account the 30-second preview (Go+ track, not signed in / no Go+).
    public var previewOnly: Bool { !formats.isEmpty && formats.allSatisfy(\.isPreview) }

    /// The uploader marked the upload itself as a snippet ("… snip", "… PREVIEW") — it may not be the full track.
    public var uploaderMarkedSnippet: Bool {
        title.range(of: #"\b(snip|snippet|preview|clip)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A "free download" that goes via a gate (Hypeddit, ToneDen…) instead of SoundCloud itself.
    public var externalDownloadURL: URL? { ExternalDownloadFinder.find(in: [title, description ?? ""]) }

    public var parsed: ParsedTitle { TitleParser.parse(title: title, uploader: uploader) }
}

/// Finds download-gate links in a track's title or description.
public enum ExternalDownloadFinder {
    static let gateHosts = ["hypeddit.com", "toneden.io", "gate.fm", "fanlink.to", "pumpyoursound.com",
                            "edmdistrict.com", "hive.co", "smarturl.it", "feature.fm", "ffm.to",
                            "dropbox.com", "drive.google.com", "wetransfer.com", "we.tl", "bandcamp.com"]

    public static func find(in texts: [String]) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts {
            let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for m in matches {
                guard let url = m.url, let host = url.host?.lowercased() else { continue }
                if gateHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return url }
            }
        }
        return nil
    }
}

/// Picks the best format: the uploader's original first, then the best stream.
public enum FormatChooser {
    public static func choose(_ formats: [SoundCloudFormat]) -> SoundCloudFormat? {
        let formats = formats.filter { !$0.isPreview }
        if let original = formats.first(where: \.isOriginal) { return original }
        // Streams. Prefer higher bitrate; at equal bitrate prefer AAC > MP3 > Opus (CDJs can't play Opus);
        // prefer progressive HTTP over HLS (one file, resumable).
        func rank(_ f: SoundCloudFormat) -> (Int, Int, Int) {
            let q = f.estimatedQuality
            let codecRank: Int = switch q.codec {
            case .aac: 3
            case .mp3: 2
            case .opus, .vorbis: 0
            default: 1
            }
            // Opus at 64 kbps is worse than MP3 128 regardless.
            let effective = (q.codec == .opus ? (q.kbps ?? 64) / 2 : (q.kbps ?? 0))
            let protoRank = (f.proto?.hasPrefix("http") == true && f.proto != "m3u8_native") ? 1 : 0
            return (effective, codecRank, protoRank)
        }
        return formats.filter { $0.acodec != "none" }.max { rank($0) < rank($1) }
    }
}

// MARK: - Decoding yt-dlp JSON

extension SoundCloudTrack {
    /// Builds a track from yt-dlp's `-J` output for a single SoundCloud track.
    public init(ytdlpJSON data: Data) throws {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StickmateError.badResponse("track info wasn't JSON")
        }
        try self.init(ytdlp: obj)
    }

    init(ytdlp obj: [String: Any]) throws {
        guard let id = (obj["id"] as? String) ?? (obj["id"] as? Int).map(String.init) else {
            throw StickmateError.badResponse("track had no id")
        }
        self.id = id
        title = obj["title"] as? String ?? "Untitled"
        uploader = obj["uploader"] as? String ?? ""
        uploaderURL = obj["uploader_url"] as? String
        durationSeconds = (obj["duration"] as? Double) ?? Double(obj["duration"] as? Int ?? 0)
        genre = (obj["genres"] as? [String])?.first ?? obj["genre"] as? String
        if let d = obj["upload_date"] as? String, d.count >= 4 { year = Int(d.prefix(4)) }
        url = obj["webpage_url"] as? String ?? obj["original_url"] as? String ?? ""
        description = obj["description"] as? String
        // Highest-resolution artwork: SoundCloud's "original", else the biggest thumbnail.
        let thumbs = obj["thumbnails"] as? [[String: Any]] ?? []
        if let original = thumbs.first(where: { ($0["id"] as? String) == "original" })?["url"] as? String {
            artworkURL = original
        } else {
            artworkURL = thumbs.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }?["url"] as? String
                ?? obj["thumbnail"] as? String
        }
        formats = (obj["formats"] as? [[String: Any]] ?? []).map {
            SoundCloudFormat(formatID: $0["format_id"] as? String ?? "",
                             ext: $0["ext"] as? String,
                             acodec: $0["acodec"] as? String,
                             abr: ($0["abr"] as? Double) ?? ($0["abr"] as? Int).map(Double.init),
                             proto: $0["protocol"] as? String,
                             preference: $0["preference"] as? Int)
        }
    }
}

extension SoundCloudPlaylist {
    /// Builds a playlist from yt-dlp's `-J --flat-playlist` output. Entry order = playlist order.
    public init(ytdlpJSON data: Data) throws {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StickmateError.badResponse("playlist info wasn't JSON")
        }
        id = (obj["id"] as? String) ?? (obj["id"] as? Int).map(String.init) ?? UUID().uuidString
        title = obj["title"] as? String ?? "Untitled playlist"
        uploader = obj["uploader"] as? String
        url = obj["webpage_url"] as? String ?? obj["original_url"] as? String ?? ""
        artworkURL = (obj["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        var ids: [String] = [], urls: [String: String] = [:]
        for e in obj["entries"] as? [[String: Any]] ?? [] {
            // A Likes page mixes tracks and liked playlists; only tracks belong in the track list.
            if let u = e["url"] as? String, u.contains("/sets/") { continue }
            guard let eid = (e["id"] as? String) ?? (e["id"] as? Int).map(String.init) else { continue }
            ids.append(eid)
            urls[eid] = (e["url"] as? String) ?? "https://api.soundcloud.com/tracks/\(eid)"
        }
        trackIDs = ids
        trackURLs = urls
    }
}


/// A playlist offered in Manage Playlists (before it's added to the library).
public struct PlaylistSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String { url }
    public var title: String
    public var url: String
    public var uploader: String?
    public var kind: PlaylistRecord.Kind

    public init(title: String, url: String, uploader: String?, kind: PlaylistRecord.Kind) {
        self.title = title; self.url = url; self.uploader = uploader; self.kind = kind
    }
}
