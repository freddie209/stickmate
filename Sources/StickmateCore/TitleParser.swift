import Foundation

/// The result of turning a messy SoundCloud title into clean tags.
public struct ParsedTitle: Equatable, Sendable {
    public var artist: String
    /// Title including the mix name, e.g. "Strobe (Kölsch Remix)".
    public var title: String
    /// Just the mix/version part, e.g. "Kölsch Remix", "Extended Mix", or nil for an untagged original.
    public var version: String?

    public init(artist: String, title: String, version: String? = nil) {
        self.artist = artist
        self.title = title
        self.version = version
    }
}

/// Parses SoundCloud-style titles such as "Artist - Title (X Remix) [FREE DL]".
///
/// The uploader is often a label, a promo channel or the remixer, so the artist in the
/// title wins over the uploader. The uploader is only used when the title has no artist.
public enum TitleParser {

    /// Words that mark a bracketed part as a mix/version we must keep.
    static let versionWords = [
        "remix", "edit", "mix", "bootleg", "rework", "re-work", "flip", "vip", "dub",
        "version", "refix", "remake", "cover", "mashup", "blend", "instrumental", "acapella",
        "a cappella", "reprise", "remaster", "live", "extended", "intro", "outro", "rmx", "redux",
    ]

    /// Bracketed or trailing junk SoundCloud uploaders add.
    static let junkPatterns: [String] = [
        #"free\s*(dl|download|downlaod|d/l)"#, #"^free$"#, #"out\s*now"#, #"premiere"#,
        #"buy\s*=\s*free"#, #"click\s*buy"#, #"supported\s+by"#, #"exclusive"#,
        #"^\s*(hq|hd|320|320\s*kbps|wav)\s*$"#, #"download\s*link"#, #"link\s*in\s*(bio|description)"#,
        #"^\s*(clip|preview|snippet)\s*$"#, #"forthcoming"#, #"available\s+(now|on)"#,
    ]

    static let artistSeparators = [" - ", " – ", " — ", " -- ", " ‒ ", " ―  ", " ~ "]

    public static func parse(title rawTitle: String, uploader: String, publisherArtist: String? = nil) -> ParsedTitle {
        var t = normalizeSpaces(rawTitle)
        t = stripPrefixes(t)
        t = stripPipeSuffix(t)
        t = removeJunkBrackets(t)
        t = stripTrailingJunk(t)
        t = tidyBrackets(t)

        var artist: String?
        var title = t

        if let (left, right) = splitArtistTitle(t) {
            artist = left
            title = right
            // "Label - Artist ‘Title’": the quoted part is the title, the bit before it the artist.
            if let (qa, qt) = splitQuotedTitle(right) {
                artist = qa
                title = qt
            }
            // "Artist - Title - X Remix" → "Title (X Remix)"
            else if let (t2, v2) = splitArtistTitle(right), looksLikeVersion(v2), !t2.isEmpty {
                title = "\(t2) (\(v2))"
            }
        } else if let (qa, qt) = splitQuotedTitle(t) {
            // "Artist ‘Title’" uploaded by a label.
            artist = qa
            title = qt
        }

        title = removeJunkBrackets(title)
        title = cleanEdges(title)

        let resolvedArtist: String
        if let artist, !artist.isEmpty {
            resolvedArtist = normalizeFeat(cleanEdges(artist))
        } else if let p = publisherArtist?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
            resolvedArtist = p
        } else {
            resolvedArtist = cleanEdges(uploader
                .replacingOccurrences(of: #"\s*[\(\[]?\b(official|officiel)\b[\)\]]?\s*$"#, with: "",
                                      options: [.regularExpression, .caseInsensitive]))
        }

        // A dangling "Title feat. X" with no brackets: move feat into brackets for consistency.
        title = bracketTrailingFeat(title)
        title = normalizeFeat(title)

