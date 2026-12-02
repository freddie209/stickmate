import Foundation
import StickmateAnalysis
import StickmateCore

// Developer / spike tool. The real app is Stickmate.app; this is for testing pieces from Terminal.
//
//   stickmate analyse <file>...             BPM + key of local files
//   stickmate playlist <url> [--aiff]       download a whole playlist into ~/Music/Stickmate
//   stickmate track <url>                   download one track
//   stickmate music-folder <folder>         list the playlists Stickmate would show for a music folder
//
// A SoundCloud session token is read from $STICKMATE_SC_TOKEN (the app uses the Keychain).

let args = Array(CommandLine.arguments.dropFirst())
let token = ProcessInfo.processInfo.environment["STICKMATE_SC_TOKEN"]
let client = SoundCloudClient(oauthToken: token)

func printTrack(_ t: LibraryTrack) {
    let bpm = t.bpm.map { String(format: "%6.2f", $0) } ?? "   —  "
    let key = t.key?.camelot.padding(toLength: 3, withPad: " ", startingAt: 0) ?? " — "
    let q = (t.quality?.badge ?? "—").padding(toLength: 18, withPad: " ", startingAt: 0)
    print("\(bpm)  \(key)  \(q)  \(t.artist) – \(t.title)   [\(t.status.label)]" + (t.note.map { "  ⚠️ \($0)" } ?? ""))
}

switch args.first {
case "analyse", "analyze":
    for path in args.dropFirst() {
        let url = URL(fileURLWithPath: path)
        let started = Date()
        let r = try await Media().analyse(url)
        print(String(format: "%@  BPM %@  key %@  (%.1fs)", url.lastPathComponent,
                     r.bpm.map { String(format: "%.2f", $0) } ?? "—", r.key?.camelot ?? "—", Date().timeIntervalSince(started)))
    }

case "beats":   // debug: raw beat positions from the tracker
    let samples = try await Media().decodeMono(URL(fileURLWithPath: args[1]))
    let beats = Analyzer.beats(monoSamples: samples, sampleRate: 44_100)
    let gaps = zip(beats.dropFirst(), beats).map { $0 - $1 }
    print("beats:", beats.count, "first:", beats.prefix(6).map { String(format: "%.3f", $0) })
    print("gaps:", gaps.prefix(12).map { String(format: "%.4f", $0) }, "mean:", gaps.reduce(0, +) / Double(max(1, gaps.count)))

case "render":  // debug: stickmate render <in> <out.mp3|.aiff|.m4a> [cover.jpg]
    let media = Media()
    let src = URL(fileURLWithPath: args[1]), dst = URL(fileURLWithPath: args[2])
    let info = try await media.probe(src)
    let q = info.quality(origin: .original)
    let plan: OutputPlan = dst.pathExtension == "aiff" ? .aiff : OutputPlan.decide(source: q, keepLosslessAsAIFF: false)
    let a = try await media.analyse(src)
    let tags = TrackTags(title: "Test Track (Someone Remix)", artist: "Test Artist", genre: "House", year: 2026,
                         uploader: "Uploader", comment: "https://soundcloud.com/x/y", bpm: a.bpm, key: a.key,
                         durationMs: Int(info.durationSeconds * 1000))
    try await media.render(source: src, plan: plan, tags: tags, artwork: args.count > 3 ? URL(fileURLWithPath: args[3]) : nil,
                           to: dst, sourceBits: info.bitsPerSample)
    print("source:", q.badge, "plan:", plan, "→", dst.lastPathComponent)

case "find":   // stickmate find <soundcloud track url>  — candidates for a locked track
    var info = try await client.track(url: args[1])
    // --duration N: the full length, when this account only sees the 30 s preview length.
    if let i = args.firstIndex(of: "--duration"), let d = Double(args[i + 1]) { info.durationSeconds = d }
    print("Looking for: \(info.parsed.artist) – \(info.parsed.title)  (\(Int(info.durationSeconds)) s)")
    let (offered, rejected) = try await AltSourceFinder(client: client).search(for: info)
    if offered.isEmpty { print("  No safe match found.") }
    for (i, r) in offered.enumerated() {
        let label = r.verdict == .strong ? "✅ strong" : { if case .possible(let why) = r.verdict { return "⚠️  \(why)" }; return "" }()
        print("  [\(i + 1)] \(label)  \(Int(r.candidate.durationSeconds ?? 0)) s  \(r.candidate.title)  — \(r.candidate.channel)\n      \(r.candidate.url)")
    }
    if args.contains("-v") {
        for r in rejected { if case .rejected(let why) = r.verdict { print("  ✗ \(why): \(r.candidate.title) (\(Int(r.candidate.durationSeconds ?? 0)) s)") } }
    } else if !rejected.isEmpty { print("  (\(rejected.count) other results rejected — add -v to see why)") }

case "use":    // stickmate use <soundcloud track url> <approved candidate url> [--duration N]
    var info = try await client.track(url: args[1])
    if let i = args.firstIndex(of: "--duration"), let d = Double(args[i + 1]) { info.durationSeconds = d }
    let cand = AltCandidate(source: args[2].contains("bandcamp") ? .bandcamp : .youtube, url: args[2],
                            title: "", channel: "", durationSeconds: nil)
    printTrack(await TrackProcessor(client: client).attach(candidate: cand, to: info))

case "music-folder":  // stickmate music-folder <folder> — what Stickmate would show for it (read-only)
    for f in MyMusicFolder.scan(URL(fileURLWithPath: args[1], isDirectory: true)) {
        let cloud = f.files.filter(MyMusicFolder.needsDownload).count
        print("\(f.title): \(f.files.count) file\(f.files.count == 1 ? "" : "s")\(cloud > 0 ? " (\(cloud) only in iCloud)" : "")")
    }

case "playlists":  // stickmate playlists <profile url>
    for p in try await client.playlists(ofProfile: args[1]) { print("[\(p.kind.rawValue)] \(p.title) — \(p.url)") }

case "track":
    guard let url = args.dropFirst().first else { print("usage: stickmate track <url>"); exit(2) }
    let p = TrackProcessor(client: client)
    printTrack(await p.process(trackURL: url) { print($0) })

case "playlist":
    guard let url = args.dropFirst().first else { print("usage: stickmate playlist <url> [--aiff]"); exit(2) }
    let settings = ProcessorSettings(keepLosslessAsAIFF: args.contains("--aiff"))
    let playlist = try await client.playlist(url: url)
    print("“\(playlist.title)” — \(playlist.trackIDs.count) tracks")
    let processor = TrackProcessor(client: client, settings: settings)
    let results = try await Downloader(processor: processor, maxParallel: 4).run(playlist: playlist) { print($0) }
    print("\nIn playlist order:")
    for id in playlist.trackIDs { if let t = results[id] { printTrack(t) } }
    let ok = results.values.filter { $0.status == .downloaded }.count
    print("\n\(ok)/\(playlist.trackIDs.count) downloaded. Files are in \(settings.musicDirectory.path)/Tracks")
    let manifest = settings.musicDirectory.appendingPathComponent("spike-\(LibraryPaths.safeFileName(playlist.title)).json")
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
    try enc.encode(SpikeManifest(playlist: playlist, tracks: playlist.trackIDs.compactMap { results[$0] })).write(to: manifest)
    print("Details: \(manifest.path)")

default:
    print("""
    stickmate analyse <file>...
    stickmate track <soundcloud track url>
    stickmate playlist <soundcloud playlist url> [--aiff]
    """)
}

struct SpikeManifest: Codable {
    var playlist: SoundCloudPlaylist
    var tracks: [LibraryTrack]
}
