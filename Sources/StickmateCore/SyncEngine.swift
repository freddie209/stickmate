import Foundation

/// Keeps the library in step with SoundCloud. One instance per app.
public actor SyncEngine {
    public let store: LibraryStore
    public var settings: ProcessorSettings
    let tokenProvider: @Sendable () -> String?
    let media = Media()
    /// A music-folder check is running / another was asked for meanwhile.
    var scanningMyMusic = false
    var rescanMyMusic = false

    /// Called (on any thread) whenever something in the library changed, so the UI can refresh.
    let onChange: @Sendable (Change) -> Void

    public enum Change: Sendable {
        case playlists
        case track(String)
        case progress(playlistID: String, done: Int, total: Int)
        case working(trackID: String, Bool)
    }

    public init(store: LibraryStore, settings: ProcessorSettings = ProcessorSettings(),
                tokenProvider: @escaping @Sendable () -> String?, onChange: @escaping @Sendable (Change) -> Void) {
        self.store = store
        self.settings = settings
        self.tokenProvider = tokenProvider
        self.onChange = onChange
    }

    var client: SoundCloudClient { SoundCloudClient(oauthToken: tokenProvider()) }
    var processor: TrackProcessor { TrackProcessor(client: client, media: media, settings: settings) }

    // MARK: Playlists

    /// Adds (or re-reads) a playlist from its link and keeps it synced.
    @discardableResult
    public func addPlaylist(url: String, kind: PlaylistRecord.Kind = .link, synced: Bool = true) async throws -> PlaylistRecord {
        let pl = try await client.playlist(url: url)
        var rec = (try? store.playlists().first { $0.id == pl.id }) ?? PlaylistRecord(
            id: pl.id, title: pl.title, url: pl.url.isEmpty ? url : pl.url, uploader: pl.uploader, artworkURL: pl.artworkURL,
            kind: kind, trackCount: pl.trackIDs.count, isSynced: synced, sortIndex: (try? store.playlists().count) ?? 0)
        rec.title = pl.title
        rec.isSynced = rec.isSynced || synced
        try store.upsert(rec)
        try placeholderTracks(for: pl)
        let hidden = try store.hiddenTrackIDs(in: pl.id)
        try store.setOrder(playlistID: pl.id, trackIDs: pl.trackIDs.filter { !hidden.contains($0) })
        onChange(.playlists)
        return rec
    }

    /// Re-reads the order from SoundCloud and downloads anything missing. Never re-downloads what you have.
    public func sync(playlistID: String, retryLocked: Bool = false) async throws {
        guard let rec = try store.playlists().first(where: { $0.id == playlistID }) else { return }
        // Files on this Mac: nothing to fetch from SoundCloud.
        if rec.kind == .folder { await refreshMyMusicFolder(); return }
        guard rec.kind != .local else { return }
        let pl = try await client.playlist(url: rec.url)
        try placeholderTracks(for: pl)

        // Tracks that left the playlist: removed on purpose, or deleted from SoundCloud altogether?
        let oldOrder = try store.trackIDs(in: playlistID)
        let newSet = Set(pl.trackIDs)
        var keepInPlace = Set<String>()
        var removed: [String] = []
        for id in oldOrder where !newSet.contains(id) {
            guard var t = try store.track(id), t.hasFile else { removed.append(id); continue }
            switch await existsOnSoundCloud(t) {
            case .gone:
                keepInPlace.insert(id)
                if !t.goneFromSoundCloud {
                    t.goneFromSoundCloud = true
                    t.note = "Gone from SoundCloud – your copy is kept."
                    try store.upsert(t)
                    store.log("\(t.artist) – \(t.title)", "Deleted or made private on SoundCloud. Your copy is kept in “\(rec.title)”.", trackID: id)
                }
            case .unknown:
                keepInPlace.insert(id)       // couldn't check (offline?) — never remove on a guess
            case .exists:
                removed.append(id)
            }
        }
        // Tracks you removed in Stickmate stay removed, whatever SoundCloud says.
        let hidden = try store.hiddenTrackIDs(in: playlistID)
        let order = OrderMerge.merge(old: oldOrder, soundcloud: pl.trackIDs, gone: keepInPlace).filter { !hidden.contains($0) }
        try store.setOrder(playlistID: playlistID, trackIDs: order)
        if !removed.isEmpty {
            try store.markRemoved(removed)
            store.log(rec.title, "\(removed.count) track(s) were removed from this playlist on SoundCloud. Files not used elsewhere are in Removed for \(settings.removedBinDays) days.")
        }
        var r = rec
        r.trackCount = order.count
        try store.upsert(r)
        onChange(.playlists)

        let tracks = try store.tracks(in: playlistID)
        let todo = tracks.filter { t in
            if t.hasFile { return false }
            switch t.status {
            case .unavailable, .externalDownload: return retryLocked
            default: return true
            }
        }
        var subset = pl
        subset.trackIDs = todo.map(\.id)
        let total = todo.count
        let counter = Counter()
        let store = self.store, onChange = self.onChange
        let settings = self.settings
        _ = try await Downloader(processor: processor, maxParallel: 4).run(
            playlist: subset,
            onStart: { id in onChange(.working(trackID: id, true)) },
            onResult: { id, lt in
                Task { await Self.save(lt, store: store, settings: settings, onChange: onChange) }
                let n = counter.increment()
                onChange(.progress(playlistID: playlistID, done: n, total: total))
            })
        r.lastSyncedAt = Date()
        try store.upsert(r)
        onChange(.playlists)
        await searchLockedTracks(in: playlistID)
    }

    // MARK: Find elsewhere, in the background

    /// Searches for copies of locked tracks that haven't been searched recently. Results wait in Review;
    /// nothing is downloaded without approval.
    public func searchLockedTracks(in playlistID: String, maxSearches: Int = 25) async {
        guard let tracks = try? store.tracks(in: playlistID) else { return }
        let recent = Date().addingTimeInterval(-7 * 86_400)
        var done = 0
        for t in tracks where !t.hasFile && t.isLockedStatus {
            if let last = try? store.lastSearched(t.id), last > recent { continue }
            guard done < maxSearches else { break }
            done += 1
            let offered: [AltSourceFinder.Result]
            do {
                offered = try await findElsewhere(trackID: t.id).offered
            } catch {
                store.log("\(t.artist) – \(t.title)", "Couldn't search for a copy: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)", trackID: t.id)
                continue
            }
            let recs = offered.prefix(3).enumerated().map { i, r in
                MatchRecord(trackID: t.id, rank: i, source: r.candidate.source.rawValue, url: r.candidate.url,
                            title: r.candidate.title, channel: r.candidate.channel, durationSeconds: r.candidate.durationSeconds,
                            strong: r.verdict == .strong,
                            note: { if case .possible(let why) = r.verdict { return why }; return nil }(),
                            searchedAt: Date())
            }
            try? store.saveMatches(Array(recs), for: t.id)
            onChange(.track(t.id))
        }
    }

    /// Uses the best match for every locked track whose best match is "strong". Returns how many were saved.
    public func approveAllStrong() async -> Int {
        guard let pending = try? store.pendingReview() else { return 0 }
        var n = 0
        for (t, m) in pending {
            guard let best = m.first, best.strong, !attaching.contains(t.id) else { continue }
            onChange(.working(trackID: t.id, true))
            try? await attach(candidate: best.candidate, toTrack: t.id)
            onChange(.working(trackID: t.id, false))
            if (try? store.track(t.id))?.hasFile == true {
                try? store.clearMatches(for: t.id)
                n += 1
            }
        }
        return n
    }

    /// A playable link for previewing a match inside the app (audio only, nothing saved).
    public func previewURL(for candidate: AltCandidate) async throws -> URL {
        let out = try await client.ytdlp(["-g", "-f", "bestaudio[ext=m4a]/bestaudio", "--no-playlist", candidate.url])
        guard let line = String(decoding: out.stdout, as: UTF8.self).split(separator: "\n").first,
              let url = URL(string: String(line)) else { throw StickmateError.badResponse("No preview available") }
        return url
    }

    /// Unticks a playlist. If `deleteFiles`, removes files of tracks that aren't in any other synced playlist.
    public func untick(playlistID: String, deleteFiles: Bool) throws -> Int {
        try store.setSynced(playlistID, false)
        var deleted = 0
        if deleteFiles {
            let ids = try store.trackIDs(in: playlistID)
            let keep = try store.trackIDsKept(excluding: playlistID)
            for id in RemovalPlanner.filesToDelete(playlistTracks: ids, keptByOthers: keep) {
                guard var t = try store.track(id), let file = t.file else { continue }
                if let u = LibraryPaths.deletableURL(forFile: file, musicDirectory: settings.musicDirectory) { try? FileManager.default.removeItem(at: u) }
                t.file = nil
                t.status = .failed("Not downloaded (playlist unticked)")
                try store.upsert(t)
                deleted += 1
            }
        }
        onChange(.playlists)
        return deleted
    }

    enum Existence { case exists, gone, unknown }

    /// Is the track still on SoundCloud? (Used only for tracks that left a playlist.)
    func existsOnSoundCloud(_ t: TrackRecord) async -> Existence {
        do {
            _ = try await client.track(url: t.url)
            return .exists
        } catch StickmateError.trackUnavailable(let why) where why.contains("deleted") {
            return .gone
        } catch {
            return .unknown
        }
    }

    /// Deletes files that have been in the Removed bin longer than the setting allows.
    @discardableResult
    public func purgeRemovedBin() throws -> Int {
        let expired = try store.expiredRemoved(days: settings.removedBinDays)
        for t in expired { try deleteFile(of: t, reason: "Deleted after \(settings.removedBinDays) days in Removed") }
        if !expired.isEmpty { onChange(.playlists) }
        return expired.count
    }

    public func deleteRemovedNow(_ id: String) throws {
        guard let t = try store.track(id) else { return }
        try deleteFile(of: t, reason: "Deleted from Removed")
        onChange(.playlists)
    }

    func deleteFile(of t: TrackRecord, reason: String) throws {
        var t = t
        if let f = t.file, let u = LibraryPaths.deletableURL(forFile: f, musicDirectory: settings.musicDirectory) { try? FileManager.default.removeItem(at: u) }
        t.file = nil
        t.removedAt = nil
        t.status = .failed(reason)
        try store.upsert(t)
    }

    // MARK: Tracks

    /// Uses a copy from elsewhere that the user approved.
    /// Tracks being saved right now — a second click on the same track is ignored.
    var attaching: Set<String> = []

    public func attach(candidate: AltCandidate, toTrack id: String) async throws {
        guard !attaching.contains(id) else { return }
        attaching.insert(id)
        defer { attaching.remove(id) }
        let info = try await fullInfo(id)
        let lt = await processor.attach(candidate: candidate, to: info)
        await Self.save(lt, store: store, settings: settings, onChange: onChange)
        if lt.status == .downloaded { try? store.clearMatches(for: id) }
    }

    /// Uses a file the user dragged onto the track (e.g. bought, or from a download gate).
    public func attach(file: URL, toTrack id: String) async throws {
        let info = try await fullInfo(id)
        let lt = await processor.attach(file: file, origin: .attached, note: nil, to: info, tolerance: 10)
        await Self.save(lt, store: store, settings: settings, onChange: onChange)
    }

    public func findElsewhere(trackID id: String) async throws -> (offered: [AltSourceFinder.Result], rejected: [AltSourceFinder.Result]) {
        let info = try await fullInfo(id)
        return try await AltSourceFinder(client: client).search(for: info)
    }

    public func retry(trackID id: String) async {
        guard let t = try? store.track(id) else { return }
        onChange(.working(trackID: id, true))
        let lt = await processor.process(trackURL: t.url)
        await Self.save(lt, store: store, settings: settings, onChange: onChange)
    }

    /// Track details, with the full length taken from what we already know when SoundCloud
    /// only shows this account the 30-second preview length.
    func fullInfo(_ id: String) async throws -> SoundCloudTrack {
        guard let t = try store.track(id) else { throw StickmateError.trackUnavailable("Unknown track") }
        var info = try await client.track(url: t.url)
        if info.durationSeconds <= 31, t.durationSeconds > info.durationSeconds { info.durationSeconds = t.durationSeconds }
        return info
    }

    // MARK: Existing files

    /// Takes over audio files already in the Tracks folder (e.g. from the spike, or a reinstall) so
    /// they're never downloaded again. Reads their tags and analyses BPM/key.
    public func adoptExistingFiles() async -> Int {
        let dir = settings.tracksDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return 0 }
        var adopted = 0
        for f in files where !f.lastPathComponent.hasPrefix(".") {
            guard let id = Self.soundcloudID(in: f.lastPathComponent) else { continue }
            let existing = try? store.track(id)
            if let existing, existing.hasFile { continue }
            guard let probe = try? await media.probe(f), probe.durationSeconds > 31 else { continue }
            let tags = await media.tags(f)
            let comment = tags["comment"] ?? ""
            let origin: AudioQuality.Origin = comment.contains("Audio from YouTube") ? .youtube
                : comment.contains("Audio from Bandcamp") ? .bandcamp : .stream
            var quality = probe.quality(origin: origin)
            if quality.codec == .wav, probe.codecName == "pcm_aiff" { quality.codec = .aiff }
            let analysis = try? await media.analyse(f)
            let parsed = ParsedTitle(artist: tags["artist"] ?? existing?.artist ?? "", title: tags["title"] ?? existing?.title ?? f.lastPathComponent,
                                     version: TitleParser.extractVersion(tags["title"] ?? ""))
            let url = comment.split(separator: " ").first.map(String.init).flatMap { $0.hasPrefix("http") ? $0 : nil }
                ?? existing?.url ?? "https://api.soundcloud.com/tracks/\(id)"
            var rec = existing ?? TrackRecord(LibraryTrack(
                soundcloudID: id, url: url, artist: parsed.artist, title: parsed.title, version: parsed.version,
                uploader: tags["publisher"] ?? "", durationSeconds: probe.durationSeconds, status: .downloaded,
                externalDownloadURL: nil, updatedAt: Date()))
            rec.file = "Tracks/" + f.lastPathComponent
            rec.status = .downloaded
            rec.quality = quality
            rec.bpm = analysis?.bpm ?? rec.bpm
            rec.keyCamelot = analysis?.key?.camelot ?? rec.keyCamelot
            if rec.durationSeconds <= 31 { rec.durationSeconds = probe.durationSeconds }
            try? store.upsert(rec)
            await media.makeThumbnail(from: f, id: id)
            adopted += 1
        }
        if adopted > 0 { onChange(.playlists) }
        return adopted
    }

    static func soundcloudID(in name: String) -> String? {
        guard let r = name.range(of: #"\[sc(\d+)\]"#, options: .regularExpression) else { return nil }
        return String(name[r].dropFirst(3).dropLast())
    }

    // MARK: -

    /// Placeholder rows so a playlist shows all its tracks (in order) before they're downloaded.
    func placeholderTracks(for pl: SoundCloudPlaylist) throws {
        for id in pl.trackIDs where (try store.track(id)) == nil {
            try store.upsert(TrackRecord(LibraryTrack(
                soundcloudID: id, url: pl.trackURLs[id] ?? "https://api.soundcloud.com/tracks/\(id)",
                artist: "", title: "Waiting…", version: nil, uploader: "", durationSeconds: 0,
                status: .failed("Not downloaded yet"), externalDownloadURL: nil, updatedAt: Date())))
        }
    }

    /// Merges a processing result into the stored track, keeping a good existing file.
    static func save(_ lt: LibraryTrack, store: LibraryStore, settings: ProcessorSettings,
                     onChange: @Sendable (Change) -> Void) async {
        var rec = TrackRecord(lt, artworkURL: lt.artworkURL)
        if let old = try? store.track(lt.soundcloudID) {
            rec.artworkURL = rec.artworkURL ?? old.artworkURL
            rec.removedAt = old.removedAt
            rec.goneFromSoundCloud = old.goneFromSoundCloud
            if rec.title.isEmpty || rec.title.hasPrefix("https://") { rec.title = old.title; rec.artist = old.artist }
            if rec.durationSeconds <= 31 && old.durationSeconds > rec.durationSeconds { rec.durationSeconds = old.durationSeconds }
            // SoundCloud said no, but we already have a copy (approved, attached, or from before): keep it.
            if lt.status != .downloaded, let f = old.file,
               FileManager.default.fileExists(atPath: LibraryPaths.url(forFile: f, musicDirectory: settings.musicDirectory).path) {
                rec.file = f
                rec.quality = old.quality
                rec.bpm = old.bpm
                rec.keyCamelot = old.keyCamelot
                rec.note = old.note
            }
        }
        if case .failed(let why) = lt.status { store.log("\(lt.artist) – \(lt.title)", why, trackID: lt.soundcloudID) }
        try? store.upsert(rec)
        if let f = rec.file, lt.status == .downloaded {
            await Media().makeThumbnail(from: LibraryPaths.url(forFile: f, musicDirectory: settings.musicDirectory), id: lt.soundcloudID)
        } else if !FileManager.default.fileExists(atPath: Media.thumbnailURL(for: lt.soundcloudID).path),
                  let art = rec.artworkURL {
            await Media().makeThumbnail(fromRemote: art, id: lt.soundcloudID)
        }
        onChange(.working(trackID: lt.soundcloudID, false))
        onChange(.track(lt.soundcloudID))
    }
}

