import Foundation
import Testing
@testable import StickmateCore

struct LibraryStoreTests {
    func track(_ id: String) -> TrackRecord {
        TrackRecord(LibraryTrack(soundcloudID: id, url: "u\(id)", artist: "A", title: "T\(id)", version: nil, uploader: "U",
                                 durationSeconds: 200, status: .downloaded, externalDownloadURL: nil, updatedAt: Date()))
    }
    func playlist(_ id: String, synced: Bool = true) -> PlaylistRecord {
        PlaylistRecord(id: id, title: "P\(id)", url: "https://soundcloud.com/x/sets/\(id)", uploader: nil, artworkURL: nil,
                       kind: .mine, trackCount: 0, isSynced: synced)
    }

    @Test func orderIsKeptAndUpdated() throws {
        let s = try LibraryStore.inMemory()
        try s.upsert(playlist("p"))
        for id in ["1", "2", "3", "4"] { try s.upsert(track(id)) }
        try s.setOrder(playlistID: "p", trackIDs: ["3", "1", "2"])
        #expect(try s.tracks(in: "p").map(\.id) == ["3", "1", "2"])
        let d = try s.setOrder(playlistID: "p", trackIDs: ["1", "4", "3"])
        #expect(d.added == ["4"])
        #expect(d.removed == ["2"])
        #expect(try s.tracks(in: "p").map(\.id) == ["1", "4", "3"])
        #expect(try s.playlists().first?.trackCount == 3)
    }

    @Test func trackStoredOnceAcrossPlaylists() throws {
        let s = try LibraryStore.inMemory()
        try s.upsert(playlist("a")); try s.upsert(playlist("b"))
        try s.upsert(track("1")); try s.upsert(track("2"))
        try s.setOrder(playlistID: "a", trackIDs: ["1", "2"])
        try s.setOrder(playlistID: "b", trackIDs: ["2"])
        #expect(try s.allSyncedTracks().count == 2)
    }

    @Test func untickingNeverDeletesTracksStillInAnotherTickedPlaylist() throws {
        let s = try LibraryStore.inMemory()
        try s.upsert(playlist("a")); try s.upsert(playlist("b")); try s.upsert(playlist("c", synced: false))
        for id in ["1", "2", "3"] { try s.upsert(track(id)) }
        try s.setOrder(playlistID: "a", trackIDs: ["1", "2", "3"])
        try s.setOrder(playlistID: "b", trackIDs: ["2"])          // ticked → keeps 2
        try s.setOrder(playlistID: "c", trackIDs: ["3"])          // not ticked → doesn't keep 3
        let keep = try s.trackIDsKept(excluding: "a")
        #expect(RemovalPlanner.filesToDelete(playlistTracks: try s.trackIDs(in: "a"), keptByOthers: keep) == ["1", "3"])
    }

    @Test func statusAndQualityRoundTrip() throws {
        let s = try LibraryStore.inMemory()
        var t = track("9")
        t.status = .unavailable("DRM")
        t.quality = AudioQuality(origin: .youtube, codec: .aac, kbps: 128)
        try s.upsert(t)
        let back = try #require(try s.track("9"))
        #expect(back.status == .unavailable("DRM"))
        #expect(back.quality?.badge == "YouTube AAC 128")
    }

    @Test func soundcloudIDFromFileName() {
        #expect(SyncEngine.soundcloudID(in: "Artist - Title (X Remix) [sc12345].m4a") == "12345")
        #expect(SyncEngine.soundcloudID(in: "random.mp3") == nil)
    }
}

struct Phase2RuleTests {
    func track(_ id: String) -> TrackRecord {
        var t = TrackRecord(LibraryTrack(soundcloudID: id, url: "u\(id)", artist: "A", title: "T\(id)", version: nil, uploader: "U",
                                         durationSeconds: 200, status: .downloaded, externalDownloadURL: nil, updatedAt: Date()))
        t.file = "Tracks/\(id).m4a"
        return t
    }
    func playlist(_ id: String, synced: Bool = true) -> PlaylistRecord {
        PlaylistRecord(id: id, title: "P\(id)", url: "x/\(id)", uploader: nil, artworkURL: nil, kind: .mine, trackCount: 0, isSynced: synced)
    }

    @Test func goneTracksKeepTheirPlace() {
        #expect(OrderMerge.merge(old: ["a", "b", "c", "d"], soundcloud: ["a", "c", "d"], gone: ["b"]) == ["a", "b", "c", "d"])
        #expect(OrderMerge.merge(old: ["a", "b", "c"], soundcloud: ["b", "c"], gone: ["a"]) == ["a", "b", "c"])
        // Removed on purpose (not gone) → really removed.
        #expect(OrderMerge.merge(old: ["a", "b", "c"], soundcloud: ["a", "c"], gone: []) == ["a", "c"])
        // New tracks and reorders from SoundCloud still win.
        #expect(OrderMerge.merge(old: ["a", "b", "c"], soundcloud: ["c", "x", "a"], gone: ["b"]) == ["c", "x", "a", "b"])
    }

