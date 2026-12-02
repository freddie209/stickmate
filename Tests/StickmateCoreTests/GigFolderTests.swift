import Foundation
import Testing
@testable import StickmateCore

struct GigFolderTests {
    let titles = ["a": "Disco", "b": "House", "c": "Techno"]

    @Test func layoutNamesMatchWhatTheStickShows() {
        let flat = USBLayout.flat(["a", "b"])
        #expect(flat.displayNames { titles[$0] } == ["Disco", "House"])
        let gigs = USBLayout.folders([GigFolder(id: "1", name: "Birmingham", playlistIDs: ["a", "b"]),
                                      GigFolder(id: "2", name: "Fred party", playlistIDs: ["b"])])
        #expect(gigs.displayNames { titles[$0] } == ["Birmingham › Disco", "Birmingham › House", "Fred party › House"])

        // What rekordbox put on the stick: the folders, with playlists inside.
        let onStick = USBContents(hasOneLibrary: true, hasLegacyLibrary: false, trackCount: 3, playlists: [
            .init(name: "Birmingham", isFolder: true, parent: nil, songs: []),
            .init(name: "Disco", isFolder: false, parent: "Birmingham", songs: []),
            .init(name: "House", isFolder: false, parent: "Birmingham", songs: []),
            .init(name: "Fred party", isFolder: true, parent: nil, songs: []),
            .init(name: "Techno", isFolder: false, parent: "Fred party", songs: []),
        ])
        let plan = USBPlan(ticked: gigs.displayNames { titles[$0] }, onStick: onStick.playlistPaths)
        #expect(plan.toAdd == ["Fred party › House"])
        #expect(plan.leftovers == ["Fred party › Techno"])
        #expect(plan.alreadyThere.count == 2)
    }

    @Test func rekordboxPlanHasTheGigFoldersAndRemembersThem() throws {
        let store = try LibraryStore.inMemory()
        for (id, title) in titles {
            try store.upsert(PlaylistRecord(id: id, title: title, url: "u\(id)", uploader: nil, artworkURL: nil, kind: .mine,
                                            trackCount: 0, isSynced: id != "c"))
        }
        let updater = RekordboxUpdater(store: store, musicDirectory: URL(fileURLWithPath: "/tmp"))
        let gigs = [GigFolder(id: "g1", name: "Birmingham", playlistIDs: ["a", "c"]), GigFolder(id: "g2", name: "Edinburgh", playlistIDs: ["b"])]
        var state = RekordboxUpdater.State()
        state.usbGroupIds = ["g1": "999"]
        let plan = try updater.buildPlan(state: state, usb: .folders(gigs))
        let usb = try #require(plan["usbFolder"] as? [String: Any])
        let groups = try #require(usb["groups"] as? [[String: Any]])
        #expect(groups.map { $0["name"] as? String } == ["Birmingham", "Edinburgh"])
        #expect(groups[0]["playlistKeys"] as? [String] == ["a"])          // "c" isn't synced, so it's left out
        #expect(groups[0]["rekordboxId"] as? String == "999")
        #expect(groups[1]["rekordboxId"] == nil)
        #expect(usb["playlistKeys"] == nil)

        // A normal update (no USB screen) keeps the gig folders as they were.
        state.usbGroups = gigs
        let again = try updater.buildPlan(state: state)
        #expect(((again["usbFolder"] as? [String: Any])?["groups"] as? [[String: Any]])?.count == 2)

        // No gig folders: the plain list, as before.
        let flat = try updater.buildPlan(state: .init(), usb: .flat(["b", "a"]))
        #expect((flat["usbFolder"] as? [String: Any])?["playlistKeys"] as? [String] == ["b", "a"])
    }

    @Test func plainFoldersNestInsideGigFolders() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("sm-gigs-\(UUID().uuidString)")
        let stick = tmp.appendingPathComponent("STICK"), src = tmp.appendingPathComponent("src")
        try fm.createDirectory(at: stick, withIntermediateDirectories: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let song = src.appendingPathComponent("song.mp3")
        fm.createFile(atPath: song.path, contents: Data(repeating: 1, count: 100))
        let file = (source: song, artist: "A", title: "T", bpm: Double?(124), key: String?.none, seconds: 200.0)
        let vol = USBVolume(url: stick, name: "STICK", format: "exfat", capacityBytes: 0, freeBytes: 0, uuid: nil)
        let root = stick.appendingPathComponent(PlainFolderExporter.rootName)

        _ = try PlainFolderExporter.sync([.init(playlist: "Disco", folder: "Birmingham", files: [file]),
                                          .init(playlist: "House", folder: "Birmingham", files: [file]),
                                          .init(playlist: "House", folder: "Fred party", files: [file])], to: vol)
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Birmingham/Disco/01 - A - T.mp3").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Fred party/House/01 - A - T.mp3").path))
        let xml = try String(contentsOf: root.appendingPathComponent("rekordbox.xml"), encoding: .utf8)
        #expect(xml.contains("Name=\"Birmingham › Disco\""))

        // Untick Disco from Birmingham and drop Fred party: only those go.
        _ = try PlainFolderExporter.sync([.init(playlist: "House", folder: "Birmingham", files: [file])], to: vol)
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("Birmingham/Disco").path))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("Fred party").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Birmingham/House/01 - A - T.mp3").path))
    }
}
