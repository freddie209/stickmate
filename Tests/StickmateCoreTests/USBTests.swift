import Foundation
import Testing
@testable import StickmateCore

struct USBTests {
    @Test func planFindsLeftoversAndAdds() {
        let p = USBPlan(ticked: ["House Party", "Black Tie"], onStick: ["Black Tie", "Old Gig"])
        #expect(p.toAdd == ["House Party"])
        #expect(p.alreadyThere == ["Black Tie"])
        #expect(p.leftovers == ["Old Gig"])
        #expect(p.needsClear)
        #expect(!USBPlan(ticked: ["A", "B"], onStick: ["A"]).needsClear)   // only adding → no clearing needed
        #expect(USBPlan(ticked: [], onStick: ["A"]).leftovers == ["A"])     // untick everything → clear
    }

    @Test func deckCompatibleFormats() {
        func v(_ f: String) -> USBVolume { USBVolume(url: URL(fileURLWithPath: "/Volumes/X"), name: "X", format: f, capacityBytes: 0, freeBytes: 0) }
        #expect(v("exfat").isDeckCompatible)
        #expect(v("msdos").isDeckCompatible)
        #expect(v("hfs").isDeckCompatible)
        #expect(!v("ntfs").isDeckCompatible)
        #expect(!v("apfs").isDeckCompatible)
        #expect(v("msdos").formatName == "FAT32")
    }

    @Test func plainFolderFileNames() {
        #expect(PlainFolderExporter.fileName(index: 1, artist: "Fatboy Slim", title: "Praise You (PDM Remix)", ext: "m4a")
                == "01 - Fatboy Slim - Praise You (PDM Remix).m4a")
        #expect(PlainFolderExporter.fileName(index: 12, artist: "AC/DC", title: "T: N?", ext: "mp3") == "12 - AC DC - T N.mp3")
    }

    @Test func plainFolderSyncMirrorsTicksAndLeavesOtherFilesAlone() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("stickmate-usb-test-\(UUID().uuidString)")
        let stick = base.appendingPathComponent("STICK"), src = base.appendingPathComponent("src")
        try fm.createDirectory(at: stick, withIntermediateDirectories: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let a = src.appendingPathComponent("a.mp3"), b = src.appendingPathComponent("b.m4a")
        try Data("aaaa".utf8).write(to: a); try Data("bbbbbb".utf8).write(to: b)
        try Data("mine".utf8).write(to: stick.appendingPathComponent("my-own-file.txt"))   // not Stickmate's
        let vol = USBVolume(url: stick, name: "STICK", format: "exfat", capacityBytes: 0, freeBytes: 0)

        let first = try PlainFolderExporter.sync([
            .init(playlist: "Gig", files: [(a, "Art", "One", 128, "Am", 200), (b, "Art", "Two", nil, nil, 180)]),
            .init(playlist: "Old", files: [(a, "Art", "One", 128, "Am", 200)]),
        ], to: vol)
        #expect(first == 3)
        let root = stick.appendingPathComponent("Stickmate")
        #expect(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("Gig").path).sorted()
                == ["01 - Art - One.mp3", "02 - Art - Two.m4a"])

        // Untick "Old", reorder "Gig": nothing re-copied that's unchanged, "Old" removed, own file kept.
        let second = try PlainFolderExporter.sync([
            .init(playlist: "Gig", files: [(b, "Art", "Two", nil, nil, 180), (a, "Art", "One", 128, "Am", 200)]),
        ], to: vol)
        #expect(second == 2)   // renumbered names are new files
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("Old").path))
        #expect(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("Gig").path).sorted()
                == ["01 - Art - Two.m4a", "02 - Art - One.mp3"])
        #expect(fm.fileExists(atPath: stick.appendingPathComponent("my-own-file.txt").path))
        let xml = try String(contentsOf: root.appendingPathComponent("rekordbox.xml"), encoding: .utf8)
        #expect(xml.contains("<NODE Name=\"Gig\" Type=\"1\""))
        #expect(!xml.contains("Name=\"Old\""))
    }

    @Test func clearingOnlyTouchesRekordboxFolders() throws {
        let fm = FileManager.default
        let stick = fm.temporaryDirectory.appendingPathComponent("stickmate-clear-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stick) }
        try fm.createDirectory(at: stick.appendingPathComponent("PIONEER/rekordbox"), withIntermediateDirectories: true)
        try fm.createDirectory(at: stick.appendingPathComponent("Contents/Artist"), withIntermediateDirectories: true)
        try fm.createDirectory(at: stick.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        try USBManager.clearRekordboxData(on: USBVolume(url: stick, name: "S", format: "exfat", capacityBytes: 0, freeBytes: 0))
        #expect(!fm.fileExists(atPath: stick.appendingPathComponent("PIONEER").path))
        #expect(!fm.fileExists(atPath: stick.appendingPathComponent("Contents").path))
        #expect(fm.fileExists(atPath: stick.appendingPathComponent("Photos").path))
    }

    @Test func noRekordboxDataMeansNothingIsCleared() throws {
        let fm = FileManager.default
        let stick = fm.temporaryDirectory.appendingPathComponent("stickmate-clear2-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stick) }
        // A "Contents" folder on a stick without a rekordbox library isn't rekordbox's — leave it.
        try fm.createDirectory(at: stick.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try USBManager.clearRekordboxData(on: USBVolume(url: stick, name: "S", format: "exfat", capacityBytes: 0, freeBytes: 0))
        #expect(fm.fileExists(atPath: stick.appendingPathComponent("Contents").path))
    }
}

struct PlaylistSearchTests {
    @Test func matchesIgnoringCaseAccentsEmojiAndWordOrder() {
        #expect(PlaylistSearch.matches("Flora Disco house", query: "disco"))
        #expect(PlaylistSearch.matches("Flora Disco house", query: "house flora"))
        #expect(PlaylistSearch.matches("Café Del Mar 🌅", query: "cafe del"))
        #expect(PlaylistSearch.matches("TEKKNO GYM MUSIC 2025 🔱", query: "tekkno 2025"))
        #expect(!PlaylistSearch.matches("Easy Techno", query: "house"))
        #expect(PlaylistSearch.matches("Anything", query: "  "))
    }
}
