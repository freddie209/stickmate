import Foundation
import Testing
@testable import StickmateCore

struct DownloadETATests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func waitsForAFewTracksThenEstimates() {
        var eta = DownloadETA()
        eta.trackFinished(at: t0)
        eta.trackFinished(at: t0 + 10)
        #expect(eta.timeLeft(remaining: 100, now: t0 + 10) == nil)       // too soon to tell
        eta.trackFinished(at: t0 + 20)
        eta.trackFinished(at: t0 + 30)
        #expect(eta.secondsPerTrack(now: t0 + 30) == 10)
        #expect(eta.timeLeft(remaining: 100, now: t0 + 30) == "About 15 min left")   // 1000 s ≈ 17 → nearest 5
        #expect(eta.timeLeft(remaining: 0, now: t0 + 30) == nil)
    }

    @Test func aStallMakesItLonger() {
        var eta = DownloadETA()
        for i in 0..<4 { eta.trackFinished(at: t0 + Double(i) * 10) }
        let quick = eta.secondsPerTrack(now: t0 + 30)!
        let stalled = eta.secondsPerTrack(now: t0 + 120)!
        #expect(stalled > quick)
    }

    @Test func aLongPauseStartsAgain() {
        var eta = DownloadETA()
        for i in 0..<4 { eta.trackFinished(at: t0 + Double(i) * 10) }
        eta.trackFinished(at: t0 + 3600)                                  // the Mac slept
        #expect(eta.secondsPerTrack(now: t0 + 3600) == nil)
    }

    @Test func friendlyWording() {
        #expect(DownloadETA.describe(seconds: 20) == "Less than a minute left")
        #expect(DownloadETA.describe(seconds: 70) == "About 1 min left")
        #expect(DownloadETA.describe(seconds: 7 * 60) == "About 7 min left")
        #expect(DownloadETA.describe(seconds: 42 * 60) == "About 40 min left")
        #expect(DownloadETA.describe(seconds: 62 * 60) == "About 1 hr left")
        #expect(DownloadETA.describe(seconds: 100 * 60) == "About 1 hr 45 min left")
    }
}
