import CryptoKit
import Foundation

/// Your own folder of music that isn't on SoundCloud (e.g. iCloud Drive → Musica). Stickmate shows it
/// like the SoundCloud playlists: music straight inside it is one playlist, and every folder inside it
/// with music is its own playlist. Add or remove files in Finder and Stickmate follows. Stickmate only
/// reads this folder: it never moves, renames or deletes anything in it.
public enum MyMusicFolder {
    static let trackPrefix = "file-"
    static let playlistPrefix = "folder:"

    public static func isFolderTrackID(_ id: String) -> Bool { id.hasPrefix(trackPrefix) }

    /// One ID per file path (moving or renaming a file makes it a new track).
    public static func trackID(path: String) -> String {
        trackPrefix + SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// "folder:" for the music straight inside the folder, "folder:SETS" for a folder inside it.
    public static func playlistID(relative: String) -> String { playlistPrefix + relative }

    /// A folder with music in it.
    public struct Found: Sendable, Equatable {
        public var relative: String          // "" = the music folder itself
        public var directory: URL
        public var files: [URL]              // in Finder's name order
        public var title: String
    }

    /// Every folder (the music folder itself and any folder inside it) that has playable music in it.
    /// Files still in iCloud (not downloaded) are listed under their real names.
    public static func scan(_ root: URL) -> [Found] {
        let fm = FileManager.default
        var byDir: [String: [URL]] = [:]
        let rootPath = root.standardizedFileURL.path
        guard let items = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                        options: [.skipsPackageDescendants]) else { return [] }
        while let u = items.nextObject() as? URL {
            var name = u.lastPathComponent
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if name.hasPrefix(".") {
                // Older macOS keeps files that are only in iCloud as ".Name.mp3.icloud".
                guard !isDir, name.hasSuffix(".icloud") else {
                    if isDir { items.skipDescendants() }
                    continue
                }
                name = String(name.dropFirst().dropLast(".icloud".count))
            }
            guard !isDir, LocalFiles.playableExtensions.contains((name as NSString).pathExtension.lowercased()) else { continue }
            let dir = u.deletingLastPathComponent().standardizedFileURL
            byDir[dir.path, default: []].append(dir.appendingPathComponent(name))
        }
        var found: [Found] = byDir.map { dirPath, files in
            let rel = dirPath == rootPath ? "" : String(dirPath.dropFirst(rootPath.count + 1))
            let sorted = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            return Found(relative: rel, directory: URL(fileURLWithPath: dirPath, isDirectory: true), files: sorted, title: "")
        }
        found.sort { a, b in a.relative.isEmpty || (!b.relative.isEmpty && a.relative.localizedStandardCompare(b.relative) == .orderedAscending) }
        // Titles: the folder's own name; the full path inside the music folder if two share a name.
        let names = found.map { $0.relative.isEmpty ? root.lastPathComponent : ($0.relative as NSString).lastPathComponent }
        for i in found.indices {
            let clash = names.filter { $0 == names[i] }.count > 1
            found[i].title = clash && !found[i].relative.isEmpty
                ? found[i].relative.replacingOccurrences(of: "/", with: " › ") : names[i]
        }
        return found
    }

    /// iCloud has the file but this Mac doesn't (yet).
    public static func needsDownload(_ url: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: url.path) { return true }      // ".Name.icloud" placeholder
        let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard v?.isUbiquitousItem == true, let status = v?.ubiquitousItemDownloadingStatus else { return false }
        return status != .current
    }

    /// Copies files into the music folder (top level), e.g. when they're dragged onto Stickmate.
    /// Files already in the music folder, or with the same name and size there, aren't copied again.
    public static func copyIn(_ urls: [URL], to root: URL) -> LocalFiles.AddResult {
        var r = LocalFiles.AddResult()
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path + "/"
        for src in LocalFiles.audioFiles(in: urls) {
            let name = src.lastPathComponent
            let ext = src.pathExtension.lowercased()
            guard LocalFiles.playableExtensions.contains(ext) else {
                r.problems.append("\(name): rekordbox and Pioneer players can't play .\(ext) files")
                continue
            }
            if src.standardizedFileURL.path.hasPrefix(rootPath) { r.alreadyThere += 1; continue }
            let same = root.appendingPathComponent(name)
            let size = { (u: URL) in (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1 }
            if fm.fileExists(atPath: same.path), size(same) == size(src) { r.alreadyThere += 1; continue }
            do {
                try fm.copyItem(at: src, to: LocalFiles.freeDestination(for: name, in: root))
                r.added.append((name as NSString).deletingPathExtension)
            } catch {
                r.problems.append("\(name): couldn't copy it (\(error.localizedDescription))")
            }
        }
        return r
    }

    public struct ScanResult: Sendable, Equatable {
        public var added = 0
        public var removed = 0
        /// Files still downloading from iCloud; they appear on a later check.
        public var waitingForICloud = 0
        public var playlists = 0
    }
}

