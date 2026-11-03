import Foundation

/// A possible copy of a locked SoundCloud track found on another site.
public struct AltCandidate: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable { case youtube, bandcamp }
    public var source: Source
    public var url: String
    public var title: String
    public var channel: String          // YouTube channel / Bandcamp artist
    public var durationSeconds: Double?

    public init(source: Source, url: String, title: String, channel: String, durationSeconds: Double?) {
        self.source = source; self.url = url; self.title = title; self.channel = channel
        self.durationSeconds = durationSeconds
    }
}

/// How well a candidate matches. Nothing is ever saved without the user approving it;
/// this only decides what to show and in what order.
public enum AltVerdict: Equatable, Sendable {
    case strong                         // same mix, length within a few seconds
    case possible(String)               // same mix, but something to check (shown with the reason)
    case rejected(String)               // never shown as an option

    public var isOffered: Bool { if case .rejected = self { false } else { true } }
}

/// Strict, remix-aware matching. The rule that matters most: **a remix never matches the
/// original, and one remixer's version never matches another's.**
public enum AltMatcher {
    public struct Target: Sendable {
        public var artist: String
        public var title: String          // including the mix, e.g. "Stupidisco (David Penn Remix)"
        public var durationSeconds: Double
        public init(artist: String, title: String, durationSeconds: Double) {
            self.artist = artist; self.title = title; self.durationSeconds = durationSeconds
        }
    }

    /// Length within this is "strong"; up to `possibleTolerance` is "possible" (YouTube uploads
    /// sometimes add a second or two of silence or a short intro).
    public static let strongTolerance = 4.0
    public static let possibleTolerance = 10.0

    /// Words that mean "this is a different recording" unless the SoundCloud title has them too.
    static let differentRecording = [
        "live", "cover", "karaoke", "instrumental", "acapella", "a cappella", "sped up", "speed up",
        "slowed", "nightcore", "reverb", "8d", "mashup", "megamix", "mixed", "continuous", "1 hour",
        "loop", "reaction", "tutorial", "lyrics video", "piano version", "acoustic", "remake", "bootleg",
        "vip", "dub", "reprise", "edit", "bass boosted", "boosted", "ai treatment", "ai remix", "ai cover",
        "ai version", "8d audio", "remastered by", "pitched", "chipmunk", "daycore", "extended loop",
    ]

    /// Labels that may only mean a different length cut, not a different recording.
    static let softDifferences: Set<String> = ["edit"]

    /// Mix-type words. Everything else in a version is the remixer's name.
    static let mixTypeWords: Set<String> = [
        "remix", "rmx", "mix", "edit", "rework", "re", "work", "refunk", "flip", "bootleg", "version",
        "vip", "dub", "refix", "remake", "extended", "radio", "club", "original", "full", "long",
        "short", "instrumental", "remaster", "remastered", "re-edit", "reedit", "redux", "vocal",
    ]
    /// Words that only describe length/format, not who made it.
    static let lengthWords: Set<String> = ["extended", "radio", "club", "full", "long", "short", "original", "mix", "version", "vocal"]

    public static func judge(_ c: AltCandidate, target: Target) -> AltVerdict {
        let channel = cleanChannel(c.channel)
        let cleaned = stripVideoJunk(c.title)
        var parsed = TitleParser.parse(title: cleaned, uploader: channel)
        let want = TitleParser.parse(title: target.title, uploader: target.artist)
        // "Title (Remix) - Artist": swap if the "artist" part is really the song title.
        if similarity(baseTitle(parsed.title), baseTitle(want.title)) < 0.5,
           similarity(baseTitle(parsed.artist), baseTitle(want.title)) >= 0.85 {
            parsed = ParsedTitle(artist: baseTitle(parsed.title), title: parsed.artist,
                                 version: TitleParser.extractVersion(parsed.artist))
        }

        // 1. Different recordings (live, sped up, cover…) — unless that's what we want.
        let candText = normalize(c.title)
        let wantText = normalize(target.artist + " " + target.title)
        var softNote: String?
        for w in differentRecording where contains(candText, w) && !contains(wantText, w) {
            // "Edit" can just mean a shorter cut; if the length matches yours exactly, it's probably yours.
            if softDifferences.contains(w), let d = c.durationSeconds, abs(d - target.durationSeconds) <= 2 {
                softNote = "Labelled “\(w)” – but the length matches yours exactly"
                continue
            }
            return .rejected("It's a “\(w)” version")
        }

        // 2. Same mix?
        let wantMix = mixSignature(want.version)
        var candMix = mixSignature(parsed.version)
        if softNote != nil, wantMix.remixer.isEmpty == false, candMix.remixer.isEmpty {
            // "(Mousse T's Feel Love Mix) (Edit)": the last bracket is "Edit"; use the remix bracket instead.
            let brackets = TitleParser.allVersions(parsed.title)
            if let named = brackets.first(where: { !mixSignature($0).remixer.isEmpty }) { candMix = mixSignature(named) }
        }
        if softNote != nil { candMix.kind = wantMix.kind }
        if wantMix.remixer != candMix.remixer {
            switch (wantMix.remixer.isEmpty, candMix.remixer.isEmpty) {
            case (true, false): return .rejected("It's a remix (\(parsed.version ?? "")), you want the original")
            case (false, true): return .rejected("It's the original, you want the \(want.version ?? "remix")")
            default: return .rejected("Different remix: \(parsed.version ?? "?")")
            }
        }
        if wantMix.kind != candMix.kind {
            return .rejected("Different version type: \(parsed.version ?? "original") vs \(want.version ?? "original")")
        }

        // 3. Same song and artist?
        let titleScore = similarity(baseTitle(parsed.title), baseTitle(want.title))
        guard titleScore >= 0.85 else { return .rejected("Different title") }
        var artistScore = max(similarity(parsed.artist, want.artist), similarity(channel, want.artist),
                              tokenContainment(want.artist, in: parsed.artist + " " + channel))
        // "PurpleDiscoMachine" = "Purple Disco Machine"
        let squash = { (x: String) in normalize(x).replacingOccurrences(of: " ", with: "") }
        if !squash(want.artist).isEmpty,
           squash(parsed.artist).contains(squash(want.artist)) || squash(channel).contains(squash(want.artist))
            || squash(want.artist).contains(squash(channel)) && squash(channel).count >= 5 {
            artistScore = 1
        }
        // 4. Same length?
        guard let d = c.durationSeconds, d > 0 else {
            return artistScore >= 0.6 ? .possible("Length unknown – check it") : .rejected("Different artist")
        }
        let diff = abs(d - target.durationSeconds)
        if diff > possibleTolerance { return .rejected(String(format: "Length differs by %.0f s", diff)) }
        if artistScore < 0.6 {
            // Same title, same mix, same length to the second, but an unknown uploader with no artist
            // in the title: offer it, flagged, since the user approves every copy anyway.
            let artistMissing = similarity(parsed.artist, channel) >= 0.99 || parsed.artist.isEmpty
            if artistMissing && diff <= strongTolerance && !wantMix.remixer.isEmpty || artistMissing && diff <= 2 {
                return .possible("Uploaded by \(c.channel) – check it's the right artist")
            }
            return .rejected("Different artist")
        }

        // Extended vs radio: only the length can tell, and it just did. Mention it if the labels differ.
        if wantMix.length != candMix.length && diff > strongTolerance {
            return .possible("Labelled \(parsed.version ?? "original") – length is close but check it")
        }
        if diff > strongTolerance { return .possible(String(format: "Length differs by %.0f s", diff)) }
        if let softNote { return .possible(softNote) }
        return .strong
    }

