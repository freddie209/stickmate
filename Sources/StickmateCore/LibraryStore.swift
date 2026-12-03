import Foundation
import GRDB

// MARK: - Records

/// A playlist Stickmate knows about. `isSynced` = ticked in Manage Playlists (kept downloaded).
public struct PlaylistRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "playlist"
    public enum Kind: String, Codable, Sendable { case mine, liked, likes, link, local, folder }

    public var id: String                 // SoundCloud playlist ID ("likes:<user>" for Likes)
    public var title: String
    public var url: String
    public var uploader: String?
    public var artworkURL: String?
    public var kind: Kind
    public var trackCount: Int
    public var isSynced: Bool
    public var sortIndex: Int
    public var lastSyncedAt: Date?
    public var addedAt: Date

    public init(id: String, title: String, url: String, uploader: String?, artworkURL: String?, kind: Kind,
                trackCount: Int, isSynced: Bool, sortIndex: Int = 0, lastSyncedAt: Date? = nil, addedAt: Date = Date()) {
        self.id = id; self.title = title; self.url = url; self.uploader = uploader; self.artworkURL = artworkURL
        self.kind = kind; self.trackCount = trackCount; self.isSynced = isSynced; self.sortIndex = sortIndex
        self.lastSyncedAt = lastSyncedAt; self.addedAt = addedAt
    }
}

/// A track's place in a playlist.
public struct PlaylistEntry: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "playlistEntry"
    public var playlistID: String
    public var trackID: String
    public var position: Int
}

/// A track, stored once however many playlists it's in.
public struct TrackRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "track"
    public var id: String                 // SoundCloud track ID
    public var url: String
    public var artist: String
    public var title: String
    public var version: String?
    public var uploader: String
    public var durationSeconds: Double
    public var bpm: Double?
    public var keyCamelot: String?
    public var quality: AudioQuality?
    public var file: String?              // relative to the music folder
    public var status: TrackStatus
    public var note: String?
    public var externalDownloadURL: String?
    public var artworkURL: String?
    public var updatedAt: Date
    /// When it left every synced playlist (it then sits in the Removed bin until purged).
    public var removedAt: Date?
    /// The track was deleted or made private on SoundCloud; the local copy is kept.
    public var goneFromSoundCloud: Bool

    public var key: MusicalKey? { keyCamelot.flatMap(MusicalKey.init(parsing:)) }
    public var hasFile: Bool { file != nil }
    /// SoundCloud won't give us this one (label DRM or Go+ preview only).
    public var isLockedStatus: Bool {
        switch status {
        case .unavailable, .previewOnly: true
        default: false
        }
    }
    /// Something the user may want to do something about.
    public var needsAttention: Bool {
        if hasFile { return note != nil }
        return true
    }

    public init(_ t: LibraryTrack, artworkURL: String? = nil) {
        id = t.soundcloudID; url = t.url; artist = t.artist; title = t.title; version = t.version
        uploader = t.uploader; durationSeconds = t.durationSeconds; bpm = t.bpm; keyCamelot = t.key?.camelot
        quality = t.quality; file = t.file; status = t.status; note = t.note
        externalDownloadURL = t.externalDownloadURL?.absoluteString; self.artworkURL = artworkURL; updatedAt = t.updatedAt
        removedAt = nil; goneFromSoundCloud = false
    }
}

/// A copy of a locked track found elsewhere, waiting for the user's OK.
public struct MatchRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "altMatch"
    public var trackID: String
    public var rank: Int                  // 0 = best
    public var source: String             // "youtube" / "bandcamp"
    public var url: String
    public var title: String
    public var channel: String
    public var durationSeconds: Double?
    public var strong: Bool
    public var note: String?              // why it's only "possible"
    public var searchedAt: Date

    public var candidate: AltCandidate {
        AltCandidate(source: AltCandidate.Source(rawValue: source) ?? .youtube, url: url, title: title,
                     channel: channel, durationSeconds: durationSeconds)
    }
}

/// A line in the failure log.
public struct LogEntry: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "logEntry"
    public var id: Int64?
    public var date: Date
    public var trackID: String?
    public var title: String
    public var message: String
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

// MARK: - Store

/// The library database (one SQLite file in Application Support). All reads and writes go through here.
public final class LibraryStore: Sendable {
    public let db: DatabaseQueue

    public static func open(at url: URL = LibraryPaths.supportDirectory.appendingPathComponent("Library.sqlite")) throws -> LibraryStore {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try LibraryStore(DatabaseQueue(path: url.path))
    }

