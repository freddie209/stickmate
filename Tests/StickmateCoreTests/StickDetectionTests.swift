import Foundation
import Testing
@testable import StickmateCore

struct StickDetectionTests {
    func stick(_ change: (inout USBManager.VolumeFacts) -> Void = { _ in }) -> USBManager.VolumeFacts {
        var f = USBManager.VolumeFacts(path: "/Volumes/TUNES", resolvedPath: "/Volumes/TUNES", isRootFileSystem: false, isInternal: false,
                                       isRemovable: true, isEjectable: true, typeName: "exfat", onStartupDisk: false, deviceIsInternal: false)
        change(&f)
        return f
    }

    @Test func aRealStickCounts() {
        #expect(USBManager.isStick(stick()))
        #expect(USBManager.isStick(stick { $0.isRemovable = false }))      // some sticks only say "ejectable"
    }

    @Test func theMacsOwnDiskNeverCounts() {
        // "/Volumes/Macintosh HD" is a link to "/" — the Mac's startup disk.
        #expect(!USBManager.isStick(stick { $0.path = "/Volumes/Macintosh HD"; $0.resolvedPath = "/" }))
        #expect(!USBManager.isStick(stick { $0.isRootFileSystem = true }))
        #expect(!USBManager.isStick(stick { $0.onStartupDisk = true }))
        #expect(!USBManager.isStick(stick { $0.isInternal = true }))
        #expect(!USBManager.isStick(stick { $0.isInternal = nil }))           // macOS didn't say: play safe
        #expect(!USBManager.isStick(stick { $0.deviceIsInternal = true }))
        #expect(!USBManager.isStick(stick { $0.isRemovable = false; $0.isEjectable = false }))
        #expect(!USBManager.isStick(stick { $0.path = "/"; $0.resolvedPath = "/" }))
        #expect(!USBManager.isStick(stick { $0.path = "/Volumes/Stickmate"; $0.typeName = "hfs" }))    // our own .dmg
    }

    /// On this Mac: the startup disk is never listed, whatever is plugged in.
    @Test func startupDiskIsNotListed() throws {
        let root = try #require(USBManager.facts(for: URL(fileURLWithPath: "/")))
        #expect(!USBManager.isStick(root))
        if let hd = USBManager.facts(for: URL(fileURLWithPath: "/Volumes/Macintosh HD")) { #expect(!USBManager.isStick(hd)) }
        #expect(!USBManager.removableVolumes().contains { $0.url.resolvingSymlinksInPath().path == "/" })
        let fake = USBVolume(url: URL(fileURLWithPath: "/Volumes/Macintosh HD"), name: "Macintosh HD", format: "apfs",
                             capacityBytes: 0, freeBytes: 0, uuid: nil)
        #expect(throws: USBManager.NotAStickError.self) { try USBManager.clearRekordboxData(on: fake) }
    }
}
