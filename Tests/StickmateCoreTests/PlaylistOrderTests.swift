import Foundation
import Testing
@testable import StickmateCore

struct PlaylistOrderTests {
    @Test func chosenOrderSticks() throws {
        let store = try LibraryStore.inMemory()
        for (i, t) in ["Flora", "GROOVE", "Tech House"].enumerated() {
            try store.upsert(PlaylistRecord(id: "p\(i)", title: t, url: "u\(i)", uploader: nil, artworkURL: nil, kind: .mine,
                                            trackCount: 0, isSynced: true, sortIndex: i))
        }
        try store.setPlaylistOrder(["p2", "p0", "p1"])
        #expect(try store.playlists().map(\.title) == ["Tech House", "Flora", "GROOVE"])
        // Your own music stays below the SoundCloud playlists.
        try store.upsert(PlaylistRecord(id: "folder:", title: "Musica", url: "/m", uploader: nil, artworkURL: nil, kind: .folder,
                                        trackCount: 0, isSynced: true, sortIndex: 2_000_000))
        #expect(try store.playlists().last?.id == "folder:")
    }
}