    /// In-memory store for tests.
    public static func inMemory() throws -> LibraryStore { try LibraryStore(DatabaseQueue()) }

    init(_ db: DatabaseQueue) throws {
        self.db = db
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "playlist") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("url", .text).notNull()
                t.column("uploader", .text)
                t.column("artworkURL", .text)
                t.column("kind", .text).notNull()
                t.column("trackCount", .integer).notNull()
                t.column("isSynced", .boolean).notNull()
                t.column("sortIndex", .integer).notNull()
                t.column("lastSyncedAt", .datetime)
                t.column("addedAt", .datetime).notNull()
            }
            try db.create(table: "track") { t in
                t.primaryKey("id", .text)
                t.column("url", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("title", .text).notNull()
                t.column("version", .text)
                t.column("uploader", .text).notNull()
                t.column("durationSeconds", .double).notNull()
                t.column("bpm", .double)
                t.column("keyCamelot", .text)
                t.column("quality", .jsonText)
                t.column("file", .text)
                t.column("status", .jsonText).notNull()
                t.column("note", .text)
                t.column("externalDownloadURL", .text)
                t.column("artworkURL", .text)
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "playlistEntry") { t in
                t.column("playlistID", .text).notNull().references("playlist", onDelete: .cascade)
                t.column("trackID", .text).notNull()
                t.column("position", .integer).notNull()
                t.primaryKey(["playlistID", "trackID"])
            }
            try db.create(index: "playlistEntry_track", on: "playlistEntry", columns: ["trackID"])
            try db.create(table: "logEntry") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("date", .datetime).notNull()
                t.column("trackID", .text)
                t.column("title", .text).notNull()
                t.column("message", .text).notNull()
            }
        }
        migrator.registerMigration("v2-removed-bin") { db in
            try db.alter(table: "track") { t in
                t.add(column: "removedAt", .datetime)
                t.add(column: "goneFromSoundCloud", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v3-matches") { db in
            try db.create(table: "altMatch") { t in
                t.column("trackID", .text).notNull()
                t.column("rank", .integer).notNull()
                t.column("source", .text).notNull()
                t.column("url", .text).notNull()
                t.column("title", .text).notNull()
                t.column("channel", .text).notNull()
                t.column("durationSeconds", .double)
                t.column("strong", .boolean).notNull()
                t.column("note", .text)
                t.column("searchedAt", .datetime).notNull()
                t.primaryKey(["trackID", "rank"])
            }
            // A search that found nothing still counts as "searched" (so we don't search again every sync).
            try db.create(table: "matchSearch") { t in
                t.primaryKey("trackID", .text)
                t.column("searchedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v4-hidden") { db in
            // Tracks the user removed from a playlist in Stickmate only (SoundCloud keeps them).
            try db.create(table: "hiddenEntry") { t in
                t.column("playlistID", .text).notNull().references("playlist", onDelete: .cascade)
                t.column("trackID", .text).notNull()
                t.column("hiddenAt", .datetime).notNull()
                t.primaryKey(["playlistID", "trackID"])
            }
        }
        try migrator.migrate(db)
    }

    // MARK: Playlists

    public func playlists() throws -> [PlaylistRecord] {
        try db.read { try PlaylistRecord.order(Column("sortIndex"), Column("title")).fetchAll($0) }
    }

    /// Puts these playlists in this order (the sidebar's, and the order "Sync All" downloads them in).
    public func setPlaylistOrder(_ ids: [String]) throws {
        try db.write { db in
            for (i, id) in ids.enumerated() {
                try db.execute(sql: "UPDATE playlist SET sortIndex = ? WHERE id = ?", arguments: [i, id])
            }
        }
    }

    public func upsert(_ p: PlaylistRecord) throws {
        try db.write { try p.save($0) }
    }

    public func setSynced(_ id: String, _ synced: Bool) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE playlist SET isSynced = ? WHERE id = ?", arguments: [synced, id])
        }
    }

    public func deletePlaylist(_ id: String) throws {
        _ = try db.write { try PlaylistRecord.deleteOne($0, key: id) }
    }

    /// Replaces a playlist's track order. Returns what changed.
    @discardableResult
    public func setOrder(playlistID: String, trackIDs: [String]) throws -> ListDiff<String> {
        try db.write { db in
            let old = try String.fetchAll(db, sql: "SELECT trackID FROM playlistEntry WHERE playlistID = ? ORDER BY position",
                                          arguments: [playlistID])
            let diff = ListDiff(old: old, new: trackIDs)
            if !diff.isEmpty {
                try db.execute(sql: "DELETE FROM playlistEntry WHERE playlistID = ?", arguments: [playlistID])
                for (i, id) in diff.newOrder.enumerated() {
                    try PlaylistEntry(playlistID: playlistID, trackID: id, position: i).insert(db)
                }
            }
            try db.execute(sql: "UPDATE playlist SET trackCount = ? WHERE id = ?", arguments: [diff.newOrder.count, playlistID])
            return diff
        }
    }

    public func trackIDs(in playlistID: String) throws -> [String] {
        try db.read {
            try String.fetchAll($0, sql: "SELECT trackID FROM playlistEntry WHERE playlistID = ? ORDER BY position",
                                arguments: [playlistID])
        }
    }

    // MARK: Tracks

    public func upsert(_ t: TrackRecord) throws { try db.write { try t.save($0) } }

    /// Forgets a track completely (used for files added from this Mac when they're removed).
    public func deleteTrack(_ id: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM playlistEntry WHERE trackID = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM hiddenEntry WHERE trackID = ?", arguments: [id])
            _ = try TrackRecord.deleteOne(db, key: id)
        }
    }

    public func track(_ id: String) throws -> TrackRecord? { try db.read { try TrackRecord.fetchOne($0, key: id) } }

    /// Tracks of one playlist, in playlist order (tracks not fetched yet are skipped).
    public func tracks(in playlistID: String) throws -> [TrackRecord] {
        try db.read {
            try TrackRecord.fetchAll($0, sql: """
                SELECT track.* FROM track JOIN playlistEntry e ON e.trackID = track.id
                WHERE e.playlistID = ? ORDER BY e.position
                """, arguments: [playlistID])
        }
    }

    /// Every track in at least one synced playlist.
    public func allSyncedTracks() throws -> [TrackRecord] {
        try db.read {
            try TrackRecord.fetchAll($0, sql: """
                SELECT DISTINCT track.* FROM track JOIN playlistEntry e ON e.trackID = track.id
                JOIN playlist p ON p.id = e.playlistID WHERE p.isSynced ORDER BY track.artist, track.title
                """)
        }
    }

    /// Track IDs that belong to *some other* synced playlist (so their files must be kept).
    public func trackIDsKept(excluding playlistID: String) throws -> Set<String> {
        try db.read {
            Set(try String.fetchAll($0, sql: """
                SELECT DISTINCT e.trackID FROM playlistEntry e JOIN playlist p ON p.id = e.playlistID
                WHERE p.isSynced AND p.id != ?
                """, arguments: [playlistID]))
        }
    }

    // MARK: Hidden (removed in Stickmate only)

    public func hiddenTrackIDs(in playlistID: String) throws -> Set<String> {
        try db.read { Set(try String.fetchAll($0, sql: "SELECT trackID FROM hiddenEntry WHERE playlistID = ?", arguments: [playlistID])) }
    }

    public func hiddenTracks(in playlistID: String) throws -> [TrackRecord] {
        try db.read {
            try TrackRecord.fetchAll($0, sql: """
                SELECT track.* FROM track JOIN hiddenEntry h ON h.trackID = track.id WHERE h.playlistID = ? ORDER BY h.hiddenAt DESC
                """, arguments: [playlistID])
        }
    }

    /// Takes a track out of a playlist in Stickmate only. It stays out on every sync until unhidden.
    public func hide(trackID: String, in playlistID: String) throws {
        try db.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO hiddenEntry (playlistID, trackID, hiddenAt) VALUES (?, ?, ?)",
                           arguments: [playlistID, trackID, Date()])
        }
        let order = try trackIDs(in: playlistID).filter { $0 != trackID }
        try setOrder(playlistID: playlistID, trackIDs: order)
        try markRemoved([trackID])
    }

    public func unhide(trackID: String, in playlistID: String) throws {
        try db.write { try $0.execute(sql: "DELETE FROM hiddenEntry WHERE playlistID = ? AND trackID = ?", arguments: [playlistID, trackID]) }
    }

    // MARK: Removed bin

    /// Tracks in the Removed bin: they left every synced playlist and still have a file.
    public func removedTracks() throws -> [TrackRecord] {
        try db.read {
            try TrackRecord.fetchAll($0, sql: """
                SELECT * FROM track WHERE removedAt IS NOT NULL AND file IS NOT NULL
                AND id NOT IN (SELECT e.trackID FROM playlistEntry e JOIN playlist p ON p.id = e.playlistID WHERE p.isSynced)
                ORDER BY removedAt DESC
                """)
        }
    }

    /// Puts tracks that just left a playlist into the Removed bin — unless another synced playlist still has them.
    /// Also takes tracks out of the bin when they're back in a synced playlist.
    public func markRemoved(_ ids: [String], now: Date = Date()) throws {
        try db.write { db in
            let kept = Set(try String.fetchAll(db, sql: """
                SELECT DISTINCT e.trackID FROM playlistEntry e JOIN playlist p ON p.id = e.playlistID WHERE p.isSynced
                """))
            for id in ids where !kept.contains(id) {
                try db.execute(sql: "UPDATE track SET removedAt = ? WHERE id = ? AND removedAt IS NULL AND file IS NOT NULL",
                               arguments: [now, id])
            }
            try db.execute(sql: """
                UPDATE track SET removedAt = NULL WHERE removedAt IS NOT NULL
                AND id IN (SELECT e.trackID FROM playlistEntry e JOIN playlist p ON p.id = e.playlistID WHERE p.isSynced)
                """)
        }
    }

    /// Removed-bin tracks older than `days`: their files can go.
    public func expiredRemoved(days: Int, now: Date = Date()) throws -> [TrackRecord] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return try removedTracks().filter { ($0.removedAt ?? now) < cutoff }
    }

    // MARK: Matches ("find elsewhere" results waiting for approval)

    public func saveMatches(_ m: [MatchRecord], for trackID: String, at date: Date = Date()) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM altMatch WHERE trackID = ?", arguments: [trackID])
            for r in m { try r.insert(db) }
            try db.execute(sql: "INSERT OR REPLACE INTO matchSearch (trackID, searchedAt) VALUES (?, ?)", arguments: [trackID, date])
        }
    }

    public func matches(for trackID: String) throws -> [MatchRecord] {
        try db.read { try MatchRecord.filter(Column("trackID") == trackID).order(Column("rank")).fetchAll($0) }
    }

    public func clearMatches(for trackID: String) throws {
        try db.write { try $0.execute(sql: "DELETE FROM altMatch WHERE trackID = ?", arguments: [trackID]) }
    }

    /// You listened and none of the copies is right: forget them, and don't look again by itself
    /// ("Find…" still works if you change your mind). The track stays in its playlists, locked.
    public func rejectMatches(for trackID: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM altMatch WHERE trackID = ?", arguments: [trackID])
            try db.execute(sql: "INSERT OR REPLACE INTO matchSearch (trackID, searchedAt) VALUES (?, ?)",
                           arguments: [trackID, Self.neverSearchAgain])
        }
    }

    /// A "last searched" date far ahead, so the weekly background search always skips the track.
    static let neverSearchAgain = Date(timeIntervalSince1970: 32_503_680_000)     // year 3000

    /// Names of the synced playlists a track is in, in sidebar order.
    public func playlistTitles(containing trackID: String) throws -> [String] {
        try db.read {
            try String.fetchAll($0, sql: """
                SELECT p.title FROM playlist p JOIN playlistEntry e ON e.playlistID = p.id
                WHERE e.trackID = ? AND p.isSynced ORDER BY p.sortIndex, p.title
                """, arguments: [trackID])
        }
    }

    /// When this track was last searched for, if ever.
    public func lastSearched(_ trackID: String) throws -> Date? {
        try db.read { try Date.fetchOne($0, sql: "SELECT searchedAt FROM matchSearch WHERE trackID = ?", arguments: [trackID]) }
    }

    /// Locked tracks in synced playlists that have a match waiting, best match first.
    public func pendingReview() throws -> [(track: TrackRecord, matches: [MatchRecord])] {
        let locked = try allSyncedTracks().filter { !$0.hasFile }
        return try locked.compactMap { t in
            let m = try matches(for: t.id)
            return m.isEmpty ? nil : (t, m)
        }
    }

    // MARK: Log

    public func log(_ title: String, _ message: String, trackID: String? = nil) {
        var e = LogEntry(id: nil, date: Date(), trackID: trackID, title: title, message: message)
        try? db.write { try e.insert($0) }
    }

    public func logEntries(limit: Int = 500) throws -> [LogEntry] {
        try db.read { try LogEntry.order(Column("date").desc).limit(limit).fetchAll($0) }
    }
}

/// Which files to delete when a playlist is unticked: only tracks in no other synced playlist.
public enum RemovalPlanner {
    public static func filesToDelete(playlistTracks: [String], keptByOthers: Set<String>) -> [String] {
        playlistTracks.filter { !keptByOthers.contains($0) }
    }
}
