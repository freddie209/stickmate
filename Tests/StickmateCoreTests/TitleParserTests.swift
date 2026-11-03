import Testing
@testable import StickmateCore

struct TitleParserTests {
    func p(_ t: String, _ up: String = "Some Label", pub: String? = nil) -> ParsedTitle {
        TitleParser.parse(title: t, uploader: up, publisherArtist: pub)
    }

    @Test func simpleArtistTitle() {
        #expect(p("Deadmau5 - Strobe") == ParsedTitle(artist: "Deadmau5", title: "Strobe"))
    }

    @Test func remixKeptAndVersionExtracted() {
        let r = p("Fred again.. - Delilah (pull me out of this) (Kölsch Remix)", "Kölsch")
        #expect(r.artist == "Fred again..")
        #expect(r.title == "Delilah (pull me out of this) (Kölsch Remix)")
        #expect(r.version == "Kölsch Remix")
    }

    @Test func uploaderIsRemixerNotArtist() {
        // Remixer uploads someone else's track: artist must come from the title.
        let r = p("Fisher - Losing It (DJ Bob Edit)", "DJ Bob")
        #expect(r.artist == "Fisher")
        #expect(r.title == "Losing It (DJ Bob Edit)")
    }

    @Test func noSeparatorFallsBackToUploader() {
        let r = p("Sunset Groove", "Jane Doe")
        #expect(r == ParsedTitle(artist: "Jane Doe", title: "Sunset Groove"))
    }

    @Test func publisherArtistBeatsUploaderWhenNoSeparator() {
        let r = p("Sunset Groove", "Big Label Records", pub: "Jane Doe")
        #expect(r.artist == "Jane Doe")
    }

    @Test func freeDownloadJunkRemoved() {
        #expect(p("Artist - Track (Extended Mix) [FREE DOWNLOAD]").title == "Track (Extended Mix)")
        #expect(p("Artist - Track [Free DL]").title == "Track")
        #expect(p("Artist - Track (BUY = FREE DL)").title == "Track")
        #expect(p("Artist - Track | Free Download").title == "Track")
        #expect(p("Artist - Track (OUT NOW)").title == "Track")
    }

    @Test func freeDownloadWithVersionInSameBracketIsJunkButVersionInOtherKept() {
        let r = p("Artist - Track (Someone Remix) [FREE DL]")
        #expect(r.title == "Track (Someone Remix)")
        #expect(r.version == "Someone Remix")
    }

    @Test func premierePrefixRemoved() {
        #expect(p("PREMIERE: Artist - Track").artist == "Artist")
        #expect(p("[Premiere] Artist - Track").artist == "Artist")
    }

    @Test func dashedRemixBecomesBracketed() {
        let r = p("Artist - Track - Someone Remix")
        #expect(r.title == "Track (Someone Remix)")
        #expect(r.version == "Someone Remix")
    }

    @Test func enDashAndEmDash() {
        #expect(p("Artist – Track").artist == "Artist")
        #expect(p("Artist — Track").title == "Track")
    }

    @Test func featNormalised() {
        let r = p("Artist ft. Singer - Track")
        #expect(r.artist == "Artist feat. Singer")
        let r2 = p("Artist - Track featuring Singer")
        #expect(r2.title == "Track (feat. Singer)")
        let r3 = p("Artist - Track (feat Singer) (VIP)")
        #expect(r3.title == "Track (feat. Singer) (VIP)")
        #expect(r3.version == "VIP")
    }

    @Test func hyphenInsideNameIsNotSeparator() {
        let r = p("Jay-Z - Track")
        #expect(r.artist == "Jay-Z")
        let r2 = p("A-Trak - Barbra Streisand-ish")
        #expect(r2.artist == "A-Trak")
        #expect(r2.title == "Barbra Streisand-ish")
    }

    @Test func separatorInsideBracketsIgnored() {
        let r = p("Track (Artist - Live at Somewhere)", "Uploader")
        #expect(r.artist == "Uploader")
        #expect(r.title == "Track (Artist - Live at Somewhere)")
    }

    @Test func extraWhitespaceAndQuotes() {
        let r = p("  Artist   -   \"Track\"  ")
        #expect(r == ParsedTitle(artist: "Artist", title: "Track"))
    }

    @Test func multipleArtists() {
        #expect(p("Artist A & Artist B - Track").artist == "Artist A & Artist B")
        #expect(p("Artist A x Artist B - Track").artist == "Artist A x Artist B")
    }

    @Test func bootlegAndFlipAreVersions() {
        #expect(p("Artist - Track (Someone Bootleg)").version == "Someone Bootleg")
        #expect(p("Artist - Track (Someone Flip)").version == "Someone Flip")
        #expect(p("Artist - Track").version == nil)
    }
}
