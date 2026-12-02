import CryptoKit
import Foundation

/// Audio files added from this Mac (a recorded set, a track bought on Bandcamp…), kept in the
/// "From this Mac" playlist. Stickmate copies them into the music folder, so the original can be
/// moved or deleted without breaking anything, and never looks for them on SoundCloud.
public enum LocalFiles {
    public static let playlistID = "local"
    public static let playlistTitle = "From this Mac"
    /// Folder inside the music folder that holds the copies.
    public static let folderName = "From this Mac"
    static let idPrefix = "local-"

    /// What rekordbox and Pioneer players can play.
    public static let playableExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac"]

    /// Longer than this (a whole set) → skip BPM/key: one number means little for a set, and
    /// decoding hours of audio would take a lot of memory. rekordbox still analyses it.
    public static let analyseUpToSeconds: Double = 20 * 60

    public static func isLocalTrackID(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// The same file (name and size) always gets the same ID, so adding it twice doesn't duplicate it.
    public static func trackID(fileName: String, size: Int) -> String {
        let digest = SHA256.hash(data: Data("\(fileName.lowercased())|\(size)".utf8))
        return idPrefix + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Artist and title from the file's tags, or from its name ("Artist - Title.m4a").
    public static func artistAndTitle(tags: [String: String], fileName: String) -> ParsedTitle {
        let tagTitle = tags["title"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let tagArtist = tags["artist"]?.trimmingCharacters(in: .whitespaces) ?? ""
        if !tagTitle.isEmpty {
            return ParsedTitle(artist: tagArtist, title: tagTitle, version: TitleParser.extractVersion(tagTitle))
        }
        let base = (fileName as NSString).deletingPathExtension
        let parts = base.components(separatedBy: " - ")
        if parts.count >= 2 {
            let title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            return ParsedTitle(artist: tagArtist.isEmpty ? parts[0].trimmingCharacters(in: .whitespaces) : tagArtist,
                               title: title, version: TitleParser.extractVersion(title))
        }
        return ParsedTitle(artist: tagArtist, title: base, version: nil)
    }

    /// A free file name in `dir`: "Name.m4a", else "Name 2.m4a", "Name 3.m4a"…
    public static func freeDestination(for fileName: String, in dir: URL) -> URL {
        let ext = (fileName as NSString).pathExtension
        let base = LibraryPaths.safeFileName((fileName as NSString).deletingPathExtension)
        var n = 1
        while true {
            let name = n == 1 ? "\(base).\(ext)" : "\(base) \(n).\(ext)"
            let url = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    /// The audio files in what was dropped or chosen: files as they are, folders searched inside.
    public static func audioFiles(in urls: [URL]) -> [URL] {
        var out: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let items = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = items?.nextObject() as? URL {
                    if playableExtensions.contains(f.pathExtension.lowercased()) { out.append(f) }
                }
            } else {
                out.append(u)
            }
        }
        return out
    }

    public struct AddResult: Sendable, Equatable {
        public var added: [String] = []          // titles
        public var alreadyThere = 0
        public var problems: [String] = []       // "name: why"
    }
}

extension TrackRecord {
    /// Added from this Mac, not from SoundCloud.
    public var isLocal: Bool { LocalFiles.isLocalTrackID(id) }
}

extension SyncEngine {
    /// Copies audio files from this Mac into the library, in the "From this Mac" playlist.
    public func addLocalFiles(_ urls: [URL]) async -> LocalFiles.AddResult {
        var result = LocalFiles.AddResult()
        let fm = FileManager.default
        let dir = settings.musicDirectory.appendingPathComponent(LocalFiles.folderName, isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try ensureLocalPlaylist()
        } catch {
            result.problems.append("Couldn't set up the “\(LocalFiles.folderName)” folder: \(error.localizedDescription)")
            return result
        }

        for src in LocalFiles.audioFiles(in: urls) {
            let name = src.lastPathComponent
            let ext = src.pathExtension.lowercased()
            guard LocalFiles.playableExtensions.contains(ext) else {
                result.problems.append("\(name): rekordbox and Pioneer players can't play .\(ext) files")
                continue
            }
            let size = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let id = LocalFiles.trackID(fileName: name, size: size)
            if let existing = try? store.track(id), let f = existing.file,
               fm.fileExists(atPath: settings.musicDirectory.appendingPathComponent(f).path) {
                appendToLocalPlaylist(id)
                result.alreadyThere += 1
                continue
            }
            guard let probe = try? await media.probe(src), probe.durationSeconds > 0 else {
                result.problems.append("\(name): couldn't read it as audio")
                continue
            }

            let dest = LocalFiles.freeDestination(for: name, in: dir)
            do {
                try fm.copyItem(at: src, to: dest)
            } catch {
                result.problems.append("\(name): couldn't copy it (\(error.localizedDescription))")
                continue
            }

            let tags = await media.tags(dest)
            let parsed = LocalFiles.artistAndTitle(tags: tags, fileName: name)
            var quality = probe.quality(origin: .attached)
            if quality.codec == .wav, probe.codecName == "pcm_aiff" { quality.codec = .aiff }
            var bpm: Double?, key: MusicalKey?
            if probe.durationSeconds <= LocalFiles.analyseUpToSeconds, let a = try? await media.analyse(dest) {
                bpm = a.bpm
                key = a.key
            }

            let lt = LibraryTrack(soundcloudID: id, url: "", artist: parsed.artist, title: parsed.title, version: parsed.version,
                                  uploader: "", durationSeconds: probe.durationSeconds, bpm: bpm, key: key, quality: quality,
                                  file: LocalFiles.folderName + "/" + dest.lastPathComponent, status: .downloaded,
                                  externalDownloadURL: nil, updatedAt: Date())
            do {
                try store.upsert(TrackRecord(lt))
            } catch {
                try? fm.removeItem(at: dest)
                result.problems.append("\(name): couldn't save it (\(error.localizedDescription))")
                continue
            }
            await media.makeThumbnail(from: dest, id: id)
            appendToLocalPlaylist(id)
            result.added.append(parsed.artist.isEmpty ? parsed.title : "\(parsed.artist) – \(parsed.title)")
            onChange(.track(id))
        }
        onChange(.playlists)
        return result
    }

    /// Takes tracks out of "From this Mac" and deletes Stickmate's copies. The originals, wherever
    /// they were on the Mac, are untouched. Returns how many were removed.
    @discardableResult
    public func removeLocalTracks(_ ids: [String]) throws -> Int {
        let local = ids.filter(LocalFiles.isLocalTrackID)
        guard !local.isEmpty else { return 0 }
        for id in local {
            guard let t = try store.track(id) else { continue }
            if let f = t.file { try? FileManager.default.removeItem(at: settings.musicDirectory.appendingPathComponent(f)) }
            try? FileManager.default.removeItem(at: Media.thumbnailURL(for: id))
            try store.deleteTrack(id)
        }
        let remaining = try store.trackIDs(in: LocalFiles.playlistID).filter { !local.contains($0) }
        if remaining.isEmpty {
            try store.deletePlaylist(LocalFiles.playlistID)
        } else {
            try store.setOrder(playlistID: LocalFiles.playlistID, trackIDs: remaining)
        }
        onChange(.playlists)
        return local.count
    }

    func ensureLocalPlaylist() throws {
        if var p = try store.playlists().first(where: { $0.id == LocalFiles.playlistID }) {
            if !p.isSynced { p.isSynced = true; try store.upsert(p) }
            return
        }
        try store.upsert(PlaylistRecord(id: LocalFiles.playlistID, title: LocalFiles.playlistTitle, url: "", uploader: nil,
                                        artworkURL: nil, kind: .local, trackCount: 0, isSynced: true, sortIndex: 1_000_000))
    }

    /// Adds to the end of "From this Mac" (no awaits inside, so two adds can't overwrite each other).
    func appendToLocalPlaylist(_ id: String) {
        guard var order = try? store.trackIDs(in: LocalFiles.playlistID), !order.contains(id) else { return }
        order.append(id)
        try? store.setOrder(playlistID: LocalFiles.playlistID, trackIDs: order)
    }
}
