import Foundation

/// What happened to one track.
public enum TrackStatus: Codable, Hashable, Sendable {
    case downloaded
    case previewOnly                     // "Preview only – Go+ needed"
    case externalDownload(URL)           // free download is behind a gate page; user can attach the file
    case unavailable(String)             // deleted / private / geo-blocked / DRM
    case failed(String)                  // something went wrong; will retry

    static let drmMessage = "Protected by the label (DRM) – can't be downloaded. Buy it to play it out."

    public var label: String {
        switch self {
        case .downloaded: "Downloaded"
        case .previewOnly: "Preview only – Go+ needed"
        case .externalDownload: "Get download"
        case .unavailable(let why): why
        case .failed(let why): "Failed: \(why)"
        }
    }
}

/// One track in the library (stored once, however many playlists it's in).
public struct LibraryTrack: Codable, Hashable, Sendable {
    public var soundcloudID: String
    public var url: String
    public var artist: String
    public var title: String
    public var version: String?
    public var uploader: String
    public var durationSeconds: Double
    public var bpm: Double?
    public var key: MusicalKey?
    public var quality: AudioQuality?
    public var file: String?              // path relative to the music folder
    public var status: TrackStatus
    public var externalDownloadURL: URL?
    /// Things worth a look, e.g. "The uploader labelled this a snippet".
    public var note: String? = nil
    /// SoundCloud artwork (used for the thumbnail when there's no file yet).
    public var artworkURL: String? = nil
    public var updatedAt: Date
}

public struct ProcessorSettings: Sendable {
    public var musicDirectory: URL
    public var keepLosslessAsAIFF: Bool
    /// How long removed tracks stay before their files are deleted.
    public var removedBinDays: Int
    /// Your own folder of music that isn't on SoundCloud (nil = none chosen). Stickmate reads it, never changes it.
    public var myMusicFolder: URL?
    public init(musicDirectory: URL = LibraryPaths.defaultMusicDirectory, keepLosslessAsAIFF: Bool = false, removedBinDays: Int = 30,
                myMusicFolder: URL? = nil) {
        self.musicDirectory = musicDirectory
        self.keepLosslessAsAIFF = keepLosslessAsAIFF
        self.removedBinDays = removedBinDays
        self.myMusicFolder = myMusicFolder
    }
    var tracksDirectory: URL { musicDirectory.appendingPathComponent("Tracks", isDirectory: true) }
    var workDirectory: URL { musicDirectory.appendingPathComponent(".incoming", isDirectory: true) }
}

/// Downloads → verifies → converts (only if needed) → analyses → tags one exact SoundCloud track.
public struct TrackProcessor: Sendable {
    public var client: SoundCloudClient
    public var media: Media
    public var settings: ProcessorSettings

    public init(client: SoundCloudClient, media: Media = Media(), settings: ProcessorSettings = ProcessorSettings()) {
        self.client = client
        self.media = media
        self.settings = settings
    }

    public func process(trackURL: String, log: @Sendable (String) -> Void = { _ in }) async -> LibraryTrack {
        let info: SoundCloudTrack
        do {
            info = try await client.track(url: trackURL)
        } catch let e as StickmateError {
            return placeholder(url: trackURL, status: Self.status(for: e))
        } catch {
            return placeholder(url: trackURL, status: .failed(error.localizedDescription))
        }
        return await process(info, log: log)
    }