    // MARK: - Pieces (internal for tests)

    struct MixSignature: Equatable {
        var remixer: Set<String>   // normalised name words; empty = original
        var kind: String           // "remix", "edit", "dub", "vip", "bootleg", "" for original
        var length: String         // "extended", "radio", ""
    }

    static func mixSignature(_ version: String?) -> MixSignature {
        guard let version else { return MixSignature(remixer: [], kind: "", length: "") }
        let words = normalize(version).split(separator: " ").map(String.init)
        var remixer = Set<String>()
        var kind = ""
        var length = ""
        for w in words {
            switch w {
            case "remix", "rmx", "refunk", "rework", "flip", "refix", "remake", "redux": kind = "remix"
            case "edit", "reedit", "re-edit": if kind.isEmpty { kind = "edit" }
            case "bootleg": kind = "bootleg"
            case "dub": kind = "dub"
            case "vip": kind = "vip"
            case "extended", "club", "full", "long": length = "extended"
            case "radio", "short": length = "radio"
            default:
                if !mixTypeWords.contains(w) && !["the", "s", "and", "x", "vs", "feat", "ft"].contains(w) {
                    remixer.insert(w)
                }
            }
        }
        if remixer.isEmpty {
            // "Extended Mix" / "Original Mix" / "Radio Edit" with no name = the original recording.
            if kind == "edit" && version.lowercased().contains("radio edit") { kind = "" }
        } else if kind.isEmpty {
            // A named "… Mix" / "… Version" ("Mousse T's Feel Love Mix") is someone's remix.
            kind = "remix"
        }
        return MixSignature(remixer: remixer, kind: kind, length: length)
    }

    /// Removes YouTube decorations: "(Official Video)", "[HQ]", "| Lyrics", "(Audio)".
    static func stripVideoJunk(_ s: String) -> String {
        var r = s
        let junk = #"\s*[\(\[]\s*(official\s*)?(music\s*)?(video|audio|visuali[sz]er|lyric[s]?\s*video|lyrics?|hq|hd|4k|1080p|out\s*now|free\s*download|premiere)\s*[\)\]]"#
        r = r.replacingOccurrences(of: junk, with: "", options: [.regularExpression, .caseInsensitive])
        r = r.replacingOccurrences(of: #"\s*\|.*$"#, with: "", options: .regularExpression)
        return r
    }

    /// "Purple Disco Machine - Topic" → "Purple Disco Machine"; "SomeArtistVEVO" → "SomeArtist".
    static func cleanChannel(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*-\s*Topic$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"VEVO$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*(official|music|records|recordings)$"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
    }

    static func baseTitle(_ title: String) -> String {
        title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: #"[^a-z0-9 ]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func contains(_ haystack: String, _ word: String) -> Bool {
        (" " + haystack + " ").contains(" " + normalize(word) + " ")
    }

    /// Token-set similarity (Dice coefficient on words), 0…1.
    static func similarity(_ a: String, _ b: String) -> Double {
        let ta = Set(normalize(a).split(separator: " ")), tb = Set(normalize(b).split(separator: " "))
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        return 2.0 * Double(ta.intersection(tb).count) / Double(ta.count + tb.count)
    }

    /// Fraction of `needle`'s words found in `haystack`.
    static func tokenContainment(_ needle: String, in haystack: String) -> Double {
        let n = Set(normalize(needle).split(separator: " ")), h = Set(normalize(haystack).split(separator: " "))
        guard !n.isEmpty else { return 0 }
        return Double(n.intersection(h).count) / Double(n.count)
    }
}
