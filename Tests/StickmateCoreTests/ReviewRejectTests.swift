import Foundation
import Testing
@testable import StickmateCore

struct ReviewRejectTests {
    @Test func wrongMatchIsForgottenAndNotSearchedAgain() throws {
        let store = try LibraryStore.inMemory()
        for (id, title, synced) in [("p1", "GROOVE", true), ("p2", "Brum - Christmas", true), ("p3", "Old", false)] {
            try store.upsert(PlaylistRecord(id: id, title: title, url: "u\(id)", uploader: nil, artworkURL: nil, kind: .mine,
                                            trackCount: 1, isSynced: synced))
        }
        let t = TrackRecord(LibraryTrack(soundcloudID: "t1", url: "", artist: "A", title: "Song", version: nil, uploader: "",
                                         durationSeconds: 200, status: .previewOnly, externalDownloadURL: nil, updatedAt: Date()))
        try store.upsert(t)
        for p in ["p1", "p2", "p3"] { try store.setOrder(playlistID: p, trackIDs: ["t1"]) }
        #expect(try store.playlistTitles(containing: "t1") == ["Brum - Christmas", "GROOVE"] || store.playlistTitles(containing: "t1") == ["GROOVE", "Brum - Christmas"])

        try store.saveMatches([MatchRecord(trackID: "t1", rank: 0, source: "youtube", url: "https://y/1", title: "Wrong one",
                                           channel: "c", durationSeconds: 200, strong: false, note: nil, searchedAt: Date())], for: "t1")
        #expect(try store.pendingReview().count == 1)
        try store.rejectMatches(for: "t1")
        #expect(try store.pendingReview().isEmpty)
        #expect(try store.matches(for: "t1").isEmpty)
        // The weekly background search skips anything searched within 7 days — this is "searched" far ahead.
        #expect(try #require(try store.lastSearched("t1")) > Date().addingTimeInterval(365 * 86_400))
        #expect(try store.track("t1") != nil)        // still in the playlist, locked
    }
}
