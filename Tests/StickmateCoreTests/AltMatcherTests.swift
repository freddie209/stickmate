import Testing
@testable import StickmateCore

struct AltMatcherTests {
    let stupidisco = AltMatcher.Target(artist: "Junior Jack", title: "Stupidisco (David Penn Remix)", durationSeconds: 372)
    let catgroove = AltMatcher.Target(artist: "Parov Stelar", title: "Catgroove (Club Version)", durationSeconds: 309.6)
    let doYouWant = AltMatcher.Target(artist: "Charles J", title: "Do You Want (Original Mix)", durationSeconds: 400)

    func yt(_ title: String, _ channel: String = "Some Channel", _ d: Double?) -> AltCandidate {
        AltCandidate(source: .youtube, url: "https://youtube.com/watch?v=x", title: title, channel: channel, durationSeconds: d)
    }

    @Test func exactRemixMatches() {
        #expect(AltMatcher.judge(yt("Junior Jack - Stupidisco (David Penn Remix)", "Defected Records", 373), target: stupidisco) == .strong)
    }

    @Test func officialVideoDecorationIgnored() {
        #expect(AltMatcher.judge(yt("Junior Jack - Stupidisco (David Penn Remix) [Official Audio]", "Defected", 371), target: stupidisco) == .strong)
    }

    @Test func originalNeverMatchesRemix() {
        let v = AltMatcher.judge(yt("Junior Jack - Stupidisco", "Junior Jack", 372), target: stupidisco)
        #expect(!v.isOffered)
        let v2 = AltMatcher.judge(yt("Junior Jack - Stupidisco (Original Mix)", "x", 372), target: stupidisco)
        #expect(!v2.isOffered)
    }

    @Test func otherRemixerNeverMatches() {
        let v = AltMatcher.judge(yt("Junior Jack - Stupidisco (Dimitri Vegas Remix)", "x", 372), target: stupidisco)
        #expect(v == .rejected("Different remix: Dimitri Vegas Remix"))
    }

    @Test func remixNeverMatchesOriginal() {
        let v = AltMatcher.judge(yt("Charles J - Do You Want (Someone Remix)", "x", 400), target: doYouWant)
        #expect(!v.isOffered)
    }

    @Test func originalMixLabelEqualsNoLabel() {
        #expect(AltMatcher.judge(yt("Charles J - Do You Want", "Charles J - Topic", 401), target: doYouWant) == .strong)
    }

    @Test func topicChannelProvidesArtist() {
        // YouTube Music "Topic" uploads have just the title; the channel is the artist.
        #expect(AltMatcher.judge(yt("Catgroove (Club Version)", "Parov Stelar - Topic", 310), target: catgroove) == .strong)
    }

    @Test func liveAndSpedUpRejected() {
        #expect(!AltMatcher.judge(yt("Parov Stelar - Catgroove (Club Version) LIVE", "x", 310), target: catgroove).isOffered)
        #expect(!AltMatcher.judge(yt("Parov Stelar - Catgroove (Club Version) sped up", "x", 310), target: catgroove).isOffered)
    }

    @Test func lengthRules() {
        #expect(AltMatcher.judge(yt("Parov Stelar - Catgroove (Club Version)", "x", 316), target: catgroove)
                == .possible("Length differs by 6 s"))
        #expect(!AltMatcher.judge(yt("Parov Stelar - Catgroove (Club Version)", "x", 340), target: catgroove).isOffered)
        #expect(AltMatcher.judge(yt("Parov Stelar - Catgroove (Club Version)", "x", nil), target: catgroove)
                == .possible("Length unknown – check it"))
    }

    @Test func differentSongRejected() {
        #expect(AltMatcher.judge(yt("Parov Stelar - Booty Swing", "x", 310), target: catgroove) == .rejected("Different title"))
        #expect(AltMatcher.judge(yt("Someone Else - Catgroove (Club Version)", "Other", 310), target: catgroove) == .rejected("Different artist"))
    }

    @Test func extendedRemixWordingVariants() {
        let t = AltMatcher.Target(artist: "Weiss", title: "Feel My Needs (Purple Disco Machine Extended Mix)", durationSeconds: 330)
        #expect(AltMatcher.judge(yt("Weiss - Feel My Needs (Purple Disco Machine Extended Remix)", "x", 331), target: t) == .strong)
        // Purple Disco Machine radio edit at a very different length → rejected by length.
        #expect(!AltMatcher.judge(yt("Weiss - Feel My Needs (Purple Disco Machine Remix) [Radio Edit]", "x", 200), target: t).isOffered)
    }

    @Test func mixSignatures() {
        #expect(AltMatcher.mixSignature("David Penn Remix").remixer == ["david", "penn"])
        #expect(AltMatcher.mixSignature("Extended Mix") == .init(remixer: [], kind: "", length: "extended"))
        #expect(AltMatcher.mixSignature(nil) == .init(remixer: [], kind: "", length: ""))
        #expect(AltMatcher.mixSignature("Gee & Cemode's 2022 Refunk").kind == "remix")
    }
}

