import Testing
@testable import StickmateCore

struct MusicalKeyTests {
    @Test func parsesCamelot() {
        #expect(MusicalKey(parsing: "8A")?.musicalName == "Am")
        #expect(MusicalKey(parsing: "12b")?.musicalName == "E")
        #expect(MusicalKey(parsing: "13A") == nil)
    }

    @Test func parsesMusicalNames() {
        #expect(MusicalKey(parsing: "Am")?.camelot == "8A")
        #expect(MusicalKey(parsing: "C")?.camelot == "8B")
        #expect(MusicalKey(parsing: "Abm")?.camelot == "1A")
        #expect(MusicalKey(parsing: "G#m")?.camelot == "1A")
        #expect(MusicalKey(parsing: "Db")?.camelot == "3B")
        #expect(MusicalKey(parsing: "F# minor")?.camelot == "11A")
        #expect(MusicalKey(parsing: "Ebmin")?.camelot == "2A")
        #expect(MusicalKey(parsing: "B♭")?.camelot == "6B")
        #expect(MusicalKey(parsing: "nonsense") == nil)
    }

    @Test func keyFinderIndexMapping() {
        #expect(MusicalKey(keyFinderIndex: 0)?.musicalName == "A")     // A major → 11B
        #expect(MusicalKey(keyFinderIndex: 0)?.camelot == "11B")
        #expect(MusicalKey(keyFinderIndex: 1)?.camelot == "8A")       // A minor
        #expect(MusicalKey(keyFinderIndex: 6)?.camelot == "8B")       // C major
        #expect(MusicalKey(keyFinderIndex: 23)?.camelot == "1A")      // Ab minor
        #expect(MusicalKey(keyFinderIndex: 24) == nil)                // silence
        // Every index maps to a distinct key.
        #expect(Set((0..<24).compactMap { MusicalKey(keyFinderIndex: $0) }).count == 24)
    }

    @Test func roundTripAllKeys() {
        for n in 1...12 {
            for major in [true, false] {
                let k = MusicalKey(camelotNumber: n, isMajor: major)!
                #expect(MusicalKey(parsing: k.musicalName) == k)
                #expect(MusicalKey(parsing: k.camelot) == k)
            }
        }
    }

    @Test func compatibleKeysWrapAround() {
        let k = MusicalKey(parsing: "12A")!
        #expect(k.compatible.map(\.camelot) == ["12A", "1A", "11A", "12B"])
    }
}

struct AudioQualityTests {
    @Test func badges() {
        #expect(AudioQuality(origin: .original, codec: .wav).badge == "Original WAV")
        #expect(AudioQuality(origin: .original, codec: .mp3, kbps: 320).badge == "Original MP3 320")
        #expect(AudioQuality(origin: .stream, codec: .mp3, kbps: 128).badge == "MP3 128")
        #expect(AudioQuality(origin: .stream, codec: .aac, kbps: 256).badge == "AAC 256")
        #expect(AudioQuality(origin: .stream, codec: .aac, kbps: 317).badge == "AAC 320")
        // 130 kbps measured is still "128", never rounded up to a better tier.
        #expect(AudioQuality(origin: .stream, codec: .mp3, kbps: 130).badge == "MP3 128")
    }

    @Test func lowQuality() {
        #expect(AudioQuality(origin: .stream, codec: .mp3, kbps: 128).isLowQuality)
        #expect(AudioQuality(origin: .stream, codec: .aac, kbps: 160).isLowQuality)
        #expect(!AudioQuality(origin: .stream, codec: .aac, kbps: 256).isLowQuality)
        #expect(!AudioQuality(origin: .original, codec: .aiff).isLowQuality)
        #expect(!AudioQuality(origin: .original, codec: .mp3, kbps: 320).isLowQuality)
        #expect(AudioQuality(origin: .stream, codec: .opus, kbps: 64).isLowQuality)
    }

