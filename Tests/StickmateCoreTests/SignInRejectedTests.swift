import Foundation
import Testing
@testable import StickmateCore

struct SignInRejectedTests {
    let warning = "WARNING: [soundcloud] Unable to download webpage: HTTP Error 400: Bad Request\nWARNING: [soundcloud] Provided authorization token is invalid. Continuing as guest\n"

    @Test func rejectedSignInIsNoticed() {
        #expect(SoundCloudClient.signInRejected(stderr: warning))
        #expect(!SoundCloudClient.signInRejected(stderr: "WARNING: [soundcloud] something else"))
    }

    @Test func failingAsAGuestMeansReconnect() {
        let e = SoundCloudClient.friendly(code: 1, message: warning + "ERROR: Postprocessing: Error opening output files")
        #expect(e == .notSignedIn)
        #expect(SoundCloudClient.friendly(code: 1, message: "ERROR: HTTP Error 404: Not Found") != .notSignedIn)
    }
}
