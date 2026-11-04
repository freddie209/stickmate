import Foundation

/// What changed between two ordered lists (playlists on SoundCloud, in rekordbox, on a USB…).
public struct ListDiff<ID: Hashable & Sendable>: Equatable, Sendable {
    public var added: [ID]          // in new order
    public var removed: [ID]        // in old order
    public var orderChanged: Bool   // order of the items present in both lists changed
    public var newOrder: [ID]

    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && !orderChanged }

    public init(old: [ID], new: [ID]) {
        // Duplicates in a playlist are kept once (first position wins), which matches rekordbox.
        let oldU = Self.unique(old), newU = Self.unique(new)
        let oldSet = Set(oldU), newSet = Set(newU)
        added = newU.filter { !oldSet.contains($0) }
        removed = oldU.filter { !newSet.contains($0) }
        let keptOld = oldU.filter { newSet.contains($0) }
        let keptNew = newU.filter { oldSet.contains($0) }
        orderChanged = keptOld != keptNew
        newOrder = newU
    }

    static func unique(_ list: [ID]) -> [ID] {
        var seen = Set<ID>()
        return list.filter { seen.insert($0).inserted }
    }
}

/// Checks a downloaded file is really the SoundCloud track we asked for.
public enum DownloadCheck {
    public enum Verdict: Equatable, Sendable {
        case ok
        case previewOnly          // we got the 30 s Go+ clip
        case lengthMismatch(expected: Double, actual: Double)
    }

    /// - Parameters:
    ///   - expectedSeconds: SoundCloud's full track duration.
    ///   - actualSeconds: what ffprobe measured.
    ///   - tolerance: allowed difference (default 2 s, a bit more for very long mixes).
    public static func verify(expectedSeconds: Double, actualSeconds: Double, tolerance: Double? = nil) -> Verdict {
        let tol = tolerance ?? max(2.0, expectedSeconds * 0.002)
        if abs(expectedSeconds - actualSeconds) <= tol { return .ok }
        if actualSeconds <= 31.5 && expectedSeconds > 45 { return .previewOnly }
        return .lengthMismatch(expected: expectedSeconds, actual: actualSeconds)
    }
}


/// Builds a playlist's new order from SoundCloud's, but keeps tracks that vanished from SoundCloud
/// entirely (deleted/private) at their old position, so a set never silently loses a track.
public enum OrderMerge {
    public static func merge(old: [String], soundcloud new: [String], gone: Set<String>) -> [String] {
        var result = new
        let newSet = Set(new)
        for (i, id) in old.enumerated() where gone.contains(id) && !newSet.contains(id) {
            // Insert after the nearest earlier neighbour that's still in the list.
            let before = old[..<i].reversed().first { result.contains($0) }
            let at = before.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(id, at: min(at, result.count))
        }
        return result
    }
}