extension SyncEngine {
    /// Brings the music-folder playlists in step with what's in the folder. Only new files are read
    /// (tags, length, BPM and key); everything else is a quick look at the folder.
    @discardableResult
    public func refreshMyMusicFolder() async -> MyMusicFolder.ScanResult {
        if scanningMyMusic { rescanMyMusic = true; return .init() }
        scanningMyMusic = true
        defer { scanningMyMusic = false }
        var result = MyMusicFolder.ScanResult()
        repeat {
            rescanMyMusic = false
            let r = await scanMyMusicOnce()
            result.added += r.added; result.removed += r.removed
            result.waitingForICloud = r.waitingForICloud; result.playlists = r.playlists
        } while rescanMyMusic
        return result
    }

    private func scanMyMusicOnce() async -> MyMusicFolder.ScanResult {
        var result = MyMusicFolder.ScanResult()
        let existing = ((try? store.playlists()) ?? []).filter { $0.kind == .folder }
        var isDir: ObjCBool = false
        guard let root = settings.myMusicFolder, FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            // No folder chosen (or it's gone): take its playlists out of Stickmate. The files are untouched.
            for p in existing { result.removed += forgetFolderPlaylist(p) }
            if !existing.isEmpty { onChange(.playlists) }
            return result
        }
        let found = MyMusicFolder.scan(root)
        let foundIDs = Set(found.map { MyMusicFolder.playlistID(relative: $0.relative) })
        for p in existing where !foundIDs.contains(p.id) || !p.url.hasPrefix(root.standardizedFileURL.path) {
            result.removed += forgetFolderPlaylist(p)
        }
        result.playlists = found.count

        for (i, f) in found.enumerated() {
            let pid = MyMusicFolder.playlistID(relative: f.relative)
            var rec = existing.first { $0.id == pid && $0.url.hasPrefix(root.standardizedFileURL.path) } ?? PlaylistRecord(
                id: pid, title: f.title, url: f.directory.path, uploader: nil, artworkURL: nil, kind: .folder,
                trackCount: 0, isSynced: true)
            rec.title = f.title
            rec.url = f.directory.path
            rec.isSynced = true
            rec.sortIndex = 2_000_000 + i
            try? store.upsert(rec)

            let old = (try? store.trackIDs(in: pid)) ?? []
            let new = f.files.filter { (try? store.track(MyMusicFolder.trackID(path: $0.path)))??.file == nil }
            var done = 0
            var order: [String] = []
            for file in f.files {
                let id = MyMusicFolder.trackID(path: file.path)
                if let t = try? store.track(id), t.file != nil {
                    order.append(id)
                    if MyMusicFolder.needsDownload(file) { try? FileManager.default.startDownloadingUbiquitousItem(at: file) }
                    continue
                }
                if MyMusicFolder.needsDownload(file) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                    result.waitingForICloud += 1
                    continue
                }
                onChange(.progress(playlistID: pid, done: done, total: new.count))
                if let t = await importedTrack(at: file, id: id, storedAs: file.path) {
                    try? store.upsert(t)
                    await media.makeThumbnail(from: file, id: id)
                    order.append(id)
                    result.added += 1
                    onChange(.track(id))
                } else {
                    store.log(file.lastPathComponent, "Couldn't read it as audio, so it isn't shown in “\(f.title)”.")
                }
                done += 1
            }
            if !new.isEmpty { onChange(.progress(playlistID: pid, done: new.count, total: new.count)) }
            for id in old where !order.contains(id) {
                try? store.deleteTrack(id)
                try? FileManager.default.removeItem(at: Media.thumbnailURL(for: id))
                result.removed += 1
            }
            try? store.setOrder(playlistID: pid, trackIDs: order)
            rec.trackCount = order.count
            rec.lastSyncedAt = Date()
            try? store.upsert(rec)
        }
        onChange(.playlists)
        return result
    }

    /// Takes a music-folder playlist out of Stickmate (rows only — the files stay). Returns tracks removed.
    private func forgetFolderPlaylist(_ p: PlaylistRecord) -> Int {
        let ids = (try? store.trackIDs(in: p.id)) ?? []
        for id in ids where MyMusicFolder.isFolderTrackID(id) {
            try? store.deleteTrack(id)
            try? FileManager.default.removeItem(at: Media.thumbnailURL(for: id))
        }
        try? store.deletePlaylist(p.id)
        return ids.count
    }

    /// Reads a file on this Mac into a library track: tags (or the file name), length, true quality,
    /// and BPM/key unless it's a long set. nil if it isn't readable audio.
    func importedTrack(at file: URL, id: String, storedAs stored: String) async -> TrackRecord? {
        guard let probe = try? await media.probe(file), probe.durationSeconds > 0 else { return nil }
        let tags = await media.tags(file)
        let parsed = LocalFiles.artistAndTitle(tags: tags, fileName: file.lastPathComponent)
        var quality = probe.quality(origin: .attached)
        if quality.codec == .wav, probe.codecName == "pcm_aiff" { quality.codec = .aiff }
        var bpm: Double?, key: MusicalKey?
        if probe.durationSeconds <= LocalFiles.analyseUpToSeconds, let a = try? await media.analyse(file) {
            bpm = a.bpm
            key = a.key
        }
        return TrackRecord(LibraryTrack(soundcloudID: id, url: "", artist: parsed.artist, title: parsed.title, version: parsed.version,
                                        uploader: "", durationSeconds: probe.durationSeconds, bpm: bpm, key: key, quality: quality,
                                        file: stored, status: .downloaded, externalDownloadURL: nil, updatedAt: Date()))
    }
}
