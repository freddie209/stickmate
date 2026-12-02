import Foundation
import Testing
@testable import StickmateCore

struct MyMusicFolderTests {
    func tempDir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("sm-mymusic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func touch(_ u: URL) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.path, contents: Data("x".utf8))
    }

    @Test func eachFolderWithMusicIsAPlaylist() throws {
        let root = try tempDir().appendingPathComponent("Musica")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try touch(root.appendingPathComponent("Loose.mp3"))
        try touch(root.appendingPathComponent("SETS/10 - Peak.wav"))
        try touch(root.appendingPathComponent("SETS/9 - Warmup.wav"))
        try touch(root.appendingPathComponent("SETS/notes.txt"))
        try touch(root.appendingPathComponent("SETS/half.mp3.part"))
        try touch(root.appendingPathComponent("SETS/.Cloud Only.m4a.icloud"))     // in iCloud, not on this Mac
        try touch(root.appendingPathComponent("Empty/readme.txt"))
        try touch(root.appendingPathComponent("Old/House/a.mp3"))
        try touch(root.appendingPathComponent("New/House/b.mp3"))

        let found = MyMusicFolder.scan(root)
        #expect(found.map(\.relative) == ["", "New/House", "Old/House", "SETS"])
        #expect(found.map(\.title) == ["Musica", "New › House", "Old › House", "SETS"])     // two "House" folders
        let sets = try #require(found.first { $0.relative == "SETS" })
        #expect(sets.files.map(\.lastPathComponent) == ["9 - Warmup.wav", "10 - Peak.wav", "Cloud Only.m4a"])  // Finder order
        #expect(MyMusicFolder.needsDownload(sets.files[2]))
        #expect(!MyMusicFolder.needsDownload(sets.files[0]))
    }

    @Test func draggedFilesAreCopiedInOnce() throws {
        let tmp = try tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("Musica"), desk = tmp.appendingPathComponent("Desktop")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try touch(desk.appendingPathComponent("Set.m4a"))
        try touch(desk.appendingPathComponent("Memo.ogg"))
        try touch(root.appendingPathComponent("Inside.mp3"))

        let r = MyMusicFolder.copyIn([desk.appendingPathComponent("Set.m4a"), desk.appendingPathComponent("Memo.ogg"),
                                      root.appendingPathComponent("Inside.mp3")], to: root)
        #expect(r.added == ["Set"])
        #expect(r.alreadyThere == 1)
        #expect(r.problems.count == 1)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Set.m4a").path))
        #expect(FileManager.default.fileExists(atPath: desk.appendingPathComponent("Set.m4a").path))    // original kept
        #expect(MyMusicFolder.copyIn([desk.appendingPathComponent("Set.m4a")], to: root).alreadyThere == 1)
    }

    /// End to end with real (generated) audio. Skipped when ffmpeg isn't installed.
    @Test func followsTheFolderAndNeverTouchesIt() async throws {
        guard let ffmpeg = try? ToolLocator().url(for: .ffmpeg) else { return }
        let fm = FileManager.default
        let tmp = try tempDir()
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("Musica"), music = tmp.appendingPathComponent("StickmateMusic")
        try fm.createDirectory(at: root.appendingPathComponent("SETS"), withIntermediateDirectories: true)
        func tone(_ path: String, _ title: String) async throws {
            _ = try await ProcessRunner.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=35", "-c:a", "libmp3lame",
                                                     "-b:a", "192k", "-metadata", "title=\(title)", "-metadata", "artist=Freddie",
                                                     root.appendingPathComponent(path).path])
        }
        try await tone("Loose.mp3", "Loose One")
        try await tone("SETS/Set A.mp3", "Set A")

        let store = try LibraryStore.inMemory()
        var engine = SyncEngine(store: store, settings: ProcessorSettings(musicDirectory: music, myMusicFolder: root),
                                tokenProvider: { nil }, onChange: { _ in })
        var r = await engine.refreshMyMusicFolder()
        #expect(r.added == 2 && r.playlists == 2)
        let ids = try store.playlists().filter { $0.kind == .folder }.map(\.id)
        #expect(ids == ["folder:", "folder:SETS"])
        let setA = try #require(try store.tracks(in: "folder:SETS").first)
        #expect(setA.title == "Set A" && setA.artist == "Freddie" && setA.isLocal && setA.hasFile)
        #expect(setA.file == root.appendingPathComponent("SETS/Set A.mp3").path)
        #expect(setA.quality?.codec == .mp3)

        // rekordbox gets the file where it is.
        let plan = try RekordboxUpdater(store: store, musicDirectory: music).buildPlan(state: .init())
        let pls = try #require(plan["playlists"] as? [[String: Any]])
        let sets = try #require(pls.first { $0["key"] as? String == "folder:SETS" })
        #expect((sets["tracks"] as? [[String: Any]])?.first?["path"] as? String == setA.file)

        // A new file in Finder appears; a deleted one goes; nothing else is re-read.
        try await tone("SETS/Set B.mp3", "Set B")
        try fm.removeItem(at: root.appendingPathComponent("Loose.mp3"))
        r = await engine.refreshMyMusicFolder()
        #expect(r.added == 1 && r.removed == 1)
        #expect(try store.tracks(in: "folder:SETS").map(\.title) == ["Set A", "Set B"])
        #expect(try store.playlists().contains { $0.id == "folder:" } == false)       // no loose music left

        // Syncing a folder playlist just checks the folder (never SoundCloud).
        try await engine.sync(playlistID: "folder:SETS")
        #expect(try store.trackIDs(in: "folder:SETS").count == 2)

        // Untick-and-delete (or any clean-up) never deletes your files.
        _ = try await engine.untick(playlistID: "folder:SETS", deleteFiles: true)
        #expect(fm.fileExists(atPath: root.appendingPathComponent("SETS/Set A.mp3").path))

        // Stop using the folder: its playlists leave Stickmate; the files stay.
        engine = SyncEngine(store: store, settings: ProcessorSettings(musicDirectory: music), tokenProvider: { nil }, onChange: { _ in })
        r = await engine.refreshMyMusicFolder()
        #expect(try store.playlists().filter { $0.kind == .folder }.isEmpty)
        #expect(try store.track(setA.id) == nil)
        #expect(fm.fileExists(atPath: root.appendingPathComponent("SETS/Set A.mp3").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("SETS/Set B.mp3").path))
    }
}