    public func process(_ info: SoundCloudTrack, log: @Sendable (String) -> Void = { _ in }) async -> LibraryTrack {
        let parsed = info.parsed
        var track = LibraryTrack(soundcloudID: info.id, url: info.url, artist: parsed.artist, title: parsed.title,
                                 version: parsed.version, uploader: info.uploader, durationSeconds: info.durationSeconds,
                                 status: .failed("not started"), externalDownloadURL: info.externalDownloadURL,
                                 updatedAt: Date())
        track.artworkURL = info.artworkURL
        let fm = FileManager.default
        let work = settings.workDirectory.appendingPathComponent("sc\(info.id)", isDirectory: true)

        guard let format = FormatChooser.choose(info.formats) else {
            if info.drmProtected {
                // Checked first: with Go+, a label-locked track still offers its 30 s clip, and
                // "Go+ needed" would be wrong — Go+ can't unlock it either.
                track.status = .unavailable(TrackStatus.drmMessage)
            } else if info.previewOnly {
                // SoundCloud reports the preview's 30 s as the track length, so the length check
                // can't catch this — we refuse preview formats up front instead.
                track.status = .previewOnly
            } else if let gate = info.externalDownloadURL {
                track.status = .externalDownload(gate)
            } else {
                track.status = .unavailable("SoundCloud offers no playable version of this track for your account.")
            }
            return track
        }

        do {
            log("⬇︎ \(parsed.artist) – \(parsed.title) [\(format.estimatedQuality.badge)]")
            let downloaded = try await client.download(track: info, format: format, into: work)

            // 1. Is it really the whole track?
            let probe = try await media.probe(downloaded)
            switch DownloadCheck.verify(expectedSeconds: info.durationSeconds, actualSeconds: probe.durationSeconds) {
            case .ok: break
            case .previewOnly:
                try? fm.removeItem(at: work)
                track.status = .previewOnly
                return track
            case .lengthMismatch(let expected, let actual):
                try? fm.removeItem(at: work)
                track.status = .failed(String(format: "File was %.0f s but SoundCloud says %.0f s — not saved.", actual, expected))
                return track
            }

            // 2. True source quality, measured from the file (never the label on the tin).
            var quality = probe.quality(origin: format.isOriginal ? .original : .stream)
            if quality.codec == .wav, probe.codecName == "pcm_aiff" { quality.codec = .aiff }
            track.quality = quality
            let plan = OutputPlan.decide(source: quality, keepLosslessAsAIFF: settings.keepLosslessAsAIFF)

            // 3. Analyse BPM + key from the downloaded audio. If that fails, keep the track anyway —
            //    rekordbox works out BPM and key itself when it analyses the track.
            let analysis: (bpm: Double?, key: MusicalKey?)
            do {
                analysis = try await media.analyse(downloaded)
            } catch {
                analysis = (nil, nil)
                log("BPM/key couldn't be read for \(parsed.artist) – \(parsed.title): \(error.localizedDescription)")
            }
            track.bpm = analysis.bpm
            track.key = analysis.key

            // 4. Artwork + tags + final file.
            let art: URL? = if let a = info.artworkURL { await media.prepareArtwork(from: a, workDir: work) } else { nil }
            let ext: String = switch plan {
            case .keep(let e): e
            case .mp3: "mp3"
            case .aiff: "aiff"
            }
            let name = LibraryPaths.safeFileName("\(parsed.artist) - \(parsed.title)") + " [sc\(info.id)].\(ext)"
            let dest = settings.tracksDirectory.appendingPathComponent(name)
            let tags = TrackTags(title: parsed.title, artist: parsed.artist, genre: info.genre, year: info.year,
                                 uploader: info.uploader, comment: info.url, bpm: analysis.bpm, key: analysis.key,
                                 durationMs: Int(probe.durationSeconds * 1000))
            // Remove any older copy of this track in a different format.
            removeOtherCopies(ofID: info.id, keeping: dest)
            try await media.render(source: downloaded, plan: plan, tags: tags, artwork: art, to: dest,
                                   sourceBits: probe.bitsPerSample)
            try? fm.removeItem(at: work)

            track.file = "Tracks/" + name
            track.status = .downloaded
            track.updatedAt = Date()
            if info.uploaderMarkedSnippet {
                track.note = "The uploader labelled this a snippet/preview – it may not be the full track."
            }
            return track
        } catch let e as StickmateError {
            track.status = Self.status(for: e)
            return track
        } catch is CancellationError {
            track.status = .failed("Cancelled")
            return track
        } catch {
            track.status = .failed(error.localizedDescription)
            return track
        }
    }

    func removeOtherCopies(ofID id: String, keeping: URL) {
        let dir = settings.tracksDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for f in files where f.contains("[sc\(id)].") && f != keeping.lastPathComponent {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
    }

    static func status(for e: StickmateError) -> TrackStatus {
        switch e {
        case .trackUnavailable(let why): .unavailable(why)
        default: .failed(e.localizedDescription)
        }
    }

    func placeholder(url: String, status: TrackStatus) -> LibraryTrack {
        let id = url.split(separator: "/").last.map(String.init) ?? url
        return LibraryTrack(soundcloudID: id, url: url, artist: "", title: url, version: nil, uploader: "",
                            durationSeconds: 0, status: status, externalDownloadURL: nil, updatedAt: Date())
    }
}