    @Test func neverReencodesLossy() {
        #expect(OutputPlan.decide(source: .init(origin: .stream, codec: .mp3, kbps: 128), keepLosslessAsAIFF: false) == .keep(ext: "mp3"))
        #expect(OutputPlan.decide(source: .init(origin: .stream, codec: .aac, kbps: 256), keepLosslessAsAIFF: false) == .keep(ext: "m4a"))
        #expect(OutputPlan.decide(source: .init(origin: .original, codec: .wav), keepLosslessAsAIFF: false) == .mp3(kbps: 320))
        #expect(OutputPlan.decide(source: .init(origin: .original, codec: .flac), keepLosslessAsAIFF: true) == .aiff)
        // Opus can't play on CDJs: encode, but at a modest tier, not 320.
        #expect(OutputPlan.decide(source: .init(origin: .stream, codec: .opus, kbps: 64), keepLosslessAsAIFF: false) == .mp3(kbps: 128))
    }
}

struct ListDiffTests {
    @Test func noChange() {
        #expect(ListDiff(old: [1, 2, 3], new: [1, 2, 3]).isEmpty)
    }

    @Test func addsAndRemoves() {
        let d = ListDiff(old: [1, 2, 3], new: [1, 3, 4])
        #expect(d.added == [4])
        #expect(d.removed == [2])
        #expect(!d.orderChanged)
        #expect(d.newOrder == [1, 3, 4])
    }

    @Test func reorderOnly() {
        let d = ListDiff(old: [1, 2, 3], new: [3, 1, 2])
        #expect(d.added.isEmpty && d.removed.isEmpty)
        #expect(d.orderChanged)
    }

    @Test func insertInMiddleIsNotReorder() {
        let d = ListDiff(old: [1, 2, 3], new: [1, 9, 2, 3])
        #expect(d.added == [9])
        #expect(!d.orderChanged)
    }

    @Test func duplicatesCollapsed() {
        let d = ListDiff(old: [1, 2], new: [1, 2, 1])
        #expect(d.isEmpty)
        #expect(d.newOrder == [1, 2])
    }

    @Test func emptyLists() {
        #expect(ListDiff<Int>(old: [], new: [1]).added == [1])
        #expect(ListDiff<Int>(old: [1], new: []).removed == [1])
    }
}

struct DownloadCheckTests {
    @Test func withinTolerance() {
        #expect(DownloadCheck.verify(expectedSeconds: 300, actualSeconds: 301.5) == .ok)
    }

    @Test func previewDetected() {
        #expect(DownloadCheck.verify(expectedSeconds: 300, actualSeconds: 30) == .previewOnly)
    }

    @Test func wrongFileDetected() {
        #expect(DownloadCheck.verify(expectedSeconds: 300, actualSeconds: 240) == .lengthMismatch(expected: 300, actual: 240))
    }

    @Test func shortTrackNotMistakenForPreview() {
        #expect(DownloadCheck.verify(expectedSeconds: 30, actualSeconds: 30.4) == .ok)
    }

    @Test func longMixGetsProportionalTolerance() {
        // 2-hour mix: 0.2% = 14.4 s tolerance (container padding varies on long files).
        #expect(DownloadCheck.verify(expectedSeconds: 7200, actualSeconds: 7210) == .ok)
    }
}

struct FormatChooserTests {
    func f(_ id: String, _ abr: Double?, pref: Int? = nil) -> SoundCloudFormat {
        SoundCloudFormat(formatID: id, ext: id.contains("mp3") ? "mp3" : "m4a", acodec: id.contains("mp3") ? "mp3" : "aac",
                         abr: abr, proto: "https", preference: pref)
    }

    @Test func previewsNeverChosen() {
        // What SoundCloud gives a logged-out visitor for a Go+ track.
        let formats = [f("hls_mp3_0_0_preview", 128, pref: -10), f("http_mp3_0_0_preview", 128, pref: -10)]
        #expect(FormatChooser.choose(formats) == nil)
    }

    @Test func originalBeatsStreams() {
        let formats = [f("http_mp3_1_0", 128), f("download", nil), f("hls_aac_256k", 256)]
        #expect(FormatChooser.choose(formats)?.formatID == "download")
    }

    @Test func bestStreamWins() {
        let formats = [f("http_mp3_1_0", 128), f("hls_aac_160k", 160), f("hls_aac_256k", 256), f("hls_opus_64", 64)]
        #expect(FormatChooser.choose(formats)?.formatID == "hls_aac_256k")
    }

    @Test func fullStreamChosenOverPreview() {
        let formats = [f("hls_aac_160k_preview", 160, pref: -10), f("http_mp3_1_0", 128)]
        #expect(FormatChooser.choose(formats)?.formatID == "http_mp3_1_0")
    }
}
