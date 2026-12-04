import Foundation

/// "Find elsewhere" for tracks SoundCloud won't give us (label DRM).
/// Off by default, only for locked tracks, and nothing is saved until the user approves a candidate.
public struct AltSourceFinder: Sendable {
    public var client: SoundCloudClient
    public init(client: SoundCloudClient) { self.client = client }

    public struct Result: Sendable {
        public var candidate: AltCandidate
        public var verdict: AltVerdict
    }

    /// Searches YouTube for the exact SoundCloud track. Returns offered candidates (best first)
    /// and, separately, the rejected ones with reasons so the app can explain "why not that one".
    public func search(for track: SoundCloudTrack, limit: Int = 10) async throws -> (offered: [Result], rejected: [Result]) {
        let parsed = track.parsed
        let target = AltMatcher.Target(artist: parsed.artist, title: parsed.title, durationSeconds: track.durationSeconds)
        let artistQ = TitleParser.splitCamelCase(parsed.artist)
        var cands = try await youtubeSearch("\(artistQ) \(parsed.title)", limit: limit)
        if cands.count < 3 {
            // Some words in mix names make YouTube return nothing; try the plain song title too.
            let plain = AltMatcher.baseTitle(parsed.title)
            let more = try await youtubeSearch("\(artistQ) \(plain)", limit: limit)
            let seen = Set(cands.map(\.url))
            cands += more.filter { !seen.contains($0.url) }
        }
        let judged = cands.map { Result(candidate: $0, verdict: AltMatcher.judge($0, target: target)) }
        let offered = judged.filter { $0.verdict.isOffered }.sorted { a, b in
            let ra = a.verdict == .strong ? 0 : 1, rb = b.verdict == .strong ? 0 : 1
            if ra != rb { return ra < rb }
            return abs((a.candidate.durationSeconds ?? 9e9) - target.durationSeconds)
                 < abs((b.candidate.durationSeconds ?? 9e9) - target.durationSeconds)
        }
        return (offered, judged.filter { !$0.verdict.isOffered })
    }
}

extension AltSourceFinder {
    func youtubeSearch(_ query: String, limit: Int) async throws -> [AltCandidate] {
        let out = try await client.ytdlp(["-J", "--flat-playlist", "ytsearch\(limit):\(query)"])
        guard let obj = try JSONSerialization.jsonObject(with: out.stdout) as? [String: Any] else {
            throw StickmateError.badResponse("YouTube search wasn't JSON")
        }
        return (obj["entries"] as? [[String: Any]] ?? []).compactMap { e in
            guard let id = e["id"] as? String, let title = e["title"] as? String else { return nil }
            return AltCandidate(source: .youtube, url: e["url"] as? String ?? "https://www.youtube.com/watch?v=\(id)",
                                title: title, channel: e["channel"] as? String ?? e["uploader"] as? String ?? "",
                                durationSeconds: (e["duration"] as? Double) ?? (e["duration"] as? Int).map(Double.init))
        }
    }
}

extension TrackProcessor {
    /// Saves an approved copy from elsewhere (YouTube/Bandcamp) or a file the user dragged in,
    /// tagged with the *SoundCloud* track's details so it keeps its place and metadata.
    public func attach(candidate: AltCandidate, to info: SoundCloudTrack) async -> LibraryTrack {
        // Each attempt gets its own folder, so two downloads can never use the same temporary file.
        let work = settings.workDirectory.appendingPathComponent("alt\(info.id)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let out = try await client.ytdlp([
                "--no-playlist", "-f", "bestaudio[ext=m4a]/bestaudio", "--no-part", "--retries", "5",
                "-o", work.appendingPathComponent("alt.%(ext)s").path,
                "--print", "after_move:%(filepath)s", candidate.url,
            ])
            guard let path = String(decoding: out.stdout, as: UTF8.self).split(separator: "\n").last.map(String.init) else {
                throw StickmateError.badResponse("Download didn't report a file")
            }
            let origin: AudioQuality.Origin = candidate.source == .youtube ? .youtube : .bandcamp
            let note = "Audio from \(candidate.source == .youtube ? "YouTube" : "Bandcamp"): \(candidate.url)"
            return await attach(file: URL(fileURLWithPath: path), origin: origin, note: note, to: info,
                                tolerance: AltMatcher.possibleTolerance, cleanup: work)
        } catch {
            try? FileManager.default.removeItem(at: work)
            var t = placeholder(url: info.url, status: .failed(error.localizedDescription))
            t.artist = info.parsed.artist; t.title = info.parsed.title
            return t
        }
    }

    /// Shared by "find elsewhere" and drag-and-drop: verify length, analyse, tag with SoundCloud details.
    public func attach(file: URL, origin: AudioQuality.Origin, note: String?, to info: SoundCloudTrack,
                       tolerance: Double = AltMatcher.possibleTolerance, cleanup: URL? = nil) async -> LibraryTrack {
        let parsed = info.parsed
        var track = LibraryTrack(soundcloudID: info.id, url: info.url, artist: parsed.artist, title: parsed.title,
                                 version: parsed.version, uploader: info.uploader, durationSeconds: info.durationSeconds,
                                 status: .failed("not started"), externalDownloadURL: info.externalDownloadURL, updatedAt: Date())
        defer { if let cleanup { try? FileManager.default.removeItem(at: cleanup) } }
        do {
            let probe = try await media.probe(file)
            if abs(probe.durationSeconds - info.durationSeconds) > tolerance {
                track.status = .failed(String(format: "That file is %.0f s but the SoundCloud track is %.0f s — it's probably a different version, so it wasn't used.",
                                              probe.durationSeconds, info.durationSeconds))
                return track
            }
            var quality = probe.quality(origin: origin)
            if quality.codec == .wav, probe.codecName == "pcm_aiff" { quality.codec = .aiff }
            track.quality = quality
            let plan = OutputPlan.decide(source: quality, keepLosslessAsAIFF: settings.keepLosslessAsAIFF)
            // BPM/key are a bonus: if they can't be read, keep the track (rekordbox analyses it anyway).
            let analysis = (try? await media.analyse(file)) ?? (bpm: nil, key: nil)
            track.bpm = analysis.bpm
            track.key = analysis.key
            let work = settings.workDirectory
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let art: URL? = if let a = info.artworkURL { await media.prepareArtwork(from: a, workDir: work) } else { nil }
            defer { if let art { try? FileManager.default.removeItem(at: art) } }
            let ext: String = switch plan { case .keep(let e): e; case .mp3: "mp3"; case .aiff: "aiff" }
            let name = LibraryPaths.safeFileName("\(parsed.artist) - \(parsed.title)") + " [sc\(info.id)].\(ext)"
            let dest = settings.tracksDirectory.appendingPathComponent(name)
            let comment = [info.url, note].compactMap { $0 }.joined(separator: " · ")
            let tags = TrackTags(title: parsed.title, artist: parsed.artist, genre: info.genre, year: info.year,
                                 uploader: info.uploader, comment: comment, bpm: analysis.bpm, key: analysis.key,
                                 durationMs: Int(probe.durationSeconds * 1000))
            removeOtherCopies(ofID: info.id, keeping: dest)
            try await media.render(source: file, plan: plan, tags: tags, artwork: art, to: dest, sourceBits: probe.bitsPerSample)
            track.file = "Tracks/" + name
            track.status = .downloaded
            return track
        } catch {
            track.status = .failed(error.localizedDescription)
            return track
        }
    }
}
