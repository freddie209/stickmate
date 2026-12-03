import AppKit
import DiskArbitration
import Foundation

/// Which physical disk a volume is on, from Disk Arbitration.
struct DiskInfo {
    var wholeDisk: String?          // e.g. "disk3" (APFS volumes share their container's disk)
    var isInternal: Bool?

    init(_ url: URL) {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else { return }
        if let d = DADiskCopyDescription(disk) as? [CFString: Any] {
            isInternal = d[kDADiskDescriptionDeviceInternalKey] as? Bool
        }
        if let whole = DADiskCopyWholeDisk(disk), let name = DADiskGetBSDName(whole) {
            wholeDisk = String(cString: name)
        }
    }
}

/// A USB stick (or SD card) plugged into the Mac.
public struct USBVolume: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public var url: URL
    public var name: String
    /// File system as macOS reports it: "msdos" (FAT32), "exfat", "hfs", "apfs", "ntfs"…
    public var format: String
    public var capacityBytes: Int64
    public var freeBytes: Int64
    public var uuid: String?

    /// What the OPUS-QUAD (and other current Pioneer/AlphaTheta decks) can read.
    public var isDeckCompatible: Bool { ["msdos", "exfat", "hfs"].contains(format.lowercased()) }

    public var formatName: String {
        switch format.lowercased() {
        case "msdos": "FAT32"
        case "exfat": "exFAT"
        case "hfs": "Mac OS Extended"
        case "apfs": "APFS"
        case "ntfs": "NTFS (Windows)"
        default: format
        }
    }
}

/// A folder on the stick holding some playlists, e.g. one per gig ("Birmingham", "Fred's party").
public struct GigFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Playlists in this folder, in order.
    public var playlistIDs: [String]
    public init(id: String = UUID().uuidString, name: String, playlistIDs: [String] = []) {
        self.id = id; self.name = name; self.playlistIDs = playlistIDs
    }
}

/// What goes on a stick: ticked playlists, or (optionally) gig folders of playlists.
public enum USBLayout: Sendable, Equatable {
    case flat([String])
    case folders([GigFolder])

    /// Stable description for "did anything change?".
    var hashValue: Any {
        switch self {
        case .flat(let ids): ids
        case .folders(let gs): gs.map { [$0.id, $0.name] + $0.playlistIDs }
        }
    }

    /// Every playlist on the stick, as "Folder › Playlist" with gig folders, or just the name without.
    public func displayNames(title: (String) -> String?) -> [String] {
        switch self {
        case .flat(let ids): ids.compactMap(title)
        case .folders(let gs): gs.flatMap { g in g.playlistIDs.compactMap(title).map { USBContents.path(folder: g.name, playlist: $0) } }
        }
    }
}

/// What rekordbox has put on a stick.
public struct USBContents: Sendable, Equatable {
    public struct Playlist: Sendable, Equatable {
        public var name: String
        public var isFolder: Bool
        public var parent: String?
        public var songs: [String]
    }
    public var hasOneLibrary: Bool
    public var hasLegacyLibrary: Bool
    public var trackCount: Int
    public var playlists: [Playlist]

    public static let empty = USBContents(hasOneLibrary: false, hasLegacyLibrary: false, trackCount: 0, playlists: [])

    /// Names of the (non-folder) playlists on the stick.
    public var playlistNames: Set<String> { Set(playlists.filter { !$0.isFolder }.map(\.name)) }
    /// Playlists on the stick as "Folder › Playlist" (just the name when not in a folder).
    public var playlistPaths: Set<String> {
        Set(playlists.filter { !$0.isFolder }.map { p in p.parent.map { Self.path(folder: $0, playlist: p.name) } ?? p.name })
    }
    public static func path(folder: String, playlist: String) -> String { "\(folder) › \(playlist)" }
    public var hasRekordboxData: Bool { hasOneLibrary || hasLegacyLibrary }
}

/// What to do to make the stick match the ticks.
public struct USBPlan: Equatable, Sendable {
    public var toAdd: [String]          // ticked, not on the stick yet
    public var leftovers: [String]      // on the stick, not ticked → stick must be cleared first
    public var alreadyThere: [String]
    public var needsClear: Bool { !leftovers.isEmpty }