    @Test func removedBinOnlyHoldsTracksInNoSyncedPlaylist() throws {
        let s = try LibraryStore.inMemory()
        try s.upsert(playlist("a")); try s.upsert(playlist("b"))
        for id in ["1", "2", "3"] { try s.upsert(track(id)) }
        try s.setOrder(playlistID: "a", trackIDs: ["1", "2", "3"])
        try s.setOrder(playlistID: "b", trackIDs: ["2"])
        // 2 and 3 removed from "a" on SoundCloud; 2 is still in "b".
        try s.setOrder(playlistID: "a", trackIDs: ["1"])
        // A track that's in no playlist at all (e.g. adopted file) isn't "removed".
        try s.upsert(track("9"))
        try s.markRemoved(["2", "3"])
        #expect(try s.removedTracks().map(\.id) == ["3"])
        // Expiry: nothing yet, everything after 30 days.
        #expect(try s.expiredRemoved(days: 30).isEmpty)
        #expect(try s.expiredRemoved(days: 30, now: Date().addingTimeInterval(31 * 86_400)).map(\.id) == ["3"])
        // It comes back → leaves the bin.
        try s.setOrder(playlistID: "a", trackIDs: ["1", "3"])
        try s.markRemoved([])
        #expect(try s.removedTracks().isEmpty)
    }
}

struct MatchStoreTests {
    @Test func pendingReviewListsLockedTracksWithMatches() throws {
        let s = try LibraryStore.inMemory()
        try s.upsert(PlaylistRecord(id: "p", title: "P", url: "x", uploader: nil, artworkURL: nil, kind: .mine, trackCount: 0, isSynced: true))
        var locked = TrackRecord(LibraryTrack(soundcloudID: "1", url: "u", artist: "A", title: "Locked", version: nil, uploader: "U",
                                              durationSeconds: 300, status: .unavailable("DRM"), externalDownloadURL: nil, updatedAt: Date()))
        locked.file = nil
        var fine = locked; fine.id = "2"; fine.file = "Tracks/x.m4a"; fine.status = .downloaded
        try s.upsert(locked); try s.upsert(fine)
        try s.setOrder(playlistID: "p", trackIDs: ["1", "2"])
        #expect(try s.pendingReview().isEmpty)
        #expect(try s.lastSearched("1") == nil)
        let m = MatchRecord(trackID: "1", rank: 0, source: "youtube", url: "https://y/1", title: "A - Locked", channel: "A",
                            durationSeconds: 300, strong: true, note: nil, searchedAt: Date())
        try s.saveMatches([m], for: "1")
        #expect(try s.pendingReview().map(\.track.id) == ["1"])
        #expect(try s.lastSearched("1") != nil)
        // A search that found nothing still counts as searched, but isn't in Review.
        try s.saveMatches([], for: "1")
        #expect(try s.pendingReview().isEmpty)
        #expect(try s.lastSearched("1") != nil)
    }
}

struct HiddenTrackTests {
    func track(_ id: String) -> TrackRecord {
        var t = TrackRecord(LibraryTrack(soundcloudID: id, url: "u\(id)", artist: "A", title: "T\(id)", version: nil, uploader: "U",
                                         durationSeconds: 200, status: .downloaded, externalDownloadURL: nil, updatedAt: Date()))
        t.file = "Tracks/\(id).m4a"
        return t
    }

    @Test func hiddenTrackLeavesOnlyThatPlaylistAndCanComeBack() throws {
        let s = try LibraryStore.inMemory()
        for p in ["a", "b"] {
            try s.upsert(PlaylistRecord(id: p, title: p, url: p, uploader: nil, artworkURL: nil, kind: .mine, trackCount: 0, isSynced: true))
        }
        for id in ["1", "2", "3"] { try s.upsert(track(id)) }
        try s.setOrder(playlistID: "a", trackIDs: ["1", "2", "3"])
        try s.setOrder(playlistID: "b", trackIDs: ["2"])
        try s.hide(trackID: "2", in: "a")
        #expect(try s.trackIDs(in: "a") == ["1", "3"])
        #expect(try s.trackIDs(in: "b") == ["2"])                 // other playlist untouched
        #expect(try s.removedTracks().isEmpty)                    // still used by "b", so not in Removed
        #expect(try s.hiddenTrackIDs(in: "a") == ["2"])
        try s.hide(trackID: "3", in: "a")
        #expect(try s.removedTracks().map(\.id) == ["3"])          // not used anywhere else → Removed bin (file kept 30 days)
        try s.unhide(trackID: "3", in: "a")
        #expect(try s.hiddenTrackIDs(in: "a") == ["2"])
    }
}