        return ParsedTitle(artist: resolvedArtist, title: title.isEmpty ? cleanEdges(rawTitle) : title,
                           version: extractVersion(title))
    }

    // MARK: - Pieces (internal so tests can poke them)

    static func normalizeSpaces(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripPrefixes(_ s: String) -> String {
        // "PREMIERE: ", "[Premiere] ", "Premiere | ", "FREE DL: "
        let pattern = #"^\s*[\[\(]?\s*(premiere|free\s*(dl|download)|exclusive|out\s*now|new)\s*[\]\)]?\s*[:|\-–]?\s+"#
        var r = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        // Leading track numbers: "10 - Artist - Title", "03. Artist - Title"
        r = r.replacingOccurrences(of: #"^\d{1,3}\s*(\.|-|–)\s+(?=.+\s[-–]\s)"#, with: "", options: .regularExpression)
        // Any ALL-CAPS tag word with a colon: "FAVTRACK: ", "TOP10: ", "HYPE: "
        r = r.replacingOccurrences(of: #"^[A-Z0-9+#!]{3,}\s*:\s+"#, with: "", options: .regularExpression)
        return r
    }

    /// "… snip", "… PREVIEW", "… **No.1 Beatport Chart", "… OUT NOW" at the end of a title.
    static func stripTrailingJunk(_ s: String) -> String {
        var r = s
        r = r.replacingOccurrences(of: #"\s*\*{2,}.*$"#, with: "", options: .regularExpression)
        r = r.replacingOccurrences(of: #"\s*(#|no\.?\s*)\s*1\b[^()\[\]]*\bchart\b.*$"#, with: "",
                                   options: [.regularExpression, .caseInsensitive])
        let trailing = #"\s+(snip|snippet|preview|clip|out\s*now|free\s*(dl|download)|buy\s*=\s*free(\s*dl)?)\s*[!.]*$"#
        var previous = ""
        while previous != r {
            previous = r
            r = r.replacingOccurrences(of: trailing, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return r
    }

    /// "( 5&Dime Edit )" → "(5&Dime Edit)"
    static func tidyBrackets(_ s: String) -> String {
        s.replacingOccurrences(of: #"([\(\[])\s+"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([\)\]])"#, with: "$1", options: .regularExpression)
    }

    /// "The Shapeshifters ‘Lola's Theme (VIP)’" → ("The Shapeshifters", "Lola's Theme (VIP)").
    static func splitQuotedTitle(_ s: String) -> (String, String)? {
        let pattern = #"^(.+?)\s+(?:‘(.+)’|“(.+)”|"(.+)"|'(.+)')$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let a = Range(m.range(at: 1), in: s) else { return nil }
        for g in 2...5 {
            if let r = Range(m.range(at: g), in: s) {
                let artist = String(s[a]).trimmingCharacters(in: .whitespaces)
                let title = String(s[r]).trimmingCharacters(in: .whitespaces)
                guard !artist.isEmpty, !title.isEmpty else { return nil }
                return (artist, title)
            }
        }
        return nil
    }

    /// "Artist - Title | Free Download" → drops everything after a pipe if it's junk.
    static func stripPipeSuffix(_ s: String) -> String {
        guard let r = s.range(of: " | ") ?? s.range(of: " // ") else { return s }
        let tail = String(s[r.upperBound...])
        if isJunk(tail) || tail.count < 3 { return String(s[..<r.lowerBound]) }
        return s
    }

    static func isJunk(_ text: String) -> Bool {
        let lower = text.lowercased()
        if looksLikeVersion(lower) && !lower.contains("free") { return false }
        return junkPatterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    static func looksLikeVersion(_ text: String) -> Bool {
        let lower = text.lowercased()
        return versionWords.contains { word in
            lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b"#, options: .regularExpression) != nil
        }
    }

    /// Removes (…) and […] groups whose contents are junk, keeping remix/edit groups.
    static func removeJunkBrackets(_ s: String) -> String {
        let pattern = #"\s*[\(\[\{]([^\)\]\}]*)[\)\]\}]"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        var result = s
        let matches = re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed()
        for m in matches {
            guard let whole = Range(m.range, in: result), let inner = Range(m.range(at: 1), in: result) else { continue }
            let content = String(result[inner])
            if isJunk(content) || content.trimmingCharacters(in: .whitespaces).isEmpty {
                result.removeSubrange(whole)
            }
        }
        return normalizeSpaces(result)
    }

    /// Splits on the first " - " style separator that is not inside brackets.
    static func splitArtistTitle(_ s: String) -> (String, String)? {
        var depth = 0
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if "([{".contains(c) { depth += 1 }
            if ")]}".contains(c) { depth = max(0, depth - 1) }
            if depth == 0 {
                for sep in artistSeparators {
                    let sepChars = Array(sep)
                    if i + sepChars.count <= chars.count, Array(chars[i..<(i + sepChars.count)]) == sepChars {
                        let left = String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
                        let right = String(chars[(i + sepChars.count)...]).trimmingCharacters(in: .whitespaces)
                        if !left.isEmpty && !right.isEmpty { return (left, right) }
                    }
                }
            }
            i += 1
        }
        return nil
    }

    static func normalizeFeat(_ s: String) -> String {
        s.replacingOccurrences(of: #"\b(ft\.?|feat\.?|featuring)\s+"#, with: "feat. ",
                               options: [.regularExpression, .caseInsensitive])
    }

    static func bracketTrailingFeat(_ s: String) -> String {
        // "Title feat. X" → "Title (feat. X)", but only if not already bracketed.
        let pattern = #"^(.+?)\s+(?:ft\.?|feat\.?|featuring)\s+([^\(\)\[\]]+?)(\s*[\(\[].*)?$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let base = Range(m.range(at: 1), in: s), let who = Range(m.range(at: 2), in: s) else { return s }
        var rest = ""
        if let r = Range(m.range(at: 3), in: s) { rest = String(s[r]) }
        return "\(s[base]) (feat. \(s[who].trimmingCharacters(in: .whitespaces)))\(rest)"
    }

    static func cleanEdges(_ s: String) -> String {
        var r = normalizeSpaces(s)
        let edge = CharacterSet(charactersIn: " -–—|:~*\"'")
        r = r.trimmingCharacters(in: edge)
        // Uploaders sometimes wrap the whole title in quotes.
        return r
    }

    /// Every bracketed group that looks like a version, in order.
    static func allVersions(_ title: String) -> [String] {
        let pattern = #"[\(\[]([^\)\]]+)[\)\]]"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: title, range: NSRange(title.startIndex..., in: title)).compactMap {
            Range($0.range(at: 1), in: title).map { String(title[$0]) }
        }.filter { looksLikeVersion($0) && !$0.lowercased().hasPrefix("feat") }
    }

    /// "PurpleDiscoMachine" → "Purple Disco Machine" (for searching other sites).
    public static func splitCamelCase(_ s: String) -> String {
        guard !s.contains(" "), s.count > 6 else { return s }
        return s.replacingOccurrences(of: #"(?<=[a-z])(?=[A-Z])"#, with: " ", options: .regularExpression)
    }

    /// The last bracketed group that looks like a version, e.g. "X Remix".
    static func extractVersion(_ title: String) -> String? {
        let pattern = #"[\(\[]([^\)\]]+)[\)\]]"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let groups = re.matches(in: title, range: NSRange(title.startIndex..., in: title)).compactMap {
            Range($0.range(at: 1), in: title).map { String(title[$0]) }
        }
        return groups.last { looksLikeVersion($0) && !$0.lowercased().hasPrefix("feat") }
    }
}


/// Search used for playlist lists: ignores case, accents and emoji; every typed word must appear.
public enum PlaylistSearch {
    public static func matches(_ title: String, query: String) -> Bool {
        let words = normalize(query).split(separator: " ")
        guard !words.isEmpty else { return true }
        let t = normalize(title)
        return words.allSatisfy { t.contains($0) }
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init).joined()
    }
}
