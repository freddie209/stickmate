import Foundation
import Testing
@testable import StickmateCore

struct LocalFilesTests {
    @Test func sameFileGetsSameID() {
        let a = LocalFiles.trackID(fileName: "My Set.m4a", size: 1000)
        #expect(a == LocalFiles.trackID(fileName: "my set.M4A", size: 1000))
        #expect(a != LocalFiles.trackID(fileName: "My Set.m4a", size: 1001))
        #expect(LocalFiles.isLocalTrackID(a))
        #expect(!LocalFiles.isLocalTrackID("123456"))
    }

    @Test func titleFromTagsThenFileName() {
        let tagged = LocalFiles.artistAndTitle(tags: ["title": "Sunrise (Extended Mix)", "artist": "DJ A"], fileName: "x.m4a")
        #expect(tagged.artist == "DJ A")
        #expect(tagged.title == "Sunrise (Extended Mix)")
        let named = LocalFiles.artistAndTitle(tags: [:], fileName: "Freddie - Summer Set - Part 1.m4a")
        #expect(named.artist == "Freddie")
        #expect(named.title == "Summer Set - Part 1")
        let plain = LocalFiles.artistAndTitle(tags: [:], fileName: "Recording 12.m4a")
        #expect(plain.artist == "")
        #expect(plain.title == "Recording 12")
    }

    @Test func freeDestinationNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sm-free-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(LocalFiles.freeDestination(for: "Set.m4a", in: dir).lastPathComponent == "Set.m4a")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("Set.m4a").path, contents: Data())
        #expect(LocalFiles.freeDestination(for: "Set.m4a", in: dir).lastPathComponent == "Set 2.m4a")
    }

    /// End to end with a real (generated) m4a. Skipped when ffmpeg isn't installed.
    @Test func addSyncAndRemoveAFile() async throws {
        guard let ffmpeg = try? ToolLocator().url(for: .ffmpeg) else { return }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("sm-local-\(UUID().uuidString)")
        let music = tmp.appendingPathComponent("Music"), outside = tmp.appendingPathComponent("Desktop")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let original = outside.appendingPathComponent("My Mix.m4a")
        _ = try await ProcessRunner.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=40",
                                                 "-c:a", "aac", "-b:a", "256k", "-metadata", "title=Summer Set",
                                                 "-metadata", "artist=Freddie", original.path])
        let ogg = outside.appendingPathComponent("Voice memo.ogg")
        fm.createFile(atPath: ogg.path, contents: Data("x".utf8))

        let store = try LibraryStore.inMemory()
        let engine = SyncEngine(store: store, settings: ProcessorSettings(musicDirectory: music),
                                tokenProvider: { nil }, onChange: { _ in })

        let r = await engine.addLocalFiles([original, ogg])
        #expect(r.added == ["Freddie – Summer Set"])
        #expect(r.problems.count == 1)
        #expect(r.problems.first?.contains(".ogg") == true)

        let p = try #require(try store.playlists().first { $0.id == LocalFiles.playlistID })
        #expect(p.kind == .local && p.isSynced)
        let t = try #require(try store.tracks(in: LocalFiles.playlistID).first)
        #expect(t.isLocal && t.hasFile && t.status == .downloaded)
        #expect(t.quality?.codec == .aac && t.quality?.origin == .attached)
        #expect(abs(t.durationSeconds - 40) < 1)
        let copy = music.appendingPathComponent(try #require(t.file))
        #expect(fm.fileExists(atPath: copy.path))
        #expect(try store.allSyncedTracks().map(\.id) == [t.id])

        // Adding the same file again doesn't make a second copy.
        let again = await engine.addLocalFiles([original])
        #expect(again.added.isEmpty && again.alreadyThere == 1)
        #expect(try store.trackIDs(in: LocalFiles.playlistID) == [t.id])

        // Syncing it never goes to SoundCloud (and so works offline).
        try await engine.sync(playlistID: LocalFiles.playlistID)
        #expect(try store.trackIDs(in: LocalFiles.playlistID) == [t.id])

        // rekordbox gets the copy, with no SoundCloud link as its comment.
        let plan = try RekordboxUpdater(store: store, musicDirectory: music).buildPlan(state: .init())
        let items = try #require(plan["playlists"] as? [[String: Any]])
        let rbTrack = try #require((items.first { $0["key"] as? String == LocalFiles.playlistID }?["tracks"] as? [[String: Any]])?.first)
        #expect(rbTrack["path"] as? String == copy.path)
        #expect(rbTrack["comment"] == nil)

        // Removing deletes Stickmate's copy only; the original stays.
        #expect(try await engine.removeLocalTracks([t.id]) == 1)
        #expect(!fm.fileExists(atPath: copy.path))
        #expect(fm.fileExists(atPath: original.path))
        #expect(try store.track(t.id) == nil)
        #expect(try store.playlists().first { $0.id == LocalFiles.playlistID } == nil)
    }
}