/// Thread-safe counter for progress.
final class Counter: @unchecked Sendable {
    private var n = 0
    private let lock = NSLock()
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

// MARK: - Artwork thumbnails & tag reading

extension Media {
    public static var artworkDirectory: URL { LibraryPaths.supportDirectory.appendingPathComponent("Artwork", isDirectory: true) }

    public static func thumbnailURL(for id: String) -> URL { artworkDirectory.appendingPathComponent("\(id).jpg") }

    /// Small square artwork for the track list, taken from the file's embedded cover.
    public func makeThumbnail(from file: URL, id: String) async {
        let out = Self.thumbnailURL(for: id)
        try? FileManager.default.createDirectory(at: Self.artworkDirectory, withIntermediateDirectories: true)
        guard let ffmpeg = try? tools.url(for: .ffmpeg) else { return }
        _ = try? await ProcessRunner.run(ffmpeg, ["-v", "error", "-y", "-i", file.path, "-an", "-frames:v", "1",
                                                  "-vf", "scale=160:160:force_original_aspect_ratio=increase,crop=160:160",
                                                  out.path], allowFailure: true)
    }

    /// Thumbnail from SoundCloud artwork, for tracks without a file (e.g. locked ones).
    public func makeThumbnail(fromRemote url: String, id: String) async {
        guard let u = URL(string: url.replacingOccurrences(of: "-original.", with: "-t200x200.")),
              let (data, resp) = try? await URLSession.shared.data(from: u),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
        try? FileManager.default.createDirectory(at: Self.artworkDirectory, withIntermediateDirectories: true)
        let raw = Self.artworkDirectory.appendingPathComponent("\(id).download")
        try? data.write(to: raw)
        _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/sips"),
                                         ["-Z", "160", "-s", "format", "jpeg", raw.path, "--out", Self.thumbnailURL(for: id).path],
                                         allowFailure: true)
        try? FileManager.default.removeItem(at: raw)
    }

    /// Reads common tags (title, artist, comment, publisher…).
    public func tags(_ file: URL) async -> [String: String] {
        guard let ffprobe = try? tools.url(for: .ffprobe),
              let out = try? await ProcessRunner.run(ffprobe, ["-v", "error", "-show_entries", "format_tags", "-of", "json", file.path]),
              let obj = try? JSONSerialization.jsonObject(with: out.stdout) as? [String: Any],
              let tags = (obj["format"] as? [String: Any])?["tags"] as? [String: String] else { return [:] }
        return Dictionary(tags.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }
}