/// Cases from searching the locked Disco House tracks.
struct AltMatcherRealWorldTests {
    func yt(_ title: String, _ channel: String = "Some Channel", _ d: Double?) -> AltCandidate {
        AltCandidate(source: .youtube, url: "https://youtube.com/watch?v=x", title: title, channel: channel, durationSeconds: d)
    }
    let onMyMind = AltMatcher.Target(artist: "Diplo", title: "On My Mind (Purple Disco Machine Remix (Extended))", durationSeconds: 442)

    @Test func alteredAudioRejected() {
        #expect(!AltMatcher.judge(yt("Diplo, SIDEPIECE - On My Mind (Purple Disco Machine Remix) | (Bass Boosted)", "Bass Boosted", 446), target: onMyMind).isOffered)
        #expect(!AltMatcher.judge(yt("Diplo, SIDEPIECE - On My Mind ( Purple Disco Machine Remix (Extended )) | ALFfx' Gems AI Treatment", "ALFfx Visual DJ", 443), target: onMyMind).isOffered)
    }

    @Test func reversedTitleArtistOrder() {
        #expect(AltMatcher.judge(yt("On My Mind (Purple Disco Machine Extended Remix) - Diplo feat. Sidepiece", "x", 444), target: onMyMind) == .strong)
    }

    @Test func leadingTrackNumberIgnored() {
        let t = AltMatcher.Target(artist: "Charles J", title: "Do You Want (Original Mix)", durationSeconds: 253)
        #expect(AltMatcher.judge(yt("10 - Charles J - Do You Want (Original Mix)", "x", 254), target: t) == .strong)
    }

    @Test func unknownUploaderButEverythingElseMatchesIsOfferedWithNote() {
        let t = AltMatcher.Target(artist: "Praise Cats", title: "Shined On Me (Les Bisous Remix) [feat. Andrea Love]", durationSeconds: 168)
        let v = AltMatcher.judge(yt("Shined On Me (Les Bisous Remix)", "Random Uploads 99", 169), target: t)
        #expect(v == .possible("Uploaded by Random Uploads 99 – check it's the right artist"))
        // …but not if the length is off as well.
        #expect(!AltMatcher.judge(yt("Shined On Me (Les Bisous Remix)", "Random Uploads 99", 200), target: t).isOffered)
    }

    @Test func friendlyReasons() {
        let t = AltMatcher.Target(artist: "Junior Jack", title: "Stupidisco (David Penn Remix)", durationSeconds: 191)
        #expect(AltMatcher.judge(yt("Junior Jack - Stupidisco (David Penn Remix) LIVE", "x", 191), target: t) == .rejected("It's a “live” version"))
    }

    @Test func squashedArtistNamesMatch() {
        let t = AltMatcher.Target(artist: "PurpleDiscoMachine", title: "Body Funk (Edit)", durationSeconds: 154)
        #expect(AltMatcher.judge(yt("Body Funk (Edit)", "Purple Disco Machine", 154), target: t) == .strong)
    }

    @Test func editLabelOfferedOnlyWhenLengthMatchesExactly() {
        let t = AltMatcher.Target(artist: "Moloko", title: "Sing It Back (Mousse T's Feel Love Mix)", durationSeconds: 364)
        #expect(AltMatcher.judge(yt("Sing It Back (Mousse T's Feel Love Mix) (Edit)", "Moloko - Topic", 365), target: t)
                == .possible("Labelled “edit” – but the length matches yours exactly"))
        #expect(!AltMatcher.judge(yt("Sing It Back (Mousse T's Feel Love Mix) (Edit)", "Moloko - Topic", 300), target: t).isOffered)
        // Live stays rejected even at the same length.
        #expect(!AltMatcher.judge(yt("Moloko - Sing It Back (Mousse T's Feel Love Mix) LIVE", "x", 364), target: t).isOffered)
    }

    @Test func camelCaseSplitForSearch() {
        #expect(TitleParser.splitCamelCase("PurpleDiscoMachine") == "Purple Disco Machine")
        #expect(TitleParser.splitCamelCase("Fatboy Slim") == "Fatboy Slim")
        #expect(TitleParser.splitCamelCase("deadmau5") == "deadmau5")
    }
}
