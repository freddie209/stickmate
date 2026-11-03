import Foundation

/// Downloads many tracks in parallel (default 4 at a time — fast, but gentle on SoundCloud),
/// retrying temporary failures with a growing pause.
public struct Downloader: Sendable {
    public var processor: TrackProcessor
    public var maxParallel: Int
    public var retries: Int

    public init(processor: TrackProcessor, maxParallel: Int = 4, retries: Int = 3) {
        self.processor = processor
        self.maxParallel = max(1, maxParallel)
        self.retries = retries
    }

    /// Processes every track of the playlist that isn't already in `skip` (already downloaded).
    public func run(playlist: SoundCloudPlaylist, skip: Set<String> = [],
                    log: @escaping @Sendable (String) -> Void = { _ in },
                    onStart: @escaping @Sendable (String) -> Void = { _ in },
                    onResult: @escaping @Sendable (String, LibraryTrack) -> Void = { _, _ in }) async throws -> [String: LibraryTrack] {
        let todo = playlist.trackIDs.filter { !skip.contains($0) }
        var results: [String: LibraryTrack] = [:]
        try await withThrowingTaskGroup(of: (String, LibraryTrack).self) { group in
            var iterator = todo.makeIterator()
            func addNext() -> Bool {
                guard let id = iterator.next() else { return false }
                let url = playlist.trackURLs[id] ?? "https://api.soundcloud.com/tracks/\(id)"
                group.addTask { onStart(id); return (id, await processWithRetry(url: url, log: log)) }
                return true
            }
            for _ in 0..<maxParallel { if !addNext() { break } }
            while let (id, track) = try await group.next() {
                results[id] = track
                onResult(id, track)
                log("  \(track.status == .downloaded ? "✓" : "✗") \(track.artist) – \(track.title): \(track.status.label)")
                _ = addNext()
            }
        }
        return results
    }

    func processWithRetry(url: String, log: @Sendable (String) -> Void) async -> LibraryTrack {
        var attempt = 0
        while true {
            let t = await processor.process(trackURL: url, log: log)
            guard case .failed = t.status, attempt < retries, !Task.isCancelled else { return t }
            attempt += 1
            try? await Task.sleep(for: .seconds(Double(attempt * attempt) * 2))
        }
    }
}