    /// - Parameters:
    ///   - ticked: names of the playlists you ticked, in order.
    ///   - onStick: names of playlists rekordbox has on the stick.
    public init(ticked: [String], onStick: Set<String>) {
        toAdd = ticked.filter { !onStick.contains($0) }
        alreadyThere = ticked.filter { onStick.contains($0) }
        let t = Set(ticked)
        // Stickmate's own folder names on the stick aren't leftovers.
        leftovers = onStick.filter { !t.contains($0) }.sorted()
    }
}

public enum USBManager {
    /// What macOS says about a mounted volume — everything needed to decide if it's a stick.
    public struct VolumeFacts: Sendable, Equatable {
        public var path: String
        /// The path with links followed ("/Volumes/Macintosh HD" is a link to "/").
        public var resolvedPath: String
        public var isRootFileSystem: Bool?
        public var isInternal: Bool?
        public var isRemovable: Bool?
        public var isEjectable: Bool?
        public var typeName: String
        /// The physical disk it's on is the one the Mac starts from.
        public var onStartupDisk: Bool
        /// The physical disk is inside the Mac (Disk Arbitration).
        public var deviceIsInternal: Bool?
        public init(path: String, resolvedPath: String, isRootFileSystem: Bool?, isInternal: Bool?, isRemovable: Bool?,
                    isEjectable: Bool?, typeName: String, onStartupDisk: Bool, deviceIsInternal: Bool?) {
            self.path = path; self.resolvedPath = resolvedPath; self.isRootFileSystem = isRootFileSystem; self.isInternal = isInternal
            self.isRemovable = isRemovable; self.isEjectable = isEjectable; self.typeName = typeName
            self.onStartupDisk = onStartupDisk; self.deviceIsInternal = deviceIsInternal
        }
    }

    /// Is this a USB stick / SD card Stickmate may show (and so offer to clear or format)?
    /// Anything that is, or might be, part of the Mac's own disk is never a stick.
    public static func isStick(_ f: VolumeFacts) -> Bool {
        guard f.path.hasPrefix("/Volumes/"), f.resolvedPath.hasPrefix("/Volumes/") else { return false }
        guard f.isRootFileSystem != true, !f.onStartupDisk else { return false }
        guard f.isInternal == false, f.deviceIsInternal != true else { return false }
        guard f.isRemovable == true || f.isEjectable == true else { return false }
        // Skip Stickmate's own disk image (an opened .dmg is "ejectable" too).
        if f.typeName.lowercased() == "hfs", f.path.hasPrefix("/Volumes/Stickmate") { return false }
        return true
    }

