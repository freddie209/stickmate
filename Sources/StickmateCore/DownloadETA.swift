import Foundation

/// Rough "time left" for downloads, from how fast the last few tracks finished.
public struct DownloadETA: Sendable, Equatable {
    /// When recent tracks finished (newest last).
    private(set) var finished: [Date] = []
    /// Only the latest tracks count, so a faster or slower Wi-Fi shows up quickly.
    static let window = 30
    /// A pause this long (e.g. the Mac slept) starts the measuring again.
    static let restartAfter: TimeInterval = 10 * 60
    /// Tracks to measure before guessing.
    static let minimumTracks = 4

    public init() {}

    public mutating func trackFinished(at date: Date = Date()) {
        if let last = finished.last, date.timeIntervalSince(last) > Self.restartAfter { finished.removeAll() }
        finished.append(date)
        if finished.count > Self.window { finished.removeFirst(finished.count - Self.window) }
    }

    public mutating func reset() { finished.removeAll() }

    /// Seconds per track lately, or nil until there's enough to go on.
    public func secondsPerTrack(now: Date = Date()) -> Double? {
        guard finished.count >= Self.minimumTracks, let first = finished.first else { return nil }
        // Counting up to now (not just the last finished track) means a stall makes the estimate grow.
        let span = max(now, finished.last ?? now).timeIntervalSince(first)
        guard span > 0 else { return nil }
        return span / Double(finished.count - 1)
    }

    /// "About 25 min left" for `remaining` tracks, or nil if it can't tell yet.
    public func timeLeft(remaining: Int, now: Date = Date()) -> String? {
        guard remaining > 0, let each = secondsPerTrack(now: now) else { return nil }
        return Self.describe(seconds: each * Double(remaining))
    }

    /// Round, friendly wording — it's an estimate, so no seconds.
    public static func describe(seconds s: Double) -> String {
        let minutes = Int((s / 60).rounded())
        switch minutes {
        case ..<1: return "Less than a minute left"
        case 1: return "About 1 min left"
        case 2..<10: return "About \(minutes) min left"
        case 10..<60: return "About \(Int((Double(minutes) / 5).rounded()) * 5) min left"
        default:
            let quarter = Int((Double(minutes) / 15).rounded()) * 15     // nearest 15 min
            let h = quarter / 60, m = quarter % 60
            return m == 0 ? "About \(h) hr left" : "About \(h) hr \(m) min left"
        }
    }

    /// Tracks a sync would still try to download (same rule as the sync itself).
    public static func waitingToDownload(_ tracks: [TrackRecord]) -> Int {
        tracks.filter { t in
            guard !t.hasFile, !t.isLocal else { return false }
            switch t.status {
            case .unavailable, .externalDownload: return false
            default: return true
            }
        }.count
    }
}
