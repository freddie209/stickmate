import Foundation
import Testing
@testable import StickmateCore

struct SetDownloadTests {
    @Test func streamsInPiecesAreRecognised() {
        #expect(SoundCloudFormat(formatID: "hls_aac_160k", proto: "m3u8_native").isStreamedInPieces)
        #expect(SoundCloudFormat(formatID: "hls_mp3_1_0", proto: nil).isStreamedInPieces)
        #expect(!SoundCloudFormat(formatID: "http_mp3_1_0", proto: "https").isStreamedInPieces)
        #expect(!SoundCloudFormat(formatID: "download", proto: "https").isStreamedInPieces)
    }

    @Test func brokenLeftoverIsRecognisedAndCleared() throws {
        let e = StickmateError.processFailed(tool: "yt-dlp", code: 1,
            message: "ERROR: Postprocessing: Error opening input files: Invalid data found when processing input")
        #expect(SoundCloudClient.isBrokenLeftover(e))
        #expect(!SoundCloudClient.isBrokenLeftover(.processFailed(tool: "yt-dlp", code: 1, message: "HTTP Error 403")))

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("sm-left-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        for n in ["sc42.m4a", "sc42.m4a.ytdl", "sc421.m4a", "cover.jpg"] { fm.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data()) }
        SoundCloudClient.removeLeftovers(of: "42", in: dir)
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == ["cover.jpg", "sc421.m4a"])
    }
}
