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