    static let volumeKeys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey,
                                               .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                               .volumeTypeNameKey, .volumeUUIDStringKey]

    /// Reads what macOS says about the volume at `url`.
    public static func facts(for url: URL) -> VolumeFacts? {
        guard let v = try? url.resourceValues(forKeys: Set(volumeKeys)) else { return nil }
        let disk = DiskInfo(url)
        let startup = DiskInfo(URL(fileURLWithPath: "/"))
        let onStartup = disk.wholeDisk != nil && disk.wholeDisk == startup.wholeDisk
        return VolumeFacts(path: url.path, resolvedPath: url.resolvingSymlinksInPath().path, isRootFileSystem: v.volumeIsRootFileSystem,
                           isInternal: v.volumeIsInternal, isRemovable: v.volumeIsRemovable, isEjectable: v.volumeIsEjectable,
                           typeName: v.volumeTypeName ?? "", onStartupDisk: onStartup, deviceIsInternal: disk.isInternal)
    }

    /// USB sticks and SD cards currently plugged in. Never the Mac's own disk.
    public static func removableVolumes() -> [USBVolume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: volumeKeys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let f = facts(for: url), isStick(f), let v = try? url.resourceValues(forKeys: Set(volumeKeys)) else { return nil }
            return USBVolume(url: url, name: v.volumeLocalizedName ?? url.lastPathComponent, format: v.volumeTypeName ?? "?",
                             capacityBytes: Int64(v.volumeTotalCapacity ?? 0), freeBytes: Int64(v.volumeAvailableCapacity ?? 0),
                             uuid: v.volumeUUIDString)
        }
    }

    public struct NotAStickError: LocalizedError {
        public var name: String
        public var errorDescription: String? {
            "Stickmate stopped: “\(name)” isn't a USB stick (it looks like part of this Mac's own disk), so nothing was changed."
        }
    }

    /// Checks again, just before changing anything, that the volume really is a plugged-in stick.
    public static func requireStick(_ volume: USBVolume) throws {
        guard let f = facts(for: volume.url), isStick(f) else { throw NotAStickError(name: volume.name) }
    }

    /// Reads which playlists rekordbox has on the stick. Never writes to the stick.
    public static func read(_ volume: USBVolume) async -> USBContents {
        guard let helper = RekordboxUpdater.helperURL(),
              let out = try? await ProcessRunner.run(helper, ["usb-read", "--path", volume.url.path], allowFailure: true),
              let obj = try? JSONSerialization.jsonObject(with: out.stdout) as? [String: Any], obj["error"] == nil
        else {
            let rb = volume.url.appendingPathComponent("PIONEER/rekordbox")
            let fm = FileManager.default
            return USBContents(hasOneLibrary: fm.fileExists(atPath: rb.appendingPathComponent("exportLibrary.db").path),
                               hasLegacyLibrary: fm.fileExists(atPath: rb.appendingPathComponent("export.pdb").path),
                               trackCount: 0, playlists: [])
        }
        let pls = (obj["playlists"] as? [[String: Any]] ?? []).map {
            USBContents.Playlist(name: $0["name"] as? String ?? "", isFolder: $0["folder"] as? Bool ?? false,
                                 parent: $0["parent"] as? String, songs: $0["songs"] as? [String] ?? [])
        }
        return USBContents(hasOneLibrary: obj["hasOneLibrary"] as? Bool ?? false, hasLegacyLibrary: obj["hasLegacyLibrary"] as? Bool ?? false,
                           trackCount: obj["trackCount"] as? Int ?? 0, playlists: pls)
    }

    /// The folders rekordbox creates on a stick when it exports. Only these are ever removed.
    public static let rekordboxFolders = ["PIONEER", "Contents"]

    /// Removes rekordbox's export from the stick (so the next export holds exactly your ticks).
    /// Only rekordbox's own folders — every other file on the stick is left alone.
    public static func clearRekordboxData(on volume: USBVolume) throws {
        try requireStick(volume)
        try removeRekordboxFolders(in: volume.url)
    }

    static func removeRekordboxFolders(in root: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.appendingPathComponent("PIONEER/rekordbox").path) else { return }
        for name in rekordboxFolders {
            let u = root.appendingPathComponent(name)
            if fm.fileExists(atPath: u.path) { try fm.removeItem(at: u) }
        }
    }

    public static func eject(_ volume: USBVolume) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
    }

    /// Erases the stick as exFAT (the format the OPUS-QUAD reads best). Everything on it is lost.
    public static func formatExFAT(_ volume: USBVolume, newName: String) async throws {
        try requireStick(volume)
        let name = LibraryPaths.safeFileName(newName, maxLength: 11).uppercased()
        try await ProcessRunner.run(URL(fileURLWithPath: "/usr/sbin/diskutil"), ["eraseVolume", "ExFAT", name, volume.url.path])
    }

    /// Bytes the ticked playlists need (each track counted once, like rekordbox copies it).
    public static func bytesNeeded(trackFiles: [URL]) -> Int64 {
        Set(trackFiles).reduce(0) { sum, u in
            sum + Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}

// MARK: - Plain folders (for other decks)

/// One folder per playlist, files named "01 - Artist - Title.mp3", plus a rekordbox XML file.
/// Everything lives in a "Stickmate" folder on the stick that only Stickmate writes to.
public enum PlainFolderExporter {
    public struct Item: Sendable {
        public var playlist: String
        /// Gig folder this playlist sits in on the stick (nil = straight inside "Stickmate").
        public var folder: String?
        public var files: [(source: URL, artist: String, title: String, bpm: Double?, key: String?, seconds: Double)]
        public init(playlist: String, folder: String? = nil,
                    files: [(source: URL, artist: String, title: String, bpm: Double?, key: String?, seconds: Double)]) {
            self.playlist = playlist; self.folder = folder; self.files = files
        }
    }

    public static let rootName = "Stickmate"

    public static func fileName(index: Int, artist: String, title: String, ext: String) -> String {
        LibraryPaths.safeFileName(String(format: "%02d - %@ - %@", index, artist, title)) + "." + ext
    }

    /// Makes `<stick>/Stickmate/` hold exactly these playlists. Copies only files that are missing or changed.
    public static func sync(_ items: [Item], to volume: USBVolume, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> Int {
        let fm = FileManager.default
        let root = volume.url.appendingPathComponent(rootName, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var wantedFolders = Set<String>()                 // straight inside Stickmate/
        var wantedInGig: [String: Set<String>] = [:]      // gig folder → playlist folders
        let total = items.reduce(0) { $0 + $1.files.count }
        var done = 0, copied = 0
        var xmlTracks: [(id: Int, path: String, artist: String, title: String, bpm: Double?, key: String?, seconds: Double)] = []
        var xmlPlaylists: [(name: String, ids: [Int])] = []
        for item in items {
            let folderName = LibraryPaths.safeFileName(item.playlist)
            var parent = root
            if let gig = item.folder.map({ LibraryPaths.safeFileName($0) }) {
                wantedFolders.insert(gig)
                wantedInGig[gig, default: []].insert(folderName)
                parent = root.appendingPathComponent(gig, isDirectory: true)
            } else {
                wantedFolders.insert(folderName)
            }
            let folder = parent.appendingPathComponent(folderName, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var wantedFiles = Set<String>()
            var ids: [Int] = []
            for (i, f) in item.files.enumerated() {
                let name = fileName(index: i + 1, artist: f.artist, title: f.title, ext: f.source.pathExtension)
                wantedFiles.insert(name)
                let dest = folder.appendingPathComponent(name)
                let srcSize = (try? f.source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                let dstSize = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
                if srcSize != dstSize {
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: f.source, to: dest)
                    copied += 1
                }
                let id = xmlTracks.count + 1
                xmlTracks.append((id, dest.path, f.artist, f.title, f.bpm, f.key, f.seconds))
                ids.append(id)
                done += 1
                progress(done, total)
            }
            // Files from earlier versions of this playlist (renumbered or removed).
            for old in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !wantedFiles.contains(old) && !old.hasPrefix(".") {
                try? fm.removeItem(at: folder.appendingPathComponent(old))
            }
            xmlPlaylists.append((item.folder.map { USBContents.path(folder: $0, playlist: item.playlist) } ?? item.playlist, ids))
        }
        // Playlists you unticked from a gig folder.
        for (gig, wanted) in wantedInGig {
            let dir = root.appendingPathComponent(gig, isDirectory: true)
            for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !wanted.contains(old) && !old.hasPrefix(".") {
                try? fm.removeItem(at: dir.appendingPathComponent(old))
            }
        }
        // Playlists you unticked.
        for old in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !wantedFolders.contains(old) && old != "rekordbox.xml" && !old.hasPrefix(".") {
            try? fm.removeItem(at: root.appendingPathComponent(old))
        }
        try rekordboxXML(tracks: xmlTracks, playlists: xmlPlaylists).write(to: root.appendingPathComponent("rekordbox.xml"), atomically: true, encoding: .utf8)
        return copied
    }

    /// A rekordbox XML file (File → Import in rekordbox / other DJ software reads it).
    public static func rekordboxXML(tracks: [(id: Int, path: String, artist: String, title: String, bpm: Double?, key: String?, seconds: Double)],
                                    playlists: [(name: String, ids: [Int])]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func loc(_ p: String) -> String {
            "file://localhost" + (p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p)
        }
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<DJ_PLAYLISTS Version=\"1.0.0\">\n"
        x += "  <PRODUCT Name=\"Stickmate\" Version=\"1\" Company=\"Stickmate\"/>\n"
        x += "  <COLLECTION Entries=\"\(tracks.count)\">\n"
        for t in tracks {
            var attrs = "TrackID=\"\(t.id)\" Name=\"\(esc(t.title))\" Artist=\"\(esc(t.artist))\" TotalTime=\"\(Int(t.seconds.rounded()))\" Location=\"\(esc(loc(t.path)))\""
            if let b = t.bpm { attrs += String(format: " AverageBpm=\"%.2f\"", b) }
            if let k = t.key { attrs += " Tonality=\"\(esc(k))\"" }
            x += "    <TRACK \(attrs)/>\n"
        }
        x += "  </COLLECTION>\n  <PLAYLISTS>\n    <NODE Type=\"0\" Name=\"ROOT\" Count=\"\(playlists.count)\">\n"
        for p in playlists {
            x += "      <NODE Name=\"\(esc(p.name))\" Type=\"1\" KeyType=\"0\" Entries=\"\(p.ids.count)\">\n"
            for id in p.ids { x += "        <TRACK Key=\"\(id)\"/>\n" }
            x += "      </NODE>\n"
        }
        x += "    </NODE>\n  </PLAYLISTS>\n</DJ_PLAYLISTS>\n"
        return x
    }
}
