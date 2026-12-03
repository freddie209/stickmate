import Foundation
import Testing
@testable import StickmateCore

struct LockedTrackLabelTests {
    func track(drm: Bool) throws -> SoundCloudTrack {
        var t = try SoundCloudTrack(ytdlp: ["id": "716305924", "title": "Get Lucky", "duration": 30,
                                            "formats": [["format_id": "http_mp3_0_1_preview", "ext": "mp3"]]])
        t.drmProtected = drm
        return t
    }

    @Test func labelLockedIsProtectedNotGoPlus() async throws {
        let p = TrackProcessor(client: SoundCloudClient())
        #expect(await p.process(try track(drm: true)).status == .unavailable(TrackStatus.drmMessage))
        #expect(await p.process(try track(drm: false)).status == .previewOnly)
    }
}
